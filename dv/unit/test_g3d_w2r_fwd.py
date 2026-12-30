"""Gate G3d — Byte-Accurate W2R Forwarding Verification & A/B Suite (+ Mutation #5).

Covers all Codex G3d gate criteria:
  1. test_g3d_disabled_parity                   : w2r_fwd_en=0 produces perf_w2r_fwd=0 & clean parity
  2. test_g3d_newest_older_write_overlapping_masks: >=2 overlapping masks, 3-way overlap, mask==0;
                                                  raises OVERLAP_BYTE_MISMATCH for Mutation #5
  3. test_g3d_partial_union_safe_fallback       : Union missing >=1 byte falls back safely to DRAM
  4. test_g3d_war_and_incomplete_w2_protection  : W1->R1->W2->R2 WAR + W1(full)->W2(no W)->R block
  5. test_g3d_slot_reuse_same_id_and_refpb_stress: Slot reuse across ages, same-ID R under B/R stall, REFpb
  6. test_g3d_csr_lock_warm_reset_snapshot      : IP_VERSION=0x00020004, lock/ERR[0]/warm-reset/snap/POR
  7. test_g3d_ab_w2r_fwd_off_vs_on              : Identical timing/trace/seed toggling ONLY POLICY_CFG_1[9]
"""
from __future__ import annotations

from pathlib import Path
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

from public_workloads import (
    WORKLOAD_REGISTRY,
    G3D_WORKLOAD_REGISTRY,
    MemReq,
)
from test_g2a_v1 import (
    TB,
    DEF_TIMING,
    DFI_RD,
    DFI_WR,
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
    pack_policy_cfg_1,
)
from test_g3c_refpb import (
    CSR_REF_CFG_1,
    CSR_PERF_REFPB_CNT,
    pack_ref_cfg_1,
)

CSR_PERF_W2R_FWD_CNT = 0x06C
FULL_MASK = (1 << 64) - 1


def pack_policy_cfg_1_g3d(
    hi_wm: int = 0,
    lo_wm: int = 0,
    idle_drain_en: int = 0,
    w2r_fwd_en: int = 0,
    drain_cap: int = 4,
    starve_cap: int = 16,
) -> int:
    return pack_policy_cfg_1(hi_wm, lo_wm, idle_drain_en, drain_cap, starve_cap) | ((w2r_fwd_en & 0x1) << 9)


def make_fill(val: int) -> bytes:
    return bytes([(val + i) & 0xFF for i in range(64)])


def mask_range(lo: int, hi_excl: int) -> int:
    m = 0
    for b in range(lo, hi_excl):
        m |= 1 << b
    return m


def merge_bytes(base: bytes, data: bytes, wstrb: int) -> bytes:
    out = bytearray(base)
    for b in range(64):
        if (wstrb >> b) & 1:
            out[b] = data[b]
    return bytes(out)


async def configure_g3d(
    tb: TB,
    w2r_fwd_en: int = 0,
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
    timing: dict | None = None,
) -> None:
    t = dict(DEF_TIMING)
    if timing:
        t.update(timing)
    tb.mon.set_cfg(t)
    await tb.apb_write(CSR_ADDR_MAP_CFG, 0)
    await tb.apb_write(CSR_TIMING_CFG_0, pack_u32((0, t["tRP"]), (8, t["tRCD"]), (16, t["tRAS"]), (24, t["tRC"])))
    await tb.apb_write(CSR_TIMING_CFG_1, pack_u32((0, t["RL"]), (8, t["WL"]), (16, t["tWR"]), (24, t["tRTP"])))
    await tb.apb_write(CSR_TIMING_CFG_2, pack_u32((0, t["R2W"]), (8, t["W2R"]), (16, t["tRRD"]), (24, t["tFAW"])))
    await tb.apb_write(CSR_TIMING_CFG_3, t["tCCD"])
    await tb.apb_write(CSR_POLICY_CFG_0, idle_timeout & 0xFFF)
    await tb.apb_write(
        CSR_POLICY_CFG_1,
        pack_policy_cfg_1_g3d(hi_wm, lo_wm, idle_drain_en, w2r_fwd_en, drain_cap, starve_cap),
    )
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
        "w2r_fwd":  await tb.apb_read(CSR_PERF_W2R_FWD_CNT),
    }
    await tb.apb_write(CSR_PERF_CTRL, 0x0)
    return out


async def recv_b_n(tb: TB, exp_n: int, timeout_cyc: int = 2000) -> list[int]:
    bids = []
    waited = 0
    while len(bids) < exp_n:
        await RisingEdge(tb.dut.clk)
        waited += 1
        if waited > timeout_cyc:
            raise AssertionError(f"TIMEOUT recv_b_n: got {len(bids)}/{exp_n} bids={bids}")
        if int(tb.dut.s_axi_bvalid.value) and int(tb.dut.s_axi_bready.value):
            assert int(tb.dut.s_axi_bresp.value) == 0
            bids.append(int(tb.dut.s_axi_bid.value))
    return bids


async def recv_r_n(tb: TB, exp_n: int, timeout_cyc: int = 2000) -> list[tuple[int, bytes]]:
    out = []
    active: dict[int, bytearray] = {}
    waited = 0
    while len(out) < exp_n:
        await RisingEdge(tb.dut.clk)
        waited += 1
        if waited > timeout_cyc:
            raise AssertionError(f"TIMEOUT recv_r_n: got {len(out)}/{exp_n} rids={[r for r,_ in out]}")
        if int(tb.dut.s_axi_rvalid.value) and int(tb.dut.s_axi_rready.value):
            rid = int(tb.dut.s_axi_rid.value)
            assert int(tb.dut.s_axi_rresp.value) == 0
            active.setdefault(rid, bytearray()).extend(int(tb.dut.s_axi_rdata.value).to_bytes(8, "little"))
            if int(tb.dut.s_axi_rlast.value):
                out.append((rid, bytes(active.pop(rid))))
    return out


async def collect_br(tb: TB, exp_b: int, exp_r: int, timeout_cyc: int = 2000) -> tuple[list[int], list[tuple[int, bytes]]]:
    """Start B and R collectors concurrently with finite watchdogs."""
    bt = cocotb.start_soon(recv_b_n(tb, exp_b, timeout_cyc))
    rt = cocotb.start_soon(recv_r_n(tb, exp_r, timeout_cyc))
    rs = await rt
    bs = await bt
    return bs, rs


def assert_bytes_equal(label: str, got: bytes, exp: bytes, overlap_lo: int = -1, overlap_hi: int = -1) -> None:
    if got != exp:
        diffs = [i for i in range(64) if got[i] != exp[i]]
        if overlap_lo >= 0 and any(overlap_lo <= i < overlap_hi for i in diffs):
            ov_diffs = [i for i in diffs if overlap_lo <= i < overlap_hi]
            raise AssertionError(
                f"OVERLAP_BYTE_MISMATCH ({label}): bytes={ov_diffs[:8]} "
                f"got={got[ov_diffs[0]]:02x} exp={exp[ov_diffs[0]]:02x}"
            )
        raise AssertionError(f"BYTE_MISMATCH ({label}): bytes={diffs[:8]} got={got.hex()[:32]} exp={exp.hex()[:32]}")


async def run_req_trace_g3d(
    tb: TB,
    reqs: list[MemReq],
    stall_mode: bool = False,
    w_delay_max: int = 0,
    seed: int = 202603,
) -> tuple[dict[str, int], int, float, int]:
    """Run deterministic AXI trace returning (perf, total_cyc, avg_lat, dfi_rd_cmds)."""
    rng = random.Random(seed)
    await perf_clear(tb)
    start_cyc = tb.mon.cycle
    start_dfi_rd = tb.mon.cmd_counts.get(DFI_RD, 0)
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
                active.setdefault(rid, bytearray()).extend(rdata)
                if rlast:
                    idx = next((i for i, e in enumerate(r_q) if e[0] == rid), None)
                    if idx is None:
                        errors.append(f"Unexpected RLAST rid={rid}")
                    else:
                        _, addr, exp_data, t0 = r_q.pop(idx)
                        got_bytes = bytes(active.pop(rid))
                        if got_bytes != exp_data:
                            errors.append(f"RD mismatch addr=0x{addr:x} rid={rid}")
                        lat_sum += tb.mon.cycle - t0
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
    dfi_rd = tb.mon.cmd_counts.get(DFI_RD, 0) - start_dfi_rd
    perf = await perf_read(tb)
    tb.assert_clean_dfi()
    assert not errors, f"Trace errors: {errors[:5]}"
    assert done_cnt == len(reqs), f"done_cnt={done_cnt} != {len(reqs)}"
    assert perf["rd"] == n_rd, f"PERF_RD_CNT={perf['rd']} != {n_rd}"
    assert perf["wr"] == n_wr, f"PERF_WR_CNT={perf['wr']} != {n_wr}"
    assert dfi_rd + perf["w2r_fwd"] == n_rd, f"Accounting error: dfi_rd({dfi_rd}) + fwd({perf['w2r_fwd']}) != {n_rd}"
    return perf, total_cyc, lat_sum / max(1, done_cnt), dfi_rd


@cocotb.test()
async def test_g3d_disabled_parity(dut):
    """w2r_fwd_en=0 yields w2r_fwd=0 and exact dfi_rd == total_rd accounting."""
    wl = WORKLOAD_REGISTRY["cpu_mix"]()
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)
    await configure_g3d(tb, w2r_fwd_en=0, ref_mode_pb=1, row_policy=ROW_POLICY_TIMEOUT, idle_timeout=64, hi_wm=2, idle_drain_en=1)
    p, total_cyc, avg_lat, dfi_rd = await run_req_trace_g3d(tb, wl)
    assert p["w2r_fwd"] == 0
    dut._log.info(f"DISABLED_PARITY_OK: cyc={total_cyc} avg={avg_lat:.1f} dfi_rd={dfi_rd} fwd={p['w2r_fwd']}")


@cocotb.test()
async def test_g3d_newest_older_write_overlapping_masks(dut):
    """2-way & 3-way overlapping partial writes + mask==0; raises OVERLAP_BYTE_MISMATCH for Mutation #5."""
    # tRCD=72 holds writes inside pool long enough for overlapping WRs + R to coexist before CAS!
    t_load = dict(DEF_TIMING, tRCD=72, tREFI=61440)
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)
    await configure_g3d(tb, w2r_fwd_en=1, timing=t_load)
    tb.dut.s_axi_bready.value = 1
    tb.dut.s_axi_rready.value = 1

    # Subtest A: 2-way overlap W1[0..47] then W2[16..63] then R (overlap=[16..48])
    addr = 0x0000_0000
    w1_d, w1_m = make_fill(0x10), mask_range(0, 48)
    w2_d, w2_m = make_fill(0xA0), mask_range(16, 64)
    exp_a = merge_bytes(merge_bytes(bytes(64), w1_d, w1_m), w2_d, w2_m)

    await perf_clear(tb)
    rd0 = tb.mon.cmd_counts.get(DFI_RD, 0)
    tb.dut.s_axi_bready.value = 0
    await tb.send_aw(addr, awid=0)
    await tb.send_w_burst(w1_d, wstrb=w1_m)
    await tb.send_aw(addr, awid=1)
    await tb.send_w_burst(w2_d, wstrb=w2_m)
    await tb.send_ar(addr, arid=8)
    bt_a = cocotb.start_soon(recv_b_n(tb, 2))
    rt_a = cocotb.start_soon(recv_r_n(tb, 1))
    tb.dut.s_axi_bready.value = 1
    rs = await rt_a
    await bt_a
    p = await perf_read(tb)
    assert_bytes_equal("2way_overlap", rs[0][1], exp_a, overlap_lo=16, overlap_hi=48)
    assert p["w2r_fwd"] == 1 and (tb.mon.cmd_counts.get(DFI_RD, 0) - rd0) == 0, f"Expected fwd=1 dfi_rd=0, p={p}"
    dut._log.info("OVERLAP_2WAY_OK: newest-older-write bytes [16..47] matched, fwd=1 dfi_rd=0")

    # Subtest B: 3-way overlap W1[0..63], W2[8..39], W3[24..55] -> R (overlap=[24..40])
    # Hold BREADY=0 while loading W1..W3 so ALL 3 writes remain live in pool when R arrives!
    w3_d, w3_m = make_fill(0x50), mask_range(24, 56)
    exp_b = merge_bytes(merge_bytes(merge_bytes(bytes(64), w1_d, FULL_MASK), w2_d, mask_range(8, 40)), w3_d, w3_m)
    await perf_clear(tb)
    rd0 = tb.mon.cmd_counts.get(DFI_RD, 0)
    tb.dut.s_axi_bready.value = 0
    await tb.send_aw(addr, awid=2)
    await tb.send_w_burst(w1_d, wstrb=FULL_MASK)
    await tb.send_aw(addr, awid=3)
    await tb.send_w_burst(w2_d, wstrb=mask_range(8, 40))
    await tb.send_aw(addr, awid=4)
    await tb.send_w_burst(w3_d, wstrb=w3_m)
    await tb.send_ar(addr, arid=9)
    bt_b = cocotb.start_soon(recv_b_n(tb, 3))
    rt_b = cocotb.start_soon(recv_r_n(tb, 1))
    tb.dut.s_axi_bready.value = 1
    rs = await rt_b
    await bt_b
    p = await perf_read(tb)
    assert_bytes_equal("3way_overlap", rs[0][1], exp_b, overlap_lo=24, overlap_hi=40)
    assert p["w2r_fwd"] == 1 and (tb.mon.cmd_counts.get(DFI_RD, 0) - rd0) == 0
    dut._log.info("OVERLAP_3WAY_OK: newest-older-write across 3 slots matched, fwd=1 dfi_rd=0")

    # Subtest C1: mask==0 alone -> safe fallback to DRAM (must read exp_b)
    await perf_clear(tb)
    rd0 = tb.mon.cmd_counts.get(DFI_RD, 0)
    tb.dut.s_axi_bready.value = 0
    await tb.send_aw(addr, awid=5)
    await tb.send_w_burst(make_fill(0xEE), wstrb=0)
    await tb.send_ar(addr, arid=10)
    bt_c1 = cocotb.start_soon(recv_b_n(tb, 1))
    rt_c1 = cocotb.start_soon(recv_r_n(tb, 1))
    tb.dut.s_axi_bready.value = 1
    rs = await rt_c1
    await bt_c1
    p = await perf_read(tb)
    assert_bytes_equal("mask0_alone", rs[0][1], exp_b)
    assert p["w2r_fwd"] == 0 and (tb.mon.cmd_counts.get(DFI_RD, 0) - rd0) == 1

    # Subtest C2: W1(full) -> W2(mask==0) -> R -> MUST forward W1's exact bytes (never W2's!)
    w1_c2 = make_fill(0x33)
    await perf_clear(tb)
    rd0 = tb.mon.cmd_counts.get(DFI_RD, 0)
    tb.dut.s_axi_bready.value = 0
    await tb.send_aw(addr, awid=6)
    await tb.send_w_burst(w1_c2, wstrb=FULL_MASK)
    await tb.send_aw(addr, awid=7)
    await tb.send_w_burst(make_fill(0xFF), wstrb=0)
    await tb.send_ar(addr, arid=11)
    bt_c2 = cocotb.start_soon(recv_b_n(tb, 2))
    rt_c2 = cocotb.start_soon(recv_r_n(tb, 1))
    tb.dut.s_axi_bready.value = 1
    rs = await rt_c2
    await bt_c2
    p = await perf_read(tb)
    tb.assert_clean_dfi()
    assert_bytes_equal("full_then_mask0", rs[0][1], w1_c2)
    assert p["w2r_fwd"] == 1 and (tb.mon.cmd_counts.get(DFI_RD, 0) - rd0) == 0
    dut._log.info("MASK0_OK: mask0_alone fallback=1, full_then_mask0 fwd=1")


@cocotb.test()
async def test_g3d_partial_union_safe_fallback(dut):
    """Union missing >=1 byte (byte 32 absent) MUST fall back safely to DRAM read."""
    t_load = dict(DEF_TIMING, tRCD=72, tREFI=61440)
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)
    await configure_g3d(tb, w2r_fwd_en=1, timing=t_load)
    addr = 0x0000_0000
    seed = make_fill(0x77)
    await tb.do_write(addr, seed, awid=0)

    w1_d, w1_m = make_fill(0x11), mask_range(0, 32)
    w2_d, w2_m = make_fill(0x99), mask_range(33, 64)  # byte 32 missing!
    exp = merge_bytes(merge_bytes(seed, w1_d, w1_m), w2_d, w2_m)
    await perf_clear(tb)
    rd0 = tb.mon.cmd_counts.get(DFI_RD, 0)
    tb.dut.s_axi_bready.value = 0
    await tb.send_aw(addr, awid=1)
    await tb.send_w_burst(w1_d, wstrb=w1_m)
    await tb.send_aw(addr, awid=2)
    await tb.send_w_burst(w2_d, wstrb=w2_m)
    await tb.send_ar(addr, arid=8)
    bt_p = cocotb.start_soon(recv_b_n(tb, 2))
    rt_p = cocotb.start_soon(recv_r_n(tb, 1))
    tb.dut.s_axi_bready.value = 1
    rs = await rt_p
    await bt_p
    p = await perf_read(tb)
    tb.assert_clean_dfi()
    assert_bytes_equal("partial_missing_b32", rs[0][1], exp)
    assert rs[0][1][32] == seed[32]
    assert p["w2r_fwd"] == 0 and (tb.mon.cmd_counts.get(DFI_RD, 0) - rd0) == 1
    dut._log.info(f"PARTIAL_FALLBACK_OK: byte[32]=0x{rs[0][1][32]:02x}==seed, fwd=0 dfi_rd=1")


@cocotb.test()
async def test_g3d_war_and_incomplete_w2_protection(dut):
    """W1->R1->W2->R2 WAR safety (partial & full) + W1(full)->W2(incomplete W)->R block."""
    t_load = dict(DEF_TIMING, tRCD=72, tREFI=61440)
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)
    await configure_g3d(tb, w2r_fwd_en=1, timing=t_load)
    addr = 0x0000_0000
    seed = make_fill(0x20)
    await tb.do_write(addr, seed, awid=0)

    # 1) W1(full) -> R1 -> W2(full) -> R2 (both reads forward, strictly seeing their OWN older write!)
    # Start collectors BEFORE sending AW/AR so fast forwarded R1 is never missed!
    w1, w2 = make_fill(0x41), make_fill(0x82)
    await perf_clear(tb)
    tb.dut.s_axi_bready.value = 0
    tb.dut.s_axi_rready.value = 1
    bt_w1 = cocotb.start_soon(recv_b_n(tb, 2))
    rt_w1 = cocotb.start_soon(recv_r_n(tb, 2))
    await tb.send_aw(addr, awid=1)
    await tb.send_w_burst(w1, wstrb=FULL_MASK)
    await tb.send_ar(addr, arid=8)
    await tb.send_aw(addr, awid=2)
    await tb.send_w_burst(w2, wstrb=FULL_MASK)
    await tb.send_ar(addr, arid=9)
    tb.dut.s_axi_bready.value = 1
    rs = await rt_w1
    await bt_w1
    by_id = dict(rs)
    assert_bytes_equal("WAR_full_R1", by_id[8], w1)
    assert_bytes_equal("WAR_full_R2", by_id[9], w2)
    p = await perf_read(tb)
    assert p["w2r_fwd"] == 2
    tb._model_write(addr, w2, FULL_MASK)
    assert_bytes_equal("WAR_full_DRAM", await tb.do_read(addr, arid=10), w2)

    # 2) W1(partial) -> R1 -> W2(full) -> R2 (R1 must NOT see W2!)
    w1p_d, w1p_m = make_fill(0x55), mask_range(0, 32)
    w2f = make_fill(0xC6)
    await perf_clear(tb)
    tb.dut.s_axi_bready.value = 0
    tb.dut.s_axi_rready.value = 1
    bt_w2 = cocotb.start_soon(recv_b_n(tb, 2))
    rt_w2 = cocotb.start_soon(recv_r_n(tb, 2))
    await tb.send_aw(addr, awid=3)
    await tb.send_w_burst(w1p_d, wstrb=w1p_m)
    await tb.send_ar(addr, arid=11)
    await tb.send_aw(addr, awid=4)
    await tb.send_w_burst(w2f, wstrb=FULL_MASK)
    await tb.send_ar(addr, arid=12)
    tb.dut.s_axi_bready.value = 1
    rs = await rt_w2
    await bt_w2
    by_id = dict(rs)
    assert_bytes_equal("WAR_part_R1", by_id[11], merge_bytes(w2, w1p_d, w1p_m))
    assert_bytes_equal("WAR_part_R2", by_id[12], w2f)

    # 3) W1(full) -> W2(incomplete, WVALID=0 for 40 CK) -> R:
    #    R MUST NOT forward while W2 lacks WDATA even though W1 has FULL_MASK!
    w1_inc = make_fill(0x61)
    w2_inc_d, w2_inc_m = make_fill(0xD4), mask_range(0, 16)
    exp_inc = merge_bytes(w1_inc, w2_inc_d, w2_inc_m)
    await perf_clear(tb)
    tb.dut.s_axi_bready.value = 0
    tb.dut.s_axi_rready.value = 1
    await tb.send_aw(addr, awid=5)
    await tb.send_w_burst(w1_inc, wstrb=FULL_MASK)
    await tb.send_aw(addr, awid=6)  # Hold WVALID=0!
    await tb.send_ar(addr, arid=13)
    for _ in range(40):
        await RisingEdge(dut.clk)
        assert int(dut.s_axi_rvalid.value) == 0, "R bypassed incomplete older write W2!"
    p_mid = await perf_read(tb)
    assert p_mid["w2r_fwd"] == 0, f"Expected fwd=0 while W2 missing WDATA, got {p_mid['w2r_fwd']}"
    bt_w3 = cocotb.start_soon(recv_b_n(tb, 2))
    rt_w3 = cocotb.start_soon(recv_r_n(tb, 1))
    await tb.send_w_burst(w2_inc_d, wstrb=w2_inc_m)
    tb.dut.s_axi_bready.value = 1
    rs = await rt_w3
    await bt_w3
    p_end = await perf_read(tb)
    tb.assert_clean_dfi()
    assert_bytes_equal("incomplete_W2_merged", rs[0][1], exp_inc, overlap_lo=0, overlap_hi=16)
    assert p_end["w2r_fwd"] == 1
    dut._log.info("WAR_INCOMPLETE_OK: WAR full+partial safe, incomplete W2 strictly blocks fwd then merges")


@cocotb.test()
async def test_g3d_slot_reuse_same_id_and_refpb_stress(dut):
    """Slot reuse across ages, same-ID R order (older DRAM + younger fwd) under B/R stalls + REFpb."""
    t_cfg = dict(DEF_TIMING, tREFI=1440, tRFCpb=96)
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)
    await configure_g3d(
        tb, w2r_fwd_en=1, ref_mode_pb=1, row_policy=ROW_POLICY_TIMEOUT, idle_timeout=16,
        hi_wm=2, lo_wm=0, idle_drain_en=1, timing=t_cfg,
    )

    # Rotate slot allocation so newer writes land in lower slot indices, then run mixed same-ID + REFpb
    reqs = []
    rng = random.Random(202634)
    for b in range(4):
        reqs.append(MemReq(True, b << ROBACO_BANK_SHIFT, 1, make_fill(0x10 + b), FULL_MASK))
    for i in range(60):
        b = i % 4
        addr = (b << ROBACO_BANK_SHIFT)
        r = rng.random()
        if r < 0.35:
            reqs.append(MemReq(True, addr, i & 0x3, make_fill(0x20 + i), FULL_MASK))
        elif r < 0.55:
            m = mask_range(0, 40) if (i & 1) else mask_range(24, 64)
            reqs.append(MemReq(True, addr, i & 0x3, make_fill(0x80 + i), m))
        else:
            # Force heavy same-ID read reuse (ID=3) mixing DRAM reads and forwarded reads!
            reqs.append(MemReq(False, addr, 3 if (i % 3 != 0) else 5))

    p, total_cyc, avg_lat, dfi_rd = await run_req_trace_g3d(tb, reqs, stall_mode=True, w_delay_max=4, seed=202634)
    assert p["w2r_fwd"] >= 1, f"Expected >=1 W2R forward under stress, got {p['w2r_fwd']}"
    assert p["refpb"] >= 4, f"Expected >=4 REFpb under stress, got {p['refpb']}"
    assert (await tb.apb_read(CSR_ERR_STATUS) & 0x8) == 0
    dut._log.info(
        f"REUSE_SAMEID_REFPB_OK: cyc={total_cyc} avg={avg_lat:.1f} dfi_rd={dfi_rd} "
        f"fwd={p['w2r_fwd']} refpb={p['refpb']}"
    )


@cocotb.test()
async def test_g3d_csr_lock_warm_reset_snapshot(dut):
    """IP_VERSION=0x00020004, POLICY_CFG_1[9] lock/ERR[0]/warm-reset/POR, W2R_FWD_CNT snapshot."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)

    ver = await tb.apb_read(CSR_VERSION)
    assert ver == 0x0002_0004, f"Expected VERSION=0x00020004, got 0x{ver:08x}"

    cfg_val = pack_policy_cfg_1_g3d(hi_wm=2, lo_wm=0, idle_drain_en=1, w2r_fwd_en=1, drain_cap=4, starve_cap=16)
    await tb.apb_write(CSR_POLICY_CFG_1, cfg_val)
    assert await tb.apb_read(CSR_POLICY_CFG_1) == cfg_val
    await tb.apb_write(CSR_TIMING_CFG_0, pack_u32((0, 20), (8, 72), (16, 45), (24, 65)))
    await tb.apb_write(CSR_REF_CFG, (DEF_TIMING["tREFI"] & 0xFFFF) | (192 << 16))
    await tb.apb_write(CSR_CTRL, 0x3)

    # Locked write rejected & sets ERR_STATUS[0]
    await tb.apb_write(CSR_POLICY_CFG_1, 0)
    assert await tb.apb_read(CSR_POLICY_CFG_1) == cfg_val
    assert (await tb.apb_read(CSR_ERR_STATUS) & 0x1) == 1
    await tb.apb_write(CSR_ERR_STATUS, 0x1)

    # Warm reset preserves locked cfg_w2r_fwd_en=1
    await tb.reset(warm_only=True)
    assert await tb.apb_read(CSR_POLICY_CFG_1) == cfg_val

    # Snapshot freeze/clear/warm-reset on CSR_PERF_W2R_FWD_CNT
    await perf_clear(tb)
    tb.dut.s_axi_bready.value = 0
    await tb.send_aw(0, awid=0)
    await tb.send_w_burst(make_fill(0xAA), wstrb=FULL_MASK)
    await tb.send_ar(0, arid=8)
    bt_s1 = cocotb.start_soon(recv_b_n(tb, 1))
    rt_s1 = cocotb.start_soon(recv_r_n(tb, 1))
    tb.dut.s_axi_bready.value = 1
    await rt_s1
    await bt_s1
    await tb.apb_write(CSR_PERF_CTRL, 0x1)
    s1 = await tb.apb_read(CSR_PERF_W2R_FWD_CNT)
    assert s1 == 1, f"Expected w2r_fwd snap=1, got {s1}"
    tb.dut.s_axi_bready.value = 0
    await tb.send_aw(0, awid=1)
    await tb.send_w_burst(make_fill(0xBB), wstrb=FULL_MASK)
    await tb.send_ar(0, arid=9)
    bt_s2 = cocotb.start_soon(recv_b_n(tb, 1))
    rt_s2 = cocotb.start_soon(recv_r_n(tb, 1))
    tb.dut.s_axi_bready.value = 1
    await rt_s2
    await bt_s2
    assert await tb.apb_read(CSR_PERF_W2R_FWD_CNT) == s1, "Frozen w2r_fwd snapshot changed!"
    await tb.apb_write(CSR_PERF_CTRL, 0x0)
    assert await tb.apb_read(CSR_PERF_W2R_FWD_CNT) == 2
    await tb.reset(warm_only=True)
    assert await tb.apb_read(CSR_PERF_W2R_FWD_CNT) == 0

    await tb.reset(warm_only=False)
    assert await tb.apb_read(CSR_POLICY_CFG_1) == 0
    dut._log.info("CSR_W2R_OK: IP_VERSION=0x00020004, lock/ERR[0]/warm-reset/snap/POR PASS")


@cocotb.test()
async def test_g3d_ab_w2r_fwd_off_vs_on(dut):
    """A/B pair toggling ONLY CSR_POLICY_CFG_1[9] (identical timing, trace, T=64, WD, REFpb)."""
    workloads = [
        ("raw_producer_consumer", G3D_WORKLOAD_REGISTRY["raw_producer_consumer"]()),
        ("cpu_mix",               WORKLOAD_REGISTRY["cpu_mix"]()),
        ("random_mix",            WORKLOAD_REGISTRY["random_mix"]()),
        ("streaming",             WORKLOAD_REGISTRY["streaming"]()),
        ("ai_burst",              WORKLOAD_REGISTRY["ai_burst"]()),
    ]
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()

    rows = []
    for wl_name, reqs in workloads:
        for cfg_name, fwd_en in (("FWD_OFF", 0), ("FWD_ON", 1)):
            await tb.reset(warm_only=False)
            await configure_g3d(
                tb, w2r_fwd_en=fwd_en, ref_mode_pb=1,
                row_policy=ROW_POLICY_TIMEOUT, idle_timeout=64,
                hi_wm=2, lo_wm=0, idle_drain_en=1,
            )
            p, total_cyc, avg_lat, dfi_rd = await run_req_trace_g3d(tb, reqs)
            rows.append({
                "wl": wl_name, "cfg": cfg_name, "n_req": len(reqs),
                "cyc": total_cyc, "avg_lat": avg_lat, "dfi_rd": dfi_rd,
                "fwd": p["w2r_fwd"], "hit": p["hit"], "miss": p["miss"], "empty": p["empty"],
            })
            dut._log.info(
                f"AB {wl_name:22s} | {cfg_name:7s} | cyc={total_cyc:4d} avg={avg_lat:5.1f} "
                f"dfi_rd={dfi_rd:2d} fwd={p['w2r_fwd']:2d} H/M/E={p['hit']}/{p['miss']}/{p['empty']}"
            )

    repo_root = Path(__file__).resolve().parents[2]
    out_path = repo_root / "reports" / "dv" / "g3d_ab_comparison.md"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    lines = [
        "# Gate G3d — Byte-Accurate W2R Forwarding A/B Comparison",
        "",
        "- **Config:** `p4_c4` (`POOL_LINES=4, CQ_DEPTH=4`), `FR-FCFS`, `hit_cap=4`, `ROBACO`, `T=64`, `hi_wm=2, lo_wm=0, idle_drain=1`, `REFpb` (`tREFI=4164, tRFCpb=96`), seed `202603`.",
        "- **Clean isolation:** Both `FWD_OFF` and `FWD_ON` execute on the **same `G3d` RTL (`IP_VERSION = 0x0002_0004`)**, toggling **ONLY `CSR_POLICY_CFG_1[9]`** with identical timing, traces, and policies.",
        "- **Measurement notes:** `Avg Req Lat` measured from `t0` before `send_aw`/`send_ar` to `B`/`RLAST` handshake (cycles). `DFI RD + W2R Fwd == Total RD` holds identically across every row.",
        "",
        "| Workload | Mode | Reqs | Total Cyc | Avg Lat (CK) | DFI `RD` | `W2R Fwd` | Hit/Miss/Empty |",
        "| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
    ]
    for r in rows:
        lines.append(
            f"| `{r['wl']}` | `{r['cfg']}` | {r['n_req']} | {r['cyc']} | {r['avg_lat']:.1f} | "
            f"{r['dfi_rd']} | {r['fwd']} | {r['hit']}/{r['miss']}/{r['empty']} |"
        )
    lines.append("")
    out_path.write_text("\n".join(lines), encoding="utf-8")
    dut._log.info(f"Wrote {out_path}")
