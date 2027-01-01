#!/usr/bin/env python3
"""Render 6 clean, high-readability RTL architectural diagrams grounded in rtl/*.v.

Outputs (under docs/images/):
  - rtl_01_architecture.png   (lpddr4_mc_top 10-module architecture & interfaces)
  - rtl_05_axi_arbitration.png (lpddr4_axi_v1_if AW/AR registered turn & anti-starvation)
  - rtl_06_data_pool.png       (lpddr4_data_pool 4 slots, age_q hazards, 8 bank queues)
  - rtl_07_scheduler.png       (lpddr4_scheduler priority, FCFS/FR-FCFS, hit_cap RR, wr_drain)
  - rtl_08_refresh_timing.png  (lpddr4_refresh_ctrl REFab/REFpb + lpddr4_timing_guard)
  - rtl_09_w2r_forwarding.png  (lpddr4_data_pool W1 0..47 + W2 16..63 byte-accurate W2R fwd)
"""
from __future__ import annotations

import argparse
import pathlib
from typing import List, Tuple
from PIL import Image, ImageDraw, ImageFont

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / "docs" / "images"

# Shared Palette (matches DV & Layout Galleries)
BG = (15, 23, 42)
CARD_BG = (22, 33, 55)
PANEL_BG = (17, 24, 39)
BORDER = (71, 85, 105)
TXT_HI = (248, 250, 252)
TXT_MID = (203, 213, 225)
TXT_LO = (100, 116, 139)

CYAN = (56, 189, 248)
EMERALD = (16, 185, 129)
AMBER = (251, 191, 36)
ROSE = (244, 63, 94)
PURPLE = (168, 85, 247)
BLUE = (59, 130, 246)
TEAL = (45, 212, 191)


def load_fonts():
    candidates = [
        (
            "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
        ),
        (
            "C:/Windows/Fonts/arialbd.ttf",
            "C:/Windows/Fonts/arial.ttf",
            "C:/Windows/Fonts/consola.ttf",
        ),
    ]
    for bp, rp, mp in candidates:
        if pathlib.Path(bp).exists():
            return {
                "h1": ImageFont.truetype(bp, 26),
                "h2": ImageFont.truetype(bp, 18),
                "sub": ImageFont.truetype(rp, 15),
                "b": ImageFont.truetype(bp, 16),
                "r": ImageFont.truetype(rp, 16),
                "m": ImageFont.truetype(mp, 15),
                "lbl": ImageFont.truetype(bp, 13),
            }
    d = ImageFont.load_default()
    return {k: d for k in ("h1", "h2", "sub", "b", "r", "m", "lbl")}


def make_frame(w: int, h: int, title: str, subtitle: str, footer: str, fonts: dict):
    im = Image.new("RGB", (w, h), BG)
    d = ImageDraw.Draw(im)
    d.rectangle([0, 0, w - 1, h - 1], outline=BORDER, width=2)
    d.rectangle([0, 0, w - 1, 72], fill=(11, 18, 32))
    d.line([(0, 72), (w, 72)], fill=BORDER, width=1)
    d.text((24, 10), title, fill=TXT_HI, font=fonts["h1"])
    d.text((24, 43), subtitle, fill=TXT_MID, font=fonts["sub"])
    d.rectangle([0, h - 38, w - 1, h - 1], fill=(11, 18, 32))
    d.line([(0, h - 38), (w, h - 38)], fill=BORDER, width=1)
    d.text((24, h - 27), footer, fill=TXT_MID, font=fonts["m"])
    return im, d, 84, h - 48


def draw_box(
    d: ImageDraw.ImageDraw,
    x0: int,
    y0: int,
    x1: int,
    y1: int,
    title: str,
    lines: List[str],
    col: Tuple[int, int, int],
    fonts: dict,
    bg=CARD_BG,
    lh: int = 26,
):
    d.rectangle([x0, y0, x1, y1], fill=bg, outline=col, width=2)
    d.rectangle([x0, y0, x1, y0 + 34], fill=(col[0] // 4, col[1] // 4, col[2] // 4))
    d.line([(x0, y0 + 34), (x1, y0 + 34)], fill=col, width=1)
    d.text((x0 + 12, y0 + 7), title, fill=TXT_HI, font=fonts["h2"])
    cy = y0 + 44
    for ln in lines:
        if cy + 16 > y1 - 4:
            raise ValueError(f'Text overflows {title}: {ln}')
        if ln == "":
            cy += lh // 2
            continue
        is_hl = ln.startswith("!")
        txt = ln[1:] if is_hl else ln
        d.text((x0 + 12, cy), txt, fill=AMBER if is_hl else TXT_MID, font=fonts["r"])
        cy += lh


def draw_arrow(
    d: ImageDraw.ImageDraw,
    x0: int,
    y0: int,
    x1: int,
    y1: int,
    col: Tuple[int, int, int],
    fonts: dict,
    label: str = "",
    lx: int = 0,
    ly: int = 0,
):
    d.line([(x0, y0), (x1, y1)], fill=col, width=3)
    if abs(x1 - x0) >= abs(y1 - y0):
        sgn = 1 if x1 > x0 else -1
        d.polygon([(x1, y1), (x1 - 10 * sgn, y1 - 6), (x1 - 10 * sgn, y1 + 6)], fill=col)
    else:
        sgn = 1 if y1 > y0 else -1
        d.polygon([(x1, y1), (x1 - 6, y1 - 10 * sgn), (x1 + 6, y1 - 10 * sgn)], fill=col)
    if label:
        mx = (x0 + x1) // 2 + lx
        my = (y0 + y1) // 2 + ly
        d.text((mx, my), label, fill=col, font=fonts["lbl"])


def draw_dff(
    d: ImageDraw.ImageDraw,
    x0: int,
    y0: int,
    x1: int,
    y1: int,
    name: str,
    sub: str,
    col: Tuple[int, int, int],
    fonts: dict,
):
    """Draw a D-Flip-Flop / Register symbol with a clock triangle."""
    d.rectangle([x0, y0, x1, y1], fill=CARD_BG, outline=col, width=2)
    d.rectangle([x0, y0, x1, y0 + 28], fill=(col[0] // 4, col[1] // 4, col[2] // 4))
    d.line([(x0, y0 + 28), (x1, y0 + 28)], fill=col, width=1)
    d.text((x0 + 10, y0 + 5), f"REG: {name}", fill=TXT_HI, font=fonts["b"])
    cy = y0 + 36
    for ln in sub.splitlines():
        d.text((x0 + 10, cy), ln, fill=TXT_MID, font=fonts["r"])
        cy += 22
    clk_y = y1 - 14
    d.polygon([(x0, clk_y - 7), (x0 + 11, clk_y), (x0, clk_y + 7)], outline=col, fill=(col[0] // 3, col[1] // 3, col[2] // 3))


def draw_mux(
    d: ImageDraw.ImageDraw,
    x0: int,
    y0: int,
    x1: int,
    y1: int,
    label: str,
    col: Tuple[int, int, int],
    fonts: dict,
):
    """Draw a trapezoid Mux symbol (wider on left inputs, narrower on right output)."""
    inset = max(14, (y1 - y0) // 6)
    pts = [(x0, y0), (x1, y0 + inset), (x1, y1 - inset), (x0, y1)]
    d.polygon(pts, fill=(col[0] // 4, col[1] // 4, col[2] // 4), outline=col)
    d.line(pts + [pts[0]], fill=col, width=2)
    lines = label.splitlines()
    ty = (y0 + y1) // 2 - len(lines) * 10
    for ln in lines:
        d.text((x0 + 14, ty), ln, fill=TXT_HI, font=fonts["b"])
        ty += 22


def draw_fifo(
    d: ImageDraw.ImageDraw,
    x0: int,
    y0: int,
    x1: int,
    y1: int,
    title: str,
    slots: List[str],
    col: Tuple[int, int, int],
    fonts: dict,
):
    """Draw a segmented FIFO / Queue / Timer bank block."""
    d.rectangle([x0, y0, x1, y1], fill=CARD_BG, outline=col, width=2)
    d.rectangle([x0, y0, x1, y0 + 30], fill=(col[0] // 4, col[1] // 4, col[2] // 4))
    d.line([(x0, y0 + 30), (x1, y0 + 30)], fill=col, width=1)
    d.text((x0 + 10, y0 + 6), title, fill=TXT_HI, font=fonts["b"])
    n = len(slots)
    sh = (y1 - (y0 + 32)) / max(n, 1)
    for i, s in enumerate(slots):
        sy = int(y0 + 32 + i * sh)
        if i > 0:
            d.line([(x0 + 4, sy), (x1 - 4, sy)], fill=BORDER, width=1)
        d.text((x0 + 10, sy + max(4, int(sh // 2) - 9)), s, fill=TXT_MID, font=fonts["m"])


def draw_wire(d: ImageDraw.ImageDraw, pts: List[Tuple[int, int]], col: Tuple[int, int, int], arrow_end: bool = True):
    for i in range(len(pts) - 1):
        d.line([pts[i], pts[i + 1]], fill=col, width=3)
    if arrow_end and len(pts) >= 2:
        x0, y0 = pts[-2]
        x1, y1 = pts[-1]
        if abs(x1 - x0) >= abs(y1 - y0):
            sgn = 1 if x1 > x0 else -1
            d.polygon([(x1, y1), (x1 - 10 * sgn, y1 - 6), (x1 - 10 * sgn, y1 + 6)], fill=col)
        else:
            sgn = 1 if y1 > y0 else -1
            d.polygon([(x1, y1), (x1 - 6, y1 - 10 * sgn), (x1 + 6, y1 - 10 * sgn)], fill=col)


# ---------------------------------------------------------------------------
# 1. Top-Level Architecture (rtl/lpddr4_mc_top.v)
# ---------------------------------------------------------------------------
def render_rtl01(fonts: dict):
    W, H = 1480, 880
    im, d, top, bot = make_frame(
        W, H,
        "1. LPDDR4 Controller Top-Level Architecture (lpddr4_mc_top)",
        "10 Synthesizable Verilog-2005 Modules | IP_VERSION = 32'h0002_0004 | p4_c4 (POOL_LINES=4, CQ_DEPTH=4)",
        "Source: rtl/lpddr4_mc_top.v | DFI-style 1:1 backend | 1 GiB logical x32 lockstep (8 banks)",
        fonts,
    )
    d.rectangle([20, top, W - 20, bot], fill=PANEL_BG, outline=BORDER, width=2)
    d.text((36, top + 10), "clk, por_rst_n, warm_rst_n  |  Post-reset Init FSM: INIT_PREA -> INIT_WAIT(tRP) -> INIT_DONE", fill=CYAN, font=fonts["b"])

    # Left column: AXI IF, APB CSR, Addr Mapper
    draw_box(d, 36, 130, 390, 385, "lpddr4_axi_v1_if (AXI4 Slave)", [
        "64-bit DATA, 32-bit ADDR, 4-bit ID",
        "Registered turn arb_prefer_ar_q",
        "Dual retire: free_wr + free_rd",
        "1-256 beat SLVERR handling",
    ], CYAN, fonts)

    draw_box(d, 36, 425, 390, 625, "lpddr4_apb_csr (APB3 CSRs)", [
        "Lockable CSRs (0x000..0x06C)",
        "Pre-lock min_tREFI & min_pb_period",
        "Warm-reset config retention",
    ], PURPLE, fonts)

    draw_box(d, 36, 665, 390, 810, "lpddr4_addr_mapper", [
        "4 modes map bits [29:6] to bank, row, col",
        "8 banks (3b), 32K rows (15b), 64 cols",
    ], TEAL, fonts)

    # Center column: Data Pool + Bank Queue
    draw_box(d, 490, 130, 910, 445, "lpddr4_data_pool (4x64B Pool)", [
        "Reserve one slot on admission",
        "4x4 age_q exact global age matrix",
        "Global RAW / WAR / WAW + same-ID block",
        "Byte-accurate W2R forwarding (64B)",
        "Oldest ready B / R response selectors",
    ], EMERALD, fonts)

    draw_box(d, 490, 520, 910, 745, "lpddr4_bank_queue (8x4 Qs)", [
        "8 per-bank FIFO queues (CQ_DEPTH=4)",
        "Stores 2-bit pool slot indices only",
        "Enqueues ready WR / non-fwd RD",
        "Dequeues & compacts on cas_deq_fire",
    ], PURPLE, fonts)

    # Right column: Scheduler, Timing+Refresh, DFI IF
    draw_box(d, 1020, 130, 1444, 370, "lpddr4_scheduler", [
        "Priority: Init > REF > CAS > ACT > PRE",
        "FCFS / FR-FCFS + hit_cap + 8-bank RR",
        "G3a timeout T & G3b write-drain",
        "!Registered command issue (cmd_fire)",
    ], BLUE, fonts)

    draw_box(d, 1020, 420, 1444, 600, "timing_guard & refresh_ctrl", [
        "10- and 12-bit timers drive can_*",
        "REFab & round-robin REFpb (0..7)",
        "Exports bank_open & ref_req_*",
    ], ROSE, fonts)

    draw_box(d, 1020, 650, 1444, 810, "lpddr4_dfi_v1_if (DFI-style 1:1)", [
        "dfi_cmd_valid, cmd, bank, row, col",
        "64-bit beats and read/write slot FIFOs",
    ], TEAL, fonts)

    # Clean non-overlapping arrows in 100px+ gaps
    draw_arrow(d, 390, 215, 490, 215, CYAN, fonts, "alloc / w_beat", -44, -20)
    draw_arrow(d, 490, 305, 390, 305, EMERALD, fonts, "b_rsp / r_rsp", -40, 8)
    d.line([(390, 346), (407, 346), (407, 698)], fill=CYAN, width=3)
    draw_arrow(d, 407, 698, 390, 698, CYAN, fonts)
    d.text((256, 389), "alloc_addr[29:0]", fill=CYAN, font=fonts["lbl"])
    draw_arrow(d, 213, 625, 213, 665, PURPLE, fonts, "map_sel", 10, -8)
    d.line([(390, 740), (440, 740)], fill=TEAL, width=3)
    d.line([(440, 740), (440, 385)], fill=TEAL, width=3)
    draw_arrow(d, 440, 385, 490, 385, TEAL, fonts, "B/R/C", -42, -20)

    draw_arrow(d, 700, 445, 700, 520, EMERALD, fonts, "enq_fire / slot", 10, -8)
    draw_arrow(d, 910, 225, 1020, 225, EMERALD, fonts, "slot_* / age_q", -46, -20)
    d.line([(910, 600), (965, 600)], fill=PURPLE, width=3)
    d.line([(965, 600), (965, 315)], fill=PURPLE, width=3)
    draw_arrow(d, 965, 315, 1020, 315, PURPLE, fonts, "bq_valid", -50, -22)

    # cmd_fire FROM scheduler TO timing_guard/refresh_ctrl AND dfi_v1_if
    draw_arrow(d, 1170, 420, 1170, 370, TEAL, fonts, "can_* / ref_req", -96, -8)
    draw_arrow(d, 1300, 370, 1300, 420, BLUE, fonts, "cmd_fire", 8, -8)
    # cmd_fire routed cleanly along right side from scheduler to dfi_v1_if
    d.line([(1444, 340), (1460, 340)], fill=BLUE, width=3)
    d.line([(1460, 340), (1460, 690)], fill=BLUE, width=3)
    draw_arrow(d, 1460, 690, 1444, 690, BLUE, fonts)
    d.text((1350, 622), "cmd_fire -> DFI", fill=BLUE, font=fonts["lbl"])

    # Beat transfers bypass the command queues.
    d.line([(861,445), (861,480), (920,480), (920,762)], fill=TEAL, width=3)
    draw_arrow(d, 920, 762, 1020, 762, TEAL, fonts)
    draw_arrow(d, 861, 480, 861, 445, TEAL, fonts)
    d.text((941, 770), "RD / WR", fill=TEAL, font=fonts["lbl"])

    im.save(OUT_DIR / "rtl_01_architecture.png", optimize=True)


# ---------------------------------------------------------------------------
# 5. AXI Arbitration & Anti-Starvation (rtl/lpddr4_axi_v1_if.v)
# ---------------------------------------------------------------------------
def render_rtl05(fonts: dict):
    W, H = 1480, 860
    im, d, top, bot = make_frame(
        W, H,
        "5. AXI4 Admission Arbitration & Anti-Starvation (lpddr4_axi_v1_if)",
        "Combinational READY from Registered Turn (arb_prefer_ar_q) + Credit + Dual Retire",
        "Source: rtl/lpddr4_axi_v1_if.v (4b56a4c fix) | Holds turn across pool_has_free == 0 stalls (max_gap = 1 opp)",
        fonts,
    )

    # Left: AW & AR Credit/FIFO Eligibility + Contract + Before/After
    draw_box(d, 28, top + 12, 370, 275, "AW Credit & Contract", [
        "aw_can = (aw_w_cnt < 4) &",
        "         (berr_cnt < 4) & pool_has_free",
        "Allocation checks on handshake",
        "  AWLEN==7, AWSIZE==3, INCR",
        "  Locked, aligned, address < 1 GiB",
    ], CYAN, fonts, lh=25)

    draw_box(d, 28, 310, 370, 540, "AR Credit & Contract", [
        "ar_can = (rerr_cnt < 4) & pool_has_free",
        "Allocation checks on handshake",
        "  ARLEN==7, ARSIZE==3, INCR",
        "  Locked, aligned, address < 1 GiB",
    ], BLUE, fonts, lh=25)

    draw_box(d, 28, 575, 370, 795, "Periodic RREADY test", [
        "a81223d: turn toggled when full",
        "!0 AW / 1189 AR admitted",
        "4b56a4c: 138 AW / 138 AR (gap<=1)",
    ], ROSE, fonts)

    # Center-Left: Combo READY AND-gates + Registered Turn DFF + Next-Turn Mux
    draw_box(d, 440, top + 12, 790, 214, "Combinational READY", [
        "awready = !arb_prefer_ar_q & aw_can",
        "arready =  arb_prefer_ar_q & ar_can",
        "Burst checks only affect allocation",
    ], TEAL, fonts, lh=25)

    draw_dff(d, 440, 250, 790, 395, "arb_prefer_ar_q", "0 = AW turn, 1 = AR turn\nHold when !aw_can & !ar_can", EMERALD, fonts)

    draw_mux(d, 440, 445, 790, 595, "Next turn (4b56a4c)\n  aw_fire->1 | ar_fire->0\n  else flip if aw_can || ar_can", AMBER, fonts)

    draw_dff(d, 440, 645, 790, 795, "b/r_prefer_good_q", "Bounded 1:1 Good vs SLVERR\nresponse launch turn", PURPLE, fonts)

    # Center-Right: Alloc Mux & Dual Retire
    draw_mux(d, 870, 130, 1060, 340, "Allocate on\nvalid contract\n+ handshake", EMERALD, fonts)
    draw_fifo(d, 860, 410, 1085, 595, "Dual Retire (Normal)", [
        "B fire -> free_wr",
        "R fire + LAST -> free_rd",
        "Both may fire together",
    ], PURPLE, fonts)

    # Right: Pool + BERR/RERR FIFOs & Bitmaps
    draw_box(d, 1150, 120, 1452, 365, "lpddr4_data_pool", [
        "alloc_fire, alloc_is_wr",
        "alloc_slot, pool_has_free",
        "free_wr_slot + free_rd_slot",
    ], EMERALD, fonts)

    draw_fifo(d, 1150, 410, 1452, 795, "BERR / RERR (SLVERR)", [
        "berr_id[0:3] + berr_wait_pool",
        "rerr_id[0:3] + rerr_wait_pool",
        "pool_wait_berr / pool_wait_rerr",
        "Same-ID dependencies",
    ], AMBER, fonts)

    # Wires
    draw_wire(d, [(370, 145), (440, 145)], CYAN)
    draw_wire(d, [(370, 415), (405, 415), (405, 175), (440, 175)], BLUE)
    draw_wire(d, [(615, 250), (615, 214)], EMERALD)
    d.text((624, 224), "turn", fill=EMERALD, font=fonts["lbl"])
    draw_wire(d, [(615, 445), (615, 390)], AMBER)
    draw_wire(d, [(790, 130), (830, 130), (830, 185), (870, 185)], CYAN)
    d.text((796, 108), "aw_alloc", fill=CYAN, font=fonts["lbl"])
    draw_wire(d, [(790, 165), (815, 165), (815, 285), (870, 285)], BLUE)
    d.text((796, 292), "ar_alloc", fill=BLUE, font=fonts["lbl"])
    draw_wire(d, [(1060, 235), (1150, 235)], EMERALD)
    d.text((1068, 213), "alloc", fill=EMERALD, font=fonts["lbl"])
    draw_wire(d, [(1085, 470), (1118, 470), (1118, 310), (1150, 310)], PURPLE)
    d.text((1062, 288), "dual free", fill=PURPLE, font=fonts["lbl"])
    draw_wire(d, [(1085, 530), (1150, 530)], AMBER)
    draw_wire(d, [(790, 720), (1150, 720)], PURPLE)

    im.save(OUT_DIR / "rtl_05_axi_arbitration.png", optimize=True)


# ---------------------------------------------------------------------------
# 6. Shared Data Pool, Hazards & 8 Bank Queues (lpddr4_data_pool + bank_queue)
# ---------------------------------------------------------------------------
def render_rtl06(fonts: dict):
    W, H = 1480, 880
    im, d, top, bot = make_frame(
        W, H,
        "6. Shared Data Pool (4 Slots), Hazards & 8 Bank Queues",
        "lpddr4_data_pool (4 x 64B) -> Age Matrix & Hazard Check -> Ready Enqueue -> lpddr4_bank_queue (8 x 4)",
        "Source: rtl/lpddr4_data_pool.v & rtl/lpddr4_bank_queue.v | Reserve-on-ACCEPT, no payload copy",
        fonts,
    )

    # Left: Pool Slots + Credit Counter + Age Matrix
    draw_fifo(d, 24, top + 6, 460, 395, "4 Pool Slots (64B each)", [
        "Slot 0: flags + 512b data + 64b strb",
        "Slot 1: flags + 512b data + 64b strb",
        "Slot 2: flags + 512b data + 64b strb",
        "Slot 3: flags + 512b data + 64b strb",
    ], EMERALD, fonts)

    draw_dff(d, 24, 425, 460, 565, "used_cnt [2:0]", "+alloc_fire - free_wr - free_rd\npool_has_free = (used_cnt < 4)", AMBER, fonts)
    draw_dff(d, 24, 595, 460, bot - 6, "4x4 age_q[hj][hi]", "1 = slot hj strictly older than hi\nSet on alloc, cleared on retire", CYAN, fonts)

    # Center: Hazard Checker, Ready Enqueue Gate, Response Muxes
    draw_box(d, 540, top + 6, 980, 355, "Global Hazard Block (slot_hazard_blk)", [
        "Older hj (age_q[hj][hi] & !done[hj]):",
        "  1) Same line + WR -> RAW / WAR / WAW",
        "  2) Same AXI ID + dir -> AXI order",
        "!An AW awaiting W data still counts.",
    ], ROSE, fonts)

    draw_box(d, 540, 395, 980, 610, "Enqueue Arb (enq_fire in mc_top)", [
        "Valid, not queued, issued or done",
        "No hazard, target bank has room",
        "Read or complete write, no forwarding",
        "Pick the oldest eligible slot using age_q",
    ], EMERALD, fonts)

    draw_mux(d, 540, 650, 980, bot - 6, "Oldest B / R Selector (age_q)\n  done & is_wr -> b_rsp\n  done & !is_wr -> r_rsp", BLUE, fonts)

    # Right: 8 Bank Queues (visual 8x4 grid)
    draw_fifo(d, 1060, top + 6, W - 24, 655, "lpddr4_bank_queue (8 Banks x 4)", [
        "Bank 0: [ s ] [ s ] [ s ] [ s ]  (2b slot IDs)",
        "Bank 1: [ s ] [ s ] [ s ] [ s ]",
        "Bank 2: [ s ] [ s ] [ s ] [ s ]",
        "Bank 3: [ s ] [ s ] [ s ] [ s ]",
        "Bank 4: [ s ] [ s ] [ s ] [ s ]",
        "Bank 5: [ s ] [ s ] [ s ] [ s ]",
        "Bank 6: [ s ] [ s ] [ s ] [ s ]",
        "Bank 7: [ s ] [ s ] [ s ] [ s ]",
    ], PURPLE, fonts)

    draw_box(d, 1060, 680, W - 24, bot - 6, "Queue Feedback", [
        "cas_deq_fire -> dequeue & compact",
        "bq_valid / bq_slot -> scheduler",
    ], BLUE, fonts, lh=24)

    # Wires (removed wrong used_cnt->enq and enq->B/R; added age_q->Oldest B/R)
    draw_wire(d, [(460, 210), (540, 210)], ROSE)
    d.text((468, 186), "meta", fill=ROSE, font=fonts["lbl"])
    draw_wire(d, [(460, 690), (500, 690), (500, 280), (540, 280)], CYAN)
    draw_wire(d, [(500, 500), (540, 500)], CYAN)
    draw_wire(d, [(460, 740), (540, 740)], CYAN)
    d.text((464, 718), "age_q", fill=CYAN, font=fonts["lbl"])
    draw_wire(d, [(760, 355), (760, 395)], ROSE)
    d.text((770, 366), "hazard_blk", fill=ROSE, font=fonts["lbl"])
    draw_wire(d, [(980, 500), (1060, 500)], PURPLE)
    d.text((986, 476), "enq_fire", fill=PURPLE, font=fonts["lbl"])

    im.save(OUT_DIR / "rtl_06_data_pool.png", optimize=True)


# ---------------------------------------------------------------------------
# 7. Multi-Bank Scheduler (rtl/lpddr4_scheduler.v)
# ---------------------------------------------------------------------------
def render_rtl07(fonts: dict):
    W, H = 1480, 860
    im, d, top, bot = make_frame(
        W, H,
        "7. Multi-Bank Scheduler Logic Flow (lpddr4_scheduler)",
        "Bank Candidate Gen -> FR-FCFS/FCFS + hit_cap + Write-Drain -> Priority Mux -> cmd_fire REG",
        "Source: rtl/lpddr4_scheduler.v | hit_cap limits row-hit bypass of same-bank miss | rr_ptr_q updates on RD/WR/ACT/PRE",
        fonts,
    )

    # Left: Per-Bank Candidate Gen + RR Ptr + Idle Timeout
    draw_box(d, 24, top + 8, 440, 325, "Per-Bank Candidate Gen [0:7]", [
        "Oldest unblocked + row-hit scan.",
        "hit_cap limits row-hit bypass of",
        "same-bank miss when >= cfg_hit_cap",
        "(cfg_hit_cap == 0 disables cap).",
    ], CYAN, fonts)

    draw_dff(d, 24, 355, 440, 505, "rr_ptr_q [2:0]", "8-bank RR pointer; updates to\nwin_bank + 1 on RD/WR/ACT/PRE", BLUE, fonts)

    draw_box(d, 24, 535, 440, bot - 6, "G3a: Idle Timeout T [0:7]", [
        "idle_cnt_q[b] counts open idle bank.",
        "PRE if >= max(T-2,0) & can_pre[b]",
        "(No ref block or ready hit)",
    ], AMBER, fonts)

    # Center: Write-Drain FSM + Mode Mux + Classification
    draw_box(d, 510, top + 8, 930, 355, "G3b: Write-Drain FSM (wr_drain_q)", [
        "Entry with a ready write and rd_turn_done",
        "  post_ready_wr_cnt >= cfg_wr_hi_wm",
        "  (if enabled), OR",
        "  nxt_rd_since_wr >= eff_starve_cap.",
        "Separate: cfg_idle_drain_en (no RD).",
    ], PURPLE, fonts, lh=24)

    draw_mux(d, 510, 395, 930, 580, "Mode Mux: FR-FCFS vs FCFS\n  prefer_wr = wr_drain_q &&\n  has_elig_wr && dfi_wr_fifo_room", BLUE, fonts)

    draw_box(d, 510, 615, 930, bot - 6, "Pre-ACT Classification (once/txn)", [
        "perf_ev_row_hit / miss / empty",
    ], TEAL, fonts)

    # Right: Priority Mux Tree -> cmd_fire DFF
    draw_mux(d, 1010, top + 40, 1210, 600, "Priority\nMux\n\n1. Init\n2. REF\n3. CAS\n4. ACT\n5. PRE", EMERALD, fonts)

    draw_dff(d, 1260, 220, 1456, 430, "cmd_fire", "cmd_type[2:0]\ncmd_bank, row, col\ncas_deq_fire", EMERALD, fonts)

    draw_box(d, 1010, 635, 1456, bot - 6, "Downstream Targets", [
        "-> lpddr4_dfi_v1_if (DFI-style)",
        "-> timing_guard & refresh_ctrl",
    ], BLUE, fonts, lh=26)

    # Wires
    draw_wire(d, [(440, 190), (475, 190), (475, 440), (510, 440)], CYAN)
    draw_wire(d, [(440, 430), (490, 430), (490, 495), (510, 495)], BLUE)
    draw_wire(d, [(440, 600), (965, 600), (965, 520), (1010, 520)], AMBER)
    draw_wire(d, [(720, 355), (720, 395)], PURPLE)
    draw_wire(d, [(930, 485), (1010, 485)], BLUE)
    draw_wire(d, [(1210, 320), (1260, 320)], EMERALD)
    draw_wire(d, [(1358, 430), (1358, 635)], EMERALD)

    im.save(OUT_DIR / "rtl_07_scheduler.png", optimize=True)


# ---------------------------------------------------------------------------
# 8. Refresh Controller & Timing Guard (refresh_ctrl + timing_guard)
# ---------------------------------------------------------------------------
def render_rtl08(fonts: dict):
    W, H = 1480, 860
    im, d, top, bot = make_frame(
        W, H,
        "8. Refresh Controller & Multi-Bank Timing Guard",
        "Shared cmd_fire from Scheduler -> Independent Timing Counters & Refresh Deadline Arbiter",
        "Source: rtl/lpddr4_refresh_ctrl.v, lpddr4_timing_guard.v, lpddr4_apb_csr.v",
        fonts,
    )

    # Top Center Source: Scheduler cmd_fire DFF
    draw_dff(d, 540, top + 6, 940, top + 108, "Scheduler cmd_fire", "cmd_type and cmd_bank", BLUE, fonts)

    # Left: Refresh Controller
    draw_dff(d, 28, 225, 420, 365, "ref_timer_q [15:0]", "Reload cfg_trefi-1 (REFab)\nor floor(tREFI/8)-1 (REFpb)", ROSE, fonts)
    draw_dff(d, 28, 395, 420, 525, "ref_pb_bank_q [2:0]", "Round-robin 0 -> 1 -> ... -> 7\non each REFpb fire (G3c)", PURPLE, fonts)

    draw_box(d, 460, 225, 720, 525, "Refresh Req Arb", [
        "ref_timer_q <= margin.",
        "Outputs to scheduler:",
        "  ref_quiesce_mask",
        "  ref_req_prea/refab",
        "  ref_req_pre_pb/refpb",
    ], ROSE, fonts, lh=25)

    draw_box(d, 28, 560, 720, bot - 6, "Pre-Lock Bounds (lpddr4_apb_csr)", [
        "REFab: cfg_trefi >= min_trefi_17 (quiesce + cas_wait + 1)",
        "REFpb: floor(tREFI/8) >= min_pb_period_17",
        "       = pb_qmargin_16 + max(max(tRFCpb,2)+2, tRRD)",
        "!Unsafe periods prevent configuration lock.",
    ], AMBER, fonts, lh=26)

    # Right: Timing Guard
    draw_fifo(d, 780, 225, 1130, 505, "Per-Bank 10b Timers [0:7]", [
        "t_act_to_cas (tRCD)",
        "t_act_to_pre (tRAS)",
        "t_act_to_act (tRC)",
        "t_pre_to_act (tRP)",
        "t_rd_to_pre  (RL+8+tRTP)",
        "t_wr_to_pre  (WL+8+tWR)",
    ], BLUE, fonts)

    draw_fifo(d, 1150, 225, W - 28, 505, "Global Timers", [
        "t_rr_act (tRRD: ACT/REFpb)",
        "faw_q[0:3] (tFAW window)",
        "t_ccd_rd / wr (>= 8)",
        "t_r2w / t_w2r",
        "t_ref_busy (tRFCab)",
        "t_refpb_bank / glob",
    ], TEAL, fonts)

    draw_box(d, 780, 560, W - 28, bot - 6, "Legality & Bank State Outputs", [
        "bank_open[7:0], bank_refpb_busy[7:0] -> scheduler & refresh_ctrl",
        "can_act/pre/rd/wr[7:0], can_prea, can_refab, can_refpb[7:0]",
        "!Counters load max(D - 2, 0) for registered issue.",
    ], TEAL, fonts, lh=28)

    # Wires from Scheduler cmd_fire to Refresh Ctrl AND BOTH Per-Bank + Global Timers
    draw_wire(d, [(540, top + 56), (224, top + 56), (224, 225)], BLUE)
    draw_wire(d, [(940, top + 56), (1300, top + 56), (1300, 225)], BLUE)
    draw_wire(d, [(955, top + 56), (955, 225)], BLUE)
    # Wires from BOTH Per-Bank & Global Timers -> Legality & Bank State Outputs
    draw_wire(d, [(955, 505), (955, 560)], TEAL)
    draw_wire(d, [(1300, 505), (1300, 560)], TEAL)
    draw_wire(d, [(420, 295), (460, 295)], ROSE)
    draw_wire(d, [(420, 460), (460, 460)], PURPLE)
    # Legality feedback from Timing Guard -> Refresh Req Arb
    draw_wire(d, [(780, 650), (748, 650), (748, 450), (720, 450)], TEAL)
    d.text((754, 535), "can_*", fill=TEAL, font=fonts["lbl"])

    im.save(OUT_DIR / "rtl_08_refresh_timing.png", optimize=True)


# ---------------------------------------------------------------------------
# 9. Byte-Accurate W2R Forwarding (rtl/lpddr4_data_pool.v)
# ---------------------------------------------------------------------------
def render_rtl09(fonts: dict):
    W, H = 1480, 880
    im, d, top, bot = make_frame(
        W, H,
        "9. Byte-Accurate W2R Forwarding (W1: Bytes 0..47, W2: Bytes 16..63)",
        "lpddr4_data_pool Stages A, B, C: Newest-Older-Write Per-Byte Merge & Safe Fallback",
        "Source: rtl/lpddr4_data_pool.v (G3d) | CSR_POLICY_CFG_1[9] (cfg_w2r_fwd_en) & CSR_PERF_W2R_FWD_CNT",
        fonts,
    )

    d.rectangle([24, top + 6, W - 24, 455], fill=PANEL_BG, outline=EMERALD, width=2)
    d.text((40, top + 14), "64-Byte Cache Line Overlap & Newest-Older-Write Merge (W1 older than W2 older than RD)", fill=EMERALD, font=fonts["h2"])

    bx0, bx1 = 290, W - 48
    bw = (bx1 - bx0) / 4.0
    for i, cl in enumerate(["Bytes 0..15", "Bytes 16..31", "Bytes 32..47", "Bytes 48..63"]):
        cx = bx0 + i * bw
        d.text((cx + bw * 0.28, top + 48), cl, fill=TXT_HI, font=fonts["b"])

    rows_vis = [
        ("Older Write W1 (slot 0)", [
            ("W1 [0..15]", CYAN), ("W1 [16..31]", CYAN), ("W1 [32..47]", CYAN), ("mask = 0", TXT_LO)
        ]),
        ("Newer Write W2 (slot 1)", [
            ("mask = 0", TXT_LO), ("W2 [16..31]", EMERALD), ("W2 [32..47]", EMERALD), ("W2 [48..63]", EMERALD)
        ]),
        ("64B Union (&fwd_union)", [
            ("Covered (W1)", BLUE), ("Covered (W1|W2)", BLUE), ("Covered (W1|W2)", BLUE), ("Covered (W2)", BLUE)
        ]),
        ("Forwarded RD (Stage C)", [
            ("W1 (0..15)", CYAN), ("W2 (16..31) NEWEST", EMERALD), ("W2 (32..47) NEWEST", EMERALD), ("W2 (48..63)", EMERALD)
        ]),
    ]
    ry = top + 76
    for lbl, segs in rows_vis:
        d.text((40, ry + 15), lbl, fill=TXT_HI, font=fonts["b"])
        for i, (stxt, col) in enumerate(segs):
            sx0, sx1 = bx0 + i * bw + 4, bx0 + (i + 1) * bw - 4
            fill_c = (col[0] // 4, col[1] // 4, col[2] // 4) if col != TXT_LO else (24, 34, 54)
            d.rectangle([sx0, ry, sx1, ry + 50], fill=fill_c, outline=col, width=2)
            d.text((sx0 + 14, ry + 15), stxt, fill=TXT_HI if col != TXT_LO else TXT_MID, font=fonts["b"])
        ry += 72

    draw_box(d, 24, 475, 490, bot - 6, "Stage A: Eligibility (slot_fwd_elig)", [
        "1) cfg_w2r_fwd_en == 1",
        "2) RD not enqueued, issued, or done",
        "3) Zero incomplete older same-line WR",
        "4) Full 64B union (&fwd_union_mask == 1)",
        "",
        "!Partial union (<64B) falls back to DRAM;",
        "!incomplete W2 blocks fwd until W2 finishes.",
    ], AMBER, fonts, lh=26)

    draw_box(d, 514, 475, 976, bot - 6, "Stage B: Oldest Eligible Select", [
        "Picks oldest forward-eligible RD",
        "(excludes same-cycle bank_queue enq).",
        "",
        "Fires w2r_fwd_fire (<= 1 RD / cycle):",
        "  - Marks slot_done <= 1",
        "  - Pulses perf_ev_w2r_fwd",
        "  - Bypasses bank_queue, sched & DFI!",
    ], PURPLE, fonts, lh=26)

    draw_box(d, 1000, 475, W - 24, bot - 6, "Stage C: Per-Byte Newest Merge", [
        "For each byte 0..63 of w2r_fwd_slot:",
        "  Selects the newest older ready WR",
        "  whose WSTRB bit is 1 for that byte.",
        "",
        "Example Result:",
        "  Bytes 0..15  <- W1",
        "  Bytes 16..63 <- W2 (newest!)",
    ], EMERALD, fonts, lh=26)

    im.save(OUT_DIR / "rtl_09_w2r_forwarding.png", optimize=True)


def main():
    parser = argparse.ArgumentParser(description="Render RTL architectural diagrams.")
    parser.add_argument("--only", nargs="*", type=int, choices=[1, 5, 6, 7, 8, 9], help="Render subset of figures")
    args = parser.parse_args()
    targets = set(args.only) if args.only else {1, 5, 6, 7, 8, 9}
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    fonts = load_fonts()
    dispatch = {1: render_rtl01, 5: render_rtl05, 6: render_rtl06, 7: render_rtl07, 8: render_rtl08, 9: render_rtl09}
    for k in sorted(targets):
        dispatch[k](fonts)
    print(f"RTL_ARCH_VIEWS_RENDERED_OK ({sorted(targets)}) -> {OUT_DIR}")


if __name__ == "__main__":
    main()
