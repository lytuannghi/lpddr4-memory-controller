"""Gate G12 — Controlled A/B Benchmarks on p4_c4 (same RTL, same trace/seed/backpressure).

1) Isolated Timeout A/B (OFF vs T=64) on ai_burst, cpu_mix, random_mix
2) Equal-Budget REFab vs REFpb A/B (tREFI_per_bank = 1440 for both: REFab tREFI=1440 vs REFpb tREFI=1440 -> tREFIpb=180)
"""
from collections import deque

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

from public_workloads import WORKLOAD_REGISTRY
from test_g2a_v1 import (
    CSR_ADDR_MAP_CFG,
    CSR_CTRL,
    CSR_ERR_STATUS,
    CSR_PERF_AXI_STALL,
    CSR_PERF_CTRL,
    CSR_PERF_CYCLES,
    CSR_PERF_RD_CNT,
    CSR_PERF_REFAB_CNT,
    CSR_PERF_ROW_EMPTY,
    CSR_PERF_ROW_HIT,
    CSR_PERF_ROW_MISS,
    CSR_PERF_WR_CNT,
    CSR_REF_CFG,
    CSR_TIMING_CFG_0,
    CSR_TIMING_CFG_1,
    CSR_TIMING_CFG_2,
    CSR_TIMING_CFG_3,
    CSR_VERSION,
    DEF_TIMING,
    TB,
)

CSR_POLICY_CFG_0 = 0x01C
CSR_POLICY_CFG_1 = 0x020
CSR_REF_CFG_1 = 0x024
CSR_PERF_IDLE_PRE_CNT = 0x060
CSR_PERF_REFPB_CNT = 0x068


async def run_ab_case(
    tb: TB,
    wl_name: str,
    timeout_t: int,
    refpb_en: int,
    trefi_cfg: int,
    stall_stress: bool = False,
) -> dict:
    reqs = WORKLOAD_REGISTRY[wl_name]()
    wl_timing = dict(DEF_TIMING)
    wl_timing["tREFI"] = trefi_cfg
    wl_timing["tRFCab"] = 24
    wl_timing["tRFCpb"] = 12
    tb.mon.set_cfg(wl_timing)

    await tb.reset(warm_only=False)
    ver = await tb.apb_read(CSR_VERSION)
    assert ver == 0x0002_0004, f"Expected IP_VERSION=0x00020004, got 0x{ver:08x}"

    await tb.apb_write(CSR_ADDR_MAP_CFG, 0)
    await tb.apb_write(
        CSR_TIMING_CFG_0,
        (wl_timing["tRC"] << 24) | (wl_timing["tRAS"] << 16) | (wl_timing["tRCD"] << 8) | wl_timing["tRP"],
    )
    await tb.apb_write(
        CSR_TIMING_CFG_1,
        (wl_timing["tRTP"] << 24) | (wl_timing["tWR"] << 16) | (wl_timing["WL"] << 8) | wl_timing["RL"],
    )
    await tb.apb_write(
        CSR_TIMING_CFG_2,
        (wl_timing["tFAW"] << 24) | (wl_timing["tRRD"] << 16) | (wl_timing["W2R"] << 8) | wl_timing["R2W"],
    )
    await tb.apb_write(CSR_TIMING_CFG_3, wl_timing["tCCD"])
    await tb.apb_write(CSR_REF_CFG, (wl_timing["tRFCab"] << 16) | wl_timing["tREFI"])
    await tb.apb_write(CSR_POLICY_CFG_0, timeout_t)
    await tb.apb_write(CSR_POLICY_CFG_1, 0)
    await tb.apb_write(CSR_REF_CFG_1, (12 << 16) | (refpb_en & 1))

    row_policy = 1 if timeout_t > 0 else 0
    ctrl = (row_policy << 8) | (4 << 4) | (1 << 1) | 1  # FR-FCFS, lock=1
    await tb.apb_write(CSR_CTRL, ctrl)
    assert (await tb.apb_read(CSR_CTRL)) & 1 == 1
    assert (await tb.apb_read(CSR_ERR_STATUS)) == 0
    await tb.apb_write(CSR_PERF_CTRL, 0x2)
    case_start = tb.mon.cycle

    b_rx_q: deque[tuple[int, int, int]] = deque()
    r_rx_q: deque[tuple[int, int, list[int], bytes]] = deque()
    stop_col = False

    async def b_collector() -> None:
        while not stop_col:
            await RisingEdge(tb.dut.clk)
            if stall_stress:
                tb.dut.s_axi_bready.value = 0 if ((tb.mon.cycle - case_start) % 17 in (0, 1, 2)) else 1
            if int(tb.dut.s_axi_bvalid.value) and int(tb.dut.s_axi_bready.value):
                b_rx_q.append((tb.mon.cycle, int(tb.dut.s_axi_bid.value), int(tb.dut.s_axi_bresp.value)))

    async def r_collector() -> None:
        rbeats = bytearray()
        resps: list[int] = []
        while not stop_col:
            await RisingEdge(tb.dut.clk)
            if stall_stress:
                tb.dut.s_axi_rready.value = 0 if ((tb.mon.cycle - case_start) % 13 in (0, 1, 2)) else 1
            if int(tb.dut.s_axi_rvalid.value) and int(tb.dut.s_axi_rready.value):
                rid = int(tb.dut.s_axi_rid.value)
                rbeats.extend(int(tb.dut.s_axi_rdata.value).to_bytes(8, "little"))
                resps.append(int(tb.dut.s_axi_rresp.value))
                if int(tb.dut.s_axi_rlast.value):
                    r_rx_q.append((tb.mon.cycle, rid, resps, bytes(rbeats)))
                    rbeats = bytearray()
                    resps = []

    bc_task = cocotb.start_soon(b_collector())
    rc_task = cocotb.start_soon(r_collector())

    pend_b: dict[int, deque[tuple[int, int, bytes, int]]] = {}
    pend_r: dict[int, deque[tuple[int, int, bytes]]] = {}
    latencies: list[int] = []
    outstanding = 0

    async def retire_one_b() -> None:
        nonlocal outstanding
        for _ in range(5000):
            if b_rx_q:
                cyc_b, bid, bresp = b_rx_q.popleft()
                assert bresp == 0
                t0, addr, data, wstrb = pend_b[bid].popleft()
                latencies.append(cyc_b - t0)
                tb._model_write(addr, data, wstrb)
                outstanding -= 1
                return
            await RisingEdge(tb.dut.clk)
        raise AssertionError(f"{wl_name}: B timeout")

    async def retire_one_r() -> None:
        nonlocal outstanding
        for _ in range(6000):
            if r_rx_q:
                cyc_r, rid, resps, data = r_rx_q.popleft()
                assert all(r == 0 for r in resps)
                t0, addr, exp = pend_r[rid].popleft()
                latencies.append(cyc_r - t0)
                assert data == exp, f"{wl_name}: RD mismatch addr=0x{addr:x}"
                outstanding -= 1
                return
            await RisingEdge(tb.dut.clk)
        raise AssertionError(f"{wl_name}: R timeout")

    for req in reqs:
        while b_rx_q:
            await retire_one_b()
        while r_rx_q:
            await retire_one_r()
        if req.is_write:
            while any(pend_r.get(k) for k in list(pend_r)):
                await retire_one_r()
            if outstanding >= 3:
                await retire_one_b()
            t0 = tb.mon.cycle
            await tb.send_aw(req.addr, awid=req.req_id)
            await tb.send_w_burst(req.wdata, wstrb=req.wstrb)
            pend_b.setdefault(req.req_id, deque()).append((t0, req.addr, req.wdata, req.wstrb))
            outstanding += 1
        else:
            while any(any(a == req.addr for _, a, _, _ in q) for q in pend_b.values()):
                await retire_one_b()
            if outstanding >= 3:
                if any(pend_b.values()):
                    await retire_one_b()
                else:
                    await retire_one_r()
            t0 = tb.mon.cycle
            exp = tb._model_read(req.addr)
            await tb.send_ar(req.addr, arid=req.req_id)
            pend_r.setdefault(req.req_id, deque()).append((t0, req.addr, exp))
            outstanding += 1

    while any(pend_b.values()):
        await retire_one_b()
    while any(pend_r.values()):
        await retire_one_r()

    stop_col = True
    bc_task.cancel()
    rc_task.cancel()
    tb.dut.s_axi_bready.value = 1
    tb.dut.s_axi_rready.value = 1

    await tb.apb_write(CSR_PERF_CTRL, 0x1)
    cyc = await tb.apb_read(CSR_PERF_CYCLES)
    rd_c = await tb.apb_read(CSR_PERF_RD_CNT)
    wr_c = await tb.apb_read(CSR_PERF_WR_CNT)
    hit_c = await tb.apb_read(CSR_PERF_ROW_HIT)
    mis_c = await tb.apb_read(CSR_PERF_ROW_MISS)
    emp_c = await tb.apb_read(CSR_PERF_ROW_EMPTY)
    refab_c = await tb.apb_read(CSR_PERF_REFAB_CNT)
    refpb_c = await tb.apb_read(CSR_PERF_REFPB_CNT)
    idle_pre_c = await tb.apb_read(CSR_PERF_IDLE_PRE_CNT)
    st_c = await tb.apb_read(CSR_PERF_AXI_STALL)
    assert (await tb.apb_read(CSR_ERR_STATUS)) == 0, f"{wl_name}: ERR_STATUS nonzero after run"
    tb.assert_clean_dfi()
    assert wr_c + rd_c == len(reqs) == len(latencies), (
        f"{wl_name}: count mismatch wr+rd={wr_c+rd_c} reqs={len(reqs)} lat={len(latencies)}"
    )

    lat_sorted = sorted(latencies)
    p95 = lat_sorted[int(0.95 * (len(lat_sorted) - 1))] if lat_sorted else 0
    worst = lat_sorted[-1] if lat_sorted else 0
    mean_lat = sum(latencies) / max(1, len(latencies))
    assert mean_lat > 0.0, f"{wl_name}: expected mean_lat > 0"
    res = {
        "wl": wl_name, "t": timeout_t, "refpb_en": refpb_en, "trefi": trefi_cfg,
        "cyc": cyc, "rd": rd_c, "wr": wr_c, "hit": hit_c, "miss": mis_c, "empty": emp_c,
        "refab": refab_c, "refpb": refpb_c, "idle_pre": idle_pre_c, "stall": st_c,
        "mean_lat": mean_lat, "p95": p95, "worst": worst,
    }
    tb.dut._log.info(
        f"[V21_AB] wl={wl_name} t={timeout_t} refpb_en={refpb_en} trefi={trefi_cfg} "
        f"cyc={cyc} hit={hit_c} miss={mis_c} empty={emp_c} refab={refab_c} refpb={refpb_c} "
        f"idle_pre={idle_pre_c} mean_lat={mean_lat:.1f} p95={p95} worst={worst}"
    )
    return res


@cocotb.test()
async def test_v21_ab_benchmarks(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()

    # 1) Isolated Timeout A/B (OFF vs T=64) on ai_burst, cpu_mix, random_mix
    for wl in ("ai_burst", "cpu_mix", "random_mix"):
        await run_ab_case(tb, wl, timeout_t=0, refpb_en=0, trefi_cfg=DEF_TIMING["tREFI"])
        await run_ab_case(tb, wl, timeout_t=64, refpb_en=0, trefi_cfg=DEF_TIMING["tREFI"])

    # 2) Equal-Budget REFab vs REFpb (tREFI_per_bank = 1440 for both)
    r_ab = await run_ab_case(tb, "refresh_and_stall_stress", timeout_t=0, refpb_en=0, trefi_cfg=1440, stall_stress=True)
    r_pb = await run_ab_case(tb, "refresh_and_stall_stress", timeout_t=0, refpb_en=1, trefi_cfg=1440, stall_stress=True)
    assert r_ab["refab"] >= 1, f"Expected refab >= 1, got {r_ab['refab']}"
    assert r_pb["refpb"] >= 8, f"Expected refpb >= 8, got {r_pb['refpb']}"
