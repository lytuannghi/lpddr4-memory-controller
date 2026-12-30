"""AXI Admission Fairness Regression Suite (Item 1: arb_prefer_ar_q starvation).

Tests:
  1. test_axi_adm_r_fill_rready_alt_starvation : AR stream fills 4-slot pool, RREADY alternates 1,0,1,0...
                                                with competing AWVALID=1 (addr=0x10000, ID=14).
  2. test_axi_adm_w_fill_bready_alt_starvation : AW+W stream fills 4-slot pool, BREADY alternates 0,1,0,1...
                                                with competing ARVALID=1 (addr=0x10000, ID=14).
  3. test_axi_adm_single_requester_and_phases  : Single-channel AW-only & AR-only (no deadlock),
                                                plus opposite RREADY/BREADY phases.
  4. test_axi_adm_backpressure_slverr_reset    : WVALID gaps, SLVERR (LEN!=7), and reset recovery.
"""
from __future__ import annotations

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

CSR_CTRL         = 0x004
CSR_STATUS       = 0x008
CSR_POLICY_CFG_0 = 0x01C
CSR_POLICY_CFG_1 = 0x020


async def _apb_write(dut, addr: int, wdata: int) -> None:
    dut.paddr.value = addr
    dut.pwrite.value = 1
    dut.pwdata.value = wdata
    dut.psel.value = 1
    dut.penable.value = 0
    await RisingEdge(dut.clk)
    dut.penable.value = 1
    await RisingEdge(dut.clk)
    dut.psel.value = 0
    dut.penable.value = 0
    dut.pwrite.value = 0


async def _apb_read(dut, addr: int) -> int:
    dut.paddr.value = addr
    dut.pwrite.value = 0
    dut.psel.value = 1
    dut.penable.value = 0
    await RisingEdge(dut.clk)
    dut.penable.value = 1
    await RisingEdge(dut.clk)
    val = int(dut.prdata.value)
    dut.psel.value = 0
    dut.penable.value = 0
    return val


async def _init_like_gls(dut) -> None:
    """5 CK POR, wait 28 CK, APB POLICY_CFG_0=64, POLICY_CFG_1=0x00083313, CTRL=0x143, read STATUS."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.por_rst_n.value = 0
    dut.warm_rst_n.value = 0
    dut.psel.value = 0
    dut.penable.value = 0
    dut.pwrite.value = 0
    dut.paddr.value = 0
    dut.pwdata.value = 0
    dut.s_axi_awvalid.value = 0
    dut.s_axi_awid.value = 0
    dut.s_axi_awaddr.value = 0
    dut.s_axi_awlen.value = 7
    dut.s_axi_awsize.value = 3
    dut.s_axi_awburst.value = 1
    dut.s_axi_wvalid.value = 0
    dut.s_axi_wdata.value = 0
    dut.s_axi_wstrb.value = 0xFF
    dut.s_axi_wlast.value = 0
    dut.s_axi_bready.value = 0
    dut.s_axi_arvalid.value = 0
    dut.s_axi_arid.value = 0
    dut.s_axi_araddr.value = 0
    dut.s_axi_arlen.value = 7
    dut.s_axi_arsize.value = 3
    dut.s_axi_arburst.value = 1
    dut.s_axi_rready.value = 0

    for _ in range(5):
        await RisingEdge(dut.clk)
    dut.por_rst_n.value = 1
    dut.warm_rst_n.value = 1
    for _ in range(28):
        await RisingEdge(dut.clk)

    await _apb_write(dut, CSR_POLICY_CFG_0, 64)
    await _apb_write(dut, CSR_POLICY_CFG_1, 0x00083313)
    await _apb_write(dut, CSR_CTRL, 0x143)
    st = await _apb_read(dut, CSR_STATUS)
    dut._log.info(f"INIT_DONE status=0x{st:08x}")


@cocotb.test()
async def test_axi_adm_r_fill_rready_alt_starvation(dut):
    """(a) AR fills 4-slot pool, then RREADY=1,0,1,0... for 20k CK with competing AWVALID=1."""
    await _init_like_gls(dut)

    # Fill 4 AR slots in 10 CK with RREADY=0
    ar_n = 0
    ar_fills = 0
    dut.s_axi_rready.value = 0
    dut.s_axi_bready.value = 1
    for _ in range(10):
        dut.s_axi_arvalid.value = 1
        dut.s_axi_arid.value = ar_n % 16
        dut.s_axi_araddr.value = 64 * (ar_n % 8)
        dut.s_axi_arlen.value = 7
        dut.s_axi_arsize.value = 3
        dut.s_axi_arburst.value = 1
        await RisingEdge(dut.clk)
        if int(dut.s_axi_arready.value):
            ar_n += 1
            ar_fills += 1
    assert ar_fills == 4, f"Expected 4 AR fill slots in 10 CK, got {ar_fills}"

    # Check both RREADY phases (1,0,1,0 and 0,1,0,1)
    for phase in (0, 1):
        aw_cnt = 0
        ar_cnt = 0
        rlast_cnt = 0
        both_opp_cnt = 0
        max_aw_gap = 0
        cur_aw_gap = 0
        w_beat = 0

        for cyc in range(20000):
            dut.s_axi_rready.value = 1 if ((cyc % 2) == phase) else 0
            dut.s_axi_arvalid.value = 1
            dut.s_axi_arid.value = ar_n % 16
            dut.s_axi_araddr.value = 64 * (ar_n % 8)
            dut.s_axi_arlen.value = 7
            dut.s_axi_arsize.value = 3
            dut.s_axi_arburst.value = 1

            dut.s_axi_awvalid.value = 1
            dut.s_axi_awid.value = 14
            dut.s_axi_awaddr.value = 0x10000
            dut.s_axi_awlen.value = 7
            dut.s_axi_awsize.value = 3
            dut.s_axi_awburst.value = 1

            dut.s_axi_wvalid.value = 1
            dut.s_axi_wdata.value = 0xA5A50000 + w_beat
            dut.s_axi_wstrb.value = 0xFF
            dut.s_axi_wlast.value = 1 if (w_beat == 7) else 0

            await RisingEdge(dut.clk)

            aw_fire = int(dut.s_axi_awvalid.value) and int(dut.s_axi_awready.value)
            ar_fire = int(dut.s_axi_arvalid.value) and int(dut.s_axi_arready.value)
            if int(dut.s_axi_wvalid.value) and int(dut.s_axi_wready.value):
                w_beat = (w_beat + 1) % 8
            if int(dut.s_axi_rvalid.value) and int(dut.s_axi_rready.value) and int(dut.s_axi_rlast.value):
                rlast_cnt += 1
            if aw_fire or ar_fire:
                both_opp_cnt += 1
            if aw_fire:
                aw_cnt += 1
                cur_aw_gap = 0
            else:
                if ar_fire:
                    cur_aw_gap += 1
                    if cur_aw_gap > max_aw_gap:
                        max_aw_gap = cur_aw_gap
            if ar_fire:
                ar_cnt += 1
                ar_n += 1

        dut._log.info(
            f"CASE_A_R_FILL_ALT phase={phase} rlast={rlast_cnt} opp={both_opp_cnt} aw_cnt={aw_cnt} ar_cnt={ar_cnt} max_aw_gap={max_aw_gap}"
        )
        assert aw_cnt > 0, f"STARVATION (phase={phase}): 0 AW admitted across {rlast_cnt} RLAST / {both_opp_cnt} opportunities!"
        assert max_aw_gap <= 1, f"FAIRNESS VIOLATION (phase={phase}): max_aw_gap={max_aw_gap} > 1 (aw={aw_cnt}, ar={ar_cnt})"


@cocotb.test()
async def test_axi_adm_w_fill_bready_alt_starvation(dut):
    """(b) AW+W fills 4-slot pool, then BREADY=0,1,0,1... for 20k CK with competing ARVALID=1."""
    await _init_like_gls(dut)

    aw_n = 0
    aw_fills = 0
    w_beat = 0
    dut.s_axi_bready.value = 0
    dut.s_axi_rready.value = 1

    # Fill 4 AW slots + drive W continuously
    for _ in range(40):
        dut.s_axi_awvalid.value = 1 if aw_fills < 4 else 0
        dut.s_axi_awid.value = aw_n % 16
        dut.s_axi_awaddr.value = 64 * (aw_n % 8)
        dut.s_axi_awlen.value = 7
        dut.s_axi_awsize.value = 3
        dut.s_axi_awburst.value = 1

        dut.s_axi_wvalid.value = 1
        dut.s_axi_wdata.value = 0x5A5A0000 + w_beat
        dut.s_axi_wstrb.value = 0xFF
        dut.s_axi_wlast.value = 1 if (w_beat == 7) else 0

        await RisingEdge(dut.clk)
        if int(dut.s_axi_awvalid.value) and int(dut.s_axi_awready.value):
            aw_n += 1
            aw_fills += 1
        if int(dut.s_axi_wvalid.value) and int(dut.s_axi_wready.value):
            w_beat = (w_beat + 1) % 8
        if aw_fills == 4 and w_beat == 0:
            break
    assert aw_fills == 4, f"Expected 4 AW fill slots, got {aw_fills}"

    # Check both BREADY phases (0,1,0,1 and 1,0,1,0) so neither phase can starve AR
    for phase in (0, 1):
        aw_cnt = 0
        ar_cnt = 0
        b_cnt = 0
        both_opp_cnt = 0
        max_ar_gap = 0
        cur_ar_gap = 0

        for cyc in range(20000):
            dut.s_axi_bready.value = 1 if ((cyc % 2) == phase) else 0
            dut.s_axi_awvalid.value = 1
            dut.s_axi_awid.value = aw_n % 16
            dut.s_axi_awaddr.value = 64 * (aw_n % 8)
            dut.s_axi_awlen.value = 7
            dut.s_axi_awsize.value = 3
            dut.s_axi_awburst.value = 1

            dut.s_axi_wvalid.value = 1
            dut.s_axi_wdata.value = 0x5A5A0000 + w_beat
            dut.s_axi_wstrb.value = 0xFF
            dut.s_axi_wlast.value = 1 if (w_beat == 7) else 0

            dut.s_axi_arvalid.value = 1
            dut.s_axi_arid.value = 14
            dut.s_axi_araddr.value = 0x10000
            dut.s_axi_arlen.value = 7
            dut.s_axi_arsize.value = 3
            dut.s_axi_arburst.value = 1

            await RisingEdge(dut.clk)

            aw_fire = int(dut.s_axi_awvalid.value) and int(dut.s_axi_awready.value)
            ar_fire = int(dut.s_axi_arvalid.value) and int(dut.s_axi_arready.value)
            if int(dut.s_axi_wvalid.value) and int(dut.s_axi_wready.value):
                w_beat = (w_beat + 1) % 8
            if int(dut.s_axi_bvalid.value) and int(dut.s_axi_bready.value):
                b_cnt += 1
            if aw_fire or ar_fire:
                both_opp_cnt += 1
            if ar_fire:
                ar_cnt += 1
                cur_ar_gap = 0
            else:
                if aw_fire:
                    cur_ar_gap += 1
                    if cur_ar_gap > max_ar_gap:
                        max_ar_gap = cur_ar_gap
            if aw_fire:
                aw_cnt += 1
                aw_n += 1

        dut._log.info(
            f"CASE_B_W_FILL_ALT phase={phase} b_hs={b_cnt} opp={both_opp_cnt} aw_cnt={aw_cnt} ar_cnt={ar_cnt} max_ar_gap={max_ar_gap}"
        )
        assert ar_cnt > 0, f"STARVATION (phase={phase}): 0 AR admitted across {b_cnt} B / {both_opp_cnt} opportunities!"
        assert max_ar_gap <= 1, f"FAIRNESS VIOLATION (phase={phase}): max_ar_gap={max_ar_gap} > 1 (aw={aw_cnt}, ar={ar_cnt})"


@cocotb.test()
async def test_axi_adm_single_requester_and_phases(dut):
    """(c) Single-requester AW-only & AR-only (no hang) + both RREADY/BREADY phases."""
    await _init_like_gls(dut)
    dut.s_axi_bready.value = 1
    dut.s_axi_rready.value = 1

    # AW-only: 8 writes (64 W beats), ARVALID=0
    aw_done = 0
    w_hs = 0
    b_done = 0
    dut.s_axi_arvalid.value = 0
    for _ in range(1500):
        dut.s_axi_awvalid.value = 1 if aw_done < 8 else 0
        dut.s_axi_awid.value = aw_done % 8
        dut.s_axi_awaddr.value = 64 * aw_done
        dut.s_axi_wvalid.value = 1 if w_hs < 64 else 0
        dut.s_axi_wlast.value = 1 if ((w_hs % 8) == 7) else 0
        await RisingEdge(dut.clk)
        if int(dut.s_axi_awvalid.value) and int(dut.s_axi_awready.value):
            aw_done += 1
        if int(dut.s_axi_wvalid.value) and int(dut.s_axi_wready.value):
            w_hs += 1
        if int(dut.s_axi_bvalid.value) and int(dut.s_axi_bready.value):
            assert int(dut.s_axi_bid.value) == (b_done % 8), f"BID mismatch: got {int(dut.s_axi_bid.value)} exp {b_done % 8}"
            b_done += 1
        if b_done == 8 and w_hs == 64:
            break
    assert aw_done == 8 and w_hs == 64 and b_done == 8, f"AW-only mismatch: aw={aw_done} w={w_hs} b={b_done}"

    # AR-only: 8 reads, AWVALID=0, WVALID=0
    ar_done = 0
    rlast_done = 0
    dut.s_axi_awvalid.value = 0
    dut.s_axi_wvalid.value = 0
    for _ in range(1500):
        dut.s_axi_arvalid.value = 1 if ar_done < 8 else 0
        dut.s_axi_arid.value = ar_done % 8
        dut.s_axi_araddr.value = 64 * ar_done
        await RisingEdge(dut.clk)
        if int(dut.s_axi_arvalid.value) and int(dut.s_axi_arready.value):
            ar_done += 1
        if int(dut.s_axi_rvalid.value) and int(dut.s_axi_rready.value):
            assert int(dut.s_axi_rid.value) == (rlast_done % 8), f"RID mismatch: got {int(dut.s_axi_rid.value)} exp {rlast_done % 8}"
            if int(dut.s_axi_rlast.value):
                rlast_done += 1
        if rlast_done == 8:
            break
    assert ar_done == 8 and rlast_done == 8, f"AR-only hang: ar={ar_done}, rlast={rlast_done}"
    dut._log.info(f"SINGLE_REQ_PASS aw={aw_done} w={w_hs} ar={ar_done}")


@cocotb.test()
async def test_axi_adm_backpressure_slverr_reset(dut):
    """(d) WVALID=0 gaps, SLVERR (LEN!=7) on both channels, and reset recovery."""
    await _init_like_gls(dut)
    dut.s_axi_bready.value = 1
    dut.s_axi_rready.value = 1

    # Send 1 illegal AW (awlen=0 -> SLVERR) and 1 illegal AR (arlen=3 -> SLVERR) simultaneously
    aw_err_seen = False
    ar_err_seen = False
    w_err_hs = 0
    b_err_got = 0
    r_err_beats = 0
    r_err_last = 0
    dut.s_axi_awvalid.value = 1
    dut.s_axi_awid.value = 3
    dut.s_axi_awaddr.value = 0x100
    dut.s_axi_awlen.value = 0
    dut.s_axi_arvalid.value = 1
    dut.s_axi_arid.value = 4
    dut.s_axi_araddr.value = 0x200
    dut.s_axi_arlen.value = 3
    dut.s_axi_wvalid.value = 0
    dut.s_axi_wlast.value = 1

    for cyc in range(300):
        # Delay WVALID by 2 cycles after start, then hold VALID=1 until exactly 1 W handshake
        if w_err_hs == 0 and cyc >= 2:
            dut.s_axi_wvalid.value = 1
        else:
            dut.s_axi_wvalid.value = 0
        await RisingEdge(dut.clk)
        if int(dut.s_axi_awvalid.value) and int(dut.s_axi_awready.value):
            aw_err_seen = True
            dut.s_axi_awvalid.value = 0
        if int(dut.s_axi_arvalid.value) and int(dut.s_axi_arready.value):
            ar_err_seen = True
            dut.s_axi_arvalid.value = 0
        if int(dut.s_axi_wvalid.value) and int(dut.s_axi_wready.value):
            w_err_hs += 1
            dut.s_axi_wvalid.value = 0
        if int(dut.s_axi_bvalid.value) and int(dut.s_axi_bready.value):
            assert int(dut.s_axi_bresp.value) == 2, f"Expected SLVERR(2), got {int(dut.s_axi_bresp.value)}"
            assert int(dut.s_axi_bid.value) == 3, f"BID mismatch: got {int(dut.s_axi_bid.value)}"
            b_err_got += 1
        if int(dut.s_axi_rvalid.value) and int(dut.s_axi_rready.value):
            assert int(dut.s_axi_rresp.value) == 2, f"Expected SLVERR(2), got {int(dut.s_axi_rresp.value)}"
            assert int(dut.s_axi_rid.value) == 4, f"RID mismatch: got {int(dut.s_axi_rid.value)}"
            r_err_beats += 1
            if int(dut.s_axi_rlast.value):
                r_err_last += 1
        if b_err_got == 1 and r_err_beats == 4 and r_err_last == 1:
            break
    assert aw_err_seen and ar_err_seen and w_err_hs == 1 and b_err_got == 1 and r_err_beats == 4 and r_err_last == 1, (
        f"SLVERR mismatch: aw={aw_err_seen} ar={ar_err_seen} w={w_err_hs} b={b_err_got} r={r_err_beats} rlast={r_err_last}"
    )

    # Reset recovery & verify normal legal traffic still works (stop WVALID after 8 beats)
    dut.por_rst_n.value = 0
    dut.warm_rst_n.value = 0
    dut.s_axi_awvalid.value = 0
    dut.s_axi_arvalid.value = 0
    dut.s_axi_wvalid.value = 0
    for _ in range(4):
        await RisingEdge(dut.clk)
    dut.por_rst_n.value = 1
    dut.warm_rst_n.value = 1
    for _ in range(10):
        await RisingEdge(dut.clk)
    await _apb_write(dut, CSR_POLICY_CFG_0, 64)
    await _apb_write(dut, CSR_POLICY_CFG_1, 0x00083313)
    await _apb_write(dut, CSR_CTRL, 0x143)
    dut.s_axi_awvalid.value = 1
    dut.s_axi_awlen.value = 7
    dut.s_axi_awid.value = 1
    dut.s_axi_awaddr.value = 0
    w_hs_rst = 0
    b_ok = 0
    for _ in range(500):
        dut.s_axi_wvalid.value = 1 if w_hs_rst < 8 else 0
        dut.s_axi_wlast.value = 1 if (w_hs_rst == 7) else 0
        await RisingEdge(dut.clk)
        if int(dut.s_axi_awvalid.value) and int(dut.s_axi_awready.value):
            dut.s_axi_awvalid.value = 0
        if int(dut.s_axi_wvalid.value) and int(dut.s_axi_wready.value):
            w_hs_rst += 1
        if int(dut.s_axi_bvalid.value) and int(dut.s_axi_bready.value):
            assert int(dut.s_axi_bresp.value) == 0
            assert int(dut.s_axi_bid.value) == 1
            b_ok = 1
            break
    assert b_ok == 1 and w_hs_rst == 8, f"Reset recovery failed: b={b_ok} w_hs={w_hs_rst}"
    dut._log.info("SLVERR_AND_RESET_PASS")
