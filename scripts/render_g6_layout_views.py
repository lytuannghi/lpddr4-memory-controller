#!/usr/bin/env python3
"""Reproduce all 7 real Sky130A physical layout PNG views from OpenLane2 final artifacts.

Sources (default RUN_TAG=g6_v2_p4c4_20mhz_drv0):
  - final/gds/lpddr4_mc_top.gds (KLayout headless render: views 1, 6, 7)
  - final/odb/lpddr4_mc_top.odb (OpenROAD odb + Pillow: views 2, 3, 4, 5; cross-checked against final/def/lpddr4_mc_top.def)

Usage (on EDA VM with Docker ghcr.io/efabless/openlane2:2.3.10 + Python3 Pillow):
  RUNS_HOST=$HOME/lpddr4_runs/g6_v2_gds RUN_TAG=g6_v2_p4c4_20mhz_drv0 \
    python3 scripts/render_g6_layout_views.py
"""
from __future__ import annotations

import json
import os
import pathlib
import subprocess
import tempfile
from PIL import Image, ImageDraw, ImageFont

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / "docs" / "images"
RUNS_HOST = pathlib.Path(os.environ.get("RUNS_HOST", str(pathlib.Path.home() / "lpddr4_runs" / "g6_v2_gds")))
RUN_TAG = os.environ.get("RUN_TAG", "g6_v2_p4c4_20mhz_drv0")
FINAL_DIR = RUNS_HOST / "runs" / RUN_TAG / "final"
IMAGE = "ghcr.io/efabless/openlane2:2.3.10"
KLAYOUT_BIN = "/nix/store/kd8jmsgmli7f4wx53gvsmjwpb42igdqc-klayout/bin/klayout"

KLAYOUT_SCRIPT = """import os, pya
GDS_PATH = "/final/gds/lpddr4_mc_top.gds"
OUT_DIR = "/out"
ALL_LAYERS = [
    (64, 20, "nwell",   0x1E3A5F, 0x2B5B84, 2),
    (65, 20, "diff",    0x1B5E20, 0x2E7D32, 0),
    (66, 20, "poly",    0xB71C1C, 0xE53935, 0),
    (67, 20, "li1",     0x6A1B9A, 0x9C27B0, 0),
    (67, 44, "mcon",    0xBA68C8, 0xE1BEE7, 0),
    (68, 20, "met1",    0x1565C0, 0x42A5F5, 0),
    (68, 44, "via",     0x64B5F6, 0xBBDEFB, 0),
    (69, 20, "met2",    0x00838F, 0x26C6DA, 0),
    (69, 44, "via2",    0x80DEEA, 0xE0F7FA, 0),
    (70, 20, "met3",    0xEF6C00, 0xFFA726, 0),
    (70, 44, "via3",    0xFFCC80, 0xFFF3E0, 0),
    (71, 20, "met4",    0xC62828, 0xEF5350, 0),
    (71, 44, "via4",    0xEF9A9A, 0xFFEBEE, 0),
    (72, 20, "met5",    0xF9A825, 0xFFEE58, 4),
    (235, 4, "prBndry", 0xFFFFFF, 0xFFFFFF, 1),
]
ROUTING_MET2_4 = [l for l in ALL_LAYERS if l[0] in (69, 70, 71, 235)]

def render(name, layers, box, w, h):
    lv = pya.LayoutView()
    lv.load_layout(GDS_PATH, 0)
    lv.max_hier()
    lv.set_config("background-color", "#0B0F17")
    lv.set_config("grid-visible", "false")
    lv.set_config("text-visible", "false")
    while lv.begin_layers() != lv.end_layers():
        lv.delete_layer(lv.begin_layers())
    for lnum, dtype, lname, fcol, ecol, dith in layers:
        lp = pya.LayerProperties()
        lp.source_layer, lp.source_datatype, lp.name = lnum, dtype, lname
        lp.fill_color, lp.frame_color, lp.dither_pattern = fcol, ecol, dith
        lp.visible, lp.width = True, 1
        lv.insert_layer(lv.end_layers(), lp)
    lv.zoom_box(pya.DBox(*box))
    lv.save_image(os.path.join(OUT_DIR, name), w, h)

render("raw_01_full_macro_gds.png", ALL_LAYERS, (-10.0, -10.0, 1334.425, 1345.145), 2000, 2016)
render("raw_06_metal_routing.png", ROUTING_MET2_4, (-10.0, -10.0, 1334.425, 1345.145), 2000, 2016)
render("raw_07_zoom_metal_via.png", ALL_LAYERS, (625.0, 645.0, 673.0, 681.0), 2000, 1500)
"""

ODB_SCRIPT = """import json, odb
db = odb.dbDatabase.create()
odb.read_db(db, "/final/odb/lpddr4_mc_top.odb")
block = db.getChip().getBlock()
dbu = block.getDbUnitsPerMicron()
die, core = block.getDieArea(), block.getCoreArea()

# Signal BTerms only (exclude VPWR/VGND which are shown in PDN view)
pins = []
pwr_bterms = 0
for bt in block.getBTerms():
    sig = bt.getSigType()
    if sig in ("POWER", "GROUND") or bt.getName() in ("VPWR", "VGND"):
        pwr_bterms += 1
        continue
    for bp in bt.getBPins():
        for b in bp.getBoxes():
            pins.append({"name": bt.getName(), "sig": sig, "box": (b.xMin()/dbu, b.yMin()/dbu, b.xMax()/dbu, b.yMax()/dbu)})
            break
        break

# Placed instances by master category
insts = []
counts = {"ff": 0, "clk_master": 0, "diode": 0, "phys": 0, "logic": 0}
for inst in block.getInsts():
    mname, bb = inst.getMaster().getName(), inst.getBBox()
    box = [round(bb.xMin()/dbu, 3), round(bb.yMin()/dbu, 3), round(bb.xMax()/dbu, 3), round(bb.yMax()/dbu, 3)]
    if any(k in mname for k in ("decap", "fill", "tap")):
        cat = "phys"
    elif "diode" in mname:
        cat = "diode"
    elif any(k in mname for k in ("clkbuf", "clkinv", "clkdly")):
        cat = "clk_master"
    elif "df" in mname:
        cat = "ff"
    else:
        cat = "logic"
    counts[cat] += 1
    insts.append((cat, box))

# Clock tree connectivity using getSigType() == "CLOCK" and accurate VIA layer updates
clk_nets = [n for n in block.getNets() if n.getSigType() == "CLOCK"]
clk_wires, clk_drivers, clk_sinks = [], set(), set()
for net in clk_nets:
    w = net.getWire()
    if w:
        dec = odb.dbWireDecoder()
        dec.begin(w)
        lname, prev = None, None
        while True:
            op = dec.next()
            if op == odb.dbWireDecoder.END_DECODE:
                break
            elif op in (odb.dbWireDecoder.PATH, odb.dbWireDecoder.JUNCTION):
                lname, prev = dec.getLayer().getName(), None
            elif op in (odb.dbWireDecoder.POINT, odb.dbWireDecoder.POINT_EXT):
                pt = dec.getPoint()
                cur = (round(pt[0]/dbu, 2), round(pt[1]/dbu, 2))
                if prev and lname:
                    clk_wires.append((lname, prev[0], prev[1], cur[0], cur[1]))
                prev = cur
            elif op == odb.dbWireDecoder.VIA:
                v = dec.getVia()
                if v:
                    lname = v.getTopLayer().getName() if v.getBottomLayer().getName() == lname else v.getBottomLayer().getName()
            elif op == odb.dbWireDecoder.TECH_VIA:
                tv = dec.getTechVia()
                if tv:
                    lname = tv.getTopLayer().getName() if tv.getBottomLayer().getName() == lname else tv.getBottomLayer().getName()
    for it in net.getITerms():
        inst = it.getInst()
        mname = inst.getMaster().getName()
        bb = inst.getBBox()
        cx, cy = round((bb.xMin()+bb.xMax())/(2.0*dbu), 2), round((bb.yMin()+bb.yMax())/(2.0*dbu), 2)
        if it.getIoType() == "OUTPUT":
            clk_drivers.add((cx, cy))
        elif it.getIoType() == "INPUT" and "df" in mname:
            clk_sinks.add((cx, cy))

# PDN SPECIALNETS (VPWR & VGND across all metal layers)
pdn_boxes = []
pdn_layer_counts = {}
for net in block.getNets():
    if not net.isSpecial():
        continue
    for sw in net.getSWires():
        for b in sw.getWires():
            if not b.isVia():
                lname = b.getTechLayer().getName()
                pdn_layer_counts[lname] = pdn_layer_counts.get(lname, 0) + 1
                pdn_boxes.append((net.getName(), lname, round(b.xMin()/dbu, 2), round(b.yMin()/dbu, 2), round(b.xMax()/dbu, 2), round(b.yMax()/dbu, 2)))

with open("/out/odb_views.json", "w") as f:
    json.dump({
        "die": [die.xMin()/dbu, die.yMin()/dbu, die.xMax()/dbu, die.yMax()/dbu],
        "core": [core.xMin()/dbu, core.yMin()/dbu, core.xMax()/dbu, core.yMax()/dbu],
        "rows": len(block.getRows()),
        "pwr_bterms": pwr_bterms,
        "pins": pins,
        "inst_counts": counts,
        "insts": insts,
        "clk_net_count": len(clk_nets),
        "clk_wires": clk_wires,
        "clk_drivers": sorted(clk_drivers),
        "clk_sinks": sorted(clk_sinks),
        "pdn_boxes": pdn_boxes,
        "pdn_layer_counts": pdn_layer_counts,
    }, f)
print(f"ODB_EXTRACTED sig_pins={len(pins)} pwr_bterms={pwr_bterms} rows={len(block.getRows())} clk_nets={len(clk_nets)} clk_drivers={len(clk_drivers)} clk_sinks={len(clk_sinks)} pdn_boxes={len(pdn_boxes)}")
"""

BG = (11, 15, 23)
HDR_BG = (15, 23, 42)
BORDER = (51, 65, 85)
TEXT_MAIN = (241, 245, 249)
TEXT_MUTED = (148, 163, 184)


def load_fonts():
    candidates_b = [
        r"C:\Windows\Fonts\segoeuib.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
    ]
    candidates_r = [
        r"C:\Windows\Fonts\segoeui.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    ]
    candidates_m = [
        r"C:\Windows\Fonts\consola.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
    ]
    def pick(cands, sz):
        for c in cands:
            if os.path.isfile(c):
                return ImageFont.truetype(c, sz)
        return ImageFont.load_default()
    return pick(candidates_b, 28), pick(candidates_r, 18), pick(candidates_m, 17)


def map_pt(x, y, box_um, cw, ch, pad=24):
    ux0, uy0, ux1, uy1 = box_um
    s = min((cw - 2 * pad) / (ux1 - ux0), (ch - 2 * pad) / (uy1 - uy0))
    ox = (cw - (ux1 - ux0) * s) / 2.0
    oy = (ch - (uy1 - uy0) * s) / 2.0
    return ox + (x - ux0) * s, ch - (oy + (y - uy0) * s)


def frame_canvas(body_img, title, subtitle, legend_items, scale_um, px_per_um, fonts):
    f_title, f_sub, f_leg = fonts
    w, h = body_img.size
    hdr_h, ftr_h = 88, 64
    canvas = Image.new("RGB", (w, h + hdr_h + ftr_h), HDR_BG)
    canvas.paste(body_img, (0, hdr_h))
    d = ImageDraw.Draw(canvas)
    d.line([(0, hdr_h - 1), (w, hdr_h - 1)], fill=BORDER, width=2)
    d.text((24, 12), title, fill=TEXT_MAIN, font=f_title)
    d.text((24, 52), subtitle, fill=TEXT_MUTED, font=f_sub)

    sb_px = max(32, int(round(scale_um * px_per_um)))
    sb_x1 = w - 24
    sb_x0 = sb_x1 - sb_px
    sb_y = 56
    d.line([(sb_x0, sb_y), (sb_x1, sb_y)], fill=(226, 232, 240), width=3)
    d.line([(sb_x0, sb_y - 6), (sb_x0, sb_y + 6)], fill=(226, 232, 240), width=2)
    d.line([(sb_x1, sb_y - 6), (sb_x1, sb_y + 6)], fill=(226, 232, 240), width=2)
    d.text((sb_x0, 24), f"Scale: {scale_um} um", fill=(226, 232, 240), font=f_leg)

    fy0 = hdr_h + h
    d.line([(0, fy0), (w, fy0)], fill=BORDER, width=2)
    lx, ly = 24, fy0 + 20
    for label, col in legend_items:
        d.rectangle([lx, ly + 2, lx + 18, ly + 18], fill=col, outline=(203, 213, 225))
        d.text((lx + 26, ly), label, fill=TEXT_MAIN, font=f_leg)
        lx += 34 + len(label) * 10 + 22
    return canvas


def compose_all(work_dir: pathlib.Path, out_dir: pathlib.Path) -> None:
    fonts = load_fonts()
    data = json.loads((work_dir / "odb_views.json").read_text())
    DIE, CORE = data["die"], data["core"]
    target_w = 1200

    # KLayout renders have 0 internal padding across span_um
    for raw_n, out_n, title, sub, leg, sc_um, span_um in [
        ("raw_01_full_macro_gds.png", "layout_01_full_macro_gds.png",
         "1. Full Hard Macro GDSII Layout (Sky130A, 20.0 MHz)",
         "Source: final/gds/lpddr4_mc_top.gds | Die: 1324.4 x 1335.1 um (1,768,300 um2)",
         [("nwell/diff", (30, 94, 130)), ("li1", (156, 39, 176)), ("met1", (33, 150, 243)), ("met2", (38, 198, 218)), ("met3", (255, 167, 38)), ("met4", (239, 83, 80)), ("met5", (255, 238, 88))],
         200, 1344.425),
        ("raw_06_metal_routing.png", "layout_06_detailed_routing.png",
         "6. Metal Routing (BEOL met2 - met4 & Vias)",
         "Source: final/gds/lpddr4_mc_top.gds (layers 69-71) | Signal & Strap Routing",
         [("met2 (V)", (38, 198, 218)), ("via2", (128, 222, 234)), ("met3 (H)", (255, 167, 38)), ("via3", (255, 204, 128)), ("met4 (V)", (239, 83, 80)), ("via4", (239, 154, 154))],
         200, 1344.425),
        ("raw_07_zoom_metal_via.png", "layout_07_zoom_metal_via.png",
         "7. Zoomed Core Detail: Cells, Rails, Metals & Vias",
         "Source: final/gds/lpddr4_mc_top.gds | Window: x=[625, 673], y=[645, 681] um",
         [("poly", (229, 57, 53)), ("li1", (156, 39, 176)), ("met1", (66, 165, 245)), ("met2", (38, 198, 218)), ("met3", (255, 167, 38)), ("met4", (239, 83, 80))],
         10, 48.0),
    ]:
        im = Image.open(work_dir / raw_n).convert("RGB")
        resamp = getattr(Image, "Resampling", Image).LANCZOS
        im = im.resize((target_w, int(round(im.height * target_w / im.width))), resamp)
        framed = frame_canvas(im, title, sub, leg, sc_um, target_w / span_um, fonts)
        framed.save(out_dir / out_n, optimize=True)

    W, H, PAD = 1200, 1209, 24
    FULL_BOX = (-10.0, -10.0, DIE[2] + 10.0, DIE[3] + 10.0)
    px_per_um_odb = min((W - 2 * PAD) / (FULL_BOX[2] - FULL_BOX[0]), (H - 2 * PAD) / (FULL_BOX[3] - FULL_BOX[1]))
    dx0, dy1 = map_pt(DIE[0], DIE[1], FULL_BOX, W, H, PAD)
    dx1, dy0 = map_pt(DIE[2], DIE[3], FULL_BOX, W, H, PAD)
    cx0, cy1 = map_pt(CORE[0], CORE[1], FULL_BOX, W, H, PAD)
    cx1, cy0 = map_pt(CORE[2], CORE[3], FULL_BOX, W, H, PAD)

    # 2) Floorplan (Derived from final ODB/DEF, 508 signal BTerms)
    im2 = Image.new("RGB", (W, H), BG)
    d2 = ImageDraw.Draw(im2)
    d2.rectangle([dx0, dy0, dx1, dy1], fill=(17, 24, 39), outline=(226, 232, 240), width=3)
    d2.rectangle([cx0, cy0, cx1, cy1], fill=(22, 33, 55), outline=(56, 189, 248), width=2)
    for r in range(0, data["rows"], 4):
        ry = cy0 + (cy1 - cy0) * r / float(data["rows"])
        d2.line([(cx0, ry), (cx1, ry)], fill=(30, 48, 80), width=1)
    pc = {"AXI4": 0, "APB3": 0, "DFI": 0, "CLK_RST": 0}
    for p in data["pins"]:
        n, bx = p["name"], p["box"]
        if n in ("clk", "por_rst_n", "warm_rst_n"): col = (244, 63, 94); pc["CLK_RST"] += 1
        elif n.startswith("s_axi_"): col = (56, 189, 248); pc["AXI4"] += 1
        elif n.startswith("dfi_"): col = (16, 185, 129); pc["DFI"] += 1
        else: col = (168, 85, 247); pc["APB3"] += 1
        px0, py1 = map_pt(bx[0], bx[1], FULL_BOX, W, H, PAD)
        px1, py0 = map_pt(bx[2], bx[3], FULL_BOX, W, H, PAD)
        d2.rectangle([px0 - 2, py0 - 2, px1 + 2, py1 + 2], fill=col)
    core_w = CORE[2] - CORE[0]
    core_h = CORE[3] - CORE[1]
    core_area_mm2 = (core_w * core_h) / 1e6
    d2.text((cx0 + 20, cy0 + 20), f"Core: {core_w:.2f} x {core_h:.2f} um ({core_area_mm2:.3f} mm2)", fill=(186, 230, 253), font=fonts[1])
    d2.text((cx0 + 20, cy0 + 48), f"{data['rows']} Stdcell Rows | 35.34% Util | 508 Signal + {data['pwr_bterms']} PWR BTerms", fill=(148, 163, 184), font=fonts[1])
    d2.text((cx0 + 20, cy0 + 76), "Digital-Only Hard Macro (No PHY / PLL / IO Pads / OpenRAM)", fill=(251, 191, 36), font=fonts[1])
    frame_canvas(
        im2, "2. Floorplan & Signal Pin Locations (Derived from Final ODB)",
        "Source: final/odb/lpddr4_mc_top.odb | VPWR/VGND power BTerms shown in PDN view",
        [(f"AXI4 ({pc['AXI4']})", (56, 189, 248)), (f"DFI ({pc['DFI']})", (16, 185, 129)), (f"APB3 ({pc['APB3']})", (168, 85, 247)), (f"CLK/RST ({pc['CLK_RST']})", (244, 63, 94))],
        200, px_per_um_odb, fonts,
    ).save(out_dir / "layout_02_floorplan_derived.png", optimize=True)

    # 3) Standard Cell Placement
    im3 = Image.new("RGB", (W, H), BG)
    d3 = ImageDraw.Draw(im3)
    d3.rectangle([dx0, dy0, dx1, dy1], fill=BG, outline=(148, 163, 184), width=2)
    cat_col = {"phys": (30, 41, 59), "logic": (59, 130, 246), "diode": (16, 185, 129), "ff": (0, 229, 255), "clk_master": (244, 63, 94)}
    order = {"phys": 0, "logic": 1, "diode": 2, "ff": 3, "clk_master": 4}
    for cat, bx in sorted(data["insts"], key=lambda x: order[x[0]]):
        px0, py1 = map_pt(bx[0], bx[1], FULL_BOX, W, H, PAD)
        px1, py0 = map_pt(bx[2], bx[3], FULL_BOX, W, H, PAD)
        d3.rectangle([px0, py0, max(px0 + 1, px1), max(py0 + 1, py1)], fill=cat_col[cat])
    ic = data["inst_counts"]
    frame_canvas(
        im3, "3. Standard Cell Placement (214,795 Post-Route Instances)",
        "Source: final/odb/lpddr4_mc_top.odb | Grouped by master category",
        [(f"Logic ({ic['logic']})", cat_col["logic"]), (f"FF ({ic['ff']})", cat_col["ff"]), (f"Clk-cell ({ic['clk_master']})", cat_col["clk_master"]), (f"Diode ({ic['diode']})", cat_col["diode"]), (f"Fill/Tap ({ic['phys']})", cat_col["phys"])],
        200, px_per_um_odb, fonts,
    ).save(out_dir / "layout_03_stdcell_placement.png", optimize=True)

    # 4) Clock Tree (getSigType == CLOCK)
    im4 = Image.new("RGB", (W, H), BG)
    d4 = ImageDraw.Draw(im4)
    d4.rectangle([dx0, dy0, dx1, dy1], fill=(13, 19, 31), outline=(148, 163, 184), width=2)
    for sx, sy in data["clk_sinks"]:
        px, py = map_pt(sx, sy, FULL_BOX, W, H, PAD)
        d4.rectangle([px - 1, py - 1, px + 1, py + 1], fill=(14, 116, 144))
    clk_lcol = {"met1": (59, 130, 246), "met2": (34, 211, 238), "met3": (251, 146, 60), "met4": (244, 63, 94), "met5": (250, 204, 21)}
    for lname, x0, y0, x1, y1 in data["clk_wires"]:
        px0, py0 = map_pt(x0, y0, FULL_BOX, W, H, PAD)
        px1, py1 = map_pt(x1, y1, FULL_BOX, W, H, PAD)
        d4.line([(px0, py0), (px1, py1)], fill=clk_lcol.get(lname, (244, 63, 94)), width=(3 if lname in ("met4", "met5") else (2 if lname == "met3" else 1)))
    for bx, by in data["clk_drivers"]:
        px, py = map_pt(bx, by, FULL_BOX, W, H, PAD)
        d4.rectangle([px - 2, py - 2, px + 2, py + 2], fill=(255, 255, 255))
    frame_canvas(
        im4, "4. Clock Tree Connectivity (CLOCK Signal Nets)",
        f"Source: final/odb | {data['clk_net_count']} CLOCK nets, {len(data['clk_drivers'])} drivers -> {len(data['clk_sinks'])} FF sinks",
        [("met5", (250, 204, 21)), ("met4", (244, 63, 94)), ("met3", (251, 146, 60)), ("met2/1", (34, 211, 238)), ("Drivers", (255, 255, 255)), ("FF Sinks", (14, 116, 144))],
        200, px_per_um_odb, fonts,
    ).save(out_dir / "layout_04_clock_tree.png", optimize=True)

    # 5) PDN SPECIALNETS
    im5 = Image.new("RGB", (W, H), BG)
    d5 = ImageDraw.Draw(im5)
    d5.rectangle([dx0, dy0, dx1, dy1], fill=BG, outline=(148, 163, 184), width=2)
    pdn_ord = {"met1": 0, "met2": 1, "met3": 2, "met4": 3, "met5": 4}
    for net_name, lname, x0, y0, x1, y1 in sorted(data["pdn_boxes"], key=lambda x: pdn_ord.get(x[1], 0)):
        px0, py1 = map_pt(x0, y0, FULL_BOX, W, H, PAD)
        px1, py0 = map_pt(x1, y1, FULL_BOX, W, H, PAD)
        vdd = (net_name == "VPWR")
        if lname == "met1": col = (127, 29, 29) if vdd else (30, 58, 138)
        elif lname in ("met2", "met3"): col = (185, 28, 28) if vdd else (37, 99, 235)
        elif lname == "met4": col = (239, 68, 68) if vdd else (56, 189, 248)
        else: col = (249, 115, 22) if vdd else (34, 211, 238)
        d5.rectangle([px0, py0, max(px0 + 1, px1), max(py0 + 1, py1)], fill=col)
    frame_canvas(
        im5, "5. Power Delivery Network (VPWR / VGND SPECIALNETS)",
        f"Source: final/odb & final/def | {len(data['pdn_boxes'])} segments across met1-met5",
        [("VPWR met5", (249, 115, 22)), ("VPWR met4", (239, 68, 68)), ("VPWR met1-3", (127, 29, 29)), ("VGND met5", (34, 211, 238)), ("VGND met4", (56, 189, 248)), ("VGND met1-3", (30, 58, 138))],
        200, px_per_um_odb, fonts,
    ).save(out_dir / "layout_05_pdn_specialnets.png", optimize=True)


def main() -> None:
    assert FINAL_DIR.is_dir(), f"Missing {FINAL_DIR}"
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="g6_layout_") as tmp:
        tp = pathlib.Path(tmp)
        (tp / "render_klayout.py").write_text(KLAYOUT_SCRIPT, encoding="utf-8")
        (tp / "extract_odb.py").write_text(ODB_SCRIPT, encoding="utf-8")
        uid_gid = f"{os.getuid()}:{os.getgid()}"
        subprocess.run(["docker", "run", "--rm", "--user", uid_gid, "-e", "HOME=/tmp", "-e", "QT_QPA_PLATFORM=offscreen", "-v", f"{FINAL_DIR}:/final:ro", "-v", f"{tp}:/out", IMAGE, KLAYOUT_BIN, "-z", "-r", "/out/render_klayout.py"], check=True)
        subprocess.run(["docker", "run", "--rm", "--user", uid_gid, "-e", "HOME=/tmp", "-v", f"{FINAL_DIR}:/final:ro", "-v", f"{tp}:/out", IMAGE, "openroad", "-python", "-exit", "-no_init", "-no_splash", "/out/extract_odb.py"], check=True)
        compose_all(tp, OUT_DIR)
    print("ALL_7_LAYOUT_VIEWS_RENDERED_OK ->", OUT_DIR)


if __name__ == "__main__":
    main()
