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
        "Combinational Ready from Registered Turn (arb_prefer_ar_q) + Credit + Dual Retire",
        "Source: rtl/lpddr4_axi_v1_if.v (4b56a4c fix) | Eliminates pool-full starvation (max_gap = 1 eligible opp)",
        fonts,
    )

    draw_box(d, 28, top + 12, 440, 385, "AXI4 Write Request (AW)", [
        "Contract (cfg_locked == 1):",
        "  AWLEN == 7 (8 beats), AWSIZE == 3 (8B)",
        "  AWBURST == INCR, AWADDR[5:0] == 0",
        "  AWADDR[31:30] == 0",
        "",
        "Credit & FIFO Eligibility:",
        "  aw_can_accept = (aw_w_cnt < 4) &",
        "                  (berr_cnt < 4) & pool_has_free",
    ], CYAN, fonts)

    draw_box(d, 28, 435, 440, 795, "AXI4 Read Request (AR)", [
        "Contract (cfg_locked == 1):",
        "  ARLEN == 7 (8 beats), ARSIZE == 3 (8B)",
        "  ARBURST == INCR, ARADDR[5:0] == 0",
        "  ARADDR[31:30] == 0",
        "",
        "Credit & FIFO Eligibility:",
        "  ar_can_accept = (rerr_cnt < 4) &",
        "                  pool_has_free",
    ], BLUE, fonts)

    draw_box(d, 540, top + 12, 1020, 415, "Turn Arbiter (arb_prefer_ar_q)", [
        "Combinational Ready from Reg Turn + Credit:",
        "  s_axi_awready = !arb_prefer_ar_q & aw_can_accept",
        "  s_axi_arready =  arb_prefer_ar_q & ar_can_accept",
        "  No combinational VALID to READY path",
        "",
        "Anti-Starvation Turn Update (4b56a4c):",
        "  Update on aw_fire / ar_fire, OR flip only",
        "  when (aw_can_accept || ar_can_accept) is true.",
        "!Holds turn across pool_has_free == 0 stalls!",
    ], EMERALD, fonts)

    draw_box(d, 540, 455, 1020, 795, "Single Alloc & Dual Retire Ports", [
        "alloc_fire = aw_alloc_fire || ar_alloc_fire",
        "(Strictly <= 1 pool allocation per cycle)",
        "",
        "Dual Independent Retire Handshakes:",
        "  free_wr_fire (B) & free_rd_fire (RLAST)",
        "  can retire on the exact same clock edge!",
        "",
        "Bounded 1:1 Good vs SLVERR Turn:",
        "  b_prefer_good_q, r_prefer_good_q",
    ], PURPLE, fonts)

    draw_box(d, 1080, top + 12, 1452, 385, "Before Fix (a81223d)", [
        "arb_prefer_ar_q toggled every",
        "cycle even when pool was full.",
        "",
        "Under periodic RREADY=1,0,1,0...",
        "freed slots aligned with AR turn:",
        "  0 AW / 1189 AR admitted.",
        "",
        "!Fixed (4b56a4c): 138 AW / 138 AR",
        "!Maximum gap of one eligible opportunity",
    ], ROSE, fonts)

    draw_box(d, 1080, 435, 1452, 795, "Same-ID Error Bitmaps", [
        "BERR / RERR FIFOs (depth 4):",
        "Handle LEN != 7 SLVERR bursts",
        "without allocating pool slots.",
        "",
        "Live-entry dependency bitmaps:",
        "  berr_wait_pool / pool_wait_berr",
        "  rerr_wait_pool / pool_wait_rerr",
        "Preserve strict same-ID ordering.",
    ], AMBER, fonts)

    draw_arrow(d, 440, 210, 540, 210, CYAN, fonts, "aw_can_accept", -46, -20)
    d.line([(440,610), (490,610)], fill=BLUE, width=3)
    d.line([(490, 610), (490, 330)], fill=BLUE, width=3)
    draw_arrow(d, 490, 330, 540, 330, BLUE, fonts, "ar_can_accept", -72, -22)
    draw_arrow(d, 780, 415, 780, 455, EMERALD, fonts, "alloc_fire", 10, -8)
    draw_arrow(d, 1020, 615, 1080, 615, AMBER, fonts, "err", -10, -20)

    im.save(OUT_DIR / "rtl_05_axi_arbitration.png", optimize=True)


# ---------------------------------------------------------------------------
# 6. Shared Data Pool, Hazards & 8 Bank Queues (lpddr4_data_pool + bank_queue)
# ---------------------------------------------------------------------------
def render_rtl06(fonts: dict):
    W, H = 1480, 880
    im, d, top, bot = make_frame(
        W, H,
        "6. Shared Data Pool (4 Slots), Global Hazards & 8 Bank Queues",
        "lpddr4_data_pool (POOL_LINES=4 x 64B) + lpddr4_bank_queue (8 banks x CQ_DEPTH=4)",
        "Source: rtl/lpddr4_data_pool.v & rtl/lpddr4_bank_queue.v | Reserve-on-ACCEPT with single-delta used_cnt",
        fonts,
    )

    # Left: 4 Pool Slots + Credit/Age
    d.rectangle([24, top + 6, 540, 531], fill=PANEL_BG, outline=EMERALD, width=2)
    d.text((38, top + 14), "Shared Data Pool: 4 Slots x 64 B", fill=EMERALD, font=fonts["h2"])
    sy = top + 46
    for idx in range(4):
        draw_box(d, 38, sy, 526, sy + 96, f"Slot {idx}: id[3:0], bank, row, col", [
            "valid | is_wr | wdata_ready | enq | iss | done",
            "512-bit data (8x64b) + 64-bit byte wstrb",
        ], CYAN if idx < 2 else TEAL, fonts, lh=24)
        sy += 98

    draw_box(d, 24, 545, 540, bot - 6, "Credit Counter & 4x4 Age Matrix", [
        "Single-delta used_cnt (0..4):",
        "  +alloc_fire - free_wr_fire - free_rd_fire",
        "age_q[hj][hi] == 1: slot hj older than hi",
        "!One allocation and two releases can coincide.",
    ], AMBER, fonts, lh=26)

    # Center: Hazard Checker, Enqueue Gate, Response Selectors
    draw_box(d, 590, top + 6, 1040, 395, "Global Hazard Block (slot_hazard_blk)", [
        "For older slot hj (age_q[hj][hi] & !done[hj]):",
        "",
        "1) Same 64B line & (is_wr[hi] || is_wr[hj]):",
        "   Blocks RAW, WAR, and WAW hazards",
        "",
        "2) Same AXI ID & same direction:",
        "   Preserves strict AXI same-ID ordering",
        "",
        "!An AW awaiting W data still counts.",
    ], ROSE, fonts, lh=25)

    draw_box(d, 590, 425, 1040, 640, "Ready-Transaction Enqueue Gate", [
        "Enqueues into bank_queue ONLY when:",
        "  valid & !enqueued & !done &",
        "  (WR with wdata_ready=1, OR non-fwd RD)",
        "!An AW awaiting W data uses no queue entry.",
    ], EMERALD, fonts, lh=25)

    draw_box(d, 590, 670, 1040, bot - 6, "Oldest B / R Response Selectors", [
        "Selects oldest done WR (b_rsp) and oldest",
        "done RD (r_rsp) via age_q -> axi_v1_if.",
    ], BLUE, fonts, lh=25)

    # Right: 8 Bank Metadata Queues
    d.rectangle([1090, top + 6, W - 24, bot - 6], fill=PANEL_BG, outline=PURPLE, width=2)
    d.text((1106, top + 14), "lpddr4_bank_queue (8 x 4)", fill=PURPLE, font=fonts["h2"])
    d.text((1106, top + 40), "2-bit slot indices (no payload copy)", fill=TXT_MID, font=fonts["lbl"])
    by = top + 64
    for b in range(8):
        draw_box(d, 1106, by, W - 40, by + 76, f"Bank {b}: bq_valid[{b}][3:0]", [
            "4x 2b slots | FIFO shift on cas_deq",
        ], PURPLE if b % 2 == 0 else BLUE, fonts, lh=22)
        by += 84

    draw_arrow(d, 540, 260, 590, 260, ROSE, fonts, "meta", -18, -20)
    draw_arrow(d, 540, 505, 590, 505, EMERALD, fonts, "elig", -16, -20)
    draw_arrow(d, 1040, 530, 1090, 530, PURPLE, fonts, "enq", -14, -20)

    im.save(OUT_DIR / "rtl_06_data_pool.png", optimize=True)


# ---------------------------------------------------------------------------
# 7. Multi-Bank Scheduler (rtl/lpddr4_scheduler.v)
# ---------------------------------------------------------------------------
def render_rtl07(fonts: dict):
    W, H = 1480, 860
    im, d, top, bot = make_frame(
        W, H,
        "7. Multi-Bank Scheduler: Priority, FCFS / FR-FCFS, hit_cap & Write-Drain",
        "lpddr4_scheduler: Strict Priority Tree + Intra-Bank hit_cap Fairness + 8-Bank Round-Robin",
        "Source: rtl/lpddr4_scheduler.v | Registered cmd_fire drives the DFI interface and timing guard",
        fonts,
    )

    d.rectangle([24, top + 8, W - 24, 252], fill=PANEL_BG, outline=BLUE, width=2)
    d.text((40, top + 16), "Command priority when the issue register is free", fill=BLUE, font=fonts["h2"])
    stages = [
        ("1. Init PREA", ["init_req_prea"], ROSE),
        ("2. Refresh", ["REFab / PREA", "REFpb / PRE_pb"], ROSE),
        ("3. CAS (RD/WR)", ["Row-hit + Timing", "& DFI room OK"], EMERALD),
        ("4. ACT", ["Row closed +", "not quiesced & can_act"], CYAN),
        ("5. PRE", ["Miss conflict or", "Idle timeout T"], AMBER),
    ]
    sx = 40
    for idx, (st, desc, col) in enumerate(stages):
        draw_box(d, sx, top + 52, sx + 248, 234, st, desc, col, fonts, lh=24)
        if idx < len(stages) - 1:
            draw_arrow(d, sx + 248, 182, sx + 280, 182, TXT_HI, fonts)
        sx += 280

    draw_box(d, 24, 272, 488, bot - 6, "FCFS vs FR-FCFS + hit_cap + RR", [
        "FCFS (cfg_sched_frfcfs == 0):",
        "  Global oldest eligible txn via age_q.",
        "",
        "FR-FCFS (cfg_sched_frfcfs == 1):",
        "  1) Prioritize open row-hit CAS",
        "  2) A nonzero hit cap limits bypass of",
        "     an older row miss in the same bank.",
        "  3) 8-bank RR scan from rr_ptr_q",
        "     Next bank after RD, WR, ACT or PRE",
        "",
        "!Pre-ACT classification once per txn:",
        "!perf_ev_row_hit / miss / empty",
    ], CYAN, fonts, lh=26)

    draw_box(d, 514, 272, 966, bot - 6, "G3a   Idle-row precharge timeout T", [
        "Enabled when ROW_POLICY_TIMEOUT & T > 0",
        "Effective threshold = max(T - 2, 0)",
        "",
        "Per-bank idle_cnt_q[0:7]:",
        "  - Resets when closed, on ACT, or on CAS",
        "  - Counts while bank open & idle",
        "",
        "Issues Idle PRE when:",
        "  idle_cnt_q[b] >= thresh & can_pre[b]",
        "  No refresh block or ready hit on bank b",
        "",
        "!Demand requests take priority.",
        "Emits perf_ev_idle_pre pulse.",
    ], AMBER, fonts, lh=26)

    draw_box(d, 992, 272, W - 24, bot - 6, "G3b   Write draining and fairness", [
        "Drain entry under FR-FCFS",
        "  A ready write waits and the read turn ends.",
        "  Enter at the high watermark or when",
        "  the reads-since-write counter reaches its cap.",
        "",
        "While wr_drain_q == 1 & !rd_turn_q:",
        "  Prefer eligible WR over RD.",
        "",
        "Exit on no ready write, rescue completion,",
        "low watermark or a capped write batch.",
        "An eligible read then gets its turn.",
        "Idle drain lets a lone write skip the hold.",
    ], PURPLE, fonts, lh=26)

    im.save(OUT_DIR / "rtl_07_scheduler.png", optimize=True)


# ---------------------------------------------------------------------------
# 8. Refresh Controller & Timing Guard (refresh_ctrl + timing_guard)
# ---------------------------------------------------------------------------
def render_rtl08(fonts: dict):
    W, H = 1480, 860
    im, d, top, bot = make_frame(
        W, H,
        "8. Refresh Controller (REFab / REFpb) & Multi-Bank Timing Guard",
        "lpddr4_refresh_ctrl (Hard-Deadline Arb) + lpddr4_timing_guard (10-bit / 12-bit Timers)",
        "Source: rtl/lpddr4_refresh_ctrl.v, lpddr4_timing_guard.v, lpddr4_apb_csr.v | Shared cmd_fire from scheduler",
        fonts,
    )

    draw_box(d, 24, top + 8, 670, 445, "lpddr4_refresh_ctrl: REFab vs REFpb", [
        "Early Quiesce Margin (protects open bursts):",
        "  max(tRAS, WL+8+tWR, RL+8+tRTP) + tRP + guard",
        "",
        "Mode 0: REFab (cfg_ref_mode_pb == 0):",
        "  Quiesce all banks, PREA if open, then REFab",
        "  Reloads ref_timer_q with cfg_trefi - 1",
        "",
        "Mode 1: REFpb (cfg_ref_mode_pb == 1, G3c):",
        "  Round-robin target bank 0 -> 1 -> ... -> 7",
        "  Period tREFIpb = floor(cfg_trefi / 8)",
        "!Other banks can issue timing-legal commands.",
    ], ROSE, fonts, lh=26)

    draw_box(d, 24, 475, 670, bot - 6, "Pre-Lock Anti-Livelock Checks (apb_csr)", [
        "1) REFab min_trefi_17 = rf_quiesce_margin +",
        "                        rf_cas_wait + 1",
        "   (Covers tRFCab/tRC/tFAW/tRRD + tRCD/R2W/W2R)",
        "",
        "2) REFpb min_pb_period_17 = pb_qmargin_16 +",
        "                            max(max(tRFCpb,2)+2, tRRD)",
        "!An invalid period prevents configuration lock.",
    ], AMBER, fonts, lh=26)

    draw_box(d, 810, top + 8, W - 24, 485, "lpddr4_timing_guard: Countdown Timers", [
        "Per-Bank 10-bit Timers [0:7]:",
        "  tRCD (ACT->CAS), tRAS (ACT->PRE), tRC (ACT->ACT)",
        "  tRP (PRE->ACT), RL+8+tRTP (RD->PRE), WL+8+tWR (WR->PRE)",
        "",
        "Global Timers:",
        "  t_rr_act (tRRD: ACT/REFPB), faw_q[0:3] (tFAW)",
        "  tCCD >= 8, eff_r2w >= RL+8-WL, eff_w2r >= WL+8-RL",
        "  tRFCab (t_ref_busy), tRFCpb (per-bank & global)",
        "",
        "!Counters use max(D - 2, 0) for registered issue.",
    ], BLUE, fonts, lh=26)

    draw_box(d, 810, 515, W - 24, bot - 6, "Exported Legality & Bank State", [
        "bank_open[7:0], bank_row_flat, bank_refpb_busy[7:0]",
        "can_act[7:0], can_pre[7:0], can_rd[7:0], can_wr[7:0]",
        "can_prea, can_refab, can_refpb[7:0]",
    ], TEAL, fonts, lh=26)

    # Note: BOTH modules receive cmd_fire from lpddr4_scheduler; timing_guard -> refresh_ctrl
    draw_arrow(d, 810, 379, 670, 379, TEAL, fonts, "can_pre /", -36, -24)
    d.text((702, 384), "bank_open", fill=TEAL, font=fonts["lbl"])
    d.text((692, 230), "Both receive", fill=BLUE, font=fonts["lbl"])
    d.text((692, 250), "cmd_fire from", fill=BLUE, font=fonts["lbl"])
    d.text((692, 270), "scheduler", fill=BLUE, font=fonts["lbl"])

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
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    fonts = load_fonts()
    render_rtl01(fonts)
    render_rtl05(fonts)
    render_rtl06(fonts)
    render_rtl07(fonts)
    render_rtl08(fonts)
    render_rtl09(fonts)
    print(f"ALL_6_RTL_ARCH_VIEWS_RENDERED_OK -> {OUT_DIR}")


if __name__ == "__main__":
    main()
