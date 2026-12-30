"""Gate G3c — Per-Bank Refresh (REFpb) Verification & REFab-vs-REFpb A/B Suite.

Covers all Codex G3c gate criteria:
  1. test_g3c_refab_default_parity                   : ref_mode_pb=0 gives perf_refpb=0 & clean parity
  2. test_g3c_idle_window_full_rotation_and_wrap     : Start/middle/end per-bank deadline while idle; 0..7->0 wrap
  3. test_g3c_timing_guards_trp_trfcpb_trrd_both_dirs: Stresses PRE->REFpb, REFpb->ACT(same), ACT<->REFpb(diff)
  4. test_g3c_concurrent_other_bank_access_during_refpb: Proves real ops to other 7 banks during tRFCpb
  5. test_g3c_prolonged_traffic_and_stall_stress     : 128 mixed R/W + W-delay + B/R stalls + T=16 + WD + REFpb
  6. test_g3c_csr_lock_min_trefi_and_warm_reset      : IP_VERSION=0x00020003, min_tREFI check, lock/warm-reset/snap
  7. test_g3c_negative_watchdog_check                : Proves independent per-bank watchdog catches +1 CK & wrap err
  8. test_g3c_ab_refab_vs_refpb                      : Identical traces/CSRs toggling ONLY CSR_REF_CFG_1[0]
"""
from __future__ import annotations

from pathlib import Path
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

from public_workloads import (
    WORKLOAD_REGISTRY,
    G3C_WORKLOAD_REGISTRY,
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
    DFI_REFPB,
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
)
from test_g3b_wr_drain import (
    CSR_POLICY_CFG_0,
    CSR_POLICY_CFG_1,
    CSR_PERF_IDLE_PRE_CNT,
    CSR_PERF_WR_DRAIN_CNT,
    ROW_POLICY_OPEN,
    ROW_POLICY_TIMEOUT,
    ROBACO_BANK_SHIFT,
    ROBACO_ROW_SHIFT,
    pack_policy_cfg_1,
    _pat,
)

CSR_REF_CFG_1      = 0x024
CSR_PERF_REFPB_CNT = 0x068


def pack_ref_cfg_1(ref_mode_pb: int = 0, trfcpb: int = 96) -> int:
    return (ref_mode_pb & 0x1) | ((trfcpb & 0xFFF) << 16)


class DFIPerBankRefreshWatchdog:
    """Independent DFI-observed per-bank refresh deadline & 0->7->0 rotation checker."""

    def __init__(self, trefi: int, start_cyc: int) -> None:
        self.trefi = trefi
        self.pb_period = trefi >> 3
        self.last_bank_cyc = [start_cyc] * 8
        self.exp_bank = 0
        self.seen_events: list[tuple[int, int]] = []
        self.errors: list[str] = []

    def on_refpb(self, cyc: int, bank: int) -> None:
        if bank != self.exp_bank:
            self.errors.append(f"REFpb bank order error at c={cyc}: got b{bank}, exp b{self.exp_bank}")
        gap = cyc - self.last_bank_cyc[bank]
        # Per-bank deadline: each bank must be refreshed strictly within tREFI
        if gap > self.trefi:
            self.errors.append(f"Per-bank REFpb deadline miss b{bank} at c={cyc}: gap={gap} > tREFI={self.trefi}")
        self.last_bank_cyc[bank] = cyc
        self.exp_bank = (bank + 1) & 0x7
        self.seen_events.append((cyc, bank))

    def check_at(self, cyc: int) -> None:
        for b in range(8):
            elapsed = cyc - self.last_bank_cyc[b]
            if elapsed > self.trefi:
                self.errors.append(f"Per-bank REFpb overdue b{b} at c={cyc}: elapsed={elapsed} > tREFI={self.trefi}")


async def configure_g3c(
    tb: TB,
    ref_mode_pb: int = 0,
    row_policy: int = ROW_POLICY_OPEN,
    idle_timeout: int = 0,
    hi_wm: int = 0,
    lo_wm: int = 0,
    idle_drain_en: int = 0,
    drain_cap: int = 4,
    starve_cap: int = 16,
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
    await tb.apb_write(CSR_REF_CFG_1, pack_ref_cfg_1(ref_mode_pb, t["tRFCpb"]))
    await tb.apb_write(CSR_REF_CFG, (t["tREFI"] & 0xFFFF) | ((t["tRFCab"] & 0xFFF) << 16))
    ctrl = 1 | ((sched_frfcfs & 1) << 1) | ((hit_cap & 0xF) << 4) | ((row_policy & 0x3) << 8)
    await tb.apb_write(CSR_CTRL, ctrl)
    await RisingEdge(tb.dut.clk)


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
        "refpb":    await tb.apb_read(CSR_PERF_REFPB_CNT),
        "stall":    await tb.apb_read(CSR_PERF_AXI_STALL),
        "idle_pre": await tb.apb_read(CSR_PERF_IDLE_PRE_CNT),
        "wr_drain": await tb.apb_read(CSR_PERF_WR_DRAIN_CNT),
    }
    await tb.apb_write(CSR_PERF_CTRL, 0x0)
    return out


def reset_mon_refpb_stats(tb: TB) -> None:
    tb.mon.refpb_events.clear()
    tb.mon.overlap_ops_during_refpb = 0
    tb.mon.min_trp_to_refpb = 10**9
    tb.mon.min_trfcpb_same_bank = 10**9
    tb.mon.min_act_to_refpb = 10**9
    tb.mon.min_refpb_to_act = 10**9


async def run_req_trace_g3c(
    tb: TB,
    reqs: list[MemReq],
    stall_mode: bool = False,
    w_delay_max: int = 0,
    seed: int = 202603,
) -> tuple[dict[str, int], int, float, int, int]:
    """Run deterministic AXI trace returning (perf, total_cyc, avg_lat, max_lat, overlap_ops)."""
    rng = random.Random(seed)
    reset_mon_refpb_stats(tb)
    await perf_clear(tb)
    start_cyc = tb.mon.cycle
    lat_sum = 0
    lat_max = 0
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
        nonlocal lat_sum, lat_max, done_cnt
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
                    lat = tb.mon.cycle - t0
                    lat_sum += lat
                    lat_max = max(lat_max, lat)
                    done_cnt += 1
                got += 1

    async def recv_r_loop(exp_n: int):
        nonlocal lat_sum, lat_max, done_cnt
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
                active.setdefault(rid, bytearray()).extend(rdata)
                if rlast:
                    idx = next((i for i, e in enumerate(r_q) if e[0] == rid), None)
                    if idx is None:
                        errors.append(f"Unexpected RLAST rid={rid}")
                    else:
                        _, addr, exp_data, t0 = r_q.pop(idx)
                        if bytes(active.pop(rid)) != exp_data:
                            errors.append(f"RD mismatch addr=0x{addr:x}")
                        lat = tb.mon.cycle - t0
                        lat_sum += lat
                        lat_max = max(lat_max, lat)
                        done_cnt += 1
                    got += 1

    n_wr = sum(1 for r in reqs if r.is_write)
    n_rd = sum(1 for r in reqs if not r.is_write)
    stall_task = cocotb.start_soon(drive_stalls()) if stall_mode else None
    btask = cocotb.start_soon(recv_b_loop(n_wr))
    rtask = cocotb.start_soon(recv_r_loop(n_rd))

    shadow: dict[int, bytearray] = {a: bytearray(v) for a, v in tb.mem_model.items()}
    for req in reqs:
        if req.is_write:
            t0 = tb.mon.cycle
            await tb.send_aw(req.addr, awid=req.req_id)
            b_q.append((req.req_id, req.addr, req.wdata, req.wstrb, t0))
            if w_delay_max > 0:
                for _ in range(rng.randint(0, w_delay_max)):
                    await RisingEdge(tb.dut.clk)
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
    overlap_ops = tb.mon.overlap_ops_during_refpb
    perf = await perf_read(tb)
    tb.assert_clean_dfi()
    assert not errors, f"Trace errors: {errors[:5]}"
    assert done_cnt == len(reqs), f"done_cnt={done_cnt} != {len(reqs)}"
    return perf, total_cyc, lat_sum / max(1, done_cnt), lat_max, overlap_ops


@cocotb.test()
async def test_g3c_refab_default_parity(dut):
    """ref_mode_pb=0 produces perf_refpb=0, zero REFPB DFI cmds, and clean data/timing."""
    wl = WORKLOAD_REGISTRY["cpu_mix"]()
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)
    await configure_g3c(tb, ref_mode_pb=0, row_policy=ROW_POLICY_TIMEOUT, idle_timeout=64, hi_wm=2, idle_drain_en=1)
    p, total_cyc, avg_lat, _, _ = await run_req_trace_g3c(tb, wl)
    assert p["refpb"] == 0 and len(tb.mon.refpb_events) == 0
    dut._log.info(f"REFAB_PARITY_OK: cyc={total_cyc} avg_lat={avg_lat:.1f} refab={p['refab']} refpb={p['refpb']}")


@cocotb.test()
async def test_g3c_idle_window_full_rotation_and_wrap(dut):
    """Idle controller for 2.6*tREFI (tREFI=1600, pb_period=200): start/mid/end deadlines & 0..7->0 wrap."""
    trefi = 1600
    t_cfg = dict(DEF_TIMING, tREFI=trefi, tRFCpb=96)
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)
    await configure_g3c(tb, ref_mode_pb=1, timing=t_cfg)
    reset_mon_refpb_stats(tb)
    await perf_clear(tb)
    wd = DFIPerBankRefreshWatchdog(trefi, tb.mon.cycle)

    # Sit completely idle for 2.6 * tREFI (4,160 CK) checking start/middle/end windows
    seen_idx = 0
    for step in range(4160):
        await RisingEdge(dut.clk)
        while seen_idx < len(tb.mon.refpb_events):
            ec, eb = tb.mon.refpb_events[seen_idx]
            wd.on_refpb(ec, eb)
            seen_idx += 1
        if step in (trefi // 2, trefi, trefi + trefi // 2, 2 * trefi, 4159):
            wd.check_at(tb.mon.cycle)

    # Verify exact == (ZERO ±1 tolerance!) at 3 independent APB snapshot freeze edges
    # aligned strictly to the RisingEdge where psel&&penable&&pwrite commits PERF_CTRL=1.
    # Remember: RTL cnt_refpb increments on cmd_fire (NBA after cmd_fire edge), so when
    # PERF_CTRL=1 commits on edge E_snap, snap_refpb captures all REFpb with cmd_fire edge < E_snap!
    async def snap_and_check_exact(tag: str) -> int:
        nonlocal seen_idx
        await tb.apb_write(CSR_PERF_CTRL, 0x1)
        # Edge E_snap is the RisingEdge that just committed PERF_CTRL=1 -> tb.mon.cycle == E_snap
        e_snap = tb.mon.cycle
        while seen_idx < len(tb.mon.refpb_events):
            ec, eb = tb.mon.refpb_events[seen_idx]
            wd.on_refpb(ec, eb)
            seen_idx += 1
        snap_val = await tb.apb_read(CSR_PERF_REFPB_CNT)
        exp_val = sum(1 for ec, _ in tb.mon.refpb_events if ec < e_snap)
        assert snap_val == exp_val, (
            f"Exact snapshot mismatch ({tag}) at E_snap={e_snap}: "
            f"CSR snap={snap_val} != obs(<{e_snap})={exp_val}"
        )
        await tb.apb_write(CSR_PERF_CTRL, 0x0)
        return snap_val

    s_a = await snap_and_check_exact("end_of_4160")
    # Wait until right after next REFpb fires (close to refresh boundary)
    prev_n = len(tb.mon.refpb_events)
    for _ in range(250):
        await RisingEdge(dut.clk)
        if len(tb.mon.refpb_events) > prev_n:
            break
    s_b = await snap_and_check_exact("right_after_refpb")
    # Wait 196 CK (right near the next REFpb firing edge)
    for _ in range(196):
        await RisingEdge(dut.clk)
    s_c = await snap_and_check_exact("near_next_refpb")
    wd.check_at(tb.mon.cycle)

    p = await perf_read(tb)
    tb.assert_clean_dfi()
    assert not wd.errors, f"Idle per-bank watchdog errors: {wd.errors[:5]}"
    assert len(wd.seen_events) >= 16, f"Expected >=2 full 8-bank wraps (>=16 REFpb), got {len(wd.seen_events)}"
    banks = [b for _, b in wd.seen_events]
    assert banks[:16] == [0, 1, 2, 3, 4, 5, 6, 7, 0, 1, 2, 3, 4, 5, 6, 7], f"Bad wrap order: {banks[:16]}"
    assert s_c >= s_b >= s_a >= 16
    assert p["refab"] == 0, f"Unexpected REFab={p['refab']} in REFpb mode"
    assert (await tb.apb_read(CSR_ERR_STATUS) & 0x8) == 0
    dut._log.info(
        f"IDLE_WRAP_OK: tREFI={trefi} pb_period={trefi>>3} snaps=({s_a},{s_b},{s_c}) exact== "
        f"first16={banks[:16]} last_gaps={[tb.mon.cycle - c for c in wd.last_bank_cyc]}"
    )


@cocotb.test()
async def test_g3c_timing_guards_trp_trfcpb_trrd_both_dirs(dut):
    """Stress PRE->REFpb (tRP), REFpb->ACT same bank (tRFCpb), ACT->REFpb & REFpb->ACT diff bank (tRRD)."""
    t_cfg = dict(DEF_TIMING, tREFI=1440, tRFCpb=96, tRRD=11, tRP=20)
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)
    await configure_g3c(tb, ref_mode_pb=1, row_policy=ROW_POLICY_OPEN, idle_timeout=0, timing=t_cfg)
    reset_mon_refpb_stats(tb)

    # Hammer all 8 banks with alternating rows & writes right across multiple REFpb cycles
    reqs = []
    for i in range(96):
        bank = i % 8
        row = (i // 8) % 2
        addr = (row << ROBACO_ROW_SHIFT) | (bank << ROBACO_BANK_SHIFT)
        is_wr = (i % 3) == 0
        reqs.append(MemReq(is_wr, addr, i & 0xF, _pat(i + 1) if is_wr else b""))

    p, total_cyc, _, _, overlap = await run_req_trace_g3c(tb, reqs)
    assert p["refpb"] >= 6, f"Expected >=6 REFpb, got {p['refpb']}"
    assert tb.mon.min_trp_to_refpb >= t_cfg["tRP"], f"tRP->REFpb vio: {tb.mon.min_trp_to_refpb}"
    assert tb.mon.min_trfcpb_same_bank >= t_cfg["tRFCpb"], f"tRFCpb vio: {tb.mon.min_trfcpb_same_bank}"
    assert tb.mon.min_act_to_refpb >= t_cfg["tRRD"], f"ACT->REFpb tRRD vio: {tb.mon.min_act_to_refpb}"
    assert tb.mon.min_refpb_to_act >= t_cfg["tRRD"], f"REFpb->ACT tRRD vio: {tb.mon.min_refpb_to_act}"
    dut._log.info(
        f"TIMING_GUARDS_OK: refpb={p['refpb']} cyc={total_cyc} overlap={overlap} "
        f"min_tRP->REFpb={tb.mon.min_trp_to_refpb} min_tRFCpb={tb.mon.min_trfcpb_same_bank} "
        f"min_ACT->REFpb={tb.mon.min_act_to_refpb} min_REFpb->ACT={tb.mon.min_refpb_to_act}"
    )


@cocotb.test()
async def test_g3c_concurrent_other_bank_access_during_refpb(dut):
    """Prove real ACT/RD/WR/PRE commands execute on OTHER 7 banks strictly inside tRFCpb."""
    t_cfg = dict(DEF_TIMING, tREFI=1440, tRFCpb=96)
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)
    await configure_g3c(
        tb, ref_mode_pb=1, row_policy=ROW_POLICY_OPEN, idle_timeout=0,
        hi_wm=2, lo_wm=0, idle_drain_en=1, timing=t_cfg,
    )
    reqs = G3C_WORKLOAD_REGISTRY["multi_bank_stream_long"](count=160, seed=1010)
    p, total_cyc, avg_lat, max_lat, overlap = await run_req_trace_g3c(tb, reqs)
    assert p["refpb"] >= 10, f"Expected >=10 REFpb, got {p['refpb']}"
    assert overlap >= 20, f"Expected >=20 concurrent ops to other banks during tRFCpb, got {overlap}"
    dut._log.info(
        f"CONCURRENT_OVERLAP_OK: refpb={p['refpb']} overlap_ops_during_tRFCpb={overlap} "
        f"cyc={total_cyc} avg_lat={avg_lat:.1f} max_lat={max_lat}"
    )


@cocotb.test()
async def test_g3c_prolonged_traffic_and_stall_stress(dut):
    """128 mixed R/W across 8 banks + W-delay + heavy B/R stalls + T=16 + WD + REFpb (tREFI=1600)."""
    trefi = 1600
    t_cfg = dict(DEF_TIMING, tREFI=trefi, tRFCpb=96)
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)
    await configure_g3c(
        tb, ref_mode_pb=1, row_policy=ROW_POLICY_TIMEOUT, idle_timeout=16,
        hi_wm=2, lo_wm=0, idle_drain_en=1, timing=t_cfg,
    )
    wd = DFIPerBankRefreshWatchdog(trefi, tb.mon.cycle)

    async def watch_wd():
        idx = 0
        while True:
            await RisingEdge(dut.clk)
            while idx < len(tb.mon.refpb_events):
                ec, eb = tb.mon.refpb_events[idx]
                wd.on_refpb(ec, eb)
                idx += 1
            wd.check_at(tb.mon.cycle)

    wt = cocotb.start_soon(watch_wd())
    reqs = G3C_WORKLOAD_REGISTRY["multi_bank_stream_long"](count=128, seed=2026)
    p, total_cyc, avg_lat, max_lat, overlap = await run_req_trace_g3c(
        tb, reqs, stall_mode=True, w_delay_max=8, seed=202633,
    )
    wt.cancel()
    assert not wd.errors, f"Prolonged stress watchdog errors: {wd.errors[:5]}"
    assert p["refpb"] >= 16, f"Expected >=16 REFpb (>=2 full 8-bank wraps), got {p['refpb']}"
    assert p["refab"] == 0
    assert (await tb.apb_read(CSR_ERR_STATUS) & 0x8) == 0
    dut._log.info(
        f"PROLONGED_STRESS_OK: refpb={p['refpb']} overlap={overlap} cyc={total_cyc} "
        f"avg_lat={avg_lat:.1f} max_lat={max_lat} idle_pre={p['idle_pre']} wr_drain={p['wr_drain']}"
    )


@cocotb.test()
async def test_g3c_csr_lock_min_trefi_and_warm_reset(dut):
    """IP_VERSION=0x00020003, invalid REFpb tREFI rejected, lock/ERR[0]/warm-reset/snapshot/POR."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)

    ver = await tb.apb_read(CSR_VERSION)
    assert ver >= 0x0002_0003, f"Expected VERSION>=0x00020003, got 0x{ver:08x}"
    assert await tb.apb_read(CSR_REF_CFG_1) == pack_ref_cfg_1(0, 96)

    # Pre-lock invalid REFpb tREFI=400 (pb_period=50 < ~164) must reject lock & set ERR_STATUS[0]
    await tb.apb_write(CSR_REF_CFG_1, pack_ref_cfg_1(1, 96))
    await tb.apb_write(CSR_REF_CFG, 400 | (192 << 16))
    await tb.apb_write(CSR_CTRL, 0x3)
    assert (await tb.apb_read(CSR_CTRL) & 0x1) == 0, "Invalid REFpb tREFI=400 should NOT lock!"
    assert (await tb.apb_read(CSR_ERR_STATUS) & 0x1) == 1
    await tb.apb_write(CSR_ERR_STATUS, 0x1)

    # Valid REFpb config locks cleanly
    cfg_val = pack_ref_cfg_1(1, 96)
    await tb.apb_write(CSR_REF_CFG, 1440 | (192 << 16))
    await tb.apb_write(CSR_CTRL, 0x3)
    assert (await tb.apb_read(CSR_CTRL) & 0x1) == 1

    # Locked write to CSR_REF_CFG_1 ignored & sets ERR_STATUS[0]
    await tb.apb_write(CSR_REF_CFG_1, pack_ref_cfg_1(0, 48))
    assert await tb.apb_read(CSR_REF_CFG_1) == cfg_val
    assert (await tb.apb_read(CSR_ERR_STATUS) & 0x1) == 1
    await tb.apb_write(CSR_ERR_STATUS, 0x1)

    # Warm reset preserves locked CSR_REF_CFG_1
    await tb.reset(warm_only=True)
    assert await tb.apb_read(CSR_REF_CFG_1) == cfg_val

    # Snapshot freeze/clear/warm-reset on CSR_PERF_REFPB_CNT
    await perf_clear(tb)
    for _ in range(420):
        await RisingEdge(dut.clk)
    await tb.apb_write(CSR_PERF_CTRL, 0x1)
    s1 = await tb.apb_read(CSR_PERF_REFPB_CNT)
    assert s1 >= 1, f"Expected refpb>=1 after 420 CK at pb_period=180, got {s1}"
    for _ in range(250):
        await RisingEdge(dut.clk)
    assert await tb.apb_read(CSR_PERF_REFPB_CNT) == s1, "Frozen REFpb snapshot changed!"
    await tb.apb_write(CSR_PERF_CTRL, 0x0)
    assert await tb.apb_read(CSR_PERF_REFPB_CNT) > s1
    await tb.reset(warm_only=True)
    assert await tb.apb_read(CSR_PERF_REFPB_CNT) == 0

    # Cold POR restores default ref_mode_pb=0, tRFCpb=96
    await tb.reset(warm_only=False)
    assert await tb.apb_read(CSR_REF_CFG_1) == pack_ref_cfg_1(0, 96)

    # Codex precheck N-1 / N forward-progress boundaries for REFpb (shared t_rr_act + tRFCpb)
    for label, trfcpb, trrd, bad_trefi, good_trefi in (
        ("small_tRFCpb_8",  8,  11,  736,  744),
        ("large_tRRD_100", 96, 100, 2160, 2168),
    ):
        await tb.reset(warm_only=False)
        t_b = dict(DEF_TIMING, tRFCpb=trfcpb, tRRD=trrd, tREFI=bad_trefi)
        tb.mon.set_cfg(t_b)
        await tb.apb_write(CSR_TIMING_CFG_2, pack_u32((0, t_b["R2W"]), (8, t_b["W2R"]), (16, trrd), (24, t_b["tFAW"])))
        await tb.apb_write(CSR_REF_CFG_1, pack_ref_cfg_1(1, trfcpb))
        await tb.apb_write(CSR_REF_CFG, (bad_trefi & 0xFFFF) | (192 << 16))
        await tb.apb_write(CSR_CTRL, 0x3)
        assert (await tb.apb_read(CSR_CTRL) & 0x1) == 0, f"{label}: N-1 tREFI={bad_trefi} MUST reject lock!"
        assert (await tb.apb_read(CSR_ERR_STATUS) & 0x1) == 1
        await tb.apb_write(CSR_ERR_STATUS, 0x1)

        t_g = dict(t_b, tREFI=good_trefi)
        tb.mon.set_cfg(t_g)
        await tb.apb_write(CSR_REF_CFG, (good_trefi & 0xFFFF) | (192 << 16))
        await tb.apb_write(CSR_CTRL, 0x3)
        assert (await tb.apb_read(CSR_CTRL) & 0x1) == 1, f"{label}: N tREFI={good_trefi} MUST lock!"
        # Wait until >=1 REFpb has fired, then confirm valid AR completes cleanly (zero livelock!)
        prev_rpb = len(tb.mon.refpb_events)
        for _ in range(good_trefi + 200):
            await RisingEdge(dut.clk)
            if len(tb.mon.refpb_events) > prev_rpb:
                break
        assert len(tb.mon.refpb_events) > prev_rpb, f"{label}: did not observe REFpb before AR"
        await tb.do_read(0x0000_0000, arid=5)
        tb.assert_clean_dfi()
        dut._log.info(f"MIN_REFPB_BOUND_OK {label}: reject={bad_trefi}, allow+progress={good_trefi}")

    dut._log.info(f"CSR_REFPB_OK: IP_VERSION=0x00020003, reject=400, N-1/N bounds, snap={s1}, warm-reset/POR PASS")


@cocotb.test()
async def test_g3c_negative_watchdog_check(dut):
    """Self-test proving DFIPerBankRefreshWatchdog catches +1 CK deadline miss & wrong bank order."""
    wd1 = DFIPerBankRefreshWatchdog(1600, 0)
    wd1.on_refpb(1601, 0)
    assert wd1.errors and "deadline miss" in wd1.errors[0], f"Expected deadline miss, got {wd1.errors}"

    wd2 = DFIPerBankRefreshWatchdog(1600, 0)
    wd2.on_refpb(200, 0)
    wd2.on_refpb(400, 2)  # Skipped bank 1!
    assert wd2.errors and "order error" in wd2.errors[0], f"Expected order error, got {wd2.errors}"
    dut._log.info("NEG_WD_OK: +1 CK deadline miss & out-of-order bank wrap caught cleanly")


@cocotb.test()
async def test_g3c_ab_refab_vs_refpb(dut):
    """A/B pair toggling ONLY CSR_REF_CFG_1[0] (identical trace/seed/T=64/WD=hi2,lo0,idle1)."""
    configs = [
        ("REFab", 0),
        ("REFpb", 1),
    ]
    cases = [
        ("multi_bank_stream_long",   4164, G3C_WORKLOAD_REGISTRY["multi_bank_stream_long"](count=192, seed=1010), False),
        ("multi_bank_stream_long",   1600, G3C_WORKLOAD_REGISTRY["multi_bank_stream_long"](count=192, seed=1010), False),
        ("random_mix",               1600, WORKLOAD_REGISTRY["random_mix"](),                                     False),
        ("cpu_mix",                  1600, WORKLOAD_REGISTRY["cpu_mix"](),                                        False),
        ("ai_burst",                 1600, WORKLOAD_REGISTRY["ai_burst"](),                                       False),
        ("refresh_and_stall_stress", 1600, WORKLOAD_REGISTRY["refresh_and_stall_stress"](),                       True),
    ]

    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()

    rows = []
    for wl_name, trefi, reqs, stall in cases:
        t_cfg = dict(DEF_TIMING, tREFI=trefi, tRFCab=192, tRFCpb=96)
        for cfg_name, mode_pb in configs:
            await tb.reset(warm_only=False)
            await configure_g3c(
                tb, ref_mode_pb=mode_pb, row_policy=ROW_POLICY_TIMEOUT, idle_timeout=64,
                hi_wm=2, lo_wm=0, idle_drain_en=1, timing=t_cfg,
            )
            p, total_cyc, avg_lat, max_lat, overlap = await run_req_trace_g3c(tb, reqs, stall_mode=stall)
            rows.append({
                "wl": wl_name, "trefi": trefi, "cfg": cfg_name, "n_req": len(reqs),
                "cyc": total_cyc, "avg_lat": avg_lat, "max_lat": max_lat,
                "refab": p["refab"], "refpb": p["refpb"], "overlap": overlap,
                "hit": p["hit"], "miss": p["miss"], "empty": p["empty"],
            })
            dut._log.info(
                f"AB {wl_name:24s} tREFI={trefi:4d} | {cfg_name:5s} | cyc={total_cyc:4d} "
                f"avg={avg_lat:5.1f} max={max_lat:4d} refab={p['refab']:2d} refpb={p['refpb']:2d} "
                f"ovl={overlap:3d} H/M/E={p['hit']}/{p['miss']}/{p['empty']}"
            )

    repo_root = Path(__file__).resolve().parents[2]
    out_path = repo_root / "reports" / "dv" / "g3c_ab_comparison.md"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    lines = [
        "# Gate G3c — `REFab` vs `REFpb` A/B Comparison",
        "",
        "- **Config:** `p4_c4` (`POOL_LINES=4, CQ_DEPTH=4`), `FR-FCFS`, `hit_cap=4`, `ROBACO`, `T=64`, `hi_wm=2, lo_wm=0, idle_drain=1`, `tRFCab=192`, `tRFCpb=96`, seed `202603`.",
        "- **Clean isolation:** Both `REFab` and `REFpb` execute on the **same `G3c` RTL (`IP_VERSION = 0x0002_0003`)**, toggling **ONLY `CSR_REF_CFG_1[0]`** with identical traces and all other CSRs held constant.",
        "- **Measurement notes:** `Avg`/`Max Req Lat` measured from `t0` before `send_aw`/`send_ar` to `B`/`RLAST` handshake (cycles). `Overlap Ops` counts non-refresh `ACT`/`PRE`/`RD`/`WR` commands to other banks strictly inside an active `tRFCpb` window. `refresh_and_stall_stress` runs with `stall_mode=True` (`BREADY`/`RREADY` backpressure).",
        "",
        "| Workload | `tREFI` | Mode | Reqs | Total Cyc | Avg Lat (CK) | Max Lat (CK) | `REFab` | `REFpb` | Overlap Ops (`tRFCpb`) | Hit/Miss/Empty |",
        "| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
    ]
    for r in rows:
        lines.append(
            f"| `{r['wl']}` | {r['trefi']} | `{r['cfg']}` | {r['n_req']} | {r['cyc']} | "
            f"{r['avg_lat']:.1f} | {r['max_lat']} | {r['refab']} | {r['refpb']} | "
            f"{r['overlap']} | {r['hit']}/{r['miss']}/{r['empty']} |"
        )
    lines.append("")
    out_path.write_text("\n".join(lines), encoding="utf-8")
    dut._log.info(f"Wrote {out_path}")
