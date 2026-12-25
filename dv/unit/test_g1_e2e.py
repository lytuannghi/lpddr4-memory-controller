import os
import random
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

# CSR Offsets
CSR_VERSION        = 0x000
CSR_CTRL           = 0x004
CSR_ADDR_MAP_CFG   = 0x008
CSR_TIMING_CFG_0   = 0x00C
CSR_STATUS         = 0x02C
CSR_ERR_STATUS     = 0x030
CSR_PERF_CTRL      = 0x034
CSR_PERF_CYCLES    = 0x040
CSR_PERF_RD_CNT    = 0x044
CSR_PERF_WR_CNT    = 0x048
CSR_PERF_ROW_HIT   = 0x04C
CSR_PERF_ROW_MISS  = 0x050
CSR_PERF_ROW_EMPTY = 0x054
CSR_PERF_AXI_STALL = 0x05C

CMD_NOP, CMD_ACT, CMD_PRE, CMD_PREA, CMD_RD, CMD_WR, CMD_REFAB, CMD_REFPB = range(8)


def ref_map(byte_addr: int, sel: int):
    line = (byte_addr >> 6) & 0xFFFFFF
    row = (line >> 9) & 0x7FFF
    if sel == 0:
        bank = (line >> 6) & 0x7
        col = line & 0x3F
    elif sel == 1:
        col = (line >> 3) & 0x3F
        bank = line & 0x7
    elif sel == 2:
        bank = ((line >> 6) & 0x7) ^ ((line >> 9) & 0x7)
        col = line & 0x3F
    else:
        bank = ((line >> 6) & 0x7) ^ ((line >> 10) & 0x7)
        col = line & 0x3F
    return row, bank, col


class DFIMonitor:
    """Observes DFI commands and asserts timing gaps directly on external pins."""
    def __init__(self, dut):
        self.dut = dut
        self.cycle = 0
        self.cmds = []
        self.last_act_bank = {}
        self.last_pre_bank = {}
        self.last_wr_cycle = None
        self.last_rd_cycle = None
        self.wr_data_beats = []
        self.rd_data_beats = []
        self.wr_en_starts = []
        self.rd_en_starts = []
        self._prev_wren = 0
        self._prev_rden = 0
        self._wr_burst_len = 0
        self._rd_burst_len = 0

    async def run(self):
        while True:
            await RisingEdge(self.dut.clk)
            if int(self.dut.por_rst_n.value) == 0 or int(self.dut.warm_rst_n.value) == 0:
                self.last_act_bank.clear()
                self.last_pre_bank.clear()
                self.last_wr_cycle = None
                self.last_rd_cycle = None
                self._prev_wren = 0
                self._prev_rden = 0
                self._wr_burst_len = 0
                self._rd_burst_len = 0
                self.cycle += 1
                continue
            if int(self.dut.obs_dfi_cmd_valid.value) == 1:
                c = int(self.dut.obs_dfi_cmd.value)
                bk = int(self.dut.obs_dfi_bank.value)
                rw = int(self.dut.obs_dfi_row.value)
                cl = int(self.dut.obs_dfi_col.value)
                self.cmds.append((self.cycle, c, bk, rw, cl))
                if c == CMD_ACT:
                    if bk in self.last_pre_bank:
                        gap = self.cycle - self.last_pre_bank[bk]
                        assert gap >= 20, f"tRP violated bank={bk} gap={gap} < 20"
                    self.last_act_bank[bk] = self.cycle
                elif c == CMD_PRE:
                    if bk in self.last_act_bank:
                        gap = self.cycle - self.last_act_bank[bk]
                        assert gap >= 45, f"tRAS violated bank={bk} gap={gap} < 45"
                    if self.last_wr_cycle is not None:
                        gap = self.cycle - self.last_wr_cycle
                        assert gap >= 38, f"WR->PRE (WL+8+tWR) violated gap={gap} < 38"
                    if self.last_rd_cycle is not None:
                        gap = self.cycle - self.last_rd_cycle
                        assert gap >= 8, f"RD->PRE (tRTP) violated gap={gap} < 8"
                    self.last_pre_bank[bk] = self.cycle
                elif c == CMD_PREA:
                    for b in range(8):
                        self.last_pre_bank[b] = self.cycle
                elif c == CMD_WR:
                    if bk in self.last_act_bank:
                        gap = self.cycle - self.last_act_bank[bk]
                        assert gap >= 20, f"tRCD(WR) violated bank={bk} gap={gap} < 20"
                    if self.last_rd_cycle is not None:
                        gap = self.cycle - self.last_rd_cycle
                        assert gap >= 25, f"R->W violated gap={gap} < 25"
                    self.last_wr_cycle = self.cycle
                elif c == CMD_RD:
                    if bk in self.last_act_bank:
                        gap = self.cycle - self.last_act_bank[bk]
                        assert gap >= 20, f"tRCD(RD) violated bank={bk} gap={gap} < 20"
                    if self.last_wr_cycle is not None:
                        gap = self.cycle - self.last_wr_cycle
                        assert gap >= 30, f"W->R violated gap={gap} < 30"
                    self.last_rd_cycle = self.cycle

            wren = int(self.dut.obs_dfi_wrdata_en.value)
            rden = int(self.dut.obs_dfi_rddata_valid.value)
            if wren:
                self._wr_burst_len += 1
                if not self._prev_wren:
                    assert self.last_wr_cycle is not None
                    wl_obs = self.cycle - self.last_wr_cycle
                    assert wl_obs == 10, f"Observed WL={wl_obs} != 10 (cmd={self.last_wr_cycle}, data={self.cycle})"
                    self.wr_en_starts.append(wl_obs)
            elif self._prev_wren:
                assert self._wr_burst_len == 8, f"WR data burst len={self._wr_burst_len} != 8"
                self._wr_burst_len = 0

            if rden:
                self._rd_burst_len += 1
                if not self._prev_rden:
                    assert self.last_rd_cycle is not None
                    rl_obs = self.cycle - self.last_rd_cycle
                    assert rl_obs == 20, f"Observed RL={rl_obs} != 20 (cmd={self.last_rd_cycle}, data={self.cycle})"
                    self.rd_en_starts.append(rl_obs)
            elif self._prev_rden:
                assert self._rd_burst_len == 8, f"RD data burst len={self._rd_burst_len} != 8"
                self._rd_burst_len = 0

            self._prev_wren = wren
            self._prev_rden = rden
            self.cycle += 1


async def reset_init(dut, warm_only=False):
    dut.psel.value = 0
    dut.penable.value = 0
    dut.pwrite.value = 0
    dut.paddr.value = 0
    dut.pwdata.value = 0
    dut.s_axi_awvalid.value = 0
    dut.s_axi_wvalid.value = 0
    dut.s_axi_wlast.value = 0
    dut.s_axi_bready.value = 1
    dut.s_axi_arvalid.value = 0
    dut.s_axi_rready.value = 1
    if not warm_only:
        dut.por_rst_n.value = 0
    dut.warm_rst_n.value = 0
    for _ in range(5):
        await RisingEdge(dut.clk)
    dut.por_rst_n.value = 1
    dut.warm_rst_n.value = 1
    # Wait for automatic PREA + tRP (20 + margin)
    for _ in range(30):
        await RisingEdge(dut.clk)


async def apb_write(dut, addr, data):
    dut.psel.value = 1
    dut.pwrite.value = 1
    dut.penable.value = 0
    dut.paddr.value = addr
    dut.pwdata.value = data
    await RisingEdge(dut.clk)
    dut.penable.value = 1
    await RisingEdge(dut.clk)
    dut.psel.value = 0
    dut.penable.value = 0
    dut.pwrite.value = 0


async def apb_read(dut, addr) -> int:
    dut.psel.value = 1
    dut.pwrite.value = 0
    dut.penable.value = 0
    dut.paddr.value = addr
    await RisingEdge(dut.clk)
    dut.penable.value = 1
    await RisingEdge(dut.clk)
    val = int(dut.prdata.value)
    dut.psel.value = 0
    dut.penable.value = 0
    return val


async def axi_write(dut, addr, beats, strbs=None, awid=0, awsize=3, awburst=1, w_stall_rng=None, b_stall_cycles=0):
    awlen = len(beats) - 1
    if strbs is None:
        strbs = [0xFF] * len(beats)
    dut.s_axi_awid.value = awid
    dut.s_axi_awaddr.value = addr
    dut.s_axi_awlen.value = awlen
    dut.s_axi_awsize.value = awsize
    dut.s_axi_awburst.value = awburst
    dut.s_axi_awvalid.value = 1
    for _ in range(500):
        await RisingEdge(dut.clk)
        if int(dut.s_axi_awready.value):
            break
    else:
        raise TimeoutError("AW handshake timeout")
    dut.s_axi_awvalid.value = 0

    for idx, (d, s) in enumerate(zip(beats, strbs)):
        if w_stall_rng is not None and w_stall_rng.random() < 0.35:
            dut.s_axi_wvalid.value = 0
            for _ in range(w_stall_rng.randint(1, 3)):
                await RisingEdge(dut.clk)
        dut.s_axi_wdata.value = d
        dut.s_axi_wstrb.value = s
        dut.s_axi_wlast.value = 1 if idx == awlen else 0
        dut.s_axi_wvalid.value = 1
        for _ in range(500):
            await RisingEdge(dut.clk)
            if int(dut.s_axi_wready.value):
                break
        else:
            raise TimeoutError(f"W handshake timeout beat={idx}")
    dut.s_axi_wvalid.value = 0
    dut.s_axi_wlast.value = 0

    dut.s_axi_bready.value = 0 if b_stall_cycles > 0 else 1
    for _ in range(2000):
        await RisingEdge(dut.clk)
        if int(dut.s_axi_bvalid.value):
            if b_stall_cycles > 0:
                for _ in range(b_stall_cycles):
                    await RisingEdge(dut.clk)
                dut.s_axi_bready.value = 1
                await RisingEdge(dut.clk)
            bresp = int(dut.s_axi_bresp.value)
            bid = int(dut.s_axi_bid.value)
            return bid, bresp
    raise TimeoutError("B handshake timeout")


async def axi_read(dut, addr, n_beats=8, arid=0, arsize=3, arburst=1, r_stall_rng=None):
    arlen = n_beats - 1
    dut.s_axi_arid.value = arid
    dut.s_axi_araddr.value = addr
    dut.s_axi_arlen.value = arlen
    dut.s_axi_arsize.value = arsize
    dut.s_axi_arburst.value = arburst
    dut.s_axi_arvalid.value = 1
    for _ in range(500):
        await RisingEdge(dut.clk)
        if int(dut.s_axi_arready.value):
            break
    else:
        raise TimeoutError("AR handshake timeout")
    dut.s_axi_arvalid.value = 0

    got_beats = []
    got_resps = []
    got_ids = []
    dut.s_axi_rready.value = 1
    for idx in range(n_beats):
        if r_stall_rng is not None and r_stall_rng.random() < 0.35:
            dut.s_axi_rready.value = 0
            for _ in range(r_stall_rng.randint(1, 3)):
                await RisingEdge(dut.clk)
            dut.s_axi_rready.value = 1
        for _ in range(2000):
            await RisingEdge(dut.clk)
            if int(dut.s_axi_rvalid.value) and int(dut.s_axi_rready.value):
                got_beats.append(int(dut.s_axi_rdata.value))
                got_resps.append(int(dut.s_axi_rresp.value))
                got_ids.append(int(dut.s_axi_rid.value))
                rlast = int(dut.s_axi_rlast.value)
                exp_last = 1 if idx == arlen else 0
                assert rlast == exp_last, f"RLAST mismatch beat={idx}/{arlen}: got={rlast} exp={exp_last}"
                break
        else:
            raise TimeoutError(f"R beat timeout idx={idx}/{n_beats}")
    return got_ids, got_beats, got_resps


@cocotb.test()
async def test_apb_csr_and_warm_reset(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    mon = DFIMonitor(dut)
    cocotb.start_soon(mon.run())
    await reset_init(dut)

    ver = await apb_read(dut, CSR_VERSION)
    assert ver == 0x00010001, f"Bad VERSION: {hex(ver)}"

    # Unlocked write/read returns SLVERR
    bid, bresp = await axi_write(dut, 0x0000_0000, [0] * 8, awid=3)
    assert bid == 3 and bresp == 2, f"Expected unlocked WR SLVERR, got ({bid},{bresp})"
    err = await apb_read(dut, CSR_ERR_STATUS)
    assert (err & 0x2) != 0, "axi_unsup_wr sticky bit not set"
    await apb_write(dut, CSR_ERR_STATUS, 0x2)
    assert ((await apb_read(dut, CSR_ERR_STATUS)) & 0x2) == 0, "W1C failed"

    # Program RoBaCo-XOR1 (mode 3) and atomically lock
    await apb_write(dut, CSR_ADDR_MAP_CFG, 3)
    await apb_write(dut, CSR_CTRL, 0x0000_0043)  # locked=1, frfcfs=1, hit_cap=4
    assert (await apb_read(dut, CSR_ADDR_MAP_CFG)) == 3

    # Locked write must be ignored and set err_status[0]
    await apb_write(dut, CSR_ADDR_MAP_CFG, 0)
    assert (await apb_read(dut, CSR_ADDR_MAP_CFG)) == 3, "Locked ADDR_MAP_CFG changed!"
    assert ((await apb_read(dut, CSR_ERR_STATUS)) & 0x1) == 1, "locked_wr_err not set"

    # Write a 64B line (leaves row open after ACT+WR!), then issue WARM RESET
    pat = [0x1122334455667700 + i for i in range(8)]
    bid, bresp = await axi_write(dut, 0x0001_0000, pat, awid=1)
    assert bresp == 0

    # Warm reset right after active row! DRAM retains data; controller preserves lock+mapper & issues PREA
    await reset_init(dut, warm_only=True)
    assert (await apb_read(dut, CSR_ADDR_MAP_CFG)) == 3, "Mapper lost across warm reset!"
    assert ((await apb_read(dut, CSR_STATUS)) & 1) == 1, "Lock lost across warm reset!"

    # Under RoBaCo-XOR1 (mode 3), 0x0001_0000 (row=2, bank=1) and 0x0001_8000 (row=3, bank=1)
    # collide on the EXACT same bank=1! Access row=3 after warm reset -> must issue PREA and not fail.
    assert ref_map(0x0001_0000, 3)[:2] == (2, 1)
    assert ref_map(0x0001_8000, 3)[:2] == (3, 1)
    pat2 = [0xCAFEBABE00000000 + i for i in range(8)]
    _, bresp2 = await axi_write(dut, 0x0001_8000, pat2, awid=2)
    assert bresp2 == 0
    _, rd1, rres1 = await axi_read(dut, 0x0001_0000, 8, arid=5)
    assert rd1 == pat and all(r == 0 for r in rres1), f"Data corrupted across warm reset: {rd1}"

    # Verify PERF counters reset on warm_rst_n (so exactly 1 WR + 1 RD since warm reset), snapshot & clear
    await apb_write(dut, CSR_PERF_CTRL, 0x1)  # freeze snapshot
    rd_snap = await apb_read(dut, CSR_PERF_RD_CNT)
    wr_snap = await apb_read(dut, CSR_PERF_WR_CNT)
    assert rd_snap == 1 and wr_snap == 1, f"Unexpected perf snapshot rd={rd_snap} wr={wr_snap}"
    await apb_write(dut, CSR_PERF_CTRL, 0x2)  # clear
    assert (await apb_read(dut, CSR_PERF_RD_CNT)) == 0
    assert (await apb_read(dut, CSR_PERF_WR_CNT)) == 0

    # Cold reset clears lock and mapper
    await reset_init(dut, warm_only=False)
    assert ((await apb_read(dut, CSR_STATUS)) & 1) == 0, "Cold reset did not clear lock"
    assert (await apb_read(dut, CSR_ADDR_MAP_CFG)) == 0, "Cold reset did not clear mapper"
    assert int(dut.obs_dram_proto_err.value) == 0, "DRAM protocol error occurred"
    dut._log.info("PASS test_apb_csr_and_warm_reset")


@cocotb.test()
async def test_per_lane_byte_enable(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    mon = DFIMonitor(dut)
    cocotb.start_soon(mon.run())
    await reset_init(dut)
    await apb_write(dut, CSR_CTRL, 0x0000_0041)  # lock, RoBaCo

    addr = 0x0004_0000
    base = [0xA5A5A5A5A5A5A5A5] * 8
    _, bresp = await axi_write(dut, addr, base, [0xFF] * 8)
    assert bresp == 0

    # 1. Verify WSTRB=0x00 changes ZERO bytes
    zero_ov = [0xFFFFFFFFFFFFFFFF] * 8
    _, bresp = await axi_write(dut, addr, zero_ov, [0x00] * 8)
    assert bresp == 0
    _, rd_z, rres_z = await axi_read(dut, addr, 8)
    assert all(r == 0 for r in rres_z)
    assert bytearray(b"".join(x.to_bytes(8, "little") for x in rd_z)) == bytearray(b"".join(x.to_bytes(8, "little") for x in base))

    # 2. Eight rotated one-hot rounds covering ALL 64 independent byte lanes (beat, lane),
    #    reading back and checking ALL 64 bytes (selected + 56 unselected) IMMEDIATELY after EACH round!
    exp_bytes = bytearray(b"".join(x.to_bytes(8, "little") for x in base))
    covered = set()
    for rnd in range(8):
        ov = []
        st = []
        for beat in range(8):
            active_lane = (beat + rnd) % 8
            covered.add((beat, active_lane))
            s = 1 << active_lane
            w = 0
            for lane in range(8):
                val = ((rnd * 29 + beat * 17 + lane * 7) ^ 0x5A) & 0xFF
                if val == exp_bytes[beat * 8 + lane]:
                    val ^= 0xFF
                w |= val << (lane * 8)
                if lane == active_lane:
                    exp_bytes[beat * 8 + lane] = val
            ov.append(w)
            st.append(s)
        _, bresp = await axi_write(dut, addr, ov, st)
        assert bresp == 0
        _, rd_beats, rres = await axi_read(dut, addr, 8)
        assert all(r == 0 for r in rres)
        got_bytes = bytearray(b"".join(x.to_bytes(8, "little") for x in rd_beats))
        assert got_bytes == exp_bytes, f"Byte-lane mismatch round={rnd}!\ngot={got_bytes.hex()}\nexp={exp_bytes.hex()}"

    assert len(covered) == 64, f"Expected 64 independent lanes covered, got {len(covered)}"
    assert int(dut.obs_dram_proto_err.value) == 0
    dut._log.info("PASS test_per_lane_byte_enable (64/64 independent lanes verified across 8 rounds)")


@cocotb.test()
async def test_all_4_mapper_modes_e2e(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    mon = DFIMonitor(dut)
    cocotb.start_soon(mon.run())

    for mode in range(4):
        await reset_init(dut)
        await apb_write(dut, CSR_ADDR_MAP_CFG, mode)
        await apb_write(dut, CSR_CTRL, 0x0000_0041)
        mon.cmds.clear()

        # Test addresses: same row/diff bank, same bank/diff row, XOR vs XOR1 distinction
        addrs = [0x0000_0000, 0x0000_1000, 0x0000_8000, 0x0001_0000]
        pats = {}
        for idx, a in enumerate(addrs):
            p = [(0x1000000000000000 * (mode + 1)) + (idx << 16) + b for b in range(8)]
            pats[a] = p
            _, bresp = await axi_write(dut, a, p, awid=idx)
            assert bresp == 0

        # Confirm observed DFI ACT/CAS coordinates match reference mapping formula
        act_coords = {(bk, rw) for (_, c, bk, rw, _) in mon.cmds if c == CMD_ACT}
        for a in addrs:
            er, eb, _ = ref_map(a, mode)
            assert (eb, er) in act_coords, f"mode={mode} addr=0x{a:x} expected ({eb},{er}) in {act_coords}"

        # Read all back and verify zero aliasing
        for idx, a in enumerate(addrs):
            _, rd, rres = await axi_read(dut, a, 8, arid=idx)
            assert rd == pats[a] and all(r == 0 for r in rres), f"Alias/data error mode={mode} addr=0x{a:x}"

        # Verify EXACT pre-ACT (hit, miss, empty) tuple against independent reference model
        exp_tuples = [(1, 5, 2), (2, 5, 1), (2, 3, 3), (0, 6, 2)]
        hits = await apb_read(dut, CSR_PERF_ROW_HIT)
        miss = await apb_read(dut, CSR_PERF_ROW_MISS)
        empty = await apb_read(dut, CSR_PERF_ROW_EMPTY)
        assert (hits, miss, empty) == exp_tuples[mode], (
            f"mode={mode}: got {(hits, miss, empty)} != expected {exp_tuples[mode]}"
        )
        dut._log.info(f"PASS mapper mode={mode}: hit={hits} miss={miss} empty={empty} WL={mon.wr_en_starts[-1]} RL={mon.rd_en_starts[-1]}")

    assert int(dut.obs_dram_proto_err.value) == 0


@cocotb.test()
async def test_slverr_256_beat_both_directions(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    mon = DFIMonitor(dut)
    cocotb.start_soon(mon.run())
    await reset_init(dut)
    await apb_write(dut, CSR_CTRL, 0x0000_0041)

    # Seed valid line that must NOT be corrupted by any SLVERR request
    good_addr = 0x0000_0000
    good_pat = [0xDEADBEEFCAFE0000 + i for i in range(8)]
    _, bresp = await axi_write(dut, good_addr, good_pat)
    assert bresp == 0
    cmds_before = len(mon.cmds)

    # 1. 256-beat (AxLEN=255) unsupported WRITE -> SLVERR, 0 DRAM cmds
    bid, bresp = await axi_write(dut, good_addr, [0xBAD] * 256, awid=0xA)
    assert bid == 0xA and bresp == 2, f"256-beat WR SLVERR failed: ({bid},{bresp})"

    # 2. 256-beat (AxLEN=255) unsupported READ -> SLVERR, 256 zero beats, RLAST only on beat 255
    rids, rbeats, rresps = await axi_read(dut, good_addr, n_beats=256, arid=0xB)
    assert len(rbeats) == 256 and all(x == 0 for x in rbeats)
    assert all(r == 2 for r in rresps) and all(rid == 0xB for rid in rids)

    # 3. High address bit (>30b), unaligned, bad AxSIZE, bad AxBURST
    bad_cases = [
        (0x4000_0000, 8, 3, 1),  # addr[30]=1 aliases to 0x0 if not decoded before truncate!
        (0x0000_0008, 8, 3, 1),  # unaligned
        (0x0000_0000, 8, 2, 1),  # AxSIZE=4B
        (0x0000_0000, 8, 3, 0),  # FIXED burst
    ]
    for a, n, sz, bst in bad_cases:
        _, br = await axi_write(dut, a, [0x5555] * n, awid=0xC, awsize=sz, awburst=bst)
        assert br == 2, f"Expected WR SLVERR for {(hex(a), n, sz, bst)}"
        _, rb, rr = await axi_read(dut, a, n_beats=n, arid=0xD, arsize=sz, arburst=bst)
        assert len(rb) == n and all(r == 2 for r in rr), f"Expected RD SLVERR for {(hex(a), n, sz, bst)}"

    assert len(mon.cmds) == cmds_before, "SLVERR leaked commands onto DFI bus!"
    err = await apb_read(dut, CSR_ERR_STATUS)
    assert (err & 0x6) == 0x6, f"Expected axi_unsup_wr|rd set, got {hex(err)}"

    # Confirm seeded line 0x0 is completely untouched
    _, rd, rres = await axi_read(dut, good_addr, 8)
    assert rd == good_pat and all(r == 0 for r in rres), "Seeded line corrupted by SLVERR!"
    assert int(dut.obs_dram_proto_err.value) == 0
    dut._log.info("PASS test_slverr_256_beat_both_directions")


@cocotb.test()
async def test_interleaved_valid_errors_and_stalls(dut):
    seed = int(os.environ.get("RANDOM_SEED", "202601"))
    rng = random.Random(seed)
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    mon = DFIMonitor(dut)
    cocotb.start_soon(mon.run())
    await reset_init(dut)
    await apb_write(dut, CSR_ADDR_MAP_CFG, 2)  # RoBaCo-XOR
    await apb_write(dut, CSR_CTRL, 0x0000_0041)

    shadow = {}
    addrs = [0x0000_0000 + i * 0x1000 for i in range(6)]
    for i, a in enumerate(addrs):
        p = [rng.getrandbits(64) for _ in range(8)]
        shadow[a] = p
        _, br = await axi_write(dut, a, p, awid=i & 0xF, w_stall_rng=rng, b_stall_cycles=rng.randint(0, 4))
        assert br == 0

    # Interleave valid writes/reads with 1-beat & 256-beat SLVERR and heavy stalls
    for t in range(12):
        a = rng.choice(addrs)
        if t % 4 == 1:
            _, br = await axi_write(dut, 0x8000_0000 | a, [0x9999] * 16, awid=7, w_stall_rng=rng, b_stall_cycles=3)
            assert br == 2
        elif t % 4 == 2:
            _, rb, rr = await axi_read(dut, a, n_beats=256 if t == 6 else 4, arid=9, r_stall_rng=rng)
            assert all(r == 2 for r in rr) and all(x == 0 for x in rb)
        elif t % 2 == 0:
            p = [rng.getrandbits(64) for _ in range(8)]
            shadow[a] = p
            _, br = await axi_write(dut, a, p, awid=t & 0xF, w_stall_rng=rng, b_stall_cycles=rng.randint(0, 5))
            assert br == 0
        _, rd, rr = await axi_read(dut, a, 8, arid=t & 0xF, r_stall_rng=rng)
        assert rd == shadow[a] and all(r == 0 for r in rr), f"Interleaved mismatch at t={t} addr=0x{a:x}"

    stalls = await apb_read(dut, CSR_PERF_AXI_STALL)
    assert stalls > 0, "Expected non-zero AXI stall count"
    assert int(dut.obs_dram_proto_err.value) == 0
    dut._log.info(f"PASS test_interleaved_valid_errors_and_stalls (seed={seed}, stalls={stalls}, cmds={len(mon.cmds)})")


@cocotb.test()
async def test_warm_reset_mid_flight_and_perf_retire_stall(dut):
    """Test warm reset mid-WR (before WDATA) & mid-RD (during rddata_valid), plus PERF retire under B stall."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    mon = DFIMonitor(dut)
    cocotb.start_soon(mon.run())
    await reset_init(dut)
    await apb_write(dut, CSR_ADDR_MAP_CFG, 2)  # RoBaCo-XOR
    await apb_write(dut, CSR_CTRL, 0x0000_0041)

    # 1. Commit golden line 0x0000_0000
    golden = [0x0123456789ABCD00 + i for i in range(8)]
    _, br = await axi_write(dut, 0x0000_0000, golden)
    assert br == 0

    # 2. Check PERF_WR_CNT does NOT increment while BREADY==0 during BVALID, and DOES increment on handshake
    await apb_write(dut, CSR_PERF_CTRL, 0x2)  # clear perf counters
    dut.s_axi_bready.value = 0
    dut.s_axi_awid.value = 4
    dut.s_axi_awaddr.value = 0x0000_1000
    dut.s_axi_awlen.value = 7
    dut.s_axi_awsize.value = 3
    dut.s_axi_awburst.value = 1
    dut.s_axi_awvalid.value = 1
    for _ in range(50):
        await RisingEdge(dut.clk)
        if int(dut.s_axi_awready.value):
            break
    dut.s_axi_awvalid.value = 0
    for i in range(8):
        dut.s_axi_wdata.value = 0x55AA0000 + i
        dut.s_axi_wstrb.value = 0xFF
        dut.s_axi_wlast.value = 1 if i == 7 else 0
        dut.s_axi_wvalid.value = 1
        for _ in range(50):
            await RisingEdge(dut.clk)
            if int(dut.s_axi_wready.value):
                break
    dut.s_axi_wvalid.value = 0
    dut.s_axi_wlast.value = 0
    for _ in range(200):
        await RisingEdge(dut.clk)
        if int(dut.s_axi_bvalid.value):
            break
    assert int(dut.s_axi_bvalid.value) == 1
    wr_before = await apb_read(dut, CSR_PERF_WR_CNT)
    assert wr_before == 0, f"PERF_WR_CNT incremented before B handshake! got={wr_before}"
    dut.s_axi_bready.value = 1
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    wr_after = await apb_read(dut, CSR_PERF_WR_CNT)
    assert wr_after == 1, f"PERF_WR_CNT did not increment after B handshake! got={wr_after}"

    # 3. Warm reset mid-WDATA (EXACTLY AFTER 3 beats of dfi_wrdata_en of a poison write!)
    dut.s_axi_awaddr.value = 0x0000_0000
    dut.s_axi_awvalid.value = 1
    for _ in range(50):
        await RisingEdge(dut.clk)
        if int(dut.s_axi_awready.value):
            break
    dut.s_axi_awvalid.value = 0
    for i in range(8):
        dut.s_axi_wdata.value = 0xDEADDEADDEADDEAD  # poison must NOT commit ANY byte!
        dut.s_axi_wstrb.value = 0xFF
        dut.s_axi_wlast.value = 1 if i == 7 else 0
        dut.s_axi_wvalid.value = 1
        await RisingEdge(dut.clk)
    dut.s_axi_wvalid.value = 0
    dut.s_axi_wlast.value = 0
    wr_beats_seen = 0
    for _ in range(100):
        await RisingEdge(dut.clk)
        if int(dut.obs_dfi_wrdata_en.value) == 1:
            wr_beats_seen += 1
            if wr_beats_seen == 3:
                break
    assert wr_beats_seen == 3, f"Expected to catch beat 3 of dfi_wrdata_en, got {wr_beats_seen}"
    await reset_init(dut, warm_only=True)  # abort mid-WDATA after 3 beats

    # Verify ALL 64 bytes of committed golden line are 100% untouched (zero partial poison!)
    _, rd, rr = await axi_read(dut, 0x0000_0000, 8)
    assert rd == golden and all(r == 0 for r in rr), f"Mid-WDATA warm reset partially corrupted golden line: {rd}"

    # 4. Simultaneous W7 + AR tie-break test: W must win core slot first so R observes NEW data!
    tie_pat = [0xBEEF123456789000 + i for i in range(8)]
    dut.s_axi_awid.value = 7
    dut.s_axi_awaddr.value = 0x0000_0000
    dut.s_axi_awlen.value = 7
    dut.s_axi_awsize.value = 3
    dut.s_axi_awburst.value = 1
    dut.s_axi_awvalid.value = 1
    for _ in range(50):
        await RisingEdge(dut.clk)
        if int(dut.s_axi_awready.value):
            break
    dut.s_axi_awvalid.value = 0
    for i in range(7):
        dut.s_axi_wdata.value = tie_pat[i]
        dut.s_axi_wstrb.value = 0xFF
        dut.s_axi_wlast.value = 0
        dut.s_axi_wvalid.value = 1
        await RisingEdge(dut.clk)
    # Present W7 and AR to SAME address on the EXACT same cycle!
    dut.s_axi_wdata.value = tie_pat[7]
    dut.s_axi_wstrb.value = 0xFF
    dut.s_axi_wlast.value = 1
    dut.s_axi_wvalid.value = 1
    dut.s_axi_arid.value = 8
    dut.s_axi_araddr.value = 0x0000_0000
    dut.s_axi_arlen.value = 7
    dut.s_axi_arsize.value = 3
    dut.s_axi_arburst.value = 1
    dut.s_axi_arvalid.value = 1
    await RisingEdge(dut.clk)
    dut.s_axi_wvalid.value = 0
    dut.s_axi_wlast.value = 0
    dut.s_axi_arvalid.value = 0
    tie_rd = []
    for _ in range(500):
        await RisingEdge(dut.clk)
        if int(dut.s_axi_rvalid.value) and int(dut.s_axi_rready.value):
            tie_rd.append(int(dut.s_axi_rdata.value))
            if int(dut.s_axi_rlast.value):
                break
    assert tie_rd == tie_pat, f"Tie-break W7+AR failed! Expected W to win first: got={tie_rd} exp={tie_pat}"

    # 5. Warm reset mid-RD (during dfi_rddata_valid)
    dut.s_axi_arid.value = 6
    dut.s_axi_araddr.value = 0x0000_0000
    dut.s_axi_arlen.value = 7
    dut.s_axi_arsize.value = 3
    dut.s_axi_arburst.value = 1
    dut.s_axi_arvalid.value = 1
    for _ in range(50):
        await RisingEdge(dut.clk)
        if int(dut.s_axi_arready.value):
            break
    dut.s_axi_arvalid.value = 0
    for _ in range(100):
        await RisingEdge(dut.clk)
        if int(dut.obs_dfi_rddata_valid.value) == 1:
            break
    assert int(dut.obs_dfi_rddata_valid.value) == 1
    await reset_init(dut, warm_only=True)

    # Read again cleanly & write a new line to confirm zero stale beats/keys
    _, rd2, rr2 = await axi_read(dut, 0x0000_0000, 8)
    assert rd2 == tie_pat and all(r == 0 for r in rr2), f"Post mid-RD warm reset read mismatch: {rd2}"
    new_pat = [0xABCDEF0123456700 + i for i in range(8)]
    _, br3 = await axi_write(dut, 0x0000_2000, new_pat)
    assert br3 == 0
    _, rd3, rr3 = await axi_read(dut, 0x0000_2000, 8)
    assert rd3 == new_pat and all(r == 0 for r in rr3)
    assert int(dut.obs_dram_proto_err.value) == 0
    dut._log.info("PASS test_warm_reset_mid_flight_and_perf_retire_stall")
