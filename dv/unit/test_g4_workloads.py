"""Gate G4 — Integrated v2.0 Public Workloads & Phase 0 vs v1.0 vs v2.0 Comparison."""
from collections import deque
from pathlib import Path
import re

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

from public_workloads import G3D_WORKLOAD_REGISTRY, WORKLOAD_REGISTRY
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
CSR_PERF_WR_DRAIN_CNT = 0x064
CSR_PERF_REFPB_CNT = 0x068
CSR_PERF_W2R_FWD_CNT = 0x06C

G4_WORKLOADS = [
    "streaming",
    "stride_l2_conflict",
    "ai_burst",
    "cpu_mix",
    "random_mix",
    "refresh_and_stall_stress",
    "raw_producer_consumer",
]


async def run_one_workload(
    tb: TB,
    wl_name: str,
    sched_frfcfs: int,
    v2_enable: bool,
) -> dict:
    gen_fn = WORKLOAD_REGISTRY.get(wl_name) or G3D_WORKLOAD_REGISTRY[wl_name]
    reqs = gen_fn()
    is_ref_stress = wl_name == "refresh_and_stall_stress"
    wl_timing = dict(DEF_TIMING)
    if is_ref_stress:
        wl_timing["tREFI"] = 1440 if v2_enable else 180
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

    if v2_enable:
        await tb.apb_write(CSR_POLICY_CFG_0, 64)  # Idle-row precharge timeout T=64
        # hi=3, lo=1, idle_drain=1, w2r_fwd=1, drain_cap=3, starve_cap=8
        await tb.apb_write(CSR_POLICY_CFG_1, (8 << 16) | (3 << 12) | (1 << 9) | (1 << 8) | (1 << 4) | 3)
        # Enable REFpb only on refresh_and_stall_stress (tRFCpb=12 with tREFI=1440 -> tREFIpb=180)
        refpb_en = 1 if is_ref_stress else 0
        await tb.apb_write(CSR_REF_CFG_1, (12 << 16) | refpb_en)
        row_policy = 1  # TIMEOUT
    else:
        await tb.apb_write(CSR_POLICY_CFG_0, 0)
        await tb.apb_write(CSR_POLICY_CFG_1, 0)
        await tb.apb_write(CSR_REF_CFG_1, (12 << 16) | 0)
        row_policy = 0  # OPEN

    ctrl = (row_policy << 8) | (4 << 4) | ((sched_frfcfs & 1) << 1) | 1
    await tb.apb_write(CSR_CTRL, ctrl)
    assert (await tb.apb_read(CSR_CTRL)) & 1 == 1, "CTRL.lock failed!"
    assert (await tb.apb_read(CSR_ERR_STATUS)) == 0, "ERR_STATUS nonzero after lock!"

    await tb.apb_write(CSR_PERF_CTRL, 0x2)
    tb.mon.refab_cycles.clear()
    tb.mon.ref_stall_cyc = 0
    if is_ref_stress and not v2_enable:
        tb.mon.ref_wd.arm(wl_timing["tREFI"], tb.mon.cycle)

    b_rx_q: deque[tuple[int, int, int]] = deque()
    r_rx_q: deque[tuple[int, int, list[int], bytes]] = deque()
    stop_col = False

    async def b_collector() -> None:
        while not stop_col:
            await RisingEdge(tb.dut.clk)
            if is_ref_stress:
                tb.dut.s_axi_bready.value = 0 if (tb.mon.cycle % 17 in (0, 1, 2)) else 1
            if int(tb.dut.s_axi_bvalid.value) and int(tb.dut.s_axi_bready.value):
                b_rx_q.append((tb.mon.cycle, int(tb.dut.s_axi_bid.value), int(tb.dut.s_axi_bresp.value)))

    async def r_collector() -> None:
        rbeats = bytearray()
        resps: list[int] = []
        while not stop_col:
            await RisingEdge(tb.dut.clk)
            if is_ref_stress:
                tb.dut.s_axi_rready.value = 0 if (tb.mon.cycle % 13 in (0, 1, 2)) else 1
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
                assert bresp == 0, f"{wl_name}: BID={bid} bresp={bresp}"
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
                assert all(r == 0 for r in resps), f"{wl_name}: RID={rid} resps={resps}"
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
    if is_ref_stress and not v2_enable:
        assert not tb.mon.ref_wd.errors, f"{wl_name}: watchdog failed {tb.mon.ref_wd.errors[:3]}"
        tb.mon.ref_wd.disarm()

    await tb.apb_write(CSR_PERF_CTRL, 0x1)
    cyc = await tb.apb_read(CSR_PERF_CYCLES)
    rd_c = await tb.apb_read(CSR_PERF_RD_CNT)
    wr_c = await tb.apb_read(CSR_PERF_WR_CNT)
    hit_c = await tb.apb_read(CSR_PERF_ROW_HIT)
    mis_c = await tb.apb_read(CSR_PERF_ROW_MISS)
    emp_c = await tb.apb_read(CSR_PERF_ROW_EMPTY)
    refab_c = await tb.apb_read(CSR_PERF_REFAB_CNT)
    st_c = await tb.apb_read(CSR_PERF_AXI_STALL)
    idle_pre_c = await tb.apb_read(CSR_PERF_IDLE_PRE_CNT)
    wr_drain_c = await tb.apb_read(CSR_PERF_WR_DRAIN_CNT)
    refpb_c = await tb.apb_read(CSR_PERF_REFPB_CNT)
    fwd_c = await tb.apb_read(CSR_PERF_W2R_FWD_CNT)
    tb.assert_clean_dfi()

    bw_gbs = ((rd_c + wr_c) * 64.0) / (max(1, cyc) * 10.0)
    lat_sorted = sorted(latencies)
    p95 = lat_sorted[int(0.95 * (len(lat_sorted) - 1))] if lat_sorted else 0
    worst = lat_sorted[-1] if lat_sorted else 0
    tb.dut._log.info(
        f"RAW_WL wl={wl_name} v2={int(v2_enable)} sched={sched_frfcfs} "
        f"cyc={cyc} rd={rd_c} wr={wr_c} hit={hit_c} mis={mis_c} emp={emp_c} "
        f"refab={refab_c} refpb={refpb_c} idle_pre={idle_pre_c} wr_drain={wr_drain_c} fwd={fwd_c} "
        f"axi_stall={st_c} bw_gbs={bw_gbs:.4f} p95={p95} worst={worst}"
    )
    return {
        "wl": wl_name,
        "cyc": cyc,
        "rd": rd_c,
        "wr": wr_c,
        "hit": hit_c,
        "miss": mis_c,
        "empty": emp_c,
        "refab": refab_c,
        "refpb": refpb_c,
        "idle_pre": idle_pre_c,
        "wr_drain": wr_drain_c,
        "fwd": fwd_c,
        "axi_stall": st_c,
        "bw_gbs": bw_gbs,
        "p95": p95,
        "worst": worst,
    }


def parse_g2a_workloads(path: Path) -> dict[tuple[str, str], dict]:
    out = {}
    txt = path.read_text(encoding="utf-8", errors="replace")
    pat = re.compile(
        r"^\|\s*`([^`]+)`\s*\|\s*`(FCFS|FR-FCFS)`\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|"
        r"\s*(\d+)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|"
        r"\s*([0-9.]+)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|",
        re.M,
    )
    for m in pat.finditer(txt):
        out[(m.group(1), m.group(2))] = {
            "cyc": int(m.group(3)),
            "bw_gbs": float(m.group(12)),
            "p95": int(m.group(13)),
            "worst": int(m.group(14)),
            "refab": int(m.group(9)),
        }
    return out


@cocotb.test()
async def test_g4_phase0_v1_v2_workloads(dut):
    """Run all 7 Gate G4 public workloads on v2.0 and generate Phase 0 vs v1.0 vs v2.0 table."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()

    repo_root = Path(__file__).resolve().parents[2]
    g2a_map = parse_g2a_workloads(repo_root / "reports" / "dv" / "g2a_v1_workloads.md")

    # Measure raw_producer_consumer baselines with v2.0 features OFF for exact apples-to-apples
    rpc_fcfs = await run_one_workload(tb, "raw_producer_consumer", sched_frfcfs=0, v2_enable=False)
    rpc_fr = await run_one_workload(tb, "raw_producer_consumer", sched_frfcfs=1, v2_enable=False)
    g2a_map[("raw_producer_consumer", "FCFS")] = rpc_fcfs
    g2a_map[("raw_producer_consumer", "FR-FCFS")] = rpc_fr

    v2_rows = []
    for wl in G4_WORKLOADS:
        res = await run_one_workload(tb, wl, sched_frfcfs=1, v2_enable=True)
        v2_rows.append(res)

    lines = [
        "# Gate G4 — `v1.0` (`FCFS` vs `FR-FCFS`) vs `v2.0` (`T=64 + WD + REFpb + W2R_FWD`) Public Workloads",
        "",
        "Synthetic clock reference: `100 MHz` (`10 ns`/cycle, ideal peak `0.8 GB/s`); scales linearly to physical Sky130A `20.0 MHz` (`50 ns`/cycle, `v1.0 GDS` sign-off). Driver backlog: `outstanding <= 3`.",
        "- **Baselines:** First 6 workloads' `v1.0 FCFS` and `v1.0 FR-FCFS` come from `reports/dv/g2a_v1_workloads.md` (`v1.0` archived); `raw_producer_consumer` baselines are `v2-off` (`0x0002_0004` with `v2.0` features disabled). Note: Phase 0 was external DRAMSim3/gem5 exploration (not RTL-equivalent) and is kept separate.",
        "- **Driver Limitation (`FWD=0` here):** For parity with `G2a`, this driver drains pending same-line `B` responses before issuing `AR`, so `W2R_FWD` is not triggered in this table (`fwd=0`). Overlapping `W2R_FWD` speedup (`-23.7%` cycles, `-27.3%` avg latency, `11` forwards on `raw_producer_consumer`) is measured in `reports/dv/g3d_ab_comparison.md`.",
        "- **Refresh Budget Note:** `refresh_and_stall_stress` runs `tREFI=180` (`REFab`) in `v1.0` vs `tREFI=1440` (`tREFIpb=180`, `tRFCpb=12`) in `v2.0` (`8x` lower per-bank refresh frequency); its delta is NOT an apples-to-apples per-bank refresh speedup.",
        "- **`v2.0` Config:** `FR-FCFS`, `T=64`, `WD (hi=3, lo=1, idle=1, cap=3, starve=8)`, `W2R_FWD=1`, and `REFpb` enabled on `refresh_and_stall_stress`.",
        "",
        "| Workload | `v1.0 FCFS` / `v2-off` Cyc (BW `GB/s`) | `v1.0 FR-FCFS` / `v2-off` Cyc (BW `GB/s`) | `v2.0` Cyc (BW `GB/s`) | `v2.0` vs `v1.0 FR` | `v2.0` p95 / Worst Lat | `v2.0` Events (`REFab/REFpb/IdlePre/WD/FWD`) |",
        "| :--- | :---: | :---: | :---: | :---: | :---: | :---: |",
    ]
    for r in v2_rows:
        wl = r["wl"]
        fc = g2a_map[(wl, "FCFS")]
        fr = g2a_map[(wl, "FR-FCFS")]
        delta_cyc = ((r["cyc"] - fr["cyc"]) / fr["cyc"]) * 100.0
        lines.append(
            f"| `{wl}` | {fc['cyc']} ({fc['bw_gbs']:.4f}) | {fr['cyc']} ({fr['bw_gbs']:.4f}) | "
            f"**{r['cyc']} ({r['bw_gbs']:.4f})** | {delta_cyc:+.1f}% | "
            f"{r['p95']} / {r['worst']} | "
            f"{r['refab']}/{r['refpb']}/{r['idle_pre']}/{r['wr_drain']}/{r['fwd']} |"
        )

    out_md = repo_root / "reports" / "dv" / "g4_phase0_v1_v2_comparison.md"
    out_md.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
    tb.mon.stop()
    tb.dut._log.info(f"PASS test_g4_phase0_v1_v2_workloads ({len(v2_rows)} workloads -> {out_md})")
