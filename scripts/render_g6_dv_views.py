#!/usr/bin/env python3
"""Render all 11 Design Verification (DV) Gallery PNGs from real VCDs and DV logs.

Sources:
  - UVM 1.2 + SVA architecture: dv/uvm/g4_uvm_tb.sv
  - Simulation VCD traces (Verilator VERILATOR_TRACE=1, pre-posedge sampled):
      TRACES_DIR/axi_burst8.vcd, backpressure.vcd, multibank_sched.vcd,
      refpb_overlap.vcd, w2r_fwd.vcd, axi_starvation_before.vcd (a81223d),
      axi_starvation_after.vcd (4b56a4c/9ba4d24)
  - Formal cover VCD witnesses (SymbiYosys):
      FORMAL_DIR/v1_credit_cover/engine_0/trace4.vcd
      FORMAL_DIR/v2_refpb_cover/engine_0/trace2.vcd
  - Signed-off DV logs & matrices:
      reports/dv/g6_questa_pass1.log, g6_questa_sva_fail.log, g6_questa_early_bvalid_fail.log,
      reports/dv/g4_critical_bins.md, reports/dv/g6_g4_mutation_summary.md

Usage (from a clean checkout on Linux/EDA VM with Verilator, Cocotb, SymbiYosys, Pillow):
  bash scripts/gen_dv_traces.sh
  TRACES_DIR=/tmp/dv_gallery_scratch/traces FORMAL_DIR=/tmp/dv_gallery_scratch/formal \
    python3 scripts/render_g6_dv_views.py
"""
from __future__ import annotations

import os
import pathlib
import re
from typing import Dict, List, Optional, Tuple
from PIL import Image, ImageDraw, ImageFont

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / "docs" / "images"
TRACES_DIR = pathlib.Path(os.environ.get("TRACES_DIR", "/tmp/dv_gallery_scratch/traces"))
FORMAL_DIR = pathlib.Path(os.environ.get("FORMAL_DIR", str(pathlib.Path.home() / "lpddr4_work" / "dv" / "formal")))

# Dark slate card palette (high contrast on both GitHub Light and Dark themes)
BG = (15, 23, 42)
CARD_BG = (22, 33, 55)
PANEL_BG = (17, 24, 39)
BORDER = (71, 85, 105)
GRID_COL = (30, 41, 59)
TXT_HI = (248, 250, 252)
TXT_MID = (148, 163, 184)
TXT_LO = (100, 116, 139)

CYAN = (56, 189, 248)
EMERALD = (16, 185, 129)
AMBER = (251, 191, 36)
ROSE = (244, 63, 94)
PURPLE = (168, 85, 247)
BLUE = (59, 130, 246)
TEAL = (45, 212, 191)


def load_fonts():
    bold_p = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
    reg_p = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
    mono_p = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
    mono_b_p = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf"
    if pathlib.Path(bold_p).exists():
        return {
            "h1": ImageFont.truetype(bold_p, 24),
            "h2": ImageFont.truetype(bold_p, 16),
            "sub": ImageFont.truetype(reg_p, 13),
            "b": ImageFont.truetype(bold_p, 13),
            "r": ImageFont.truetype(reg_p, 12),
            "m": ImageFont.truetype(mono_p, 12),
            "mb": ImageFont.truetype(mono_b_p if pathlib.Path(mono_b_p).exists() else mono_p, 12),
            "ms": ImageFont.truetype(mono_p, 10),
        }
    d = ImageFont.load_default()
    return {k: d for k in ("h1", "h2", "sub", "b", "r", "m", "mb", "ms")}


def make_frame(w: int, h: int, title: str, subtitle: str, footer: str, fonts: dict) -> Tuple[Image.Image, ImageDraw.ImageDraw, int, int]:
    im = Image.new("RGB", (w, h), BG)
    d = ImageDraw.Draw(im)
    d.rectangle([0, 0, w - 1, h - 1], outline=BORDER, width=2)
    d.rectangle([0, 0, w - 1, 66], fill=(11, 18, 32))
    d.line([(0, 66), (w, 66)], fill=BORDER, width=1)
    d.text((22, 12), title, fill=TXT_HI, font=fonts["h1"])
    d.text((22, 42), subtitle, fill=TXT_MID, font=fonts["sub"])
    d.rectangle([0, h - 36, w - 1, h - 1], fill=(11, 18, 32))
    d.line([(0, h - 36), (w, h - 36)], fill=BORDER, width=1)
    d.text((22, h - 25), footer, fill=TXT_MID, font=fonts["m"])
    return im, d, 76, h - 44


def sample_sim_vcd(path: pathlib.Path, sigs: List[str], clk_sig: str, max_cycle: int) -> List[Dict[str, int]]:
    """Sample Verilator VCD just BEFORE each rising edge of clk_sig."""
    scope: List[str] = []
    name_to_code: Dict[str, str] = {}
    want = set(sigs) | {clk_sig}
    with open(path, "r", errors="ignore") as f:
        for line in f:
            s = line.strip()
            if s.startswith("$scope "):
                scope.append(s.split()[2])
            elif s.startswith("$upscope"):
                if scope:
                    scope.pop()
            elif s.startswith("$var "):
                p = s.split()
                full = ".".join(scope + [p[4]])
                if full in want:
                    name_to_code[full] = p[3]
            elif s.startswith("$enddefinitions"):
                break
        missing_sim = [n for n in want if n not in name_to_code]
        if missing_sim:
            raise KeyError(f"Missing VCD signal(s) in {path}: {missing_sim[:5]}")
        c2n: Dict[str, List[str]] = {}
        for n, c in name_to_code.items():
            c2n.setdefault(c, []).append(n)
        clk_c = name_to_code[clk_sig]
        vals = {n: 0 for n in sigs}
        prev_clk = 0
        samples: List[Dict[str, int]] = []
        for line in f:
            s = line.strip()
            if not s or s.startswith("$") or s[0] == "#":
                continue
            if s[0] in ("0", "1", "x", "z", "X", "Z"):
                c = s[1:]
                v = 1 if s[0] == "1" else 0
                if c == clk_c:
                    if prev_clk == 0 and v == 1:
                        samples.append(dict(vals))
                        if len(samples) > max_cycle:
                            break
                    prev_clk = v
                if c in c2n:
                    for n in c2n[c]:
                        if n != clk_sig:
                            vals[n] = v
            elif s[0] in ("b", "B"):
                bv, c = s[1:].split()
                if c in c2n:
                    iv = int(bv.replace("x", "0").replace("z", "0"), 2) if bv else 0
                    for n in c2n[c]:
                        if n != clk_sig:
                            vals[n] = iv
    if len(samples) <= max_cycle:
        raise ValueError(f"VCD {path} only has {len(samples)} cycles, need > {max_cycle}")
    return samples


def sample_sby_vcd(path: pathlib.Path, sigs: List[str]) -> List[Dict[str, int]]:
    """Sample SymbiYosys formal VCD at integer step timestamps (0, 10, 20, ...)."""
    scope: List[str] = []
    name_to_code: Dict[str, str] = {}
    want = set(sigs)
    with open(path, "r", errors="ignore") as f:
        for line in f:
            s = line.strip()
            if s.startswith("$scope "):
                scope.append(s.split()[2])
            elif s.startswith("$upscope"):
                if scope:
                    scope.pop()
            elif s.startswith("$var "):
                p = s.split()
                full = ".".join(scope + [p[4]])
                if full in want:
                    name_to_code[full] = p[3]
            elif s.startswith("$enddefinitions"):
                break
        missing_sby = [n for n in want if n not in name_to_code]
        if missing_sby:
            raise KeyError(f"Missing SBY VCD signal(s) in {path}: {missing_sby[:5]}")
        c2n: Dict[str, List[str]] = {}
        for n, c in name_to_code.items():
            c2n.setdefault(c, []).append(n)
        vals = {n: 0 for n in sigs}
        steps: Dict[int, Dict[str, int]] = {}
        cur_t: Optional[int] = None
        for line in f:
            s = line.strip()
            if not s or s.startswith("$"):
                continue
            if s[0] == "#":
                if cur_t is not None and cur_t % 10 == 0:
                    steps[cur_t // 10] = dict(vals)
                cur_t = int(s[1:])
                continue
            if s[0] in ("0", "1", "x", "z", "X", "Z"):
                c = s[1:]
                v = 1 if s[0] == "1" else 0
                if c in c2n:
                    for n in c2n[c]:
                        vals[n] = v
            elif s[0] in ("b", "B"):
                bv, c = s[1:].split()
                if c in c2n:
                    iv = int(bv.replace("x", "0").replace("z", "0"), 2) if bv else 0
                    for n in c2n[c]:
                        vals[n] = iv
        if cur_t is not None and cur_t % 10 == 0:
            steps[cur_t // 10] = dict(vals)
    return [steps[k] for k in sorted(steps)]


def draw_wave_panel(
    d: ImageDraw.ImageDraw,
    box: Tuple[int, int, int, int],
    panel_title: str,
    cycles: List[int],
    tracks: List[dict],
    fonts: dict,
    markers: Optional[List[Tuple[int, str, Tuple[int, int, int]]]] = None,
    step_label: str = "CK",
):
    x0, y0, x1, y1 = box
    d.rectangle([x0, y0, x1, y1], fill=PANEL_BG, outline=BORDER, width=1)
    d.rectangle([x0, y0, x1, y0 + 28], fill=(24, 35, 58))
    d.line([(x0, y0 + 28), (x1, y0 + 28)], fill=BORDER, width=1)
    d.text((x0 + 12, y0 + 7), panel_title, fill=TXT_HI, font=fonts["b"])

    label_w = 205
    wx0 = x0 + label_w
    wx1 = x1 - 14
    n = len(cycles)
    cw = (wx1 - wx0) / max(n, 1)
    top_y = y0 + 62
    bot_y = y1 - 10
    row_h = (bot_y - top_y) / max(len(tracks), 1)

    # Cycle grid & axis labels
    tick_step = max(1, n // 16)
    for idx, cyc in enumerate(cycles):
        cx = wx0 + idx * cw
        d.line([(cx, top_y - 14), (cx, bot_y)], fill=GRID_COL, width=1)
        if idx % tick_step == 0:
            d.text((cx + 2, y0 + 31), f"{step_label}{cyc}", fill=TXT_MID, font=fonts["ms"])

    if markers:
        lane_ends = [-1e9, -1e9]
        for m_cyc, m_lbl, m_col in markers:
            if m_cyc in cycles:
                idx = cycles.index(m_cyc)
                cx = wx0 + idx * cw + cw * 0.5
                pw = len(m_lbl) * 6 + 8
                lane = 0 if cx >= lane_ends[0] else 1
                lane_ends[lane] = cx + pw + 4
                pill_y = (top_y - 16) if lane == 0 else (top_y - 31)
                d.line([(cx, pill_y + 13), (cx, bot_y)], fill=m_col, width=2)
                d.rectangle([cx + 2, pill_y, cx + pw, pill_y + 13], fill=m_col)
                d.text((cx + 5, pill_y + 1), m_lbl, fill=(10, 15, 28), font=fonts["ms"])

    for r_idx, tr in enumerate(tracks):
        ry = top_y + r_idx * row_h
        mid_y = ry + row_h * 0.5
        hi_y = ry + 4
        lo_y = ry + row_h - 4
        d.line([(x0 + 8, ry + row_h), (wx1, ry + row_h)], fill=(25, 34, 52), width=1)
        d.text((x0 + 12, mid_y - 6), tr["label"], fill=tr.get("label_col", TXT_HI), font=fonts["m"])
        vals = tr["vals"]
        col = tr.get("col", CYAN)
        kind = tr.get("kind", "bit")

        if kind == "clk":
            pts = []
            for i in range(n):
                cx = wx0 + i * cw
                pts.extend([(cx, lo_y), (cx, hi_y), (cx + cw * 0.5, hi_y), (cx + cw * 0.5, lo_y), (cx + cw, lo_y)])
            d.line(pts, fill=col, width=2)
        elif kind == "bit":
            pts = []
            for i, v in enumerate(vals):
                cx = wx0 + i * cw
                yv = hi_y if v else lo_y
                if i > 0 and (1 if vals[i - 1] else 0) != (1 if v else 0):
                    pts.append((cx, yv))
                pts.append((cx, yv))
                pts.append((cx + cw, yv))
            if pts:
                d.line(pts, fill=col, width=2)
            # Highlight active high pulses lightly
            for i, v in enumerate(vals):
                if v and tr.get("shade_hi", True):
                    cx = wx0 + i * cw
                    d.rectangle([cx + 1, hi_y + 1, cx + cw - 1, lo_y - 1], fill=(col[0] // 5, col[1] // 5, col[2] // 5))
                    d.line([(cx, hi_y), (cx + cw, hi_y)], fill=col, width=2)
        elif kind == "bus":
            fmt = tr.get("fmt", lambda v: f"{v:x}")
            col_fn = tr.get("col_fn", None)
            # Group contiguous identical formatted strings
            i = 0
            while i < n:
                s_val = fmt(vals[i])
                j = i + 1
                while j < n and fmt(vals[j]) == s_val:
                    j += 1
                bx0 = wx0 + i * cw
                bx1 = wx0 + j * cw
                bcol = col_fn(vals[i]) if col_fn else col
                is_idle = s_val in ("-", "NOP", "0x0", "0")
                fill_c = (24, 34, 54) if is_idle else (bcol[0] // 4, bcol[1] // 4, bcol[2] // 4)
                edge_c = TXT_LO if is_idle else bcol
                d.polygon(
                    [(bx0 + 2, mid_y), (bx0 + 6, hi_y), (bx1 - 6, hi_y), (bx1 - 2, mid_y), (bx1 - 6, lo_y), (bx0 + 6, lo_y)],
                    fill=fill_c,
                    outline=edge_c,
                )
                max_chars = max(0, int((bx1 - bx0 - 6) // 6))
                if max_chars >= 1 and s_val != "-":
                    txt = s_val[:max_chars]
                    d.text((bx0 + 4, mid_y - 5), txt, fill=TXT_HI if not is_idle else TXT_MID, font=fonts["ms"])
                i = j


# ---------------------------------------------------------------------------
# 1. UVM Architecture Diagram (dv/uvm/g4_uvm_tb.sv)
# ---------------------------------------------------------------------------
def render_dv01_uvm_arch(fonts: dict):
    W, H = 1440, 840
    im, d, top, bot = make_frame(
        W, H,
        "1. UVM 1.2 + SVA Verification Architecture (dv/uvm/g4_uvm_tb.sv)",
        "Top: tb_g2a_uvm | Direct virtual g2a_if drive from g2a_test -> DUT + DRAM + SVA -> g2a_monitor -> g2a_scoreboard",
        "Source: dv/uvm/g4_uvm_tb.sv, dv/sva/lpddr4_dfi_sva.sv, models/lpddr4_dram_model.v (QuestaSim 2025.2)",
        fonts,
    )

    def box(x0, y0, x1, y1, title, lines, col, bg=CARD_BG):
        d.rectangle([x0, y0, x1, y1], fill=bg, outline=col, width=2)
        d.rectangle([x0, y0, x1, y0 + 30], fill=(col[0] // 4, col[1] // 4, col[2] // 4))
        d.line([(x0, y0 + 30), (x1, y0 + 30)], fill=col, width=1)
        t_font = fonts["b"] if len(title) > 32 else fonts["h2"]
        d.text((x0 + 12, y0 + 8), title, fill=TXT_HI, font=t_font)
        cy = y0 + 42
        for ln in lines:
            d.text((x0 + 14, cy), ln, fill=TXT_MID, font=fonts["m"])
            cy += 21

    def arrow(x0, y0, x1, y1, col, label=""):
        d.line([(x0, y0), (x1, y1)], fill=col, width=2)
        # simple arrowhead
        if abs(x1 - x0) >= abs(y1 - y0):
            sgn = 1 if x1 > x0 else -1
            d.polygon([(x1, y1), (x1 - 9 * sgn, y1 - 5), (x1 - 9 * sgn, y1 + 5)], fill=col)
        else:
            sgn = 1 if y1 > y0 else -1
            d.polygon([(x1, y1), (x1 - 5, y1 - 9 * sgn), (x1 + 5, y1 - 9 * sgn)], fill=col)
        if label:
            mx, my = (x0 + x1) // 2, (y0 + y1) // 2
            if abs(x1 - x0) >= abs(y1 - y0):
                d.text((mx - len(label) * 3, my - 16), label, fill=col, font=fonts["ms"])
            else:
                d.text((mx + 8, my - 6), label, fill=col, font=fonts["ms"])

    # Outer tb_g2a_uvm frame
    d.rectangle([28, top + 6, W - 28, bot - 6], fill=PANEL_BG, outline=BORDER, width=2)
    d.text((44, top + 14), "module tb_g2a_uvm  (clk 100 MHz / 10 ns sim clock, +define+G4_UVM_PASS / INJECT_SVA_FAIL / INJECT_EARLY_BVALID)", fill=CYAN, font=fonts["b"])

    # Left: g2a_test (direct virtual interface drive)
    box(52, 130, 405, 425, "class g2a_test extends uvm_test", [
        "virtual g2a_if vif",
        "g2a_env env",
        "",
        "Tasks (direct vif stimulus):",
        " - apb_wr() / apb_rd()",
        " - drive_aw_only() / drive_w_only()",
        " - drive_aw_w() / drive_ar()",
        " - b_stall / r_stall backpressure",
        "",
        "Note: No separate uvm_driver",
        "or uvm_sequencer classes.",
    ], CYAN)

    # Center-Left: g2a_if
    box(465, 130, 915, 290, "interface g2a_if(input logic clk)", [
        "Reset: por_rst_n, warm_rst_n",
        "APB3:  psel, penable, pwrite, paddr, pwdata, prdata",
        "AXI4:  aw*, w*, b*, ar*, r* (ID_W=4, DATA_W=64)",
        "DFI:   dfi_cmd_valid, dfi_cmd[2:0], bank, row, col",
        "       dfi_wrdata_en/wrdata/strb, dfi_rddata*, dram_proto_err",
    ], TEAL)

    # Center: DUT lpddr4_mc_top
    box(465, 330, 915, 550, "DUT: lpddr4_mc_top (IP_VERSION=0x0002_0004)", [
        "POOL_LINES=4, CQ_DEPTH=4",
        "- lpddr4_apb_csr + lpddr4_addr_mapper",
        "- lpddr4_axi_v1_if (Registered AW/AR arbiter)",
        "- lpddr4_data_pool (4-slot + W2R byte-mask fwd)",
        "- lpddr4_bank_queue (8x4 metadata Qs)",
        "- lpddr4_scheduler (FR-FCFS + timeout T + wr_drain)",
        "- lpddr4_refresh_ctrl (REFab + REFpb) & timing_guard",
        "- lpddr4_dfi_v1_if",
    ], BLUE)

    # Bottom-Center: DRAM model + SVA
    box(465, 585, 680, 765, "lpddr4_dram_model", [
        "8-bank LPDDR4 model",
        "Tracks ACT/PRE/WR/RD",
        "REFab / REFpb bank state",
        "dram_proto_err",
    ], EMERALD)
    box(700, 585, 915, 765, "lpddr4_dfi_sva (SVA)", [
        "Concurrent assertions:",
        "- cmd_valid vs NOP",
        "- REFab / REFpb checks",
        "- DFI wr/rd protocol",
    ], ROSE)

    # Right: g2a_env -> g2a_monitor + g2a_scoreboard
    d.rectangle([975, 130, W - 52, 765], fill=(19, 28, 48), outline=PURPLE, width=2)
    d.text((990, 140), "class g2a_env extends uvm_env", fill=PURPLE, font=fonts["h2"])

    box(995, 185, W - 72, 375, "g2a_monitor extends uvm_monitor", [
        "Samples virtual g2a_if vif",
        "Checks B_STAB / R_STAB / protocol",
        "Analysis port: mon.ap",
        "Emits g2a_obs_item (AXI)",
        "Counts REFab / REFpb directly",
    ], AMBER)

    box(995, 425, W - 72, 745, "g2a_scoreboard extends uvm_scoreboard", [
        "uvm_analysis_imp sb.imp",
        "",
        "Embedded Components:",
        "1) mem_bytes (reference memory)",
        "   Checks RDATA, B_BEFORE_W7, RAW/WAR/WAW",
        "2) covergroup cg_axi (cp_dir, cp_bank,",
        "   cp_row) -> cg_cov = 100.00%",
        "",
        "Pass Run: sb_pass=79/79, uvm_err=0",
        "Neg Inject: 7 UVM_ERRORs caught",
    ], PURPLE)

    # Connections
    arrow(405, 210, 465, 210, CYAN, "vif drive")
    arrow(690, 290, 690, 330, TEAL, "AXI / APB")
    arrow(572, 550, 572, 585, EMERALD, "DFI")
    arrow(808, 550, 808, 585, ROSE, "dfi_cmd*")
    arrow(915, 210, 995, 210, AMBER, "vif obs")
    arrow(1185, 375, 1185, 425, PURPLE, "mon.ap -> sb.imp")

    # Negative injection note at bottom-left
    box(52, 470, 405, 765, "Negative Fault-Injection Hooks", [
        "1) +define+INJECT_SVA_FAIL:",
        "   Forces cmd_valid with NOP enc",
        "   -> lpddr4_dfi_sva catches 232",
        "   [SVA_FAIL][CONCURRENT] errors",
        "",
        "2) +define+INJECT_EARLY_BVALID:",
        "   Forces premature BVALID on vif",
        "   -> g2a_scoreboard/monitor catch",
        "   7 UVM_ERRORs ([B_BEFORE_W7],",
        "   [B_EARLY_UNEXP], [B_STAB])",
    ], ROSE)

    im.save(OUT_DIR / "dv_01_uvm_architecture.png", optimize=True)


# ---------------------------------------------------------------------------
# 2..7: Real VCD Waveform Views
# ---------------------------------------------------------------------------
def dfi_cmd_name(c: int) -> str:
    return {0: "NOP", 1: "ACT", 2: "PRE", 3: "PREA", 4: "RD", 5: "WR", 6: "REFAB", 7: "REFPB"}.get(c, f"C{c}")


def dfi_cmd_col(c: int) -> Tuple[int, int, int]:
    return {1: CYAN, 2: AMBER, 3: AMBER, 4: BLUE, 5: EMERALD, 6: PURPLE, 7: ROSE}.get(c, TXT_LO)


def render_dv02_axi_burst8(fonts: dict):
    b = "$rootio."
    sigs = [
        b+"s_axi_awvalid", b+"s_axi_awready", b+"s_axi_awid", b+"s_axi_awaddr",
        b+"s_axi_wvalid", b+"s_axi_wready", b+"s_axi_wlast", b+"s_axi_wdata",
        b+"s_axi_bvalid", b+"s_axi_bready", b+"s_axi_bresp",
        b+"s_axi_arvalid", b+"s_axi_arready", b+"s_axi_arid", b+"s_axi_araddr",
        b+"s_axi_rvalid", b+"s_axi_rready", b+"s_axi_rlast", b+"s_axi_rdata", b+"s_axi_rresp",
    ]
    s = sample_sim_vcd(TRACES_DIR / "axi_burst8.vcd", sigs, b + "clk", 190)

    W, H = 1500, 900
    im, d, top, bot = make_frame(
        W, H,
        "2. Real Simulation Waveform: AXI4 Burst-8 Write & Readback (Excerpt)",
        "Source: Verilator VCD (test_b2b_8plus8_bursts, pre-posedge sampled) | Excerpt showing 4 AW/W + 1 B and 4 AR + 2 RLAST",
        "Trace: axi_burst8.vcd | Window 1: CK 48..104 (WR + 1st B), Window 2: CK 123..183 (AR + 1st/2nd RLAST)",
        fonts,
    )

    c1 = list(range(48, 105))
    tr1 = [
        {"label": "clk", "kind": "clk", "vals": [0]*len(c1), "col": TXT_MID},
        {"label": "s_axi_awvalid", "kind": "bit", "vals": [s[i][b+"s_axi_awvalid"] for i in c1], "col": CYAN},
        {"label": "s_axi_awready", "kind": "bit", "vals": [s[i][b+"s_axi_awready"] for i in c1], "col": TEAL},
        {"label": "awaddr[31:0]", "kind": "bus", "vals": [s[i][b+"s_axi_awaddr"] if s[i][b+"s_axi_awvalid"] else -1 for i in c1], "fmt": lambda v: "-" if v < 0 else f"0x{v:04x}", "col": CYAN},
        {"label": "s_axi_wvalid", "kind": "bit", "vals": [s[i][b+"s_axi_wvalid"] for i in c1], "col": EMERALD},
        {"label": "s_axi_wready", "kind": "bit", "vals": [s[i][b+"s_axi_wready"] for i in c1], "col": BLUE},
        {"label": "s_axi_wlast", "kind": "bit", "vals": [s[i][b+"s_axi_wlast"] for i in c1], "col": AMBER},
        {"label": "wdata[7:0]", "kind": "bus", "vals": [s[i][b+"s_axi_wdata"] if s[i][b+"s_axi_wvalid"] else -1 for i in c1], "fmt": lambda v: "-" if v < 0 else f"{v & 0xff:02x}", "col": EMERALD},
        {"label": "s_axi_bvalid", "kind": "bit", "vals": [s[i][b+"s_axi_bvalid"] for i in c1], "col": PURPLE},
        {"label": "s_axi_bready", "kind": "bit", "vals": [s[i][b+"s_axi_bready"] for i in c1], "col": TXT_MID},
    ]
    draw_wave_panel(d, (20, top, W - 20, 465), "Write Channel Excerpt: 4x 8-beat AW/W -> 1st B Response (CK 48..104)", c1, tr1, fonts,
                    markers=[(49, "AW0", CYAN), (99, "B0", PURPLE)])

    c2 = list(range(123, 184))
    tr2 = [
        {"label": "clk", "kind": "clk", "vals": [0]*len(c2), "col": TXT_MID},
        {"label": "s_axi_arvalid", "kind": "bit", "vals": [s[i][b+"s_axi_arvalid"] for i in c2], "col": CYAN},
        {"label": "s_axi_arready", "kind": "bit", "vals": [s[i][b+"s_axi_arready"] for i in c2], "col": TEAL},
        {"label": "araddr[31:0]", "kind": "bus", "vals": [s[i][b+"s_axi_araddr"] if s[i][b+"s_axi_arvalid"] else -1 for i in c2], "fmt": lambda v: "-" if v < 0 else f"0x{v:04x}", "col": CYAN},
        {"label": "s_axi_rvalid", "kind": "bit", "vals": [s[i][b+"s_axi_rvalid"] for i in c2], "col": BLUE},
        {"label": "s_axi_rready", "kind": "bit", "vals": [s[i][b+"s_axi_rready"] for i in c2], "col": TXT_MID},
        {"label": "s_axi_rlast", "kind": "bit", "vals": [s[i][b+"s_axi_rlast"] for i in c2], "col": AMBER},
        {"label": "rdata[7:0]", "kind": "bus", "vals": [s[i][b+"s_axi_rdata"] if s[i][b+"s_axi_rvalid"] else -1 for i in c2], "fmt": lambda v: "-" if v < 0 else f"{v & 0xff:02x}", "col": BLUE},
        {"label": "rresp[1:0]", "kind": "bus", "vals": [s[i][b+"s_axi_rresp"] if s[i][b+"s_axi_rvalid"] else -1 for i in c2], "fmt": lambda v: "-" if v < 0 else ("OK" if v == 0 else f"E{v}"), "col": EMERALD},
    ]
    draw_wave_panel(d, (20, 480, W - 20, bot), "Read Channel Excerpt: 4x AR -> 1st & 2nd 8-beat R Bursts (CK 123..183)", c2, tr2, fonts,
                    markers=[(124, "AR0", CYAN), (171, "RLAST0", AMBER), (180, "RLAST1", AMBER)])

    im.save(OUT_DIR / "dv_02_wave_axi_burst8.png", optimize=True)


def render_dv03_backpressure(fonts: dict):
    b = "$rootio."
    sigs = [
        b+"s_axi_rvalid", b+"s_axi_rready", b+"s_axi_rlast", b+"s_axi_rid", b+"s_axi_rdata",
        b+"s_axi_bvalid", b+"s_axi_bready", b+"s_axi_bid", b+"s_axi_bresp",
    ]
    s = sample_sim_vcd(TRACES_DIR / "backpressure.vcd", sigs, b + "clk", 970)

    W, H = 1500, 820
    im, d, top, bot = make_frame(
        W, H,
        "3. Real Simulation Waveform: AXI4 R & B Backpressure Stall and Release",
        "Source: Verilator VCD (test_refab_under_long_axi_stall, pre-posedge sampled) | Both RREADY=0 and BREADY=0 stalls",
        "Trace: backpressure.vcd | Top: R stall release (CK 510..532), Bottom: B stall release (CK 945..966)",
        fonts,
    )

    c1 = list(range(510, 533))
    tr1 = [
        {"label": "clk", "kind": "clk", "vals": [0]*len(c1), "col": TXT_MID},
        {"label": "s_axi_rvalid", "kind": "bit", "vals": [s[i][b+"s_axi_rvalid"] for i in c1], "col": BLUE},
        {"label": "s_axi_rready", "kind": "bit", "vals": [s[i][b+"s_axi_rready"] for i in c1], "col": EMERALD},
        {"label": "s_axi_rlast", "kind": "bit", "vals": [s[i][b+"s_axi_rlast"] for i in c1], "col": AMBER},
        {"label": "rid[3:0]", "kind": "bus", "vals": [s[i][b+"s_axi_rid"] if s[i][b+"s_axi_rvalid"] else -1 for i in c1], "fmt": lambda v: "-" if v < 0 else f"ID{v}", "col": PURPLE},
        {"label": "rdata[63:0]", "kind": "bus", "vals": [s[i][b+"s_axi_rdata"] if s[i][b+"s_axi_rvalid"] else -1 for i in c1], "fmt": lambda v: "-" if v < 0 else f"{v:08x}", "col": CYAN},
    ]
    draw_wave_panel(d, (20, top, W - 20, 425), "Read Backpressure: rvalid=1 held with stable payload while rready=0 -> drains on release (CK 510..532)", c1, tr1, fonts,
                    markers=[(521, "RREADY=1", EMERALD), (528, "RLAST", AMBER)])

    c2 = list(range(945, 967))
    tr2 = [
        {"label": "clk", "kind": "clk", "vals": [0]*len(c2), "col": TXT_MID},
        {"label": "s_axi_bvalid", "kind": "bit", "vals": [s[i][b+"s_axi_bvalid"] for i in c2], "col": PURPLE},
        {"label": "s_axi_bready", "kind": "bit", "vals": [s[i][b+"s_axi_bready"] for i in c2], "col": EMERALD},
        {"label": "bid[3:0]", "kind": "bus", "vals": [s[i][b+"s_axi_bid"] if s[i][b+"s_axi_bvalid"] else -1 for i in c2], "fmt": lambda v: "-" if v < 0 else f"ID{v}", "col": CYAN},
        {"label": "bresp[1:0]", "kind": "bus", "vals": [s[i][b+"s_axi_bresp"] if s[i][b+"s_axi_bvalid"] else -1 for i in c2], "fmt": lambda v: "-" if v < 0 else ("OKAY" if v == 0 else f"E{v}"), "col": TEAL},
    ]
    draw_wave_panel(d, (20, 440, W - 20, bot), "Write Response Backpressure: bvalid=1 held with stable bid/bresp while bready=0 -> handshake at CK 960", c2, tr2, fonts,
                    markers=[(960, "B_HS", EMERALD)])

    im.save(OUT_DIR / "dv_03_wave_backpressure.png", optimize=True)


def render_dv04_multibank_sched(fonts: dict):
    b = "$rootio."
    sigs = [
        b+"obs_dfi_cmd_valid", b+"obs_dfi_cmd", b+"obs_dfi_bank", b+"obs_dfi_row", b+"obs_dfi_col",
        b+"obs_dfi_wrdata_en", b+"obs_dfi_rddata_valid",
    ]
    s = sample_sim_vcd(TRACES_DIR / "multibank_sched.vcd", sigs, b + "clk", 15666)

    W, H = 1500, 740
    im, d, top, bot = make_frame(
        W, H,
        "4. Real Simulation Waveform: Multi-Bank DFI Scheduling (ACT / PRE / WR / RD)",
        "Source: Verilator VCD (test_frfcfs_vs_fcfs_and_intrabank_fairness, CK 15616..15664, pre-posedge sampled)",
        "Trace: multibank_sched.vcd | Interleaved PRE B6, RD B1, PRE B3, ACT B6, ACT B3, WR B6 across banks",
        fonts,
    )

    c = list(range(15616, 15665))
    cmds = [s[i][b+"obs_dfi_cmd"] if s[i][b+"obs_dfi_cmd_valid"] else 0 for i in c]
    banks = [s[i][b+"obs_dfi_bank"] if s[i][b+"obs_dfi_cmd_valid"] else -1 for i in c]
    rows = [s[i][b+"obs_dfi_row"] if s[i][b+"obs_dfi_cmd_valid"] and s[i][b+"obs_dfi_cmd"] == 1 else -1 for i in c]
    cols = [s[i][b+"obs_dfi_col"] if s[i][b+"obs_dfi_cmd_valid"] and s[i][b+"obs_dfi_cmd"] in (4, 5) else -1 for i in c]

    tr = [
        {"label": "clk", "kind": "clk", "vals": [0]*len(c), "col": TXT_MID},
        {"label": "obs_dfi_cmd_valid", "kind": "bit", "vals": [s[i][b+"obs_dfi_cmd_valid"] for i in c], "col": CYAN},
        {"label": "dfi_cmd[2:0]", "kind": "bus", "vals": cmds, "fmt": dfi_cmd_name, "col_fn": dfi_cmd_col},
        {"label": "dfi_bank[2:0]", "kind": "bus", "vals": banks, "fmt": lambda v: "-" if v < 0 else f"B{v}", "col": PURPLE},
        {"label": "dfi_row[14:0]", "kind": "bus", "vals": rows, "fmt": lambda v: "-" if v < 0 else f"R{v}", "col": TEAL},
        {"label": "dfi_col[5:0]", "kind": "bus", "vals": cols, "fmt": lambda v: "-" if v < 0 else f"C{v}", "col": BLUE},
        {"label": "obs_dfi_wrdata_en", "kind": "bit", "vals": [s[i][b+"obs_dfi_wrdata_en"] for i in c], "col": EMERALD},
        {"label": "obs_dfi_rddata_valid", "kind": "bit", "vals": [s[i][b+"obs_dfi_rddata_valid"] for i in c], "col": BLUE},
    ]
    markers = [(i, f"{dfi_cmd_name(cmds[idx])} B{banks[idx]}", dfi_cmd_col(cmds[idx])) for idx, i in enumerate(c) if cmds[idx] != 0][:8]
    draw_wave_panel(d, (20, top, W - 20, bot), "DFI Command & Data Interleaving Across Banks 1, 3, 6 (CK 15616..15664)", c, tr, fonts, markers=markers)

    im.save(OUT_DIR / "dv_04_wave_multibank_sched.png", optimize=True)


def render_dv05_refpb_overlap(fonts: dict):
    b = "$rootio."
    sigs = [
        b+"obs_dfi_cmd_valid", b+"obs_dfi_cmd", b+"obs_dfi_bank",
        b+"obs_dfi_wrdata_en", b+"obs_dfi_rddata_valid", b+"obs_dram_proto_err",
    ]
    s = sample_sim_vcd(TRACES_DIR / "refpb_overlap.vcd", sigs, b + "clk", 235)

    W, H = 1500, 720
    im, d, top, bot = make_frame(
        W, H,
        "5. Real Simulation Waveform: Per-Bank Refresh (REFpb) Overlapping Active Banks",
        "Source: Verilator VCD (test_g3c_concurrent_other_bank_access_during_refpb, CK 166..226, pre-posedge sampled)",
        "Trace: refpb_overlap.vcd | REFpb on Bank 0 (CK 171) while WR B7 (CK 176) & RD B1/B2/B3 (CK 206/214/222) proceed",
        fonts,
    )

    c = list(range(166, 227))
    cmds = [s[i][b+"obs_dfi_cmd"] if s[i][b+"obs_dfi_cmd_valid"] else 0 for i in c]
    banks = [s[i][b+"obs_dfi_bank"] if s[i][b+"obs_dfi_cmd_valid"] else -1 for i in c]

    tr = [
        {"label": "clk", "kind": "clk", "vals": [0]*len(c), "col": TXT_MID},
        {"label": "obs_dfi_cmd_valid", "kind": "bit", "vals": [s[i][b+"obs_dfi_cmd_valid"] for i in c], "col": CYAN},
        {"label": "dfi_cmd[2:0]", "kind": "bus", "vals": cmds, "fmt": dfi_cmd_name, "col_fn": dfi_cmd_col},
        {"label": "dfi_bank[2:0]", "kind": "bus", "vals": banks, "fmt": lambda v: "-" if v < 0 else f"B{v}", "col": PURPLE},
        {"label": "obs_dfi_wrdata_en", "kind": "bit", "vals": [s[i][b+"obs_dfi_wrdata_en"] for i in c], "col": EMERALD},
        {"label": "obs_dfi_rddata_valid", "kind": "bit", "vals": [s[i][b+"obs_dfi_rddata_valid"] for i in c], "col": BLUE},
        {"label": "dram_proto_err", "kind": "bus", "vals": [s[i][b+"obs_dram_proto_err"] for i in c], "fmt": lambda v: f"{v}", "col": EMERALD},
    ]
    markers = [(i, f"{dfi_cmd_name(cmds[idx])} B{banks[idx]}", dfi_cmd_col(cmds[idx])) for idx, i in enumerate(c) if cmds[idx] != 0][:6]
    draw_wave_panel(d, (20, top, W - 20, bot), "Concurrent Non-Refreshed Bank Accesses During B0 REFpb Window (CK 166..226)", c, tr, fonts, markers=markers)

    im.save(OUT_DIR / "dv_05_wave_refpb_overlap.png", optimize=True)


def render_dv06_w2r_fwd(fonts: dict):
    b = "$rootio."
    # Include internal perf_ev_w2r_fwd from g2a_sim_top.u_dut
    perf_sig = "g2a_sim_top.u_dut.perf_ev_w2r_fwd"
    sigs = [
        b+"s_axi_awvalid", b+"s_axi_awready", b+"s_axi_wvalid", b+"s_axi_wstrb", b+"s_axi_wdata",
        b+"s_axi_arvalid", b+"s_axi_arready", b+"s_axi_rvalid", b+"s_axi_rlast", b+"s_axi_rdata",
        b+"obs_dfi_cmd_valid", b+"obs_dfi_cmd", perf_sig,
    ]
    s = sample_sim_vcd(TRACES_DIR / "w2r_fwd.vcd", sigs, b + "clk", 110)

    c = list(range(48, 93))
    fwd_cks = [i for i in c if s[i][perf_sig]]
    if not fwd_cks:
        raise ValueError("No perf_ev_w2r_fwd pulse found in w2r_fwd.vcd CK 48..92")
    W, H = 1500, 780
    im, d, top, bot = make_frame(
        W, H,
        "6. Real Simulation Waveform: Byte-Accurate W2R Forwarding (Partial Byte Masks)",
        "Source: Verilator VCD (test_g3d_newest_older_write_overlapping_masks, CK 48..92, pre-posedge sampled)",
        f"Trace: w2r_fwd.vcd | Partial WSTRB writes merge newest-older-write bytes; perf_ev_w2r_fwd fires at CK {fwd_cks[0]} without DFI RD",
        fonts,
    )

    cmds = [s[i][b+"obs_dfi_cmd"] if s[i][b+"obs_dfi_cmd_valid"] else 0 for i in c]
    tr = [
        {"label": "clk", "kind": "clk", "vals": [0]*len(c), "col": TXT_MID},
        {"label": "s_axi_awvalid", "kind": "bit", "vals": [s[i][b+"s_axi_awvalid"] for i in c], "col": CYAN},
        {"label": "s_axi_wvalid", "kind": "bit", "vals": [s[i][b+"s_axi_wvalid"] for i in c], "col": EMERALD},
        {"label": "wstrb[7:0]", "kind": "bus", "vals": [s[i][b+"s_axi_wstrb"] if s[i][b+"s_axi_wvalid"] else -1 for i in c], "fmt": lambda v: "-" if v < 0 else f"0x{v:02x}", "col": AMBER},
        {"label": "s_axi_arvalid", "kind": "bit", "vals": [s[i][b+"s_axi_arvalid"] for i in c], "col": PURPLE},
        {"label": "s_axi_arready", "kind": "bit", "vals": [s[i][b+"s_axi_arready"] for i in c], "col": TEAL},
        {"label": "perf_ev_w2r_fwd", "kind": "bit", "vals": [s[i][perf_sig] for i in c], "col": ROSE},
        {"label": "s_axi_rvalid", "kind": "bit", "vals": [s[i][b+"s_axi_rvalid"] for i in c], "col": BLUE},
        {"label": "s_axi_rlast", "kind": "bit", "vals": [s[i][b+"s_axi_rlast"] for i in c], "col": AMBER},
        {"label": "rdata[7:0]", "kind": "bus", "vals": [s[i][b+"s_axi_rdata"] if s[i][b+"s_axi_rvalid"] else -1 for i in c], "fmt": lambda v: "-" if v < 0 else f"{v & 0xff:02x}", "col": BLUE},
        {"label": "dfi_cmd[2:0]", "kind": "bus", "vals": cmds, "fmt": dfi_cmd_name, "col_fn": dfi_cmd_col},
    ]
    draw_wave_panel(d, (20, top, W - 20, bot), "Partial WSTRB Writes + Forwarded RDATA Response (CK 48..92)", c, tr, fonts,
                    markers=[(ck, "W2R_FWD", ROSE) for ck in fwd_cks])

    im.save(OUT_DIR / "dv_06_wave_w2r_fwd.png", optimize=True)


def render_dv07_axi_starvation_ab(fonts: dict):
    b = "$rootio."
    sigs = [
        b+"s_axi_awvalid", b+"s_axi_awready", b+"s_axi_arvalid", b+"s_axi_arready",
        b+"s_axi_rvalid", b+"s_axi_rready", b+"s_axi_rlast",
    ]
    sb = sample_sim_vcd(TRACES_DIR / "axi_starvation_before.vcd", sigs, b + "clk", 185)
    sa = sample_sim_vcd(TRACES_DIR / "axi_starvation_after.vcd", sigs, b + "clk", 185)

    W, H = 1500, 840
    im, d, top, bot = make_frame(
        W, H,
        "7. Real Simulation Waveform Comparison: AXI Admission Starvation (a81223d vs 4b56a4c)",
        "Source: Verilator VCDs (test_axi_adm_r_fill_rready_alt_starvation, same stimulus RREADY=1,0,1,0... & AWVALID=1, CK 104..180)",
        "Traces: axi_starvation_before.vcd (0 AW / 1189 AR) vs axi_starvation_after.vcd (138 AW / 138 AR, max_gap=1 opp)",
        fonts,
    )

    c = list(range(104, 181))
    def mk_tracks(s):
        return [
            {"label": "clk", "kind": "clk", "vals": [0]*len(c), "col": TXT_MID},
            {"label": "s_axi_rready", "kind": "bit", "vals": [s[i][b+"s_axi_rready"] for i in c], "col": TXT_MID},
            {"label": "s_axi_rlast", "kind": "bit", "vals": [s[i][b+"s_axi_rlast"] for i in c], "col": AMBER},
            {"label": "s_axi_awvalid", "kind": "bit", "vals": [s[i][b+"s_axi_awvalid"] for i in c], "col": CYAN},
            {"label": "s_axi_awready", "kind": "bit", "vals": [s[i][b+"s_axi_awready"] for i in c], "col": EMERALD},
            {"label": "s_axi_arvalid", "kind": "bit", "vals": [s[i][b+"s_axi_arvalid"] for i in c], "col": PURPLE},
            {"label": "s_axi_arready", "kind": "bit", "vals": [s[i][b+"s_axi_arready"] for i in c], "col": BLUE},
        ]

    draw_wave_panel(
        d, (20, top, W - 20, 430),
        "BEFORE (a81223d): arb_prefer_ar_q toggles every CK even while pool is full -> starves AW (0 AW / 1189 AR)",
        c, mk_tracks(sb), fonts,
        markers=[(110, "AR", BLUE), (126, "AR", BLUE), (142, "AR", BLUE), (158, "AR", BLUE), (174, "AR", BLUE)],
    )
    draw_wave_panel(
        d, (20, 444, W - 20, bot),
        "AFTER (4b56a4c / 9ba4d24): arb_prefer_ar_q holds across stalls & updates on grant/eligible idle (138 AW / 138 AR, max_gap=1 opp)",
        c, mk_tracks(sa), fonts,
        markers=[(110, "AW", EMERALD), (126, "AR", BLUE), (142, "AW", EMERALD), (158, "AR", BLUE)],
    )

    im.save(OUT_DIR / "dv_07_wave_axi_starvation_ab.png", optimize=True)


# ---------------------------------------------------------------------------
# 8. UVM Scoreboard & SVA / Early-B Negative Qualification
# ---------------------------------------------------------------------------
def render_dv08_uvm_sva_negative(fonts: dict):
    pass_txt = (ROOT / "reports" / "dv" / "g6_questa_pass1.log").read_text(errors="ignore")
    sva_txt = (ROOT / "reports" / "dv" / "g6_questa_sva_fail.log").read_text(errors="ignore")
    eb_txt = (ROOT / "reports" / "dv" / "g6_questa_early_bvalid_fail.log").read_text(errors="ignore")

    m_pass = re.search(r"sb_pass=(\d+)\s+exp_pass=(\d+).*?b_stall=(\d+)\s+r_stall=(\d+)\s+uvm_err=(\d+)\s+sva_fail=(\d+).*?cg_cov=([0-9.]+)", pass_txt)
    if not m_pass:
        raise ValueError("Failed to parse [G4_SUMMARY] from reports/dv/g6_questa_pass1.log")
    m_bins = re.search(r"wr=(\d+)\s+rd=(\d+)\s+b0_3=(\d+)\s+b4_7=(\d+)\s+row0=(\d+)\s+row1=(\d+)\s+refab=(\d+)\s+refpb=(\d+)", pass_txt)
    if not m_bins:
        raise ValueError("Failed to parse [G4_BINS] from reports/dv/g6_questa_pass1.log")
    if "# G4_UVM_PASS" not in [l.strip() for l in pass_txt.splitlines()]:
        raise ValueError("Expected '# G4_UVM_PASS' in reports/dv/g6_questa_pass1.log")

    sva_lines = [ln.strip() for ln in sva_txt.splitlines() if "[SVA_FAIL][CONCURRENT]" in ln]
    sva_cnt = len(sva_lines)
    m_sva_sum = re.search(r"\[G4_SUMMARY\].*sva_fail=(\d+).*", sva_txt)
    if not sva_lines or not m_sva_sum or "# G4_UVM_FAIL" not in [l.strip() for l in sva_txt.splitlines()]:
        raise ValueError("Failed to parse SVA fault-injection log reports/dv/g6_questa_sva_fail.log")
    if int(m_sva_sum.group(1)) != sva_cnt:
        raise ValueError(f"SVA count mismatch: lines={sva_cnt} summary={m_sva_sum.group(1)}")

    m_eb = re.search(r"sb_pass=(\d+)\s+exp_pass=(\d+)\s+sb_mismatch=(\d+)\s+mon_err=(\d+).*?uvm_err=(\d+)", eb_txt)
    if not m_eb or "# G4_UVM_FAIL" not in [l.strip() for l in eb_txt.splitlines()]:
        raise ValueError("Failed to parse early-BVALID log reports/dv/g6_questa_early_bvalid_fail.log")
    eb_id_counts = {
        tag: int(m.group(1))
        for tag in ("B_BEFORE_W7", "B_EARLY_UNEXP", "B_STAB")
        for m in [re.search(rf"# \[{tag}\]\s+(\d+)", eb_txt)]
        if m
    }
    if len(eb_id_counts) != 3:
        raise ValueError(f"Missing UVM_ERROR report ID counts in early-BVALID log: {eb_id_counts}")

    W, H = 1440, 780
    im, d, top, bot = make_frame(
        W, H,
        "8. QuestaSim 2025.2 UVM 1.2 + SVA Sign-Off & Negative Checker Qualification",
        "Sources: reports/dv/g6_questa_pass1.log, g6_questa_sva_fail.log, g6_questa_early_bvalid_fail.log (seed=202604)",
        "Negative fault-injection runs are isolated with cov_merge=EXCLUDE_NEGATIVE and never merged into functional pass counts",
        fonts,
    )

    # Left Card: Clean Pass Run
    lx0, ly0, lx1, ly1 = 28, top + 6, 706, bot - 6
    d.rectangle([lx0, ly0, lx1, ly1], fill=PANEL_BG, outline=EMERALD, width=2)
    d.rectangle([lx0, ly0, lx1, ly0 + 36], fill=(6, 78, 59))
    d.text((lx0 + 16, ly0 + 9), "Clean Functional Run (+define+G4_UVM_PASS) — G4_UVM_PASS", fill=TXT_HI, font=fonts["h2"])

    sb_p, exp_p, bst, rst, uerr, sfail, cgcov = m_pass.groups()
    wr, rd, b03, b47, r0, r1, rab, rpb = m_bins.groups()

    pass_metrics = [
        ("Scoreboard Matches", f"{sb_p} / {exp_p}", EMERALD),
        ("cg_axi (cp_dir, cp_bank, cp_row)", f"{cgcov}%", CYAN),
        ("UVM_ERROR / SVA Failures / DRAM Err", f"{uerr} / {sfail} / 0", EMERALD),
        ("AXI Stalls (b_stall / r_stall)", f"{bst} / {rst}", AMBER),
    ]
    cy = ly0 + 54
    for k, v, col in pass_metrics:
        d.rectangle([lx0 + 18, cy, lx1 - 18, cy + 44], fill=CARD_BG, outline=BORDER, width=1)
        d.text((lx0 + 30, cy + 14), k, fill=TXT_MID, font=fonts["b"])
        d.text((lx1 - 140, cy + 12), v, fill=col, font=fonts["h2"])
        cy += 54

    d.text((lx0 + 18, cy + 4), "Observed [G4_BINS] Distribution (79 AXI Txns & 31 Refresh Events):", fill=TXT_HI, font=fonts["b"])
    cy += 26
    bars = [
        ("Write txns (wr)", int(wr), 79, EMERALD),
        ("Read txns (rd)", int(rd), 79, BLUE),
        ("Banks 0..3 (b0_3)", int(b03), 79, CYAN),
        ("Banks 4..7 (b4_7)", int(b47), 79, TEAL),
        ("Row 0 (row0)", int(r0), 79, PURPLE),
        ("Row 1 (row1)", int(r1), 79, PURPLE),
        ("REFpb (refpb)", int(rpb), 31, AMBER),
        ("REFab (refab)", int(rab), 31, ROSE),
    ]
    for lbl, val, mx, col in bars:
        d.text((lx0 + 22, cy + 2), lbl, fill=TXT_MID, font=fonts["m"])
        bx0, bx1 = lx0 + 210, lx1 - 96
        d.rectangle([bx0, cy + 2, bx1, cy + 16], fill=(30, 41, 59))
        fw = int((bx1 - bx0) * min(1.0, val / max(mx, 1)))
        d.rectangle([bx0, cy + 2, bx0 + fw, cy + 16], fill=col)
        d.text((bx1 + 10, cy + 2), f"{val}/{mx}", fill=TXT_HI, font=fonts["mb"])
        cy += 24

    # Right Card: Negative Fault-Injection Runs
    rx0, ry0, rx1, ry1 = 734, top + 6, W - 28, bot - 6
    d.rectangle([rx0, ry0, rx1, ry1], fill=PANEL_BG, outline=ROSE, width=2)
    d.rectangle([rx0, ry0, rx1, ry0 + 36], fill=(127, 29, 29))
    d.text((rx0 + 16, ry0 + 9), "Negative Fault-Injection Qualification (cov_merge=EXCLUDE_NEGATIVE)", fill=TXT_HI, font=fonts["h2"])

    # Subcard 1: INJECT_SVA_FAIL
    d.rectangle([rx0 + 18, ry0 + 54, rx1 - 18, ry0 + 310], fill=CARD_BG, outline=ROSE, width=1)
    d.text((rx0 + 32, ry0 + 68), "NEG-SVA-01: +define+INJECT_SVA_FAIL -> G4_UVM_FAIL (CAUGHT)", fill=ROSE, font=fonts["h2"])
    d.text((rx0 + 32, ry0 + 98), f"Total [SVA_FAIL][CONCURRENT] triggers: {sva_cnt}", fill=TXT_HI, font=fonts["b"])
    d.text((rx0 + 32, ry0 + 122), "Assertion: cmd_valid with NOP encoding (non-vacuous concurrent check)", fill=TXT_MID, font=fonts["m"])
    d.text((rx0 + 32, ry0 + 150), "Parsed log excerpt (g6_questa_sva_fail.log):", fill=AMBER, font=fonts["b"])
    sva_excerpt = [
        sva_lines[0][:68],
        sva_lines[1][:68] if len(sva_lines) > 1 else sva_lines[0][:68],
        m_sva_sum.group(0).strip()[:68],
        "# G4_UVM_FAIL",
    ]
    for idx, ln in enumerate(sva_excerpt):
        d.text((rx0 + 38, ry0 + 174 + idx * 24), ln, fill=TXT_MID, font=fonts["m"])

    # Subcard 2: INJECT_EARLY_BVALID
    d.rectangle([rx0 + 18, ry0 + 332, rx1 - 18, ry1 - 18], fill=CARD_BG, outline=AMBER, width=1)
    eb_sb, eb_exp, eb_mis, eb_mon, eb_uvm = m_eb.groups()
    if sum(eb_id_counts.values()) != int(eb_uvm):
        raise ValueError(f"UVM_ERROR breakdown {eb_id_counts} != total {eb_uvm}")
    d.text((rx0 + 32, ry0 + 346), "NEG-UVM-01: +define+INJECT_EARLY_BVALID -> G4_UVM_FAIL (CAUGHT)", fill=AMBER, font=fonts["b"])
    d.text((rx0 + 32, ry0 + 376), f"Total UVM_ERRORs: {eb_uvm}  |  sb_mismatch={eb_mis}  |  mon_err={eb_mon}  |  sb_pass={eb_sb}/{eb_exp}", fill=TXT_HI, font=fonts["b"])
    d.text((rx0 + 32, ry0 + 404), "Parsed UVM Report ID counts (g6_questa_early_bvalid_fail.log):", fill=TXT_MID, font=fonts["b"])
    for idx, ln in enumerate([
        f" - [B_BEFORE_W7]   : {eb_id_counts['B_BEFORE_W7']} errors (Premature BVALID before final W beat)",
        f" - [B_EARLY_UNEXP] : {eb_id_counts['B_EARLY_UNEXP']} error  (First BVALID for unexpected BID)",
        f" - [B_STAB]        : {eb_id_counts['B_STAB']} errors (B payload changed while BVALID && !BREADY)",
        f" - Result          : G4_UVM_FAIL (UVM_ERROR={eb_uvm})",
    ]):
        d.text((rx0 + 38, ry0 + 432 + idx * 26), ln, fill=TXT_MID, font=fonts["m"])

    im.save(OUT_DIR / "dv_08_uvm_sva_negative.png", optimize=True)


# ---------------------------------------------------------------------------
# 9. Critical Reachable Scenario Bins Matrix (21/21 + 2/2 Negative)
# ---------------------------------------------------------------------------
def render_dv09_coverage_matrix(fonts: dict):
    txt = (ROOT / "reports" / "dv" / "g4_critical_bins.md").read_text(encoding="utf-8")
    func_rows = []
    neg_rows = []
    for line in txt.splitlines():
        if line.startswith("| `BIN-"):
            cols = [c.strip().strip("`") for c in line.split("|")[1:-1]]
            func_rows.append(cols)
        elif line.startswith("| `NEG-"):
            cols = [c.strip().strip("`") for c in line.split("|")[1:-1]]
            neg_rows.append(cols)

    if len(func_rows) != 21 or not all("HIT" in r[4] for r in func_rows):
        raise ValueError(f"Expected 21/21 HIT functional bins, got {len(func_rows)}")
    if len(neg_rows) != 2 or not all("HIT" in r[4] for r in neg_rows):
        raise ValueError(f"Expected 2/2 HIT negative checks, got {len(neg_rows)}")

    W, H = 1500, 960
    im, d, top, bot = make_frame(
        W, H,
        f"9. Critical Reachable Scenario Bins Matrix ({len(func_rows)}/{len(func_rows)} Functional + {len(neg_rows)}/{len(neg_rows)} Negative)",
        "Source: reports/dv/g4_critical_bins.md | Scenario/bin-based closure (distinct from RTL line/toggle closure)",
        "Note: 21/21 functional bins HIT after G6 AXI fairness fix (BIN-AXI-01); 2/2 negative checks isolated (EXCLUDE_NEGATIVE)",
        fonts,
    )

    y = top + 6
    headers = [("Bin ID", 130), ("Category", 130), ("Reachable Scenario", 620), ("Denom", 110), ("Status", 180), ("Source Log", 270)]
    x = 24
    d.rectangle([20, y, W - 20, y + 28], fill=(24, 35, 58), outline=BORDER)
    for h_txt, hw in headers:
        d.text((x + 6, y + 6), h_txt, fill=CYAN, font=fonts["b"])
        x += hw
    y += 30

    for idx, r in enumerate(func_rows):
        bg = CARD_BG if idx % 2 == 0 else PANEL_BG
        d.rectangle([20, y, W - 20, y + 29], fill=bg, outline=(30, 41, 59))
        x = 24
        bid, cat, scen, denom, stat, slog = r[0], r[1], r[2], r[3], r[4], r[5]
        vals = [
            (bid, 130, CYAN),
            (cat, 130, TXT_MID),
            (scen[:82] + ("..." if len(scen) > 82 else ""), 620, TXT_HI),
            (denom, 110, TXT_MID),
            ("HIT" if "HIT" in stat else stat, 180, EMERALD),
            (slog[:34], 270, TXT_MID),
        ]
        for val, hw, col in vals:
            d.text((x + 6, y + 7), val, fill=col, font=fonts["m"])
            x += hw
        y += 30

    y += 12
    d.rectangle([20, y, W - 20, y + 28], fill=(88, 28, 39), outline=ROSE)
    d.text((30, y + 6), "Negative Checker Qualification (cov_merge=EXCLUDE_NEGATIVE, NOT counted in 21/21 functional denominator)", fill=TXT_HI, font=fonts["b"])
    y += 30
    for r in neg_rows:
        d.rectangle([20, y, W - 20, y + 30], fill=(32, 20, 30), outline=ROSE)
        x = 24
        bid, cat, scen, denom, stat, slog = r[0], r[1], r[2], r[3], r[4], r[5]
        for val, hw, col in [
            (bid, 130, ROSE),
            (cat, 130, TXT_MID),
            (scen[:82], 620, TXT_HI),
            (denom, 110, TXT_MID),
            (stat, 180, AMBER),
            (slog[:34], 270, TXT_MID),
        ]:
            d.text((x + 6, y + 7), val, fill=col, font=fonts["m"])
            x += hw
        y += 32

    im.save(OUT_DIR / "dv_09_coverage_matrix.png", optimize=True)


# ---------------------------------------------------------------------------
# 10. Mutation Kill Chart (5/5)
# ---------------------------------------------------------------------------
def render_dv10_mutation_chart(fonts: dict):
    txt = (ROOT / "reports" / "dv" / "g6_g4_mutation_summary.md").read_text(encoding="utf-8")
    rows = []
    for line in txt.splitlines():
        if line.startswith("| ") and ("KILLED" in line or "PASS" in line) and "`" in line:
            cols = [c.strip() for c in line.split("|")[1:-1]]
            rows.append(cols)

    if len(rows) != 6 or "PASS" not in rows[0][3] or not all("KILLED (rc=2)" in r[3].replace("*", "") for r in rows[1:]):
        raise ValueError(f"Expected 1 baseline PASS + 5 KILLED (rc=2) mutants, got {len(rows)} rows")

    W, H = 1440, 680
    im, d, top, bot = make_frame(
        W, H,
        "10. Mutation Testing Kill Matrix (5/5 Mutants Killed on v2.0 RTL)",
        "Source: reports/dv/g6_g4_mutation_summary.md | Exact same v2.0 RTL (IP_VERSION=0x0002_0004, seed=202604)",
        "Each mutant must compile, execute Cocotb tests, exit nonzero (MUT_RC!=0), and match its target checker regex",
        fonts,
    )

    y = top + 16
    for idx, r in enumerate(rows):
        num = r[0]
        var = re.sub(r"\s+", " ", r[1].replace("`", "")).strip()
        mk = re.sub(r"\s+", " ", r[2].replace("`", "")).strip()
        killed = re.sub(r"\s+", " ", r[4].replace("`", "")).strip()
        is_base = (num == "-")
        col = EMERALD if is_base else ROSE
        rc_col = CYAN if is_base else EMERALD
        d.rectangle([28, y, W - 28, y + 74], fill=CARD_BG, outline=BORDER, width=1)
        d.rectangle([28, y, 42, y + 74], fill=col)
        d.text((58, y + 12), f"{'BASELINE' if is_base else 'MUTANT #' + num}: {var}", fill=TXT_HI, font=fonts["h2"])
        d.text((58, y + 40), f"Suite: {mk}  |  Checker: {killed[:98]}", fill=TXT_MID, font=fonts["m"])
        badge = "PASS (13/13)" if is_base else "KILLED (rc=2)"
        d.rectangle([W - 220, y + 18, W - 46, y + 54], fill=(16, 65, 50) if not is_base else (20, 60, 90), outline=rc_col, width=2)
        d.text((W - 200, y + 26), badge, fill=TXT_HI, font=fonts["b"])
        y += 88

    im.save(OUT_DIR / "dv_10_mutation_kill_chart.png", optimize=True)


# ---------------------------------------------------------------------------
# 11. Formal Cover VCD Waveforms (v1_credit + v2_refpb)
# ---------------------------------------------------------------------------
def render_dv11_formal_cover(fonts: dict):
    s1 = sample_sby_vcd(
        FORMAL_DIR / "v1_credit_cover" / "engine_0" / "trace4.vcd",
        [
            "v1_credit_formal.alloc_fire", "v1_credit_formal.alloc_slot", "v1_credit_formal.alloc_is_wr",
            "v1_credit_formal.free_wr_fire", "v1_credit_formal.free_wr_slot_in",
            "v1_credit_formal.free_rd_fire", "v1_credit_formal.free_rd_slot_in",
        ],
    )
    s2 = sample_sby_vcd(
        FORMAL_DIR / "v2_refpb_cover" / "engine_0" / "trace2.vcd",
        [
            "v2_refpb_formal.cmd_fire", "v2_refpb_formal.cmd_type", "v2_refpb_formal.cmd_bank",
            "v2_refpb_formal.bank_open", "v2_refpb_formal.perf_ev_refpb", "v2_refpb_formal.ref_busy",
        ],
    )

    W, H = 1500, 820
    im, d, top, bot = make_frame(
        W, H,
        "11. Real Formal Cover VCD Witnesses (SymbiYosys + Bitwuzla)",
        "Sources: v1_credit_cover/engine_0/trace4.vcd (simultaneous alloc+free_wr+free_rd) & v2_refpb_cover/engine_0/trace2.vcd",
        "Note: Formal traces use integer BMC/cover step indices (S0, S1, ...) from signed-off SBY runs",
        fonts,
    )

    c1 = list(range(max(0, len(s1) - 1)))
    tr1 = [
        {"label": "alloc_fire", "kind": "bit", "vals": [s1[i]["v1_credit_formal.alloc_fire"] for i in c1], "col": CYAN},
        {"label": "alloc_slot[1:0]", "kind": "bus", "vals": [s1[i]["v1_credit_formal.alloc_slot"] if s1[i]["v1_credit_formal.alloc_fire"] else -1 for i in c1], "fmt": lambda v: "-" if v < 0 else f"S{v}", "col": CYAN},
        {"label": "free_wr_fire", "kind": "bit", "vals": [s1[i]["v1_credit_formal.free_wr_fire"] for i in c1], "col": EMERALD},
        {"label": "free_wr_slot[1:0]", "kind": "bus", "vals": [s1[i]["v1_credit_formal.free_wr_slot_in"] if s1[i]["v1_credit_formal.free_wr_fire"] else -1 for i in c1], "fmt": lambda v: "-" if v < 0 else f"S{v}", "col": EMERALD},
        {"label": "free_rd_fire", "kind": "bit", "vals": [s1[i]["v1_credit_formal.free_rd_fire"] for i in c1], "col": PURPLE},
        {"label": "free_rd_slot[1:0]", "kind": "bus", "vals": [s1[i]["v1_credit_formal.free_rd_slot_in"] if s1[i]["v1_credit_formal.free_rd_fire"] else -1 for i in c1], "fmt": lambda v: "-" if v < 0 else f"S{v}", "col": PURPLE},
    ]
    draw_wave_panel(d, (20, top, W - 20, 405), "v1_credit_cover (trace4.vcd): Simultaneous alloc(slot 2) + free_wr(slot 0) + free_rd(slot 1) at Step 3", c1, tr1, fonts,
                    markers=[(3, "SIMUL_3", AMBER)], step_label="S")

    c2 = list(range(max(0, len(s2) - 1)))
    def fcmd(v):
        return {0: "-", 1: "ACT", 2: "PRE", 3: "WR", 4: "RD", 5: "RW", 6: "REFAB", 7: "REFPB"}.get(v, f"T{v}")
    def fcol(v):
        return {1: CYAN, 5: EMERALD, 7: ROSE}.get(v, BLUE)
    cmds2 = [s2[i]["v2_refpb_formal.cmd_type"] if s2[i]["v2_refpb_formal.cmd_fire"] else 0 for i in c2]
    banks2 = [s2[i]["v2_refpb_formal.cmd_bank"] if s2[i]["v2_refpb_formal.cmd_fire"] else -1 for i in c2]
    tr2 = [
        {"label": "cmd_fire", "kind": "bit", "vals": [s2[i]["v2_refpb_formal.cmd_fire"] for i in c2], "col": CYAN},
        {"label": "cmd_type[2:0]", "kind": "bus", "vals": cmds2, "fmt": fcmd, "col_fn": fcol},
        {"label": "cmd_bank[2:0]", "kind": "bus", "vals": banks2, "fmt": lambda v: "-" if v < 0 else f"B{v}", "col": PURPLE},
        {"label": "bank_open[7:0]", "kind": "bus", "vals": [s2[i]["v2_refpb_formal.bank_open"] for i in c2], "fmt": lambda v: f"0x{v:02x}", "col": TEAL},
        {"label": "perf_ev_refpb", "kind": "bit", "vals": [s2[i]["v2_refpb_formal.perf_ev_refpb"] for i in c2], "col": ROSE},
        {"label": "ref_busy", "kind": "bit", "vals": [s2[i]["v2_refpb_formal.ref_busy"] for i in c2], "col": AMBER},
    ]
    draw_wave_panel(d, (20, 420, W - 20, bot), "v2_refpb_cover (trace2.vcd): Two REFPB Refreshes (B0 @ S9, B1 @ S18) with Banks 3,6,7 Open", c2, tr2, fonts,
                    markers=[(9, "REFPB B0", ROSE), (18, "REFPB B1", ROSE)], step_label="S")

    im.save(OUT_DIR / "dv_11_formal_cover_vcd.png", optimize=True)


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    fonts = load_fonts()
    render_dv01_uvm_arch(fonts)
    render_dv02_axi_burst8(fonts)
    render_dv03_backpressure(fonts)
    render_dv04_multibank_sched(fonts)
    render_dv05_refpb_overlap(fonts)
    render_dv06_w2r_fwd(fonts)
    render_dv07_axi_starvation_ab(fonts)
    render_dv08_uvm_sva_negative(fonts)
    render_dv09_coverage_matrix(fonts)
    render_dv10_mutation_chart(fonts)
    render_dv11_formal_cover(fonts)
    print(f"ALL_11_DV_VIEWS_RENDERED_OK -> {OUT_DIR}")


if __name__ == "__main__":
    main()
