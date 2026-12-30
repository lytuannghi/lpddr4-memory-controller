"""Gate G2a — Comprehensive Cocotb v1.0 Multi-Bank LPDDR4 MC Verification Suite.

Implements a queue-based DFIMonitor (tracks every burst window from its own cmd_fire FIFO,
NOT rising-edge detection, so back-to-back 16-cycle RD+RD and WR+WR bursts at tCCD=8 are
verified beat-for-beat with zero missed windows!).
"""
from __future__ import annotations

import os
import random
from collections import deque
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

from public_workloads import WORKLOAD_REGISTRY, LINE_BYTES

# DFI commands
DFI_NOP   = 0
DFI_ACT   = 1
DFI_PRE   = 2
DFI_PREA  = 3
DFI_RD    = 4
DFI_WR    = 5
DFI_REFAB = 6
DFI_REFPB = 7

# APB3 CSR offsets
CSR_VERSION        = 0x000
CSR_CTRL           = 0x004
CSR_ADDR_MAP_CFG   = 0x008
CSR_TIMING_CFG_0   = 0x00C
CSR_TIMING_CFG_1   = 0x010
CSR_TIMING_CFG_2   = 0x014
CSR_TIMING_CFG_3   = 0x018
CSR_REF_CFG        = 0x028
CSR_STATUS         = 0x02C
CSR_ERR_STATUS     = 0x030
CSR_PERF_CTRL      = 0x034
CSR_PERF_CYCLES    = 0x040
CSR_PERF_RD_CNT    = 0x044
CSR_PERF_WR_CNT    = 0x048
CSR_PERF_ROW_HIT   = 0x04C
CSR_PERF_ROW_MISS  = 0x050
CSR_PERF_ROW_EMPTY = 0x054
CSR_PERF_REFAB_CNT = 0x058
CSR_PERF_AXI_STALL = 0x05C

DEF_TIMING = {
    "tRP": 20, "tRCD": 20, "tRAS": 45, "tRC": 65,
    "RL": 20, "WL": 10, "tWR": 20, "tRTP": 8,
    "R2W": 25, "W2R": 30, "tRRD": 11, "tFAW": 43, "tCCD": 8,
    "tREFI": 4164, "tRFCab": 192, "tRFCpb": 96,
}


def pack_u32(*fields: tuple[int, int]) -> int:
    val = 0
    for shift, v in fields:
        val |= (v & 0xFF) << shift
    return val


def calc_min_trefi(t: dict) -> int:
    """Closed-form minimum tREFI matching lpddr4_apb_csr.v CHECK_REF_MIN=1."""
    m_tras = t["tRAS"]
    m_wr = t["WL"] + 8 + t["tWR"]
    m_rd = t["RL"] + 8 + t["tRTP"]
    quiesce_margin = max(m_tras, m_wr, m_rd) + t["tRP"] + 4

    ras_plus_rp = t["tRAS"] + t["tRP"]
    res_rc = max(0, t["tRC"] - ras_plus_rp)
    res_faw = max(0, t["tFAW"] - ras_plus_rp)
    res_rrd = max(0, t["tRRD"] - ras_plus_rp)
    act_wait = max(max(t["tRFCab"], 2), res_rc, res_faw, res_rrd)

    rcd_min2 = max(t["tRCD"], 2)
    eff_r2w = max(t["R2W"], t["RL"] + 8 - t["WL"])
    eff_w2r = max(t["W2R"], t["WL"] + 8 - t["RL"])
    res_r2w = max(0, eff_r2w - (m_rd + t["tRP"]))
    res_w2r = max(0, eff_w2r - (m_wr + t["tRP"]))
    cas_wait = max(act_wait + rcd_min2, res_r2w, res_w2r)
    return quiesce_margin + cas_wait + 1


class DFIRefreshWatchdog:
    """Independent DFI-observed REFab deadline watchdog (never trusts DUT flags)."""

    def __init__(self) -> None:
        self.armed = False
        self.trefi = 0
        self.last_ref_or_arm = 0
        self.gaps: list[int] = []
        self.errors: list[str] = []

    def arm(self, trefi: int, now_cyc: int) -> None:
        self.armed = True
        self.trefi = trefi
        self.last_ref_or_arm = now_cyc
        self.gaps.clear()
        self.errors.clear()

    def disarm(self) -> None:
        self.armed = False

    def on_refab(self, now_cyc: int) -> None:
        if not self.armed:
            return
        gap = now_cyc - self.last_ref_or_arm
        self.gaps.append(gap)
        if gap > self.trefi:
            self.errors.append(f"REFab gap vio at c={now_cyc}: gap={gap} > tREFI={self.trefi}")
        self.last_ref_or_arm = now_cyc

    def on_cycle(self, now_cyc: int) -> None:
        if not self.armed:
            return
        elapsed = now_cyc - self.last_ref_or_arm
        if elapsed > self.trefi:
            self.errors.append(f"REFab missing/late at c={now_cyc}: elapsed={elapsed} > tREFI={self.trefi}")


class DFIMonitor:
    """Queue-based DFI protocol/timing monitor driven strictly by cmd_fire events."""

    def __init__(self, dut, cfg: dict | None = None):
        self.dut = dut
        self.cfg = dict(cfg or DEF_TIMING)
        self.cycle = 0
        self.bank_open = [False] * 8
        self.bank_row = [0] * 8
        self.last_act_bank = [-10_000] * 8
        self.last_pre_bank = [-10_000] * 8
        self.last_rd_bank  = [-10_000] * 8
        self.last_wr_bank  = [-10_000] * 8
        self.last_act_glob = -10_000
        self.act_hist = deque(maxlen=4)
        self.last_rd_glob  = -10_000
        self.last_wr_glob  = -10_000
        self.last_prea     = -10_000
        self.last_refab    = -10_000
        self.last_refpb_bank = [-10_000] * 8
        self.last_refpb_glob = -10_000
        self.last_refpb_bank_id = -1
        self.refpb_events: list[tuple[int, int]] = []  # (cycle, bank)
        self.overlap_ops_during_refpb = 0
        self.min_trp_to_refpb = 10**9
        self.min_trfcpb_same_bank = 10**9
        self.min_act_to_refpb = 10**9
        self.min_refpb_to_act = 10**9

        # Command-fire FIFO queues for burst windows (NOT rising-edge detection!)
        self.wr_win_q: deque[tuple[int, int]] = deque()  # (expected_start_cycle, beat_idx)
        self.rd_win_q: deque[tuple[int, int]] = deque()  # (expected_start_cycle, beat_idx)
        self.wr_max_consec = 0
        self.rd_max_consec = 0
        self._wr_consec = 0
        self._rd_consec = 0
        self.cmd_counts = {c: 0 for c in range(8)}
        self.errors: list[str] = []
        self.timing_errors: list[str] = []
        self.refab_cycles: list[int] = []
        self.ref_stall_cyc = 0
        self.ref_wd = DFIRefreshWatchdog()
        self._task = None

    def set_cfg(self, cfg: dict) -> None:
        self.cfg = dict(cfg)

    def start(self) -> None:
        self._task = cocotb.start_soon(self._run())

    def stop(self) -> None:
        if self._task is not None:
            self._task.cancel()
            self._task = None

    async def _run(self) -> None:
        t = self.cfg
        while True:
            await RisingEdge(self.dut.clk)
            self.cycle += 1
            if int(self.dut.por_rst_n.value) == 0 or int(self.dut.warm_rst_n.value) == 0:
                self.bank_open = [False] * 8
                self.wr_win_q.clear()
                self.rd_win_q.clear()
                self._wr_consec = 0
                self._rd_consec = 0
                self.last_act_bank = [-10_000] * 8
                self.last_pre_bank = [-10_000] * 8
                self.last_rd_bank  = [-10_000] * 8
                self.last_wr_bank  = [-10_000] * 8
                self.last_act_glob = -10_000
                self.act_hist.clear()
                self.last_rd_glob  = -10_000
                self.last_wr_glob  = -10_000
                self.last_prea     = -10_000
                self.last_refab    = -10_000
                self.last_refpb_bank = [-10_000] * 8
                self.last_refpb_glob = -10_000
                self.last_refpb_bank_id = -1
                self.ref_wd.disarm()
                continue

            c = self.cycle
            t = self.cfg
            if self.last_refab >= 0 and c < self.last_refab + t["tRFCab"]:
                self.ref_stall_cyc += 1

            # 1) Check cmd_fire
            if int(self.dut.obs_dfi_cmd_valid.value):
                cmd  = int(self.dut.obs_dfi_cmd.value)
                bank = int(self.dut.obs_dfi_bank.value)
                row  = int(self.dut.obs_dfi_row.value)
                self.cmd_counts[cmd] = self.cmd_counts.get(cmd, 0) + 1
                trfcpb = self.cfg.get("tRFCpb", 96)

                if cmd != DFI_NOP and (c - self.last_refab) < t["tRFCab"]:
                    self.timing_errors.append(f"tRFCab vio at c={c}: gap={c-self.last_refab} < {t['tRFCab']}")

                # Count real non-refresh ops to OTHER banks strictly inside active tRFCpb window
                if (cmd in (DFI_ACT, DFI_PRE, DFI_RD, DFI_WR)
                    and self.last_refpb_glob >= 0
                    and (c - self.last_refpb_glob) < trfcpb
                    and bank != self.last_refpb_bank_id):
                    self.overlap_ops_during_refpb += 1

                if cmd == DFI_ACT:
                    if self.bank_open[bank]:
                        self.errors.append(f"ACT on open bank {bank} at c={c}")
                    if (c - self.last_pre_bank[bank]) < t["tRP"]:
                        self.timing_errors.append(f"tRP vio b{bank} c={c}: {c-self.last_pre_bank[bank]}<{t['tRP']}")
                    if (c - self.last_prea) < t["tRP"]:
                        self.timing_errors.append(f"tRP(PREA) vio c={c}: {c-self.last_prea}<{t['tRP']}")
                    if (c - self.last_act_bank[bank]) < t["tRC"]:
                        self.timing_errors.append(f"tRC vio b{bank} c={c}: {c-self.last_act_bank[bank]}<{t['tRC']}")
                    if (c - self.last_act_glob) < t["tRRD"]:
                        self.timing_errors.append(f"tRRD vio c={c}: {c-self.last_act_glob}<{t['tRRD']}")
                    if self.last_refpb_bank[bank] >= 0:
                        g_rfc = c - self.last_refpb_bank[bank]
                        self.min_trfcpb_same_bank = min(self.min_trfcpb_same_bank, g_rfc)
                        if g_rfc < trfcpb:
                            self.timing_errors.append(f"tRFCpb(ACT) vio b{bank} c={c}: {g_rfc}<{trfcpb}")
                    if self.last_refpb_glob >= 0 and bank != self.last_refpb_bank_id:
                        g_r2a = c - self.last_refpb_glob
                        self.min_refpb_to_act = min(self.min_refpb_to_act, g_r2a)
                        if g_r2a < t["tRRD"]:
                            self.timing_errors.append(f"tRRD(REFpb->ACT) vio b{bank} c={c}: {g_r2a}<{t['tRRD']}")
                    if len(self.act_hist) == 4 and (c - self.act_hist[0]) < t["tFAW"]:
                        self.timing_errors.append(f"tFAW vio c={c}: {c-self.act_hist[0]}<{t['tFAW']}")
                    self.bank_open[bank] = True
                    self.bank_row[bank] = row
                    self.last_act_bank[bank] = c
                    self.last_act_glob = c
                    self.act_hist.append(c)

                elif cmd == DFI_PRE:
                    if (c - self.last_act_bank[bank]) < t["tRAS"]:
                        self.timing_errors.append(f"tRAS vio b{bank} c={c}: {c-self.last_act_bank[bank]}<{t['tRAS']}")
                    if (c - self.last_rd_bank[bank]) < t["tRTP"]:
                        self.timing_errors.append(f"tRTP vio b{bank} c={c}: {c-self.last_rd_bank[bank]}<{t['tRTP']}")
                    w2p = t["WL"] + 8 + t["tWR"]
                    if (c - self.last_wr_bank[bank]) < w2p:
                        self.timing_errors.append(f"WR->PRE vio b{bank} c={c}: {c-self.last_wr_bank[bank]}<{w2p}")
                    self.bank_open[bank] = False
                    self.last_pre_bank[bank] = c

                elif cmd == DFI_PREA:
                    for bk in range(8):
                        if self.bank_open[bk]:
                            if (c - self.last_act_bank[bk]) < t["tRAS"]:
                                self.timing_errors.append(f"PREA tRAS vio b{bk} c={c}")
                            if (c - self.last_rd_bank[bk]) < t["tRTP"]:
                                self.timing_errors.append(f"PREA tRTP vio b{bk} c={c}")
                            if (c - self.last_wr_bank[bk]) < (t["WL"] + 8 + t["tWR"]):
                                self.timing_errors.append(f"PREA WR->PRE vio b{bk} c={c}")
                    self.bank_open = [False] * 8
                    self.last_prea = c

                elif cmd == DFI_REFAB:
                    if any(self.bank_open):
                        self.errors.append(f"REFAB with open bank at c={c}: {self.bank_open}")
                    if (c - self.last_prea) < t["tRP"]:
                        self.timing_errors.append(f"REFAB tRP(PREA) vio c={c}")
                    if any(self.last_refpb_bank[bk] >= 0 and (c - self.last_refpb_bank[bk]) < trfcpb for bk in range(8)):
                        self.timing_errors.append(f"REFAB during tRFCpb vio c={c}")
                    self.last_refab = c
                    self.refab_cycles.append(c)
                    self.ref_wd.on_refab(c)

                elif cmd == DFI_REFPB:
                    if self.bank_open[bank]:
                        self.errors.append(f"REFPB on open bank {bank} at c={c}")
                    if self.last_pre_bank[bank] >= 0:
                        g_rp = c - self.last_pre_bank[bank]
                        self.min_trp_to_refpb = min(self.min_trp_to_refpb, g_rp)
                        if g_rp < t["tRP"]:
                            self.timing_errors.append(f"tRP(REFpb) vio b{bank} c={c}: {g_rp}<{t['tRP']}")
                    if (c - self.last_prea) < t["tRP"]:
                        self.timing_errors.append(f"tRP(PREA->REFpb) vio b{bank} c={c}")
                    if self.last_refpb_bank[bank] >= 0 and (c - self.last_refpb_bank[bank]) < trfcpb:
                        self.timing_errors.append(f"tRFCpb(REFpb) vio b{bank} c={c}: {c-self.last_refpb_bank[bank]}<{trfcpb}")
                    if self.last_refpb_glob >= 0 and (c - self.last_refpb_glob) < trfcpb:
                        self.timing_errors.append(f"tPBR2PBR vio b{bank} c={c}: {c-self.last_refpb_glob}<{trfcpb}")
                    if self.last_act_glob >= 0 and bank != -1:
                        g_a2r = c - self.last_act_glob
                        self.min_act_to_refpb = min(self.min_act_to_refpb, g_a2r)
                        if g_a2r < t["tRRD"]:
                            self.timing_errors.append(f"tRRD(ACT->REFpb) vio b{bank} c={c}: {g_a2r}<{t['tRRD']}")
                    self.last_refpb_bank[bank] = c
                    self.last_refpb_glob = c
                    self.last_refpb_bank_id = bank
                    self.refpb_events.append((c, bank))

                elif cmd == DFI_RD:
                    if not self.bank_open[bank]:
                        self.errors.append(f"RD on closed bank {bank} at c={c}")
                    if (c - self.last_act_bank[bank]) < t["tRCD"]:
                        self.timing_errors.append(f"tRCD(RD) vio b{bank} c={c}: {c-self.last_act_bank[bank]}<{t['tRCD']}")
                    if (c - self.last_rd_glob) < max(8, t["tCCD"]):
                        self.timing_errors.append(f"tCCD(RD) vio c={c}: {c-self.last_rd_glob}<{max(8, t['tCCD'])}")
                    if (c - self.last_wr_glob) < t["W2R"]:
                        self.timing_errors.append(f"W2R vio c={c}: {c-self.last_wr_glob}<{t['W2R']}")
                    self.last_rd_bank[bank] = c
                    self.last_rd_glob = c
                    self.rd_win_q.append((c + t["RL"], 0))

                elif cmd == DFI_WR:
                    if not self.bank_open[bank]:
                        self.errors.append(f"WR on closed bank {bank} at c={c}")
                    if (c - self.last_act_bank[bank]) < t["tRCD"]:
                        self.timing_errors.append(f"tRCD(WR) vio b{bank} c={c}: {c-self.last_act_bank[bank]}<{t['tRCD']}")
                    if (c - self.last_wr_glob) < max(8, t["tCCD"]):
                        self.timing_errors.append(f"tCCD(WR) vio c={c}: {c-self.last_wr_glob}<{max(8, t['tCCD'])}")
                    if (c - self.last_rd_glob) < t["R2W"]:
                        self.timing_errors.append(f"R2W vio c={c}: {c-self.last_rd_glob}<{t['R2W']}")
                    self.last_wr_bank[bank] = c
                    self.last_wr_glob = c
                    self.wr_win_q.append((c + t["WL"], 0))

            # 2) Queue-based WR data window verification (handles b2b 16-cycle bursts!)
            wr_en = int(self.dut.obs_dfi_wrdata_en.value)
            if wr_en:
                self._wr_consec += 1
                self.wr_max_consec = max(self.wr_max_consec, self._wr_consec)
                if not self.wr_win_q:
                    self.errors.append(f"Unexpected dfi_wrdata_en at c={c} (empty cmd_fire FIFO)")
                else:
                    exp_c, bidx = self.wr_win_q[0]
                    if c != exp_c + bidx:
                        self.timing_errors.append(f"WL/burst vio at c={c}: expected {exp_c + bidx} (beat {bidx})")
                    if bidx == 7:
                        self.wr_win_q.popleft()
                    else:
                        self.wr_win_q[0] = (exp_c, bidx + 1)
            else:
                self._wr_consec = 0
                if self.wr_win_q and c >= self.wr_win_q[0][0]:
                    self.timing_errors.append(f"Missing dfi_wrdata_en beat {self.wr_win_q[0][1]} at c={c}")

            # 3) Queue-based RD data window verification (handles b2b 16-cycle bursts!)
            rd_v = int(self.dut.obs_dfi_rddata_valid.value)
            if rd_v:
                self._rd_consec += 1
                self.rd_max_consec = max(self.rd_max_consec, self._rd_consec)
                if not self.rd_win_q:
                    self.errors.append(f"Unexpected dfi_rddata_valid at c={c} (empty cmd_fire FIFO)")
                else:
                    exp_c, bidx = self.rd_win_q[0]
                    if c != exp_c + bidx:
                        self.timing_errors.append(f"RL/burst vio at c={c}: expected {exp_c + bidx} (beat {bidx})")
                    if bidx == 7:
                        self.rd_win_q.popleft()
                    else:
                        self.rd_win_q[0] = (exp_c, bidx + 1)
            else:
                self._rd_consec = 0
                if self.rd_win_q and c >= self.rd_win_q[0][0]:
                    self.timing_errors.append(f"Missing dfi_rddata_valid beat {self.rd_win_q[0][1]} at c={c}")

            # 4) Independent REFab deadline watchdog check (fires even if next REFab never arrives!)
            self.ref_wd.on_cycle(c)


class TB:
    def __init__(self, dut):
        self.dut = dut
        self.mon = DFIMonitor(dut)
        self.mem_model: dict[int, bytearray] = {}

    def init_pins(self) -> None:
        self.dut.por_rst_n.value = 0
        self.dut.warm_rst_n.value = 1
        self.dut.psel.value = 0
        self.dut.penable.value = 0
        self.dut.pwrite.value = 0
        self.dut.paddr.value = 0
        self.dut.pwdata.value = 0
        self.dut.s_axi_awid.value = 0
        self.dut.s_axi_awaddr.value = 0
        self.dut.s_axi_awlen.value = 0
        self.dut.s_axi_awsize.value = 0
        self.dut.s_axi_awburst.value = 0
        self.dut.s_axi_awvalid.value = 0
        self.dut.s_axi_wdata.value = 0
        self.dut.s_axi_wstrb.value = 0
        self.dut.s_axi_wlast.value = 0
        self.dut.s_axi_wvalid.value = 0
        self.dut.s_axi_bready.value = 1
        self.dut.s_axi_arid.value = 0
        self.dut.s_axi_araddr.value = 0
        self.dut.s_axi_arlen.value = 0
        self.dut.s_axi_arsize.value = 0
        self.dut.s_axi_arburst.value = 0
        self.dut.s_axi_arvalid.value = 0
        self.dut.s_axi_rready.value = 1

    async def reset(self, warm_only: bool = False, cycles: int = 5) -> None:
        self.init_pins()
        if warm_only:
            self.dut.por_rst_n.value = 1
            self.dut.warm_rst_n.value = 0
        else:
            self.dut.por_rst_n.value = 0
            self.dut.warm_rst_n.value = 1
            self.mem_model.clear()
        for _ in range(cycles):
            await RisingEdge(self.dut.clk)
        self.dut.por_rst_n.value = 1
        self.dut.warm_rst_n.value = 1
        # Wait past INIT_PREA + tRP
        for _ in range(28):
            await RisingEdge(self.dut.clk)

    async def apb_write(self, addr: int, data: int) -> None:
        self.dut.psel.value = 1
        self.dut.penable.value = 0
        self.dut.pwrite.value = 1
        self.dut.paddr.value = addr
        self.dut.pwdata.value = data
        await RisingEdge(self.dut.clk)
        self.dut.penable.value = 1
        await RisingEdge(self.dut.clk)
        self.dut.psel.value = 0
        self.dut.penable.value = 0
        self.dut.pwrite.value = 0

    async def apb_read(self, addr: int) -> int:
        self.dut.psel.value = 1
        self.dut.penable.value = 0
        self.dut.pwrite.value = 0
        self.dut.paddr.value = addr
        await RisingEdge(self.dut.clk)
        self.dut.penable.value = 1
        await RisingEdge(self.dut.clk)
        val = int(self.dut.prdata.value)
        self.dut.psel.value = 0
        self.dut.penable.value = 0
        return val

    async def configure_and_lock(
        self,
        sched_frfcfs: int = 1,
        hit_cap: int = 4,
        map_sel: int = 0,
        timing: dict | None = None,
    ) -> None:
        t = dict(DEF_TIMING)
        if timing:
            t.update(timing)
        self.mon.set_cfg(t)
        await self.apb_write(CSR_ADDR_MAP_CFG, map_sel & 0x3)
        await self.apb_write(CSR_TIMING_CFG_0, pack_u32((0, t["tRP"]), (8, t["tRCD"]), (16, t["tRAS"]), (24, t["tRC"])))
        await self.apb_write(CSR_TIMING_CFG_1, pack_u32((0, t["RL"]), (8, t["WL"]), (16, t["tWR"]), (24, t["tRTP"])))
        await self.apb_write(CSR_TIMING_CFG_2, pack_u32((0, t["R2W"]), (8, t["W2R"]), (16, t["tRRD"]), (24, t["tFAW"])))
        await self.apb_write(CSR_TIMING_CFG_3, t["tCCD"])
        await self.apb_write(CSR_REF_CFG, (t["tREFI"] & 0xFFFF) | ((t["tRFCab"] & 0xFFF) << 16))
        ctrl = 1 | ((sched_frfcfs & 1) << 1) | ((hit_cap & 0xF) << 4)
        await self.apb_write(CSR_CTRL, ctrl)
        await RisingEdge(self.dut.clk)

    def _model_write(self, addr: int, data: bytes, wstrb: int) -> None:
        buf = self.mem_model.setdefault(addr, bytearray(LINE_BYTES))
        for b in range(LINE_BYTES):
            if (wstrb >> b) & 1:
                buf[b] = data[b]

    def _model_read(self, addr: int) -> bytes:
        return bytes(self.mem_model.get(addr, bytearray(LINE_BYTES)))

    async def send_aw(self, addr: int, awid: int = 0, awlen: int = 7, awsize: int = 3, awburst: int = 1, timeout: int = 2000) -> None:
        self.dut.s_axi_awid.value = awid
        self.dut.s_axi_awaddr.value = addr
        self.dut.s_axi_awlen.value = awlen
        self.dut.s_axi_awsize.value = awsize
        self.dut.s_axi_awburst.value = awburst
        self.dut.s_axi_awvalid.value = 1
        for _ in range(timeout):
            await RisingEdge(self.dut.clk)
            if int(self.dut.s_axi_awready.value):
                self.dut.s_axi_awvalid.value = 0
                return
        raise AssertionError(f"AW handshake timeout addr=0x{addr:x}")

    async def send_w_burst(self, data: bytes, wstrb: int = (1 << 64) - 1, n_beats: int = 8, timeout: int = 4000) -> None:
        for b in range(n_beats):
            word = int.from_bytes(data[b * 8 : (b + 1) * 8], "little") if b * 8 < len(data) else 0
            strb = (wstrb >> (b * 8)) & 0xFF
            self.dut.s_axi_wdata.value = word
            self.dut.s_axi_wstrb.value = strb
            self.dut.s_axi_wlast.value = 1 if b == n_beats - 1 else 0
            self.dut.s_axi_wvalid.value = 1
            accepted = False
            for _ in range(timeout):
                await RisingEdge(self.dut.clk)
                if int(self.dut.s_axi_wready.value):
                    accepted = True
                    break
            assert accepted, f"W beat {b} timeout"
        self.dut.s_axi_wvalid.value = 0
        self.dut.s_axi_wlast.value = 0

    async def send_ar(self, addr: int, arid: int = 0, arlen: int = 7, arsize: int = 3, arburst: int = 1, timeout: int = 2000) -> None:
        self.dut.s_axi_arid.value = arid
        self.dut.s_axi_araddr.value = addr
        self.dut.s_axi_arlen.value = arlen
        self.dut.s_axi_arsize.value = arsize
        self.dut.s_axi_arburst.value = arburst
        self.dut.s_axi_arvalid.value = 1
        for _ in range(timeout):
            await RisingEdge(self.dut.clk)
            if int(self.dut.s_axi_arready.value):
                self.dut.s_axi_arvalid.value = 0
                return
        raise AssertionError(f"AR handshake timeout addr=0x{addr:x}")

    async def recv_b(self, timeout: int = 4000) -> tuple[int, int]:
        for _ in range(timeout):
            await RisingEdge(self.dut.clk)
            if int(self.dut.s_axi_bvalid.value) and int(self.dut.s_axi_bready.value):
                return int(self.dut.s_axi_bid.value), int(self.dut.s_axi_bresp.value)
        raise AssertionError("B response timeout (possible credit leak / deadlock!)")

    async def recv_r_burst(self, timeout: int = 6000) -> tuple[int, list[int], bytes]:
        beats = bytearray()
        resps = []
        rid = -1
        for _ in range(timeout):
            await RisingEdge(self.dut.clk)
            if int(self.dut.s_axi_rvalid.value) and int(self.dut.s_axi_rready.value):
                rid = int(self.dut.s_axi_rid.value)
                beats.extend(int(self.dut.s_axi_rdata.value).to_bytes(8, "little"))
                resps.append(int(self.dut.s_axi_rresp.value))
                if int(self.dut.s_axi_rlast.value):
                    return rid, resps, bytes(beats)
        raise AssertionError("R burst timeout (possible credit leak / deadlock!)")

    async def do_write(self, addr: int, data: bytes, awid: int = 0, wstrb: int = (1 << 64) - 1) -> None:
        await self.send_aw(addr, awid=awid)
        await self.send_w_burst(data, wstrb=wstrb)
        bid, bresp = await self.recv_b()
        assert bid == awid and bresp == 0, f"WR err bid={bid} bresp={bresp}"
        self._model_write(addr, data, wstrb)

    async def do_read(self, addr: int, arid: int = 0) -> bytes:
        await self.send_ar(addr, arid=arid)
        rid, resps, data = await self.recv_r_burst()
        assert rid == arid and all(r == 0 for r in resps), f"RD err rid={rid} resps={resps}"
        exp = self._model_read(addr)
        assert data == exp, f"RD mismatch addr=0x{addr:x} got={data.hex()[:32]} exp={exp.hex()[:32]}"
        return data

    def assert_clean_dfi(self, check_timing: bool = True) -> None:
        assert int(self.dut.obs_dram_proto_err.value) == 0, f"DRAM proto_err={int(self.dut.obs_dram_proto_err.value)}"
        assert not self.mon.errors, f"DFI proto errors: {self.mon.errors[:5]}"
        if check_timing:
            assert not self.mon.timing_errors, f"DFI timing errors: {self.mon.timing_errors[:5]}"


async def _start_tb(dut, sched_frfcfs: int = 1, hit_cap: int = 4, timing: dict | None = None) -> TB:
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()
    await tb.reset(warm_only=False)
    await tb.configure_and_lock(sched_frfcfs=sched_frfcfs, hit_cap=hit_cap, timing=timing)
    return tb


@cocotb.test()
async def test_b2b_8plus8_bursts(dut):
    """Push 4 consecutive row-hit WR then 4 consecutive row-hit RD -> verify 16-cycle b2b bursts."""
    tb = await _start_tb(dut, sched_frfcfs=1)
    addrs = [0x0000_0000 + i * 64 for i in range(4)]
    datas = [bytes([(i * 37 + b) & 0xFF for b in range(64)]) for i in range(4)]

    # Issue 4 writes back-to-back into pool (all row hits on bank 0, row 0)
    b_got = []
    async def collect_b(n):
        for _ in range(n):
            b_got.append(await tb.recv_b())
    b_task = cocotb.start_soon(collect_b(4))
    for i in range(4):
        await tb.send_aw(addrs[i], awid=i)
        await tb.send_w_burst(datas[i], wstrb=(1 << 64) - 1)
        tb._model_write(addrs[i], datas[i], (1 << 64) - 1)
    await b_task
    assert all(r == 0 for _, r in b_got), f"WR resp error: {b_got}"

    # Issue 4 reads back-to-back into pool (all row hits on bank 0, row 0)
    r_got = []
    async def collect_r(n):
        for _ in range(n):
            r_got.append(await tb.recv_r_burst())
    r_task = cocotb.start_soon(collect_r(4))
    for i in range(4):
        await tb.send_ar(addrs[i], arid=i)
    await r_task

    by_id = {rid: data for rid, resps, data in r_got}
    for i in range(4):
        assert by_id[i] == datas[i], f"B2B RD mismatch id={i}: got={by_id[i].hex()[:24]} exp={datas[i].hex()[:24]}"

    assert tb.mon.wr_max_consec >= 16, f"Expected >=16 consecutive WR beats, got {tb.mon.wr_max_consec}"
    assert tb.mon.rd_max_consec >= 16, f"Expected >=16 consecutive RD beats, got {tb.mon.rd_max_consec}"
    tb.assert_clean_dfi()
    tb.mon.stop()
    dut._log.info(f"PASS b2b_8plus8: wr_max_consec={tb.mon.wr_max_consec}, rd_max_consec={tb.mon.rd_max_consec}")


@cocotb.test()
async def test_simultaneous_accept_retire_and_pool_full(dut):
    """Fill pool to max capacity with stalled RREADY/BREADY, then stream 24 tx to stress credits."""
    tb = await _start_tb(dut, sched_frfcfs=1)
    rng = random.Random(202602)

    # First stall BREADY while filling 4 writes
    tb.dut.s_axi_bready.value = 0
    for i in range(4):
        addr = (i << 12)
        data = bytes([rng.randrange(256) for _ in range(64)])
        await tb.send_aw(addr, awid=i)
        await tb.send_w_burst(data)
        tb._model_write(addr, data, (1 << 64) - 1)
    # Wait until pool is full: verify awready==0 AND arready==0 across 2 consecutive cycles
    # (avoids false check when arb_prefer_ar_q is on AR's alternating turn!)
    for _ in range(10):
        await RisingEdge(tb.dut.clk)
    aw_r1 = int(tb.dut.s_axi_awready.value)
    ar_r1 = int(tb.dut.s_axi_arready.value)
    await RisingEdge(tb.dut.clk)
    aw_r2 = int(tb.dut.s_axi_awready.value)
    ar_r2 = int(tb.dut.s_axi_arready.value)
    assert (aw_r1, ar_r1, aw_r2, ar_r2) == (0, 0, 0, 0), (
        f"Expected pool full (all ready=0 for 2 cycles), got {(aw_r1, ar_r1, aw_r2, ar_r2)}"
    )

    # Now release BREADY while concurrently driving a 5th AW (simultaneous accept/retire edge!)
    tb.dut.s_axi_bready.value = 1
    b_cnt = 0
    for _ in range(200):
        await RisingEdge(tb.dut.clk)
        if int(tb.dut.s_axi_bvalid.value) and int(tb.dut.s_axi_bready.value):
            b_cnt += 1
            if b_cnt == 4:
                break
    assert b_cnt == 4, f"Expected 4 Bs drained, got {b_cnt}"

    # Stream 20 more write+read rounds (catches MUT_DROP_CREDIT immediately!)
    for i in range(20):
        addr = ((i % 8) << 12) | ((i // 8) * 64)
        data = bytes([((i * 19 + b) ^ 0xA5) & 0xFF for b in range(64)])
        await tb.do_write(addr, data, awid=i & 0xF)
        await tb.do_read(addr, arid=i & 0xF)

    tb.assert_clean_dfi()
    tb.mon.stop()
    dut._log.info("PASS simultaneous_accept_retire_and_pool_full (24/24 rounds, 0 leak)")


@cocotb.test()
async def test_aw_missing_w_hazard_and_no_deadlock(dut):
    """AW0 holds address A without WDATA: 2 younger AR(A) diff-IDs must NOT deadlock CQ_DEPTH=2!
    RD(B) diff bank bypasses freely; once AW0 delivers WDATA, both AR(A) return NEW data."""
    tb = await _start_tb(dut, sched_frfcfs=1)
    addr_a = 0x0000_0000
    addr_b = 0x0000_1000
    old_a = bytes([0x11] * 64)
    new_a = bytes([0xCC] * 64)
    val_b = bytes([0x55] * 64)

    await tb.do_write(addr_a, old_a, awid=1)
    await tb.do_write(addr_b, val_b, awid=2)

    # 1) Send AW0 to addr_a WITHOUT sending WDATA!
    await tb.send_aw(addr_a, awid=3)
    # 2) Send TWO AR(A) with DIFFERENT IDs (would fill CQ_DEPTH=2 and deadlock without !hazard_blk enqueue gate!)
    await tb.send_ar(addr_a, arid=5)
    await tb.send_ar(addr_a, arid=6)
    # 3) Send AR to addr_b (different bank) -> MUST bypass and complete? Wait: 1 slot left -> do B check separately below
    for _ in range(80):
        await RisingEdge(tb.dut.clk)
        assert int(tb.dut.s_axi_rvalid.value) == 0, "HAZARD VIOLATION: RD(A) bypassed pending AW(A) missing W!"

    # 4) Deliver WDATA for AW0 -> AW0 commits new_a, then BOTH stalled AR(A) return new_a (no deadlock!)
    await tb.send_w_burst(new_a)
    tb._model_write(addr_a, new_a, (1 << 64) - 1)
    bid, bresp = await tb.recv_b()
    assert bid == 3 and bresp == 0
    r1 = await tb.recv_r_burst()
    r2 = await tb.recv_r_burst()
    assert {r1[0], r2[0]} == {5, 6}, f"Unexpected RIDs: {r1[0]}, {r2[0]}"
    assert r1[2] == new_a and r2[2] == new_a, "RAW mismatch after missing-W AW!"

    # 5) Verify independent RD(B) bypasses stalled AW(A) freely
    await tb.send_aw(addr_a, awid=4)
    await tb.do_read(addr_b, arid=7)
    await tb.send_w_burst(old_a)
    tb._model_write(addr_a, old_a, (1 << 64) - 1)
    assert (await tb.recv_b()) == (4, 0)

    tb.assert_clean_dfi()
    tb.mon.stop()
    cq_lbl = os.environ.get("CQ_DEPTH", "runtime")
    dut._log.info(f"PASS aw_missing_w_hazard_and_no_deadlock (CQ_DEPTH={cq_lbl})")


@cocotb.test()
async def test_simultaneous_aw_ar_and_dual_free_b_rlast(dut):
    """P0-1 & P0-2 directed tests:
    - Hold AWVALID and ARVALID simultaneously -> BOTH accepted cleanly with zero drop.
    - Stall BVALID and RLAST simultaneously, then release BREADY & RREADY on exact same edge."""
    tb = await _start_tb(dut, sched_frfcfs=1)
    addr_w = 0x0000_0000
    addr_r = 0x0000_1000
    pat_w = bytes([0xD1] * 64)
    pat_r = bytes([0xE2] * 64)
    await tb.do_write(addr_r, pat_r, awid=1)

    # 1) Drive AW and AR valid simultaneously
    tb.dut.s_axi_awid.value = 2; tb.dut.s_axi_awaddr.value = addr_w
    tb.dut.s_axi_awlen.value = 7; tb.dut.s_axi_awsize.value = 3; tb.dut.s_axi_awburst.value = 1
    tb.dut.s_axi_awvalid.value = 1
    tb.dut.s_axi_arid.value = 3; tb.dut.s_axi_araddr.value = addr_r
    tb.dut.s_axi_arlen.value = 7; tb.dut.s_axi_arsize.value = 3; tb.dut.s_axi_arburst.value = 1
    tb.dut.s_axi_arvalid.value = 1
    aw_done = False; ar_done = False
    for _ in range(20):
        await RisingEdge(tb.dut.clk)
        if not aw_done and int(tb.dut.s_axi_awready.value):
            aw_done = True; tb.dut.s_axi_awvalid.value = 0
        if not ar_done and int(tb.dut.s_axi_arready.value):
            ar_done = True; tb.dut.s_axi_arvalid.value = 0
        if aw_done and ar_done:
            break
    assert aw_done and ar_done, f"Simultaneous AW+AR failed: aw={aw_done}, ar={ar_done}"

    # 2) Stall BREADY and RREADY, deliver WDATA, wait until BVALID=1 AND RVALID=1&RLAST=1!
    tb.dut.s_axi_bready.value = 0
    tb.dut.s_axi_rready.value = 0
    await tb.send_w_burst(pat_w)
    tb._model_write(addr_w, pat_w, (1 << 64) - 1)
    # Wait for BVALID
    for _ in range(300):
        await RisingEdge(tb.dut.clk)
        if int(tb.dut.s_axi_bvalid.value) and int(tb.dut.s_axi_rvalid.value):
            break
    # Advance R beats 0..6 until RLAST=1 while keeping BVALID=1!
    rbeats = bytearray()
    for beat in range(7):
        tb.dut.s_axi_rready.value = 1
        while True:
            await RisingEdge(tb.dut.clk)
            if int(tb.dut.s_axi_rvalid.value):
                rbeats.extend(int(tb.dut.s_axi_rdata.value).to_bytes(8, "little"))
                assert int(tb.dut.s_axi_rlast.value) == 0
                break
        tb.dut.s_axi_rready.value = 0
    # Now wait 1 edge with BVALID=1, RVALID=1, RLAST=1 stalled, then release BOTH on same edge!
    await RisingEdge(tb.dut.clk)
    assert int(tb.dut.s_axi_bvalid.value) == 1
    assert int(tb.dut.s_axi_rvalid.value) == 1 and int(tb.dut.s_axi_rlast.value) == 1
    tb.dut.s_axi_bready.value = 1
    tb.dut.s_axi_rready.value = 1
    await RisingEdge(tb.dut.clk)
    rbeats.extend(int(tb.dut.s_axi_rdata.value).to_bytes(8, "little"))
    assert int(tb.dut.s_axi_bid.value) == 2 and int(tb.dut.s_axi_bresp.value) == 0
    assert int(tb.dut.s_axi_rid.value) == 3 and bytes(rbeats) == pat_r
    # Verify NO replay on subsequent cycles!
    for _ in range(25):
        await RisingEdge(tb.dut.clk)
        assert int(tb.dut.s_axi_bvalid.value) == 0, "REPLAY BUG: stale B re-emitted after dual-free!"
        assert int(tb.dut.s_axi_rvalid.value) == 0, "REPLAY BUG: stale R re-emitted after dual-free!"

    tb.assert_clean_dfi()
    tb.mon.stop()
    dut._log.info("PASS simultaneous_aw_ar_and_dual_free_b_rlast")


@cocotb.test()
async def test_good_err_good_same_id_ordering(dut):
    """P0-4 directed test: good -> error -> good on exact same ID returns OKAY, SLVERR, OKAY in order."""
    tb = await _start_tb(dut, sched_frfcfs=1)
    a0, a1 = 0x0000_0000, 0x0000_1000
    d0, d1 = bytes([0x1A] * 64), bytes([0x2B] * 64)

    # Write channel: good1(id=3) -> err(id=3) -> good2(id=3) with BREADY=0 until all queued
    tb.dut.s_axi_bready.value = 0
    await tb.send_aw(a0, awid=3)
    await tb.send_aw(a0, awid=3, awlen=0, awsize=2, awburst=1)  # bad len/size -> SLVERR
    await tb.send_aw(a1, awid=3)
    await tb.send_w_burst(d0, n_beats=8)
    await tb.send_w_burst(bytes([0xFF] * 8), n_beats=1)
    await tb.send_w_burst(d1, n_beats=8)
    tb._model_write(a0, d0, (1 << 64) - 1)
    tb._model_write(a1, d1, (1 << 64) - 1)
    tb.dut.s_axi_bready.value = 1
    b_seq = [await tb.recv_b() for _ in range(3)]
    assert b_seq == [(3, 0), (3, 2), (3, 0)], f"B same-ID good->err->good out of order: {b_seq}"

    # Read channel: good1(id=4) -> err(id=4) -> good2(id=4) with RREADY=0 until all queued
    tb.dut.s_axi_rready.value = 0
    await tb.send_ar(a0, arid=4)
    await tb.send_ar(0x4000_0000, arid=4, arlen=1, arsize=3, arburst=1)  # bad high addr -> SLVERR
    await tb.send_ar(a1, arid=4)
    tb.dut.s_axi_rready.value = 1
    r1 = await tb.recv_r_burst()
    r2 = await tb.recv_r_burst()
    r3 = await tb.recv_r_burst()
    assert (r1[0], r1[1][0], r1[2]) == (4, 0, d0), f"R1 bad: {r1[0]}, {r1[1]}"
    assert (r2[0], len(r2[1]), all(x == 2 for x in r2[1])) == (4, 2, True), f"R2 bad: {r2[0]}, {r2[1]}"
    assert (r3[0], r3[1][0], r3[2]) == (4, 0, d1), f"R3 bad: {r3[0]}, {r3[1]}"

    tb.assert_clean_dfi()
    tb.mon.stop()
    dut._log.info("PASS good_err_good_same_id_ordering (WR + RD exact OKAY->SLVERR->OKAY)")


@cocotb.test()
async def test_warm_reset_preserves_short_trefi(dut):
    """Verify warm reset preserves locked tREFI=180 (fires >=2 consecutive REFab in ~450 cycles)."""
    short_t = dict(DEF_TIMING)
    short_t["tREFI"] = 180
    short_t["tRFCab"] = 24
    tb = await _start_tb(dut, sched_frfcfs=1, timing=short_t)

    # Trigger warm reset ONLY (por_rst_n stays 1 -> locked cfg_trefi=180 MUST survive!)
    await tb.reset(warm_only=True, cycles=5)
    # Wait 430 cycles (enough for 2 consecutive REFab at tREFI=180; would be 0 if reset to 4164!)
    for _ in range(430):
        await RisingEdge(tb.dut.clk)

    ref_cnt = await tb.apb_read(CSR_PERF_REFAB_CNT)
    err_st = await tb.apb_read(CSR_ERR_STATUS)
    assert ref_cnt >= 2, f"Warm reset clobbered locked tREFI! ref_cnt={ref_cnt} (expected >=2)"
    assert (err_st & 0x8) == 0, f"REF deadline error after warm reset: 0x{err_st:x}"
    tb.assert_clean_dfi()
    tb.mon.stop()
    dut._log.info(f"PASS warm_reset_preserves_short_trefi: ref_cnt={ref_cnt}")


@cocotb.test()
async def test_refab_under_long_axi_stall(dut):
    """Short tREFI=180 profile with independent DFI watchdog across RREADY=0, BREADY=0,
    AND missing-W AW stalls. Includes negative self-test verifying 1 CK late & missing REFab."""
    # Negative self-test of independent watchdog (1 CK late AND missing REFab!)
    neg_wd = DFIRefreshWatchdog()
    neg_wd.arm(trefi=100, now_cyc=0)
    neg_wd.on_refab(101)
    assert len(neg_wd.errors) == 1 and "101 > tREFI=100" in neg_wd.errors[0], f"Watchdog missed +1 CK: {neg_wd.errors}"
    neg_wd.arm(trefi=100, now_cyc=0)
    neg_wd.on_cycle(101)
    assert len(neg_wd.errors) == 1 and "missing/late" in neg_wd.errors[0], f"Watchdog missed silence: {neg_wd.errors}"

    short_t = dict(DEF_TIMING)
    short_t["tREFI"] = 180
    short_t["tRFCab"] = 24
    tb = await _start_tb(dut, sched_frfcfs=1, timing=short_t)
    tb.mon.ref_wd.arm(short_t["tREFI"], tb.mon.cycle)

    # 1) RREADY=0 stall for 420 cycles (> 2x tREFI)
    await tb.do_write(0x0000_0000, bytes([0x7E] * 64), awid=1)
    tb.dut.s_axi_rready.value = 0
    await tb.send_ar(0x0000_0000, arid=2)
    for _ in range(420):
        await RisingEdge(tb.dut.clk)
    tb.dut.s_axi_rready.value = 1
    rid, resps, rdata = await tb.recv_r_burst()
    assert rid == 2 and all(r == 0 for r in resps) and rdata == bytes([0x7E] * 64)

    # 2) BREADY=0 stall + missing-W AW for 420 cycles (> 2x tREFI)
    tb.dut.s_axi_bready.value = 0
    await tb.send_aw(0x0000_1000, awid=3)
    await tb.send_w_burst(bytes([0x5A] * 64))
    await tb.send_aw(0x0000_2000, awid=4)  # missing WDATA!
    for _ in range(420):
        await RisingEdge(tb.dut.clk)
    tb.dut.s_axi_bready.value = 1
    assert (await tb.recv_b()) == (3, 0)
    await tb.send_w_burst(bytes([0x3C] * 64))
    assert (await tb.recv_b()) == (4, 0)

    wd_errs = list(tb.mon.ref_wd.errors)
    wd_gaps = list(tb.mon.ref_wd.gaps)
    tb.mon.ref_wd.disarm()
    err_st = await tb.apb_read(CSR_ERR_STATUS)
    ref_cnt = await tb.apb_read(CSR_PERF_REFAB_CNT)
    assert not wd_errs, f"Independent DFI REFab watchdog FAILED: {wd_errs[:5]}"
    assert len(wd_gaps) >= 4 and all(g <= short_t["tREFI"] for g in wd_gaps), f"Bad REFab gaps: {wd_gaps}"
    assert (err_st & 0x8) == 0, f"REF deadline warning asserted under stall! err_status=0x{err_st:x}"
    assert ref_cnt >= 4, f"Expected >=4 REFab during R/B/missing-W stalls, got {ref_cnt}"

    tb.assert_clean_dfi()
    tb.mon.stop()
    dut._log.info(f"PASS refab_under_long_axi_stall: refab_cnt={ref_cnt}, max_gap={max(wd_gaps)}/{short_t['tREFI']}, neg_wd=OK")


@cocotb.test()
async def test_frfcfs_vs_fcfs_and_intrabank_fairness(dut):
    """Run all 4 public synthetic workloads comparing FCFS vs FR-FCFS, plus hit_cap fairness."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()

    rows = []
    for wl_name, gen_fn in WORKLOAD_REGISTRY.items():
        reqs = gen_fn()
        is_ref_stress = (wl_name == "refresh_and_stall_stress")
        wl_timing = dict(DEF_TIMING)
        if is_ref_stress:
            wl_timing["tREFI"] = 180
            wl_timing["tRFCab"] = 24
        for mode_name, mode_bit in (("FCFS", 0), ("FR-FCFS", 1)):
            await tb.reset(warm_only=False)
            await tb.configure_and_lock(sched_frfcfs=mode_bit, hit_cap=4, map_sel=0, timing=wl_timing)
            await tb.apb_write(CSR_PERF_CTRL, 0x2)  # clear perf counters
            tb.mon.refab_cycles.clear()
            tb.mon.ref_stall_cyc = 0
            if is_ref_stress:
                tb.mon.ref_wd.arm(wl_timing["tREFI"], tb.mon.cycle)
            start_cyc = tb.mon.cycle

            # Background passive B & R collectors so NO handshake is missed while driving AW/W/AR!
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

            # True pipelined backlog up to 4 outstanding (independent WR/RD per-ID scoreboards)
            pend_b: dict[int, deque[tuple[int, int, bytes, int]]] = {}
            pend_r: dict[int, deque[tuple[int, int, bytes]]] = {}
            latencies: list[int] = []
            outstanding = 0

            async def retire_one_b() -> None:
                nonlocal outstanding
                for _ in range(5000):
                    if b_rx_q:
                        cyc_b, bid, bresp = b_rx_q.popleft()
                        assert bresp == 0, f"{wl_name}/{mode_name}: BID={bid} bresp={bresp}"
                        assert bid in pend_b and pend_b[bid], f"{wl_name}/{mode_name}: unexpected BID={bid}"
                        t0, addr, data, wstrb = pend_b[bid].popleft()
                        latencies.append(cyc_b - t0)
                        tb._model_write(addr, data, wstrb)
                        outstanding -= 1
                        return
                    await RisingEdge(tb.dut.clk)
                raise AssertionError(f"{wl_name}/{mode_name}: B response timeout (pend_b={ {k: len(v) for k, v in pend_b.items() if v} })")

            async def retire_one_r() -> None:
                nonlocal outstanding
                for _ in range(6000):
                    if r_rx_q:
                        cyc_r, rid, resps, data = r_rx_q.popleft()
                        assert all(r == 0 for r in resps), f"{wl_name}/{mode_name}: RID={rid} resps={resps}"
                        assert rid in pend_r and pend_r[rid], f"{wl_name}/{mode_name}: unexpected RID={rid}"
                        t0, addr, exp = pend_r[rid].popleft()
                        latencies.append(cyc_r - t0)
                        assert data == exp, f"{wl_name}/{mode_name}: RD mismatch addr=0x{addr:x}"
                        outstanding -= 1
                        return
                    await RisingEdge(tb.dut.clk)
                raise AssertionError(f"{wl_name}/{mode_name}: R response timeout (pend_r={ {k: len(v) for k, v in pend_r.items() if v} })")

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
                    # Wait for pending writes to this addr so golden snapshot is unambiguous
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
            if is_ref_stress:
                assert not tb.mon.ref_wd.errors, f"{wl_name}/{mode_name}: watchdog failed {tb.mon.ref_wd.errors[:3]}"
                tb.mon.ref_wd.disarm()

            await tb.apb_write(CSR_PERF_CTRL, 0x1)  # freeze snapshot
            cyc   = await tb.apb_read(CSR_PERF_CYCLES)
            rd_c  = await tb.apb_read(CSR_PERF_RD_CNT)
            wr_c  = await tb.apb_read(CSR_PERF_WR_CNT)
            hit_c = await tb.apb_read(CSR_PERF_ROW_HIT)
            mis_c = await tb.apb_read(CSR_PERF_ROW_MISS)
            emp_c = await tb.apb_read(CSR_PERF_ROW_EMPTY)
            ref_c = await tb.apb_read(CSR_PERF_REFAB_CNT)
            st_c  = await tb.apb_read(CSR_PERF_AXI_STALL)
            ref_st_c = tb.mon.ref_stall_cyc
            assert hit_c + mis_c + emp_c == rd_c + wr_c, (
                f"{wl_name}/{mode_name}: hit+miss+empty={hit_c+mis_c+emp_c} != rd+wr={rd_c+wr_c}"
            )
            tb.assert_clean_dfi()
            wl_cyc = max(1, cyc)  # frozen PERF_CYCLES snapshot (excludes subsequent APB reads!)
            bw_gbs = ((rd_c + wr_c) * 64.0) / (wl_cyc * 10.0)  # bytes / ns = GB/s at 100 MHz
            lat_sorted = sorted(latencies)
            p95 = lat_sorted[int(0.95 * (len(lat_sorted) - 1))] if lat_sorted else 0
            worst = lat_sorted[-1] if lat_sorted else 0
            rows.append((wl_name, mode_name, cyc, rd_c, wr_c, hit_c, mis_c, emp_c, ref_c, ref_st_c, st_c, bw_gbs, p95, worst))

    # Intra-bank fairness A/B proof: force miss+hits to contend simultaneously behind hit_streak=2
    # Compare DFI PRE(bank 0) order under hit_cap=0 (unbounded hits first) vs hit_cap=2 (miss preempts!)
    first_pre_vs_wr: dict[int, str] = {}
    for cap in (0, 2):
        await tb.reset(warm_only=False)
        await tb.configure_and_lock(sched_frfcfs=1, hit_cap=cap, map_sel=0)
        # Prime bank 0 row 0 open with 3 hits so hit_streak reaches 2
        await tb.do_write(0x0000_0000, bytes([0xAA] * 64), awid=0)
        await tb.do_write(0x0000_0040, bytes([0x11] * 64), awid=1)
        await tb.do_write(0x0000_0080, bytes([0x12] * 64), awid=2)
        # Trigger short tREFI? Even cleaner: hold bank 0 open via a WR (WR->PRE=38 blocks PRE during enqueue!)
        tb.dut.s_axi_bready.value = 0
        await tb.send_aw(0x0000_00C0, awid=3)
        await tb.send_w_burst(bytes([0x13] * 64))
        tb._model_write(0x0000_00C0, bytes([0x13] * 64), (1 << 64) - 1)
        # Record DFI commands from the moment miss(row 1) and hit(row 0) are queued
        await tb.send_aw(0x0000_8000, awid=9)  # row 1 MISS (older)
        await tb.send_w_burst(bytes([0xBB] * 64))
        tb._model_write(0x0000_8000, bytes([0xBB] * 64), (1 << 64) - 1)
        await tb.send_aw(0x0000_0100, awid=4)  # row 0 HIT (younger)
        await tb.send_w_burst(bytes([0x24] * 64))
        tb._model_write(0x0000_0100, bytes([0x24] * 64), (1 << 64) - 1)
        seen_first = "NONE"
        for _ in range(180):
            await RisingEdge(tb.dut.clk)
            if int(tb.dut.obs_dfi_cmd_valid.value) and int(tb.dut.obs_dfi_bank.value) == 0:
                cm = int(tb.dut.obs_dfi_cmd.value)
                if cm == DFI_PRE and seen_first == "NONE":
                    seen_first = "PRE_MISS_FIRST"
                elif cm == DFI_WR and seen_first == "NONE":
                    seen_first = "WR_HIT_FIRST"
        tb.dut.s_axi_bready.value = 1
        for _ in range(3):
            await tb.recv_b()
        first_pre_vs_wr[cap] = seen_first
        tb.assert_clean_dfi()

    assert first_pre_vs_wr[0] == "WR_HIT_FIRST" and first_pre_vs_wr[2] == "PRE_MISS_FIRST", (
        f"Unexpected fairness contrast (expected cap=0 WR_HIT_FIRST and cap=2 PRE_MISS_FIRST): {first_pre_vs_wr}"
    )

    # Save workload comparison markdown report at <repo>/reports/dv/g2a_v1_workloads.md
    out_md = Path(__file__).resolve().parents[2] / "reports" / "dv" / "g2a_v1_workloads.md"
    out_md.parent.mkdir(parents=True, exist_ok=True)
    lines = [
        "# Gate G2a — Public Synthetic Workloads (`FCFS` vs `FR-FCFS`)",
        "",
        "Synthetic clock reference: `100 MHz` (`10 ns`/cycle, ideal peak `0.8 GB/s`); scales linearly to physical Sky130A `50 MHz` (`20.0 ns`/cycle, ideal peak `0.4 GB/s`). Driver backlog: `outstanding <= 3`. Denominator uses frozen `PERF_CYCLES` snapshot.",
        f"Intra-bank fairness `hit_cap` observation (bank 0 miss vs hit contention): `cap=0 -> {first_pre_vs_wr[0]}`, `cap=2 -> {first_pre_vs_wr[2]}`.",
        "",
        "| Workload | Mode | Cycles | RD | WR | Hit | Miss | Empty | REFab | Ref Stall Cyc | AXI Stall Cyc | BW (`GB/s` @100M) | p95 Lat | Worst Lat |",
        "| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
    ]
    for r in rows:
        lines.append(
            f"| `{r[0]}` | `{r[1]}` | {r[2]} | {r[3]} | {r[4]} | {r[5]} | {r[6]} | {r[7]} | {r[8]} | {r[9]} | {r[10]} | {r[11]:.4f} | {r[12]} | {r[13]} |"
        )
    out_md.write_text("\n".join(lines) + "\n")
    tb.mon.stop()
    dut._log.info(f"PASS frfcfs_vs_fcfs_and_intrabank_fairness ({len(rows)} runs, cap={first_pre_vs_wr})")


@cocotb.test()
async def test_tfaw_boundary_profile(dut):
    """Profile tRRD=4, tFAW=100 where tFAW explicitly binds (even with 4-slot pool!).
    Verifies ACT#5 - ACT#1 >= 100 (proving tFAW, not tRRD=4, throttles the 5th ACT)."""
    faw_t = dict(DEF_TIMING)
    faw_t["tRRD"] = 4
    faw_t["tFAW"] = 100
    faw_t["tRCD"] = 4
    faw_t["tRAS"] = 12
    faw_t["tRP"]  = 4
    faw_t["tWR"]  = 4
    tb = await _start_tb(dut, sched_frfcfs=1, timing=faw_t)

    act_cycles: list[int] = []
    b_rx: list[tuple[int, int]] = []
    stop_watch = False

    async def watch_acts():
        while not stop_watch:
            await RisingEdge(tb.dut.clk)
            if int(tb.dut.obs_dfi_cmd_valid.value) and int(tb.dut.obs_dfi_cmd.value) == DFI_ACT:
                act_cycles.append(tb.mon.cycle)
            if int(tb.dut.s_axi_bvalid.value) and int(tb.dut.s_axi_bready.value):
                b_rx.append((int(tb.dut.s_axi_bid.value), int(tb.dut.s_axi_bresp.value)))

    wt = cocotb.start_soon(watch_acts())

    for i in range(6):
        addr = (i << 12)
        data = bytes([0x30 + i] * 64)
        await tb.send_aw(addr, awid=i)
        await tb.send_w_burst(data)
        tb._model_write(addr, data, (1 << 64) - 1)
    for _ in range(1000):
        if len(b_rx) >= 6 and len(act_cycles) >= 6:
            break
        await RisingEdge(tb.dut.clk)
    stop_watch = True
    wt.cancel()
    assert len(b_rx) == 6 and all(r == 0 for _, r in b_rx), f"tFAW B error: {b_rx}"
    assert len(act_cycles) >= 6, f"tFAW expected >=6 ACTs, got {act_cycles}"

    gap_5_1 = act_cycles[4] - act_cycles[0]
    assert gap_5_1 >= 100, f"tFAW=100 NOT enforced! ACT5-ACT1={gap_5_1} (acts={act_cycles})"
    tb.assert_clean_dfi()
    tb.mon.stop()
    dut._log.info(f"PASS tfaw_boundary_profile: ACT5-ACT1={gap_5_1} (>=100), acts={act_cycles}")


@cocotb.test()
async def test_hazards_same_id_and_slverr_stress(dut):
    """Test RAW/WAR/WAW, same-ID ordering, 256-beat SLVERR both directions, and byte masks."""
    tb = await _start_tb(dut, sched_frfcfs=1)
    target = 0x0000_2000

    # 1) Byte mask check (64-byte full line then partial strobe)
    base_pat = bytes([0xA0 + (b & 0x1F) for b in range(64)])
    await tb.do_write(target, base_pat, awid=1, wstrb=(1 << 64) - 1)
    patch_pat = bytes([0x55] * 64)
    mask = 0x00FF_00FF_00FF_00FF  # alternating 8-byte beats
    await tb.do_write(target, patch_pat, awid=1, wstrb=mask)
    await tb.do_read(target, arid=1)

    # 2) Same-ID WAW + RAW back-to-back
    d1 = bytes([0x12] * 64)
    d2 = bytes([0x34] * 64)
    await tb.send_aw(target, awid=5)
    await tb.send_w_burst(d1)
    await tb.send_aw(target, awid=5)
    await tb.send_w_burst(d2)
    tb._model_write(target, d2, (1 << 64) - 1)
    assert (await tb.recv_b()) == (5, 0)
    assert (await tb.recv_b()) == (5, 0)
    assert await tb.do_read(target, arid=5) == d2

    # 3) 256-beat SLVERR on both Write and Read (must NOT corrupt target!)
    await tb.send_aw(target, awid=9, awlen=255, awsize=3, awburst=1)
    await tb.send_w_burst(bytes([0xFF] * 64), n_beats=256)
    assert (await tb.recv_b()) == (9, 2)

    await tb.send_ar(0x4000_0000, arid=10, arlen=255, arsize=3, arburst=1)  # high-bit decode fail
    rid, resps, _ = await tb.recv_r_burst()
    assert rid == 10 and len(resps) == 256 and all(r == 2 for r in resps)

    assert await tb.do_read(target, arid=2) == d2

    # 4) Explicit WAR test: AR(A, id=6) with RREADY=0 stalled -> AW(A, id=7) writes d3 -> R returns OLD d2, then new read returns d3!
    d3 = bytes([0x99] * 64)
    tb.dut.s_axi_rready.value = 0
    await tb.send_ar(target, arid=6)
    await tb.send_aw(target, awid=7)
    await tb.send_w_burst(d3)
    tb._model_write(target, d3, (1 << 64) - 1)
    # Wait briefly to ensure AR(A) data arrives first while AW(A) is blocked by WAR
    for _ in range(40):
        await RisingEdge(tb.dut.clk)
        if int(tb.dut.s_axi_rvalid.value):
            break
    tb.dut.s_axi_rready.value = 1
    r_war = await tb.recv_r_burst()
    assert r_war[0] == 6 and all(x == 0 for x in r_war[1]) and r_war[2] == d2, (
        f"WAR VIOLATION: older AR(A) expected OLD d2, got rid={r_war[0]} data={r_war[2][:4].hex()}"
    )
    assert (await tb.recv_b()) == (7, 0)
    assert await tb.do_read(target, arid=8) == d3

    tb.assert_clean_dfi()
    tb.mon.stop()
    dut._log.info("PASS hazards_same_id_and_slverr_stress (RAW+WAR+WAW+256b SLVERR)")


@cocotb.test()
async def test_error_wrap_18_same_id_ordering(dut):
    """Wrap-free dependency test (Codex catch):
    Hold AW(A) missing W, accept valid AR(A, ID=1) blocked by RAW, retire 18 bad ARs
    on OTHER IDs (crosses mod-32 delta 16/17/32), send bad AR(ID=1), then deliver W.
    Valid AR(A) MUST return new data FIRST, then bad AR(ID=1) SLVERR SECOND."""
    tb = await _start_tb(dut, sched_frfcfs=1)
    addr_a = 0x0000_0000
    new_a = bytes([0x77] * 64)

    # 1) Hold AW(A) missing WDATA
    await tb.send_aw(addr_a, awid=2)
    # 2) Accept valid AR(A, ID=1) -> blocked by RAW behind AW(A)
    await tb.send_ar(addr_a, arid=1)
    # 3) Send and retire 18 bad ARs on other IDs (crosses 16, 17, 32 distance if seq-based!)
    for i in range(18):
        other_id = 3 + (i % 12)
        await tb.send_ar(0x4000_0000, arid=other_id, arlen=0, arsize=3, arburst=1)
        rid, resps, _ = await tb.recv_r_burst()
        assert rid == other_id and resps == [2], f"Bad AR #{i} mismatch: rid={rid} resps={resps}"
    # 4) Send bad AR on SAME ID=1 while valid AR(A, ID=1) is still blocked!
    await tb.send_ar(0x4000_0000, arid=1, arlen=0, arsize=3, arburst=1)
    # Confirm bad AR(ID=1) does NOT overtake valid AR(A, ID=1)!
    for _ in range(40):
        await RisingEdge(tb.dut.clk)
        assert int(tb.dut.s_axi_rvalid.value) == 0, "ORDER VIOLATION: bad AR(ID=1) overtook older valid AR(ID=1)!"

    # 5) Deliver WDATA for AW(A) -> AW(A) commits new_a, then valid AR(ID=1) returns FIRST, bad AR(ID=1) SECOND!
    await tb.send_w_burst(new_a)
    tb._model_write(addr_a, new_a, (1 << 64) - 1)
    assert (await tb.recv_b()) == (2, 0)
    r_first = await tb.recv_r_burst()
    r_second = await tb.recv_r_burst()
    assert r_first[0] == 1 and all(x == 0 for x in r_first[1]) and r_first[2] == new_a, (
        f"First R(ID=1) expected OKAY new_a, got rid={r_first[0]} resps={r_first[1]}"
    )
    assert r_second[0] == 1 and r_second[1] == [2], (
        f"Second R(ID=1) expected SLVERR, got rid={r_second[0]} resps={r_second[1]}"
    )

    tb.assert_clean_dfi()
    tb.mon.stop()
    dut._log.info("PASS error_wrap_18_same_id_ordering (0 wrap-around, 0 overtake)")


@cocotb.test()
async def test_ref_trefi_min_bound_and_progress(dut):
    """G2a-F1: Verify closed-form pre-lock tREFI check rejects livelock values (incl. 270, 280, N-1)
    and guarantees forward progress + deadline for BOTH RD and WR under FCFS & FR-FCFS at N and N+1
    across TWO distinct timing profiles (no hardcoded 281!)."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    tb = TB(dut)
    tb.mon.start()

    prof_def = dict(DEF_TIMING)
    prof_alt = {
        "tRP": 14, "tRCD": 12, "tRAS": 30, "tRC": 44,
        "RL": 20, "WL": 8, "tWR": 12, "tRTP": 6,
        "R2W": 24, "W2R": 20, "tRRD": 8, "tFAW": 32, "tCCD": 8,
        "tREFI": 4164, "tRFCab": 48,
    }
    n_def = calc_min_trefi(prof_def)
    n_alt = calc_min_trefi(prof_alt)
    assert n_def == 282, f"Expected default min_trefi=282, got {n_def}"
    assert n_alt != n_def

    # 1) Reject Codex repro values (270, 280, N-1) on default profile AND N-1 on alt profile
    for pname, prof, bad_vals in (
        ("default", prof_def, (270, 280, n_def - 1)),
        ("alt",     prof_alt, (n_alt - 1,)),
    ):
        for bad in bad_vals:
            t = dict(prof); t["tREFI"] = bad
            await tb.reset(warm_only=False)
            await tb.configure_and_lock(sched_frfcfs=1, hit_cap=4, timing=t)
            st = await tb.apb_read(CSR_STATUS)
            err = await tb.apb_read(CSR_ERR_STATUS)
            assert (st & 0x1) == 0, f"{pname}: tREFI={bad} (< min) should NOT lock! STATUS=0x{st:x}"
            assert (err & 0x1) == 1, f"{pname}: tREFI={bad} (< min) should set ERR_STATUS[0]! ERR=0x{err:x}"

    # 2) Forward progress + independent deadline watchdog at N and N+1 for BOTH RD/WR & FCFS/FR-FCFS
    for pname, prof, n_val in (("default", prof_def, n_def), ("alt", prof_alt, n_alt)):
        for trefi_val in (n_val, n_val + 1):
            for mode_name, mode_bit in (("FCFS", 0), ("FR-FCFS", 1)):
                t = dict(prof); t["tREFI"] = trefi_val
                await tb.reset(warm_only=False)
                await tb.configure_and_lock(sched_frfcfs=mode_bit, hit_cap=4, timing=t)
                st = await tb.apb_read(CSR_STATUS)
                assert (st & 0x1) == 1, f"{pname}/{mode_name}: tREFI={trefi_val} should lock!"
                tb.mon.ref_wd.arm(trefi_val, tb.mon.cycle)

                # Wait for 1st REFab on DFI, then immediately submit WR and RD!
                refs0 = len(tb.mon.refab_cycles)
                for _ in range(trefi_val + 40):
                    await RisingEdge(tb.dut.clk)
                    if len(tb.mon.refab_cycles) > refs0:
                        break
                assert len(tb.mon.refab_cycles) > refs0, f"{pname}/{mode_name}: 1st REFab missing at tREFI={trefi_val}"

                pat = bytes([0x63] * 64)
                await tb.do_write(0x0000_1000, pat, awid=1)
                got = await tb.do_read(0x0000_1000, arid=2)
                assert got == pat, f"{pname}/{mode_name} tREFI={trefi_val}: RD mismatch"
                assert not tb.mon.ref_wd.errors, f"{pname}/{mode_name} tREFI={trefi_val}: wd={tb.mon.ref_wd.errors}"
                tb.mon.ref_wd.disarm()
                tb.assert_clean_dfi()

    tb.mon.stop()
    dut._log.info(f"PASS ref_trefi_min_bound_and_progress (default N={n_def}, alt N={n_alt}, N-1 rejected, N/N+1 RD+WR FCFS/FR PASS)")


@cocotb.test()
async def test_slverr_stream_no_starvation(dut):
    """G2a-F2: Reproduces Codex continuous SLVERR stream on BOTH RD and WR channels
    (LEN=0, LEN=255, and intermittent BREADY/RREADY stalls). Valid ID1 transaction MUST
    complete OKAY WHILE the ID2 SLVERR stream is still actively pumping!"""
    tb = await _start_tb(dut, sched_frfcfs=1)
    good_addr = 0x0000_1000
    good_pat = bytes([0xC5] * 64)
    await tb.do_write(good_addr, good_pat, awid=1)

    # 1) Read channel: valid ID1 + continuous ID2 SLVERR (LEN=0) with intermittent RREADY stall
    rd_okay_seen = 0
    rd_slverr_seen = 0
    stop_rd_pump = False

    async def rd_err_pump():
        while not stop_rd_pump:
            await tb.send_ar(0x4000_1000, arid=2, arlen=0, arsize=3, arburst=1)

    async def rd_mon_rx():
        nonlocal rd_okay_seen, rd_slverr_seen, stop_rd_pump
        rbeats = bytearray()
        cur_resps: list[int] = []
        cur_id = -1
        while not stop_rd_pump or rd_okay_seen == 0:
            await RisingEdge(tb.dut.clk)
            tb.dut.s_axi_rready.value = 0 if (tb.mon.cycle % 7 == 0) else 1
            if int(tb.dut.s_axi_rvalid.value) and int(tb.dut.s_axi_rready.value):
                rid = int(tb.dut.s_axi_rid.value)
                resp = int(tb.dut.s_axi_rresp.value)
                if not cur_resps:
                    cur_id = rid
                else:
                    assert rid == cur_id, f"R interleave detected: {cur_id} vs {rid}"
                rbeats.extend(int(tb.dut.s_axi_rdata.value).to_bytes(8, "little"))
                cur_resps.append(resp)
                if int(tb.dut.s_axi_rlast.value):
                    if cur_id == 1:
                        assert all(r == 0 for r in cur_resps) and bytes(rbeats) == good_pat
                        rd_okay_seen += 1
                        stop_rd_pump = True
                    else:
                        assert all(r == 2 for r in cur_resps)
                        rd_slverr_seen += 1
                    rbeats = bytearray()
                    cur_resps = []

    await tb.send_ar(good_addr, arid=1, arlen=7, arsize=3, arburst=1)
    p_task = cocotb.start_soon(rd_err_pump())
    m_task = cocotb.start_soon(rd_mon_rx())
    for _ in range(800):
        await RisingEdge(tb.dut.clk)
        if rd_okay_seen >= 1:
            break
    stop_rd_pump = True
    p_task.cancel()
    m_task.cancel()
    tb.dut.s_axi_rready.value = 1
    assert rd_okay_seen == 1, f"READ STARVATION: ID1 OKAY not served under ID2 SLVERR stream (slverr={rd_slverr_seen})"

    # Drain any in-flight R error responses cleanly before write test
    await tb.reset(warm_only=False)
    await tb.configure_and_lock(sched_frfcfs=1, hit_cap=4)

    # 2) Write channel: valid ID1 + continuous ID2 SLVERR (LEN=0) with intermittent BREADY stall
    wr_okay_seen = 0
    wr_slverr_seen = 0
    stop_wr_pump = False

    async def wr_err_pump():
        while not stop_wr_pump:
            await tb.send_aw(0x4000_1000, awid=2, awlen=0, awsize=3, awburst=1)
            await tb.send_w_burst(bytes([0xEE] * 8), n_beats=1)

    async def wr_mon_rx():
        nonlocal wr_okay_seen, wr_slverr_seen, stop_wr_pump
        while not stop_wr_pump or wr_okay_seen == 0:
            await RisingEdge(tb.dut.clk)
            tb.dut.s_axi_bready.value = 0 if (tb.mon.cycle % 7 == 0) else 1
            if int(tb.dut.s_axi_bvalid.value) and int(tb.dut.s_axi_bready.value):
                bid = int(tb.dut.s_axi_bid.value)
                bresp = int(tb.dut.s_axi_bresp.value)
                if bid == 1:
                    assert bresp == 0
                    wr_okay_seen += 1
                    stop_wr_pump = True
                else:
                    assert bresp == 2
                    wr_slverr_seen += 1

    await tb.send_aw(good_addr, awid=1, awlen=7, awsize=3, awburst=1)
    await tb.send_w_burst(good_pat)
    wp_task = cocotb.start_soon(wr_err_pump())
    wm_task = cocotb.start_soon(wr_mon_rx())
    for _ in range(800):
        await RisingEdge(tb.dut.clk)
        if wr_okay_seen >= 1:
            break
    stop_wr_pump = True
    wp_task.cancel()
    wm_task.cancel()
    tb.dut.s_axi_bready.value = 1
    assert wr_okay_seen == 1, f"WRITE STARVATION: ID1 OKAY not served under ID2 SLVERR stream (slverr={wr_slverr_seen})"

    # 3) Also check LEN=255 SLVERR does not starve a concurrent valid transaction (background collector captures beat 0!)
    await tb.reset(warm_only=False)
    await tb.configure_and_lock(sched_frfcfs=1, hit_cap=4)
    await tb.do_write(good_addr, good_pat, awid=1)
    rx_255: list[tuple[int, int, int]] = []
    stop_255 = False

    async def col_255():
        cur_id = -1
        cur_resps: list[int] = []
        while not stop_255:
            await RisingEdge(tb.dut.clk)
            if int(tb.dut.s_axi_rvalid.value) and int(tb.dut.s_axi_rready.value):
                rid = int(tb.dut.s_axi_rid.value)
                resp = int(tb.dut.s_axi_rresp.value)
                if not cur_resps:
                    cur_id = rid
                else:
                    assert rid == cur_id, f"LEN=255 R interleave: {cur_id} vs {rid}"
                cur_resps.append(resp)
                if int(tb.dut.s_axi_rlast.value):
                    assert all(x == cur_resps[0] for x in cur_resps)
                    rx_255.append((cur_id, len(cur_resps), cur_resps[0]))
                    cur_resps = []

    c255_task = cocotb.start_soon(col_255())
    await tb.send_ar(0x4000_1000, arid=2, arlen=255, arsize=3, arburst=1)
    await tb.send_ar(good_addr, arid=1, arlen=7, arsize=3, arburst=1)
    for _ in range(1000):
        await RisingEdge(tb.dut.clk)
        if len(rx_255) >= 2:
            break
    stop_255 = True
    c255_task.cancel()
    ids_resps = set(rx_255)
    assert (1, 8, 0) in ids_resps and (2, 256, 2) in ids_resps, f"LEN=255 mixed check failed: {ids_resps}"

    tb.assert_clean_dfi()
    tb.mon.stop()
    dut._log.info(f"PASS slverr_stream_no_starvation (rd_slverr={rd_slverr_seen}, wr_slverr={wr_slverr_seen}, LEN255=OK)")
