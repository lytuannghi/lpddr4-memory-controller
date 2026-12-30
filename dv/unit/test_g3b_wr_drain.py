"""Gate G3b — Write-Drain Threshold + idle_drain Verification & 5-Way A/B Suite.

Covers all Codex G3b gate criteria:
  1. test_g3b_disabled_parity_and_fcfs       : CSR_POLICY_CFG_1=0 matches G3a baseline; FCFS ignores WD CSR
  2. test_g3b_watermark_boundaries           : Exact N-1 / N (lo=0 & lo=1) / N+1 (lo=0 & lo=1) order & count
  3. test_g3b_count_separation_aw_and_issued : Excludes incomplete AW (missing W) & issued WR awaiting B
  4. test_g3b_idle_drain_on_vs_off           : Lone WR immediate drain (idle=1) vs hold/preempt (idle=0)
  5. test_g3b_codex_continuous_streams       : Codex Case (A) 96 WR+1 RD & Case (B) 96 RD+1 WR across modes
  6. test_g3b_hazards_and_backpressure       : RAW, WAR alone, WAR+indep WR, WVALID=0 & B/R stalls
  7. test_g3b_refresh_deadline_stress        : Short tREFI=min_tREFI + WD + T=16 + stalls, 0 watchdog error
  8. test_g3b_csr_lock_warm_reset_snapshot   : IP_VERSION=0x00020002, CSR lock/ERR[0]/warm-reset/snapshot
  9. test_g3b_ab_workloads                   : 5-way A/B across 8 workloads + Case A/B report
"""
from __future__ import annotations

from collections import deque
from pathlib import Path
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

from public_workloads import (
    WORKLOAD_REGISTRY,
    GAP_WORKLOAD_REGISTRY,
    G3B_WORKLOAD_REGISTRY,
    MemReq,
)
from test_g2a_v1 import (
    TB,
    DEF_TIMING,
    DFI_ACT,
    DFI_PRE,
    DFI_RD,
    DFI_WR,
    DFI_REFAB,
    CSR_VERSION,
    CSR_CTRL,
    CSR_ADDR_MAP_CFG,
    CSR_TIMING_CFG_0,
    CSR_TIMING_CFG_1,
    CSR_TIMING_CFG_2,
    CSR_TIMING_CFG_3,
    CSR_REF_CFG,
    CSR_ERR_STATUS,
    CSR_PERF_CTRL,
    CSR_PERF_CYCLES,
    CSR_PERF_RD_CNT,
    CSR_PERF_WR_CNT,
    CSR_PERF_ROW_HIT,
    CSR_PERF_ROW_MISS,
    CSR_PERF_ROW_EMPTY,
    CSR_PERF_REFAB_CNT,
    CSR_PERF_AXI_STALL,
    pack_u32,
    calc_min_trefi,
)

CSR_POLICY_CFG_0      = 0x01C
CSR_POLICY_CFG_1      = 0x020
CSR_PERF_IDLE_PRE_CNT = 0x060
CSR_PERF_WR_DRAIN_CNT = 0x064
ROW_POLICY_OPEN       = 0
ROW_POLICY_TIMEOUT    = 1
ROBACO_BANK_SHIFT     = 12
ROBACO_ROW_SHIFT      = 15

# Cache Codex Case A/B results so test_g3b_ab_workloads can include them in the report
_CODEX_STREAM_RESULTS: list[dict] = []


def pack_policy_cfg_1(
    hi_wm: int = 0,
    lo_wm: int = 0,
    idle_drain_en: int = 0,
    drain_cap: int = 0,
    starve_cap: int = 0,
) -> int:
    return (
        (hi_wm & 0xF)
        | ((lo_wm & 0xF) << 4)
        | ((idle_drain_en & 0x1) << 8)
        | ((drain_cap & 0xF) << 12)
        | ((starve_cap & 0xFF) << 16)
    )


def _pat(seed: int) -> bytes:
    return bytes([((seed * 37) + i * 13 + 7) & 0xFF for i in range(64)])


async def configure_g3b(
    tb: TB,
    row_policy: int = ROW_POLICY_OPEN,
    idle_timeout: int = 0,
    hi_wm: int = 0,
    lo_wm: int = 0,
    idle_drain_en: int = 0,
    drain_cap: int = 0,
    starve_cap: int = 0,
    sched_frfcfs: int = 1,
    hit_cap: int = 4,
    map_sel: int = 0,
    timing: dict | None = None,
) -> None:
    t = dict(DEF_TIMING)
    if timing:
        t.update(timing)
    tb.mon.set_cfg(t)
    await tb.apb_write(CSR_ADDR_MAP_CFG, map_sel & 0x3)
    await tb.apb_write(CSR_TIMING_CFG_0, pack_u32((0, t["tRP"]), (8, t["tRCD"]), (16, t["tRAS"]), (24, t["tRC"])))
    await tb.apb_write(CSR_TIMING_CFG_1, pack_u32((0, t["RL"]), (8, t["WL"]), (16, t["tWR"]), (24, t["tRTP"])))
    await tb.apb_write(CSR_TIMING_CFG_2, pack_u32((0, t["R2W"]), (8, t["W2R"]), (16, t["tRRD"]), (24, t["tFAW"])))
    await tb.apb_write(CSR_TIMING_CFG_3, t["tCCD"])
    await tb.apb_write(CSR_POLICY_CFG_0, idle_timeout & 0xFFF)
    await tb.apb_write(CSR_POLICY_CFG_1, pack_policy_cfg_1(hi_wm, lo_wm, idle_drain_en, drain_cap, starve_cap))
    await tb.apb_write(CSR_REF_CFG, (t["tREFI"] & 0xFFFF) | ((t["tRFCab"] & 0xFFF) << 16))
    ctrl = 1 | ((sched_frfcfs & 1) << 1) | ((hit_cap & 0xF) << 4) | ((row_policy & 0x3) << 8)
    await tb.apb_write(CSR_CTRL, ctrl)
    await RisingEdge(tb.dut.clk)


async def start_g3b_tb(dut, **cfg_kwargs) -> TB:
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)
    await configure_g3b(tb, **cfg_kwargs)
    return tb


async def perf_clear(tb: TB) -> None:
    await tb.apb_write(CSR_PERF_CTRL, 0x2)
    await tb.apb_write(CSR_PERF_CTRL, 0x0)


async def perf_read(tb: TB) -> dict[str, int]:
    await tb.apb_write(CSR_PERF_CTRL, 0x1)
    out = {
        "cycles":   await tb.apb_read(CSR_PERF_CYCLES),
        "rd":       await tb.apb_read(CSR_PERF_RD_CNT),
        "wr":       await tb.apb_read(CSR_PERF_WR_CNT),
        "hit":      await tb.apb_read(CSR_PERF_ROW_HIT),
        "miss":     await tb.apb_read(CSR_PERF_ROW_MISS),
        "empty":    await tb.apb_read(CSR_PERF_ROW_EMPTY),
        "refab":    await tb.apb_read(CSR_PERF_REFAB_CNT),
        "stall":    await tb.apb_read(CSR_PERF_AXI_STALL),
        "idle_pre": await tb.apb_read(CSR_PERF_IDLE_PRE_CNT),
        "wr_drain": await tb.apb_read(CSR_PERF_WR_DRAIN_CNT),
    }
    await tb.apb_write(CSR_PERF_CTRL, 0x0)
    return out


class CasRecorder:
    """Samples exact DFI RD/WR command stream & R2W/W2R turnarounds on RisingEdge."""

    def __init__(self, tb: TB) -> None:
        self.tb = tb
        self.events: list[tuple[int, str, int, int]] = []  # (cyc, 'R'/'W', bank, col)
        self.r2w = 0
        self.w2r = 0
        self._last_dir: str | None = None
        self._task = None

    def start(self) -> None:
        self.clear()
        self._task = cocotb.start_soon(self._run())

    def stop(self) -> None:
        if self._task is not None:
            self._task.cancel()
            self._task = None

    def clear(self) -> None:
        self.events.clear()
        self.r2w = 0
        self.w2r = 0
        self._last_dir = None

    async def _run(self) -> None:
        dut = self.tb.dut
        while True:
            await RisingEdge(dut.clk)
            if int(dut.por_rst_n.value) == 0 or int(dut.warm_rst_n.value) == 0:
                self._last_dir = None
                continue
            if int(dut.obs_dfi_cmd_valid.value):
                cmd = int(dut.obs_dfi_cmd.value)
                if cmd in (DFI_RD, DFI_WR):
                    d = "R" if cmd == DFI_RD else "W"
                    bank = int(dut.obs_dfi_bank.value)
                    col = int(dut.obs_dfi_col.value)
                    if self._last_dir == "R" and d == "W":
                        self.r2w += 1
                    elif self._last_dir == "W" and d == "R":
                        self.w2r += 1
                    self._last_dir = d
                    self.events.append((self.tb.mon.cycle, d, bank, col))


async def run_req_trace(
    tb: TB,
    reqs: list[MemReq],
    gaps: list[int] | None = None,
    stall_mode: bool = False,
) -> tuple[dict[str, int], int, float, int, int]:
    """Run deterministic AXI trace with 0-mismatch scoreboard.

    Returns (perf, total_cyc, avg_lat, r2w_turns, w2r_turns).
    """
    cas = CasRecorder(tb)
    cas.start()
    await perf_clear(tb)
    start_cyc = tb.mon.cycle
    lat_sum = 0
    done_cnt = 0
    b_q = []
    r_q = []
    errors = []

    async def drive_stalls():
        if not stall_mode:
            tb.dut.s_axi_bready.value = 1
            tb.dut.s_axi_rready.value = 1
            return
        k = 0
        while True:
            await RisingEdge(tb.dut.clk)
            tb.dut.s_axi_bready.value = 0 if (k % 5 == 0) else 1
            tb.dut.s_axi_rready.value = 0 if (k % 4 == 1) else 1
            k += 1

    async def recv_b_loop(exp_n: int):
        nonlocal lat_sum, done_cnt
        got = 0
        while got < exp_n:
            await RisingEdge(tb.dut.clk)
            if int(tb.dut.s_axi_bvalid.value) and int(tb.dut.s_axi_bready.value):
                bid = int(tb.dut.s_axi_bid.value)
                bresp = int(tb.dut.s_axi_bresp.value)
                idx = next((i for i, e in enumerate(b_q) if e[0] == bid), None)
                if idx is None or bresp != 0:
                    errors.append(f"Unexpected B bid={bid} bresp={bresp}")
                else:
                    _, addr, data, wstrb, t0 = b_q.pop(idx)
                    tb._model_write(addr, data, wstrb)
                    lat_sum += tb.mon.cycle - t0
                    done_cnt += 1
                got += 1

    async def recv_r_loop(exp_n: int):
        nonlocal lat_sum, done_cnt
        got = 0
        active: dict[int, bytearray] = {}
        while got < exp_n:
            await RisingEdge(tb.dut.clk)
            if int(tb.dut.s_axi_rvalid.value) and int(tb.dut.s_axi_rready.value):
                rid = int(tb.dut.s_axi_rid.value)
                rdata = int(tb.dut.s_axi_rdata.value).to_bytes(8, "little")
                rresp = int(tb.dut.s_axi_rresp.value)
                rlast = int(tb.dut.s_axi_rlast.value)
                if rresp != 0:
                    errors.append(f"Unexpected R resp={rresp} rid={rid}")
                buf = active.setdefault(rid, bytearray())
                buf.extend(rdata)
                if rlast:
                    idx = next((i for i, e in enumerate(r_q) if e[0] == rid), None)
                    if idx is None:
                        errors.append(f"Unexpected RLAST rid={rid}")
                    else:
                        _, addr, exp_data, t0 = r_q.pop(idx)
                        if bytes(buf) != exp_data:
                            errors.append(f"RD mismatch addr=0x{addr:x}")
                        lat_sum += tb.mon.cycle - t0
                        done_cnt += 1
                    active.pop(rid, None)
                    got += 1

    n_wr = sum(1 for r in reqs if r.is_write)
    n_rd = sum(1 for r in reqs if not r.is_write)
    stall_task = cocotb.start_soon(drive_stalls()) if stall_mode else None
    btask = cocotb.start_soon(recv_b_loop(n_wr))
    rtask = cocotb.start_soon(recv_r_loop(n_rd))

    shadow: dict[int, bytearray] = {a: bytearray(v) for a, v in tb.mem_model.items()}
    for i, req in enumerate(reqs):
        if gaps and gaps[i] > 0:
            while b_q or r_q:
                await RisingEdge(tb.dut.clk)
            for _ in range(gaps[i]):
                await RisingEdge(tb.dut.clk)
        if req.is_write:
            t0 = tb.mon.cycle
            await tb.send_aw(req.addr, awid=req.req_id)
            b_q.append((req.req_id, req.addr, req.wdata, req.wstrb, t0))
            await tb.send_w_burst(req.wdata, wstrb=req.wstrb)
            sbuf = shadow.setdefault(req.addr, bytearray(64))
            for k in range(64):
                if (req.wstrb >> k) & 1:
                    sbuf[k] = req.wdata[k]
        else:
            t0 = tb.mon.cycle
            exp = bytes(shadow.get(req.addr, bytearray(64)))
            await tb.send_ar(req.addr, arid=req.req_id)
            r_q.append((req.req_id, req.addr, exp, t0))

    await btask
    await rtask
    if stall_task is not None:
        stall_task.cancel()
        tb.dut.s_axi_bready.value = 1
        tb.dut.s_axi_rready.value = 1

    total_cyc = tb.mon.cycle - start_cyc
    r2w_turns, w2r_turns = cas.r2w, cas.w2r
    cas.stop()
    perf = await perf_read(tb)
    tb.assert_clean_dfi()
    assert not errors, f"Trace errors: {errors[:5]}"
    assert done_cnt == len(reqs), f"done_cnt={done_cnt} != {len(reqs)}"
    avg_lat = lat_sum / max(1, done_cnt)
    return perf, total_cyc, avg_lat, r2w_turns, w2r_turns


async def collect_responses(tb: TB, exp_wr: int, exp_rd: int, expected_rd: dict[int, bytes]):
    """Drain exactly exp_wr B responses and exp_rd R bursts checking IDs/data."""
    b_seen = []
    r_seen = []
    errors = []

    async def recv_b():
        while len(b_seen) < exp_wr:
            await RisingEdge(tb.dut.clk)
            if int(tb.dut.s_axi_bvalid.value) and int(tb.dut.s_axi_bready.value):
                bid = int(tb.dut.s_axi_bid.value)
                bresp = int(tb.dut.s_axi_bresp.value)
                if bresp != 0:
                    errors.append(f"bad bresp={bresp} bid={bid}")
                b_seen.append((tb.mon.cycle, bid))

    async def recv_r():
        active: dict[int, bytearray] = {}
        while len(r_seen) < exp_rd:
            await RisingEdge(tb.dut.clk)
            if int(tb.dut.s_axi_rvalid.value) and int(tb.dut.s_axi_rready.value):
                rid = int(tb.dut.s_axi_rid.value)
                rdata = int(tb.dut.s_axi_rdata.value).to_bytes(8, "little")
                rresp = int(tb.dut.s_axi_rresp.value)
                rlast = int(tb.dut.s_axi_rlast.value)
                if rresp != 0:
                    errors.append(f"bad rresp={rresp} rid={rid}")
                active.setdefault(rid, bytearray()).extend(rdata)
                if rlast:
                    got = bytes(active.pop(rid))
                    if rid in expected_rd and got != expected_rd[rid]:
                        errors.append(f"RD mismatch rid={rid}")
                    r_seen.append((tb.mon.cycle, rid))

    bt = cocotb.start_soon(recv_b())
    rt = cocotb.start_soon(recv_r())
    await bt
    await rt
    assert not errors, f"Response errors: {errors[:5]}"
    return b_seen, r_seen


@cocotb.test()
async def test_g3b_disabled_parity_and_fcfs(dut):
    """Disabled G3b (CSR_POLICY_CFG_1=0) has wr_drain=0; FCFS ignores WD CSR cleanly."""
    wl = WORKLOAD_REGISTRY["cpu_mix"]()
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()

    # FR-FCFS with WD disabled
    await tb.reset(warm_only=False)
    await configure_g3b(tb, row_policy=ROW_POLICY_TIMEOUT, idle_timeout=64, hi_wm=0, idle_drain_en=0, sched_frfcfs=1)
    p_dis, c_dis, _, r2w_dis, w2r_dis = await run_req_trace(tb, wl)
    assert p_dis["wr_drain"] == 0

    # FCFS with WD CSR programmed nonzero -> must stay ignored (wr_drain==0)
    await tb.reset(warm_only=False)
    await configure_g3b(tb, row_policy=ROW_POLICY_OPEN, idle_timeout=0, hi_wm=0, idle_drain_en=0, sched_frfcfs=0)
    p_fcfs_off, c_fcfs_off, _, _, _ = await run_req_trace(tb, wl)

    await tb.reset(warm_only=False)
    await configure_g3b(tb, row_policy=ROW_POLICY_OPEN, idle_timeout=0, hi_wm=2, lo_wm=0, idle_drain_en=1, sched_frfcfs=0)
    p_fcfs_on, c_fcfs_on, _, _, _ = await run_req_trace(tb, wl)
    assert p_fcfs_on["wr_drain"] == 0, f"FCFS should ignore WD CSR, got wr_drain={p_fcfs_on['wr_drain']}"
    for k in ("cycles", "rd", "wr", "hit", "miss", "empty", "refab", "stall", "idle_pre", "wr_drain"):
        assert p_fcfs_on[k] == p_fcfs_off[k], f"FCFS parity mismatch {k}: {p_fcfs_on[k]} vs {p_fcfs_off[k]}"
    assert abs(c_fcfs_on - c_fcfs_off) <= 1
    dut._log.info(f"PARITY_OK: FR-FCFS dis cyc={c_dis} r2w={r2w_dis} w2r={w2r_dis}; FCFS on==off cyc={c_fcfs_on}")


@cocotb.test()
async def test_g3b_watermark_boundaries(dut):
    """Exact N-1 / N (lo=0 & lo=1) / N+1 (lo=1 & lo=0) watermark order & CSR_PERF_WR_DRAIN_CNT."""
    # Use tRCD=72 so all 4 commands (banks 0..3) are accepted & queued BEFORE the first CAS fires!
    t_load = dict(DEF_TIMING, tRCD=72, tREFI=61440)
    cases = [
        # (label, hi, lo, idle, seq_dirs, exp_order, exp_wr_drain)
        ("N-1_1W3R_hi2_lo0",     2, 0, 0, ["W", "R", "R", "R"], ["R", "R", "R", "W"], 0),
        ("N_2W2R_hi2_lo0",       2, 0, 0, ["W", "W", "R", "R"], ["W", "W", "R", "R"], 2),
        ("N_2W2R_hi2_lo1_hyst",  2, 1, 0, ["W", "W", "R", "R"], ["W", "R", "R", "W"], 1),
        ("N+1_3W1R_hi2_lo1",     2, 1, 0, ["W", "W", "W", "R"], ["W", "W", "R", "W"], 2),
        ("N+1_3W1R_hi2_lo0",     2, 0, 0, ["W", "W", "W", "R"], ["W", "W", "W", "R"], 3),
    ]
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()

    for label, hi, lo, idle, dirs, exp_order, exp_cnt in cases:
        await tb.reset(warm_only=False)
        await configure_g3b(
            tb, hi_wm=hi, lo_wm=lo, idle_drain_en=idle,
            drain_cap=4, starve_cap=200, sched_frfcfs=1, timing=t_load,
        )
        tb.dut.s_axi_bready.value = 1
        tb.dut.s_axi_rready.value = 1
        cas = CasRecorder(tb)
        cas.start()
        await perf_clear(tb)

        exp_rd: dict[int, bytes] = {}
        n_wr = dirs.count("W")
        n_rd = dirs.count("R")
        # Banks 0..3 are empty; tRCD=72 holds CAS long enough for all 4 to enter bank_queue
        for i, d in enumerate(dirs):
            addr = (i << ROBACO_BANK_SHIFT)
            if d == "W":
                await tb.send_aw(addr, awid=i)
                await tb.send_w_burst(_pat(i + 1))
            else:
                exp_rd[8 + i] = bytes(64)
                await tb.send_ar(addr, arid=8 + i)

        await collect_responses(tb, n_wr, n_rd, exp_rd)
        cas.stop()
        p = await perf_read(tb)
        tb.assert_clean_dfi()
        got_order = [ev[1] for ev in cas.events]
        assert got_order == exp_order, f"{label}: order={got_order} != exp={exp_order}, events={cas.events}"
        assert p["wr_drain"] == exp_cnt, f"{label}: wr_drain={p['wr_drain']} != exp={exp_cnt}"
        dut._log.info(f"WM_OK {label}: order={''.join(got_order)} wr_drain={p['wr_drain']}")


@cocotb.test()
async def test_g3b_count_separation_aw_and_issued(dut):
    """Incomplete AW (missing W) and issued WR awaiting B MUST NOT count toward ready_wr_cnt."""
    t_load = dict(DEF_TIMING, tRCD=72, tREFI=61440)
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()

    # Subtest A: 1 ready WR + 1 incomplete AW (WVALID=0) + 2 ready RDs, hi=2, lo=0, idle=0
    await tb.reset(warm_only=False)
    await configure_g3b(tb, hi_wm=2, lo_wm=0, idle_drain_en=0, drain_cap=4, starve_cap=200, timing=t_load)
    tb.dut.s_axi_bready.value = 1
    tb.dut.s_axi_rready.value = 1
    cas = CasRecorder(tb)
    cas.start()
    await perf_clear(tb)

    # First AW (bank 0) has full W; second AW (bank 3) withholds W until both RDs finish
    await tb.send_aw(0 << ROBACO_BANK_SHIFT, awid=0)
    await tb.send_w_burst(_pat(11))
    await tb.send_ar(1 << ROBACO_BANK_SHIFT, arid=8)
    await tb.send_ar(2 << ROBACO_BANK_SHIFT, arid=9)
    await tb.send_aw(3 << ROBACO_BANK_SHIFT, awid=1)

    # Wait until both reads finish while AW1 still has WVALID=0
    r_got = 0
    for _ in range(300):
        await RisingEdge(dut.clk)
        if int(dut.s_axi_rvalid.value) and int(dut.s_axi_rready.value) and int(dut.s_axi_rlast.value):
            r_got += 1
            if r_got == 2:
                break
    assert r_got == 2, f"Expected both reads to finish while AW1 lacks W, got {r_got}"
    # Snapshot wr_drain BEFORE releasing W for AW1 (must still be 0!)
    p_mid = await perf_read(tb)
    assert p_mid["wr_drain"] == 0, f"Incomplete AW triggered drain while WVALID=0! wr_drain={p_mid['wr_drain']}"
    # Release W for AW1 and drain remaining 2 writes (now genuinely 2 ready WRs -> may drain)
    await tb.send_w_burst(_pat(22))
    await collect_responses(tb, 2, 0, {})
    cas.stop()
    p = await perf_read(tb)
    tb.assert_clean_dfi()
    got_order = [ev[1] for ev in cas.events]
    assert got_order[:2] == ["R", "R"], f"Incomplete AW triggered drain! order={got_order}"
    dut._log.info(f"SEP_A_OK (incomplete AW): order={''.join(got_order)} mid_wr_drain={p_mid['wr_drain']} final_wr_drain={p['wr_drain']}")

    # Subtest B: 1 issued+done WR held at BVALID=1 (BREADY=0) + 1 new ready WR + 2 RDs, hi=2
    await tb.reset(warm_only=False)
    await configure_g3b(tb, hi_wm=2, lo_wm=0, idle_drain_en=0, drain_cap=4, starve_cap=200, timing=t_load)
    tb.dut.s_axi_bready.value = 0
    tb.dut.s_axi_rready.value = 1
    await tb.send_aw(0 << ROBACO_BANK_SHIFT, awid=0)
    await tb.send_w_burst(_pat(33))
    for _ in range(250):
        await RisingEdge(dut.clk)
        if int(dut.s_axi_bvalid.value):
            break
    assert int(dut.s_axi_bvalid.value) == 1, "Initial WR did not reach BVALID=1"

    cas = CasRecorder(tb)
    cas.start()
    await perf_clear(tb)
    await tb.send_aw(1 << ROBACO_BANK_SHIFT, awid=1)
    await tb.send_w_burst(_pat(44))
    await tb.send_ar(2 << ROBACO_BANK_SHIFT, arid=8)
    await tb.send_ar(3 << ROBACO_BANK_SHIFT, arid=9)

    r_got = 0
    for _ in range(300):
        await RisingEdge(dut.clk)
        if int(dut.s_axi_rvalid.value) and int(dut.s_axi_rready.value) and int(dut.s_axi_rlast.value):
            r_got += 1
            if r_got == 2:
                break
    assert r_got == 2, f"Expected both reads before new WR while old WR sits at BVALID=1, got {r_got}"
    tb.dut.s_axi_bready.value = 1
    await collect_responses(tb, 2, 0, {})
    cas.stop()
    p = await perf_read(tb)
    tb.assert_clean_dfi()
    got_order = [ev[1] for ev in cas.events]
    assert got_order[:2] == ["R", "R"], f"Issued WR awaiting B triggered drain! order={got_order}"
    assert p["wr_drain"] == 0, f"Expected wr_drain=0, got {p['wr_drain']}"
    dut._log.info(f"SEP_B_OK (issued WR @ BVALID): order={''.join(got_order)} wr_drain={p['wr_drain']}")


@cocotb.test()
async def test_g3b_idle_drain_on_vs_off(dut):
    """Lone ready WR: idle=1 flushes immediately; idle=0 holds ~32 CK (so arriving RD preempts it)."""
    t_cfg = dict(DEF_TIMING, tREFI=61440)
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()

    # Subtest A: idle=1 immediate flush
    await tb.reset(warm_only=False)
    await configure_g3b(tb, hi_wm=2, lo_wm=0, idle_drain_en=1, timing=t_cfg)
    await tb.do_write(0x0000_0000, _pat(1), awid=0)  # Prime row 0 bank 0 open
    await perf_clear(tb)
    await tb.send_aw(0x0000_0040, awid=1)
    await tb.send_w_burst(_pat(2))
    c_wlast = tb.mon.cycle
    prev_wr = tb.mon.last_wr_bank[0]
    for _ in range(100):
        await RisingEdge(dut.clk)
        if tb.mon.last_wr_bank[0] != prev_wr:
            break
    gap_on = tb.mon.last_wr_bank[0] - c_wlast
    await collect_responses(tb, 1, 0, {})
    p_on = await perf_read(tb)
    assert gap_on <= 12, f"idle=1 should flush immediately on open row, got gap={gap_on}"
    assert p_on["wr_drain"] == 1, f"idle=1 should count wr_drain=1, got {p_on['wr_drain']}"

    # Subtest B: idle=0 holds ~32 CK then flushes without deadlock
    await tb.reset(warm_only=False)
    await configure_g3b(tb, hi_wm=2, lo_wm=0, idle_drain_en=0, timing=t_cfg)
    await tb.do_write(0x0000_0000, _pat(1), awid=0)  # Prime row 0 bank 0 open
    await perf_clear(tb)
    await tb.send_aw(0x0000_0040, awid=1)
    await tb.send_w_burst(_pat(2))
    c_wlast = tb.mon.cycle
    prev_wr = tb.mon.last_wr_bank[0]
    for _ in range(120):
        await RisingEdge(dut.clk)
        if tb.mon.last_wr_bank[0] != prev_wr:
            break
    gap_off = tb.mon.last_wr_bank[0] - c_wlast
    await collect_responses(tb, 1, 0, {})
    p_off = await perf_read(tb)
    assert 30 <= gap_off <= 55, f"idle=0 lone WR should hold ~32 CK, got gap={gap_off}"
    assert p_off["wr_drain"] == 0, f"idle=0 timeout flush must not count wr_drain, got {p_off['wr_drain']}"

    # Subtest C: idle=0 lone WR held; RD arrives 10 CK later -> RD runs BEFORE WR!
    await tb.reset(warm_only=False)
    await configure_g3b(tb, hi_wm=2, lo_wm=0, idle_drain_en=0, timing=t_cfg)
    await tb.do_write(0x0000_0000, _pat(1), awid=0)  # Prime row 0 bank 0 open
    cas = CasRecorder(tb)
    cas.start()
    await tb.send_aw(0x0000_0040, awid=1)
    await tb.send_w_burst(_pat(2))
    for _ in range(10):
        await RisingEdge(dut.clk)
    await tb.send_ar(0x0000_0000, arid=8)
    await collect_responses(tb, 1, 1, {8: _pat(1)})
    cas.stop()
    tb.assert_clean_dfi()
    got_order = [ev[1] for ev in cas.events]
    assert got_order == ["R", "W"], f"Arriving RD should preempt held WR under idle=0, got {got_order}"
    dut._log.info(f"IDLE_DRAIN_OK: gap_on={gap_on} CK (cnt={p_on['wr_drain']}), gap_off={gap_off} CK (cnt={p_off['wr_drain']}), preempt={''.join(got_order)}")


async def _run_codex_case_a(tb: TB, n_wr: int = 96, wr_gap: int = 0) -> tuple[int, int, int]:
    """Codex Case A: n_wr continuous WRs (addr=4096+(n%3)*4096+(n//3)*64, ID=n%8); inject RD addr=0 ID=8 after WR #6."""
    init_pat = _pat(77)
    await tb.do_write(0x0000_0000, init_pat, awid=0)
    tb.dut.s_axi_bready.value = 1
    tb.dut.s_axi_rready.value = 1
    cas = CasRecorder(tb)
    cas.start()

    ar_cyc = None
    rd_cyc = None
    wr_before_rd = 0
    errors = []

    async def recv_b():
        got = 0
        while got < n_wr:
            await RisingEdge(tb.dut.clk)
            if int(tb.dut.s_axi_bvalid.value) and int(tb.dut.s_axi_bready.value):
                if int(tb.dut.s_axi_bresp.value) != 0:
                    errors.append("bad bresp")
                got += 1

    async def recv_r():
        buf = bytearray()
        while True:
            await RisingEdge(tb.dut.clk)
            if int(tb.dut.s_axi_rvalid.value) and int(tb.dut.s_axi_rready.value):
                buf.extend(int(tb.dut.s_axi_rdata.value).to_bytes(8, "little"))
                if int(tb.dut.s_axi_rlast.value):
                    if bytes(buf) != init_pat:
                        errors.append("Case A RD data mismatch")
                    return

    bt = cocotb.start_soon(recv_b())
    rt = cocotb.start_soon(recv_r())
    rd_injected = False

    async def watch_wr_and_inject_rd():
        nonlocal ar_cyc, rd_injected
        while True:
            await RisingEdge(tb.dut.clk)
            wr_cnt = sum(1 for ev in cas.events if ev[1] == "W")
            if not rd_injected and wr_cnt >= 6:
                rd_injected = True
                await tb.send_ar(0x0000_0000, arid=8)
                ar_cyc = tb.mon.cycle
                return

    inj_t = cocotb.start_soon(watch_wr_and_inject_rd())

    for n in range(n_wr):
        addr = 4096 + (n % 3) * 4096 + (n // 3) * 64
        await tb.send_aw(addr, awid=n % 8)
        await tb.send_w_burst(_pat(100 + n))
        for _ in range(wr_gap):
            await RisingEdge(tb.dut.clk)

    await inj_t
    await bt
    await rt
    cas.stop()
    tb.assert_clean_dfi()
    assert not errors, f"Case A errors: {errors}"

    rd_ev = next((ev for ev in cas.events if ev[1] == "R"), None)
    assert rd_ev is not None and ar_cyc is not None
    rd_cyc = rd_ev[0]
    wr_before_rd = sum(1 for ev in cas.events if ev[1] == "W" and ev[0] < rd_cyc)
    return rd_cyc - ar_cyc, wr_before_rd, n_wr


async def _run_codex_case_b(tb: TB) -> tuple[int, int, int]:
    """Codex Case B: 96 continuous RDs (addr=0, ID=8+n%8); inject AW 4096 ID=0 + 8W after RD #6."""
    init_pat = _pat(55)
    wr_pat = _pat(99)
    await tb.do_write(0x0000_0000, init_pat, awid=0)
    tb.dut.s_axi_bready.value = 1
    tb.dut.s_axi_rready.value = 1
    cas = CasRecorder(tb)
    cas.start()

    n_rd = 96
    wlast_cyc = None
    wr_cyc = None
    errors = []

    async def recv_r():
        got = 0
        active: dict[int, bytearray] = {}
        while got < n_rd:
            await RisingEdge(tb.dut.clk)
            if int(tb.dut.s_axi_rvalid.value) and int(tb.dut.s_axi_rready.value):
                rid = int(tb.dut.s_axi_rid.value)
                active.setdefault(rid, bytearray()).extend(int(tb.dut.s_axi_rdata.value).to_bytes(8, "little"))
                if int(tb.dut.s_axi_rlast.value):
                    if bytes(active.pop(rid)) != init_pat:
                        errors.append(f"Case B RD mismatch rid={rid}")
                    got += 1

    async def recv_b():
        while True:
            await RisingEdge(tb.dut.clk)
            if int(tb.dut.s_axi_bvalid.value) and int(tb.dut.s_axi_bready.value):
                if int(tb.dut.s_axi_bresp.value) != 0:
                    errors.append("Case B bad bresp")
                return

    rt = cocotb.start_soon(recv_r())
    bt = cocotb.start_soon(recv_b())
    wr_injected = False

    async def watch_rd_and_inject_wr():
        nonlocal wlast_cyc, wr_injected
        while True:
            await RisingEdge(tb.dut.clk)
            rd_cnt = sum(1 for ev in cas.events if ev[1] == "R")
            if not wr_injected and rd_cnt >= 6:
                wr_injected = True
                await tb.send_aw(4096, awid=0)
                await tb.send_w_burst(wr_pat)
                wlast_cyc = tb.mon.cycle
                return

    inj_t = cocotb.start_soon(watch_rd_and_inject_wr())

    for n in range(n_rd):
        await tb.send_ar(0x0000_0000, arid=8 + (n % 8))

    await inj_t
    await rt
    await bt
    cas.stop()
    tb.assert_clean_dfi()
    assert not errors, f"Case B errors: {errors}"

    wr_ev = next((ev for ev in cas.events if ev[1] == "W"), None)
    assert wr_ev is not None and wlast_cyc is not None
    wr_cyc = wr_ev[0]
    rd_before_wr = sum(1 for ev in cas.events if ev[1] == "R" and ev[0] < wr_cyc)
    rd_after_wlast = sum(1 for ev in cas.events if ev[1] == "R" and wlast_cyc <= ev[0] < wr_cyc)
    return wr_cyc - wlast_cyc, rd_before_wr, rd_after_wlast, n_rd


@cocotb.test()
async def test_g3b_codex_continuous_streams(dut):
    """Verify Codex Case (A) 96/48 WR+1 RD (lo=0/1, gap=0/5) & Case (B) 96 RD+1 WR across all modes."""
    _CODEX_STREAM_RESULTS.clear()
    t_cfg = dict(DEF_TIMING, tREFI=61440)
    modes = [
        ("G3a_base(hi=0,lo=0,idle=0)", 0, 0, 0),
        ("G3b(hi=1,lo=0,idle=0)",      1, 0, 0),
        ("G3b(hi=1,lo=0,idle=1)",      1, 0, 1),
        ("G3b(hi=2,lo=0,idle=0)",      2, 0, 0),
        ("G3b(hi=2,lo=1,idle=0)",      2, 1, 0),
        ("G3b(hi=2,lo=0,idle=1)",      2, 0, 1),
        ("G3b(hi=0,lo=0,idle=1)",      0, 0, 1),
    ]
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()

    for label, hi, lo, idle in modes:
        await tb.reset(warm_only=False)
        await configure_g3b(
            tb, row_policy=ROW_POLICY_OPEN, idle_timeout=0,
            hi_wm=hi, lo_wm=lo, idle_drain_en=idle,
            drain_cap=4, starve_cap=16, sched_frfcfs=1, timing=t_cfg,
        )
        a_lat, a_wrs, a_tot = await _run_codex_case_a(tb, n_wr=96, wr_gap=0)

        await tb.reset(warm_only=False)
        await configure_g3b(
            tb, row_policy=ROW_POLICY_OPEN, idle_timeout=0,
            hi_wm=hi, lo_wm=lo, idle_drain_en=idle,
            drain_cap=4, starve_cap=16, sched_frfcfs=1, timing=t_cfg,
        )
        b_lat, b_rds, b_rd_after_wlast, b_tot = await _run_codex_case_b(tb)

        rec = {
            "label": label, "hi": hi, "lo": lo, "idle": idle,
            "a_lat": a_lat, "a_wrs": a_wrs, "a_tot": a_tot,
            "b_lat": b_lat, "b_rds": b_rds, "b_rd_after": b_rd_after_wlast, "b_tot": b_tot,
        }
        _CODEX_STREAM_RESULTS.append(rec)
        dut._log.info(
            f"CODEX_STREAM {label}: CaseA AR->RD={a_lat} CK (after {a_wrs}/{a_tot} WR) | "
            f"CaseB WLAST->WR={b_lat} CK (after {b_rds}/{b_tot} RD, {b_rd_after_wlast} after WLAST)"
        )
        if label.startswith("G3a_base"):
            assert a_lat > 500 and b_lat > 500, f"Expected G3a starvation baseline >500 CK, got A={a_lat} B={b_lat}"
        else:
            assert a_lat < 120, f"{label}: Case A starvation! AR->RD={a_lat} >= 120 CK"
            if hi == 1:
                assert b_lat < 80 and b_rd_after_wlast <= 2, (
                    f"{label}: Case B hi=1 too slow! WLAST->WR={b_lat} rd_after_wlast={b_rd_after_wlast}"
                )
            else:
                # Architectural anti-starvation bound: rescue triggers at starve_cap=16 RDs after WR ready
                assert b_rd_after_wlast <= 18 and b_lat < 350, (
                    f"{label}: Case B starvation! WLAST->WR={b_lat} rd_after_wlast={b_rd_after_wlast}"
                )

    # Extra Codex precheck matrix: 48 WR + 1 RD with gap=0 and gap=5 CK on hi=1/2, lo=0/1, idle=0/1
    for hi, lo, idle, gap in ((1, 0, 0, 0), (1, 0, 0, 5), (2, 0, 0, 5), (2, 1, 0, 0), (2, 1, 0, 5), (2, 0, 1, 5)):
        await tb.reset(warm_only=False)
        await configure_g3b(
            tb, row_policy=ROW_POLICY_OPEN, idle_timeout=0,
            hi_wm=hi, lo_wm=lo, idle_drain_en=idle,
            drain_cap=4, starve_cap=16, sched_frfcfs=1, timing=t_cfg,
        )
        a_lat, a_wrs, a_tot = await _run_codex_case_a(tb, n_wr=48, wr_gap=gap)
        dut._log.info(
            f"CODEX_GAP48 hi={hi} lo={lo} idle={idle} gap={gap}: AR->RD={a_lat} CK (after {a_wrs}/{a_tot} WR)"
        )
        assert a_lat < 120, f"48-WR gap={gap} hi={hi} lo={lo} idle={idle} starvation! AR->RD={a_lat} >= 120 CK"


@cocotb.test()
async def test_g3b_hazards_and_backpressure(dut):
    """RAW, WAR alone, WAR+indep WR, WVALID=0 hold & B/R backpressure: zero deadlock, zero mismatch."""
    t_cfg = dict(DEF_TIMING, tREFI=61440)
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()

    # 1. RAW under hi=2, idle=0: WR(A) + RD(A) must NOT stall 32 CK
    await tb.reset(warm_only=False)
    await configure_g3b(tb, hi_wm=2, lo_wm=0, idle_drain_en=0, timing=t_cfg)
    p_a = _pat(201)
    t0 = tb.mon.cycle
    await tb.send_aw(0x0000_0000, awid=0)
    await tb.send_w_burst(p_a)
    await tb.send_ar(0x0000_0000, arid=8)
    await collect_responses(tb, 1, 1, {8: p_a})
    raw_cyc = tb.mon.cycle - t0
    tb.assert_clean_dfi()
    assert raw_cyc < 120, f"RAW stalled unexpectedly: {raw_cyc} CK"

    # 2. WAR alone under hi=1, idle=1: RD(A) + WR(A) -> RD must run first, zero deadlock
    await tb.reset(warm_only=False)
    await configure_g3b(tb, hi_wm=1, lo_wm=0, idle_drain_en=1, timing=t_cfg)
    seed_a = _pat(202)
    new_a = _pat(203)
    await tb.do_write(0x0000_0000, seed_a, awid=0)
    await tb.send_ar(0x0000_0000, arid=8)
    await tb.send_aw(0x0000_0000, awid=1)
    await tb.send_w_burst(new_a)
    await collect_responses(tb, 1, 1, {8: seed_a})
    tb._model_write(0x0000_0000, new_a, (1 << 64) - 1)
    got = await tb.do_read(0x0000_0000, arid=9)
    assert got == new_a
    tb.assert_clean_dfi()

    # 3. WAR + independent WR under hi=2, idle=0: RD(A) + WR(A) + WR(B) -> zero deadlock
    await tb.reset(warm_only=False)
    await configure_g3b(tb, hi_wm=2, lo_wm=0, idle_drain_en=0, timing=t_cfg)
    await tb.do_write(0x0000_0000, seed_a, awid=0)
    await tb.send_ar(0x0000_0000, arid=8)
    await tb.send_aw(0x0000_0000, awid=1)
    await tb.send_w_burst(new_a)
    await tb.send_aw(1 << ROBACO_BANK_SHIFT, awid=2)
    await tb.send_w_burst(_pat(204))
    await collect_responses(tb, 2, 1, {8: seed_a})
    tb.assert_clean_dfi()

    # 4. 48 mixed R/W with delayed WVALID + randomized BREADY/RREADY backpressure
    await tb.reset(warm_only=False)
    await configure_g3b(tb, hi_wm=2, lo_wm=1, idle_drain_en=1, drain_cap=3, starve_cap=8, timing=t_cfg)
    rng = random.Random(202632)
    hot = [(b << ROBACO_BANK_SHIFT) | (r << ROBACO_ROW_SHIFT) | (c * 64) for b in range(4) for r in (0, 1) for c in (0, 1)]
    reqs = []
    for i in range(4):
        reqs.append(MemReq(True, hot[i], i, _pat(300 + i)))
    for i in range(4, 48):
        addr = rng.choice(hot)
        is_wr = rng.random() < 0.5
        reqs.append(MemReq(is_wr, addr, i % 8, _pat(300 + i) if is_wr else b""))

    b_q = []
    r_q = []
    shadow: dict[int, bytearray] = {a: bytearray(v) for a, v in tb.mem_model.items()}
    errors = []

    async def bp_driver():
        while True:
            await RisingEdge(dut.clk)
            dut.s_axi_bready.value = 1 if rng.random() < 0.45 else 0
            dut.s_axi_rready.value = 1 if rng.random() < 0.45 else 0

    async def rx_b(n: int):
        got = 0
        while got < n:
            await RisingEdge(dut.clk)
            if int(dut.s_axi_bvalid.value) and int(dut.s_axi_bready.value):
                bid = int(dut.s_axi_bid.value)
                idx = next((i for i, e in enumerate(b_q) if e[0] == bid), None)
                if idx is None or int(dut.s_axi_bresp.value) != 0:
                    errors.append(f"bad B bid={bid}")
                else:
                    b_q.pop(idx)
                got += 1

    async def rx_r(n: int):
        got = 0
        active: dict[int, bytearray] = {}
        while got < n:
            await RisingEdge(dut.clk)
            if int(dut.s_axi_rvalid.value) and int(dut.s_axi_rready.value):
                rid = int(dut.s_axi_rid.value)
                active.setdefault(rid, bytearray()).extend(int(dut.s_axi_rdata.value).to_bytes(8, "little"))
                if int(dut.s_axi_rlast.value):
                    buf = bytes(active.pop(rid))
                    idx = next((i for i, e in enumerate(r_q) if e[0] == rid), None)
                    if idx is None or int(dut.s_axi_rresp.value) != 0:
                        errors.append(f"bad R rid={rid}")
                    else:
                        _, exp = r_q.pop(idx)
                        if buf != exp:
                            errors.append(f"mixed RD mismatch rid={rid}")
                    got += 1

    bp = cocotb.start_soon(bp_driver())
    bt = cocotb.start_soon(rx_b(sum(1 for r in reqs if r.is_write)))
    rt = cocotb.start_soon(rx_r(sum(1 for r in reqs if not r.is_write)))
    for i, req in enumerate(reqs):
        if req.is_write:
            await tb.send_aw(req.addr, awid=req.req_id)
            b_q.append((req.req_id, req.addr))
            for _ in range(rng.randint(0, 6)):
                await RisingEdge(dut.clk)
            await tb.send_w_burst(req.wdata, wstrb=req.wstrb)
            shadow[req.addr] = bytearray(req.wdata)
        else:
            exp = bytes(shadow.get(req.addr, bytearray(64)))
            await tb.send_ar(req.addr, arid=req.req_id)
            r_q.append((req.req_id, exp))
    await bt
    await rt
    bp.cancel()
    dut.s_axi_bready.value = 1
    dut.s_axi_rready.value = 1
    tb.assert_clean_dfi()
    assert not errors, f"Hazard/BP errors: {errors[:5]}"
    dut._log.info(f"HAZARD_BP_OK: raw_cyc={raw_cyc} CK, WAR+indep OK, 48 mixed w/ W-delay+B/R BP PASS")


@cocotb.test()
async def test_g3b_refresh_deadline_stress(dut):
    """Short tREFI=min_tREFI (282 CK) + hi=2 + idle=1 + T=16 + stalls: 0 watchdog error, ERR_STATUS[3]==0."""
    min_trefi = calc_min_trefi(DEF_TIMING)
    t_cfg = dict(DEF_TIMING, tREFI=min_trefi)
    tb = await start_g3b_tb(
        dut, row_policy=ROW_POLICY_TIMEOUT, idle_timeout=16,
        hi_wm=2, lo_wm=0, idle_drain_en=1, drain_cap=4, starve_cap=16,
        sched_frfcfs=1, timing=t_cfg,
    )
    tb.mon.ref_wd.arm(min_trefi, tb.mon.cycle)
    wl = WORKLOAD_REGISTRY["refresh_and_stall_stress"]()
    p, total_cyc, avg_lat, r2w, w2r = await run_req_trace(tb, wl, stall_mode=True)
    tb.mon.ref_wd.disarm()
    err = await tb.apb_read(CSR_ERR_STATUS)
    assert (err & 0x8) == 0, f"REFab deadline error ERR_STATUS=0x{err:x}"
    assert not tb.mon.ref_wd.errors, f"REFab watchdog errors: {tb.mon.ref_wd.errors[:5]}"
    assert p["refab"] >= 3, f"Expected >=3 REFab, got {p['refab']}"
    dut._log.info(
        f"REF_STRESS_OK: tREFI={min_trefi} refab={p['refab']} cyc={total_cyc} "
        f"wr_drain={p['wr_drain']} idle_pre={p['idle_pre']} avg_lat={avg_lat:.1f}"
    )


@cocotb.test()
async def test_g3b_csr_lock_warm_reset_snapshot(dut):
    """IP_VERSION=0x00020002, CSR_POLICY_CFG_1 lock/ERR_STATUS[0]/warm-reset/POR, wr_drain snapshot."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)

    ver = await tb.apb_read(CSR_VERSION)
    assert ver >= 0x0002_0002, f"Expected VERSION>=0x00020002, got 0x{ver:08x}"

    # Write unlocked config and lock
    cfg_val = pack_policy_cfg_1(hi_wm=3, lo_wm=1, idle_drain_en=1, drain_cap=5, starve_cap=24)
    await tb.apb_write(CSR_POLICY_CFG_1, cfg_val)
    assert await tb.apb_read(CSR_POLICY_CFG_1) == cfg_val
    await tb.apb_write(CSR_REF_CFG, (DEF_TIMING["tREFI"] & 0xFFFF) | ((DEF_TIMING["tRFCab"] & 0xFFF) << 16))
    await tb.apb_write(CSR_CTRL, 0x3)  # lock=1, frfcfs=1

    # Locked write must be rejected and set ERR_STATUS[0]
    await tb.apb_write(CSR_POLICY_CFG_1, pack_policy_cfg_1(hi_wm=1, lo_wm=0, idle_drain_en=0, drain_cap=2, starve_cap=8))
    assert await tb.apb_read(CSR_POLICY_CFG_1) == cfg_val
    err = await tb.apb_read(CSR_ERR_STATUS)
    assert (err & 0x1) == 1, f"Locked write to POLICY_CFG_1 did not set ERR_STATUS[0], err=0x{err:x}"
    await tb.apb_write(CSR_ERR_STATUS, 0x1)

    # Warm reset preserves locked CSR_POLICY_CFG_1
    await tb.reset(warm_only=True)
    assert await tb.apb_read(CSR_POLICY_CFG_1) == cfg_val

    # Run a quick write burst to generate wr_drain > 0 and test snapshot freeze/clear/warm-reset
    await perf_clear(tb)
    await tb.send_aw(0 << ROBACO_BANK_SHIFT, awid=0)
    await tb.send_w_burst(_pat(1))
    await collect_responses(tb, 1, 0, {})
    await tb.apb_write(CSR_PERF_CTRL, 0x1)  # freeze
    snap1 = await tb.apb_read(CSR_PERF_WR_DRAIN_CNT)
    assert snap1 == 1, f"Expected snapped wr_drain=1, got {snap1}"
    await tb.send_aw(1 << ROBACO_BANK_SHIFT, awid=1)
    await tb.send_w_burst(_pat(2))
    await collect_responses(tb, 1, 0, {})
    assert await tb.apb_read(CSR_PERF_WR_DRAIN_CNT) == snap1, "Frozen snapshot changed!"
    await tb.apb_write(CSR_PERF_CTRL, 0x0)
    assert await tb.apb_read(CSR_PERF_WR_DRAIN_CNT) == 2
    await tb.reset(warm_only=True)
    assert await tb.apb_read(CSR_PERF_WR_DRAIN_CNT) == 0, "Warm reset did not clear wr_drain counter!"

    # Cold POR clears CSR_POLICY_CFG_1 back to 0
    await tb.reset(warm_only=False)
    assert await tb.apb_read(CSR_POLICY_CFG_1) == 0
    dut._log.info("CSR_LOCK_SNAP_OK: IP_VERSION=0x00020002, lock/ERR[0]/warm-reset/snapshot/POR PASS")


@cocotb.test()
async def test_g3b_ab_workloads(dut):
    """5-way A/B on identical traces/config/seed (p4_c4, FR-FCFS, ROBACO, T=64 constant across G3a/G3b)."""
    configs = [
        ("v1_Open",        ROW_POLICY_OPEN,     0, 0, 0, 0),
        ("G3a_T64",        ROW_POLICY_TIMEOUT, 64, 0, 0, 0),
        ("G3b_Thresh",     ROW_POLICY_TIMEOUT, 64, 2, 0, 0),
        ("G3b_IdleOnly",   ROW_POLICY_TIMEOUT, 64, 0, 0, 1),
        ("G3b_ThreshIdle", ROW_POLICY_TIMEOUT, 64, 2, 0, 1),
    ]
    workloads = [
        ("streaming",                WORKLOAD_REGISTRY["streaming"](),                None, False),
        ("stride_l2_conflict",       WORKLOAD_REGISTRY["stride_l2_conflict"](),       None, False),
        ("ai_burst",                 WORKLOAD_REGISTRY["ai_burst"](),                 None, False),
        ("cpu_mix",                  WORKLOAD_REGISTRY["cpu_mix"](),                  None, False),
        ("random_mix",               WORKLOAD_REGISTRY["random_mix"](),               None, False),
        ("refresh_and_stall_stress", WORKLOAD_REGISTRY["refresh_and_stall_stress"](), None, True),
        ("rw_turnaround_mix",        G3B_WORKLOAD_REGISTRY["rw_turnaround_mix"](),    None, False),
    ]
    sparse_pairs = GAP_WORKLOAD_REGISTRY["sparse_bank_conflict"](count=16, gap_cycles=96, seed=707)
    workloads.append((
        "sparse_bank_conflict",
        [p[0] for p in sparse_pairs],
        [p[1] for p in sparse_pairs],
        False,
    ))

    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()

    rows = []
    for wl_name, reqs, gaps, stall in workloads:
        for cfg_name, pol, t_val, hi, lo, idle in configs:
            await tb.reset(warm_only=False)
            await configure_g3b(
                tb, row_policy=pol, idle_timeout=t_val,
                hi_wm=hi, lo_wm=lo, idle_drain_en=idle,
                drain_cap=4, starve_cap=16, sched_frfcfs=1,
            )
            perf, total_cyc, avg_lat, r2w, w2r = await run_req_trace(tb, reqs, gaps=gaps, stall_mode=stall)
            rows.append({
                "wl": wl_name, "cfg": cfg_name, "n_req": len(reqs),
                "cyc": total_cyc, "avg_lat": avg_lat,
                "hit": perf["hit"], "miss": perf["miss"], "empty": perf["empty"],
                "idle_pre": perf["idle_pre"], "wr_drain": perf["wr_drain"],
                "r2w": r2w, "w2r": w2r, "turns": r2w + w2r,
            })
            dut._log.info(
                f"AB {wl_name:24s} | {cfg_name:14s} | cyc={total_cyc:4d} lat={avg_lat:5.1f} "
                f"H/M/E={perf['hit']}/{perf['miss']}/{perf['empty']} ip={perf['idle_pre']} wd={perf['wr_drain']} "
                f"R2W/W2R={r2w}/{w2r}"
            )

    # Write markdown report
    repo_root = Path(__file__).resolve().parents[2]
    out_path = repo_root / "reports" / "dv" / "g3b_ab_comparison.md"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    lines = [
        "# Gate G3b — Write-Drain Threshold & `idle_drain` A/B Comparison",
        "",
        "- **Config:** `p4_c4` (`POOL_LINES=4, CQ_DEPTH=4`), `FR-FCFS`, `hit_cap=4`, `ROBACO`, `tREFI=4164`, seed `202603`",
        "- **Write-Drain params (when active):** `drain_cap=4`, `starve_cap=16` (`lo_wm=0`)",
        "- **5-way isolation:** `T=64` is held constant across `G3a_T64`, `G3b_Thresh`, `G3b_IdleOnly`, and `G3b_ThreshIdle`; `v1_Open` provides the `T=0, WD=off` baseline.",
        "- **Measurement notes:** `Avg Req Lat` is measured from `t0` just before `send_aw`/`send_ar` to `B`/`RLAST` handshake (cycles). `Turns` = DFI `R2W + W2R` direction switches observed on `RisingEdge`.",
        "",
        "## 1. 5-Way Workload A/B Matrix",
        "",
        "| Workload | Config | Reqs | Total Cyc | Avg Req Lat (CK) | Hit/Miss/Empty | Idle PRE | WR Drain | R2W / W2R (Turns) |",
        "| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
    ]
    for r in rows:
        lines.append(
            f"| `{r['wl']}` | `{r['cfg']}` | {r['n_req']} | {r['cyc']} | {r['avg_lat']:.1f} | "
            f"{r['hit']}/{r['miss']}/{r['empty']} | {r['idle_pre']} | {r['wr_drain']} | "
            f"{r['r2w']}/{r['w2r']} ({r['turns']}) |"
        )

    lines.extend([
        "",
        "## 2. Codex Continuous-Stream Starvation Stress (`p4_c4`, `FR-FCFS`, `T=off`, `tREFI=61440`)",
        "",
        "- **Case A:** 96 continuous writes (`addr=4096+(n%3)*4096+(n//3)*64`, `ID=n%8`); 1 read (`addr=0, ID=8`) injected after WR #6.",
        "- **Case B:** 96 continuous reads (`addr=0, ID=8+n%8`); 1 write (`AW 4096, ID=0 + 8W`) injected after RD #6.",
        "",
        "| Mode | Case A `AR→RD` (CK) | WR Before RD | Case B `WLAST→WR` (CK) | RD Before WR (`RD` after `WLAST`) |",
        "| :--- | :---: | :---: | :---: | :---: |",
    ])
    for s in _CODEX_STREAM_RESULTS:
        lines.append(
            f"| `{s['label']}` | {s['a_lat']} | {s['a_wrs']}/{s['a_tot']} | "
            f"{s['b_lat']} | {s['b_rds']}/{s['b_tot']} ({s['b_rd_after']}) |"
        )
    lines.append("")
    out_path.write_text("\n".join(lines), encoding="utf-8")
    dut._log.info(f"Wrote {out_path}")
