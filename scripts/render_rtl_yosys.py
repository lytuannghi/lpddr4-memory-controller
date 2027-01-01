#!/usr/bin/env python3
"""Rebuild RTL figures 02, 03, 04 and 10. Requires Pillow and Yosys 0.72.

Run from any directory. Set YOSYS to the executable path if needed.
The diagram layouts are curated. Fail on a changed logic cone or configuration
rather than silently drawing stale connections.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build/rtl_gallery"
OUT = ROOT / "docs/images"
TOP = "lpddr4_mc_top"
SCRIPT = "scripts/rtl_p4_c4.ys"
BG, CARD, PANEL, LINE = "#0f172a", "#162137", "#0b1220", "#475569"
WHITE, GRAY = "#f8fafc", "#b2c2d6"
CYAN, GREEN, TEAL, GOLD, VIOLET, ROSE = (
    "#38bdf8", "#34d399", "#2dd4bf", "#fbbf24", "#c4a4ff", "#fb7185")
COLORS = dict(axi_v1_if=CYAN, apb_csr=VIOLET, addr_mapper=GREEN, data_pool=GREEN,
              bank_queue=VIOLET, scheduler=CYAN, refresh_ctrl=ROSE, timing_guard=GOLD,
              dfi_v1_if=TEAL, mc_top=GRAY)


def require(test, reason):
    if not test:
        raise ValueError(reason)


def short(name):
    return re.search(r"lpddr4_(\w+)", name).group(1)


def elaborate():
    BUILD.mkdir(parents=True, exist_ok=True)
    exe = os.getenv("YOSYS") or shutil.which("yosys") or shutil.which("yowasp-yosys")
    require(exe, "Install Yosys or yowasp-yosys and put it on PATH.")
    for line in (ROOT / "reports/pnr/g6_rtl_sha256.txt").read_text().splitlines():
        expected, filename = line.split()
        require(hashlib.sha256((ROOT / filename).read_bytes()).hexdigest() == expected,
                f"Source differs from G6 manifest: {filename}")
    with (BUILD / "run.log").open("wb") as log:
        subprocess.run([exe, "-Q", "-s", SCRIPT], cwd=ROOT, stdout=log,
                       stderr=subprocess.STDOUT, check=True)
    stats = json.loads((BUILD / "stat.json").read_bytes())
    modules = json.loads((BUILD / "views.json").read_bytes())["modules"]
    top = modules[TOP]
    config = {k: int(v, 2) for k, v in top["parameter_default_values"].items()}
    require(config["POOL_LINES"] == config["CQ_DEPTH"] == 4, config)
    counts = {short(k): v["num_cells"] for k, v in stats["modules"].items()}
    require(len(counts) == len(stats["modules"]) == 10 and set(counts) == set(COLORS),
            "Unexpected hierarchy")
    require(sum(counts.values()) == stats["design"]["num_cells"], "Cell totals disagree")
    report = dict(top=TOP, parameters=config, flow=SCRIPT, rtl_manifest="reports/pnr/g6_rtl_sha256.txt",
                  creator=stats["creator"].split(", Release")[0].rstrip(")") + ")",
                  passes=["proc", "opt_clean", "check -assert", "select -assert-none t:$dlatch"],
                  modules=stats["modules"], design=stats["design"])
    return top, modules, counts, report


def font(size, style):
    linux = Path("/usr/share/fonts/truetype/dejavu")
    family = ("DejaVuSans", "DejaVuSans-Bold", "DejaVuSansMono")[style]
    path = linux / (family + ".ttf")
    if not path.exists():
        path = Path("C:/Windows/Fonts") / ("arial.ttf", "arialbd.ttf", "consola.ttf")[style]
    return ImageFont.truetype(str(path), size)


class Frame:
    def __init__(self, title, subtitle, footer):
        self.image = Image.new("RGB", (1440, 860), BG)
        self.d = ImageDraw.Draw(self.image)
        for box in ((0, 0, 1439, 76), (0, 816, 1439, 859)):
            self.d.rectangle(box, fill=PANEL, outline=LINE)
        self.text(28, 25, title, 26, WHITE, 1)
        self.text(28, 55, subtitle, 17, GRAY)
        self.text(28, 837, footer, 16, GRAY, 2)
        self.text(1405, 35, "YOSYS   /   p4_c4", 18, TEAL, 2, "rm")

    def text(self, x, y, s, size=19, color=WHITE, style=0, anchor="lm"):
        self.d.text((x, y), str(s), font=font(size, style), fill=color, anchor=anchor)

    def box(self, x, y, w, h, edge=LINE, fill=CARD):
        self.d.rounded_rectangle((x, y, x+w, y+h), radius=9, fill=fill, outline=edge, width=2)

    def arrow(self, x, y, end, color):
        self.d.line((x, y, end-7, y), color, 3)
        self.d.polygon([(end, y), (end-11, y-6), (end-11, y+6)], color)

    def save(self, name):
        self.image.save(OUT / f"rtl_{name}.png", optimize=True)


def hierarchy(top):
    f = Frame("2. RTL module hierarchy", "One top module and nine child instances  /  Port counts are per instance.",
              "Source   rtl/lpddr4_mc_top.v    |    Line numbers point to each instance in the G6 source.")
    f.box(38, 315, 310, 185, CYAN)
    f.text(193, 354, "TOP MODULE", 17, CYAN, 1, "mm")
    f.text(193, 402, TOP, 25, WHITE, 2, "mm")
    f.text(193, 456, f"{len(top['ports'])} ports   /   9 children", 18, GRAY, 0, "mm")
    children = sorted((int(c["attributes"]["src"].split(":")[1].split(".")[0]), n, c)
                      for n, c in top["cells"].items() if n.startswith("u_"))
    require(len(children) == 9, "Unexpected top-level instances")
    for x, label in [(455, "INSTANCE"), (780, "MODULE"), (1130, "PORTS"), (1260, "SOURCE")]:
        f.text(x, 114, label, 16, GRAY, 1)
    f.d.line((348, 407, 387, 407), LINE, 3)
    f.d.line((387, 170, 387, 762), LINE, 3)
    for i, (line, name, child) in enumerate(children):
        y = 170 + 74*i
        key = short(child["type"])
        color = COLORS[key]
        f.d.line((387, y, 430, y), color, 3)
        f.d.ellipse((382, y-5, 392, y+5), color)
        f.box(430, y-29, 970, 58)
        f.text(455, y, name, 22, color, 2)
        f.text(780, y, "lpddr4_"+key, 21, WHITE, 2)
        f.text(1155, y, len(child["connections"]), 20, WHITE, 2, "mm")
        f.text(1260, y, f"L{line}", 20, GRAY, 2)
    f.save("02_hierarchy")


def nets(module):
    return {name: tuple(info["bits"]) for name, info in module["netnames"].items()}


def drivers(module):
    return {tuple(c["connections"]["Y"]): (c["type"], c["connections"])
            for c in module["cells"].values() if "Y" in c["connections"]}


def read_path(dfi):
    # Trace both output cones back to named inputs or register Q nets.
    wires, cells = nets(dfi), drivers(dfi)
    leaves = {wires[n]: n for n in ("rd_fifo_cnt", "rd_beat_q", "dfi_rddata_valid")}

    def trace(bits):
        if bits in leaves:
            return leaves[bits]
        if all(b in ("0", "1") for b in bits):
            return int("".join(reversed(bits)), 2)
        op, pins = cells[bits]
        return (op, trace(tuple(pins["A"])), trace(tuple(pins["B"])))

    valid = "dfi_rddata_valid"
    nonempty = ("$gt", "rd_fifo_cnt", 0)
    last = ("$eq", "rd_beat_q", 7)
    we, pop = (trace(wires[k]) for k in ("rd_beat_we", "rd_pop"))
    require(we == ("$logic_and", valid, nonempty), we)
    require(pop == ("$logic_and", ("$logic_and", valid, last), nonempty), pop)
    f = Frame("3. Elaborated RTL schematic  /  Read return path",
              "lpddr4_dfi_v1_if   •   Two combinational cones extracted from the Yosys JSON netlist",
              "Source   rtl/lpddr4_dfi_v1_if.v    |    Named inputs and register Q nets form the left boundary.")
    for y, label, detail, color in [
            (108, "A    Write the returned beat", "A valid beat needs a pending read.", GREEN),
            (419, "B    Pop the read command", "Only the eighth beat releases the FIFO entry.", CYAN)]:
        f.text(48, y+10, label, 23, color, 1)
        f.text(1390, y+10, detail, 20, GRAY, 0, "rm")

    def node(x, y, w, title, detail, color):
        f.box(x, y-39, w, 78, color)
        f.text(x+w//2, y-12, title, 20, WHITE, 2, "mm")
        f.text(x+w//2, y+15, detail, 17, color, 0, "mm")

    for y, color, output, desc in [(237, GREEN, "rd_beat_we", "pool write enable"),
                                   (630, CYAN, "rd_pop", "advance read head")]:
        node(895, y, 196, "$logic_and", "AND", color)
        f.arrow(1091, y, 1160, color)
        node(1160, y, 230, output, desc, color)
        node(47, y+90, 245, "rd_fifo_cnt", "3-bit register", GRAY)
        f.arrow(292, y+90, 559, GRAY)
        node(559, y+90, 203, "$gt", "count > 0", GOLD)
        f.d.line((762, y+90, 827, y+90, 827, y+19), GOLD, 3)
        f.arrow(827, y+19, 895, GOLD)
    node(47, 218, 245, valid, "1-bit input", GRAY)
    f.arrow(292, 218, 895, GREEN)
    node(47, 506, 245, valid, "1-bit input", GRAY)
    f.d.line((292, 506, 530, 506, 530, 554), GRAY, 3)
    f.arrow(530, 554, 559, GRAY)
    node(47, 594, 245, "rd_beat_q", "3-bit register", GRAY)
    f.arrow(292, 594, 330, GRAY)
    node(330, 594, 186, "$eq", "beat = 7", GOLD)
    f.arrow(516, 594, 559, GOLD)
    node(559, 574, 203, "$logic_and", "AND", CYAN)
    f.d.line((762, 574, 827, 574, 827, 611), CYAN, 3)
    f.arrow(827, 611, 895, CYAN)
    f.save("03_read_path")


def mapper(module):
    wires, cells = nets(module), drivers(module)
    addr = wires["byte_addr"]
    line = wires["line_addr"]
    require(addr[:6] == wires["byte_off"] and addr[6:] == line, "Address split changed")

    def expr(bits):
        if bits in cells:
            op, pins = cells[bits]
            require(op == "$xor", op)
            return " ^ ".join(expr(tuple(pins[k])) for k in ("A", "B"))
        lo = line.index(bits[0])
        hi = lo + len(bits) - 1
        require(bits == line[lo:hi+1], "Non-contiguous line address bits")
        return f"L[{hi}:{lo}]"

    def decode(name):
        op, mux = cells[wires[name]]
        require(op == "$pmux", op)
        width = len(mux["Y"])
        modes = {}
        for i, net in enumerate(mux["S"]):
            gate, pins = cells[(net,)]
            require(tuple(pins["A"]) == wires["map_sel"] and gate in ("$eq", "$logic_not"), gate)
            sel = 0 if gate == "$logic_not" else int("".join(reversed(pins["B"])), 2)
            modes[sel] = expr(tuple(mux["B"][i*width:(i+1)*width]))
        require(sorted(modes) == [0, 1, 2, 3], modes)
        return modes

    row, bank, col = map(decode, ["row", "bank", "col"])
    require(set(row.values()) == {"L[23:9]"}, row)
    f = Frame("4. Address mapper  /  Bank selection",
              "lpddr4_addr_mapper   •   Decoded $pmux inputs, grouped by map_sel   •   ^ denotes bitwise XOR",
              "Source   rtl/lpddr4_addr_mapper.v    |    Both XOR operators are 3 bits wide. All four modes preserve the byte offset.")
    for x, w, label, detail, color in [
            (42, 1084, "L = byte_addr[29:6]", "24-bit line address", CYAN),
            (1126, 272, "byte_addr[5:0]", "Byte offset", GRAY)]:
        f.box(x, 109, w, 90, color)
        f.text(x+w//2, 137, label, 23, color, 2, "mm")
        f.text(x+w//2, 171, detail, 18, WHITE, 0, "mm")
    f.text(42, 251, "map_sel", 18, GRAY, 2)
    f.text(395, 251, "BANK INPUT   /   3 BITS", 17, GRAY, 1)
    f.text(1150, 251, "COLUMN   /   6 BITS", 17, GRAY, 1)
    for i, name in enumerate(("RoBaCo", "RoCoBa", "RoBaCo-XOR", "RoBaCo-XOR1")):
        y = 315 + 96*i
        color = GOLD if "^" in bank[i] else CYAN
        f.text(48, y, f"{i:02b}", 24, VIOLET, 2)
        f.text(121, y, name, 20, WHITE, 1)
        f.box(338, y-33, 399, 66, color)
        f.text(537, y, bank[i], 24, color, 2, "mm")
        f.arrow(737, y, 807, color)
        f.box(1138, y-33, 260, 66)
        f.text(1268, y, col[i], 23, WHITE, 2, "mm")
    f.box(807, 282, 235, 354, TEAL)
    for y, label, size, color in [(390, "$pmux", 29, TEAL), (453, "4 inputs", 20, GRAY),
                                  (508, "bank[2:0]", 23, WHITE)]:
        f.text(924, y, label, size, color, 2, "mm")
    f.box(42, 690, 1356, 85, LINE, PANEL)
    f.text(78, 733, "Fixed fields", 20, GRAY, 1)
    f.text(371, 733, "row[14:0] = L[23:9]", 22, CYAN, 2)
    f.text(836, 733, "byte_off = byte_addr[5:0]", 22, WHITE, 2)
    f.save("04_address_mapper")


def resources(counts):
    total = sum(counts.values())
    f = Frame("10. RTLIL cells by module",
              "Yosys   /   proc → opt_clean   •   Local counts before technology mapping   •   One instance per child",
              "Source   reports/pnr/rtl_p4_c4.json    |    Cells may span multiple bits. Physical area and mapped gate counts differ.")
    f.text(44, 133, f"{total:,}", 42, WHITE, 1)
    f.text(232, 137, "cells across 10 modules", 23, GRAY)
    f.text(1179, 144, "CELLS", 17, GRAY, 1, "rm")
    f.text(1385, 144, "SHARE", 17, GRAY, 1, "rm")
    for i, (key, count) in enumerate(sorted(counts.items(), key=lambda p: -p[1])):
        y = 214 + 60*i
        name = "mc_top (local)" if key == "mc_top" else key
        f.text(48, y, name, 22, WHITE, 2)
        f.d.rectangle([315, y-12, 987, y+12], "#26344c")
        size = max(1, round(672 * count / max(counts.values())))
        f.d.rectangle([315, y-12, 314+size, y+12], COLORS[key])
        f.text(1179, y, f"{count:,}", 23, WHITE, 2, "rm")
        f.text(1385, y, f"{count/total:.2%}", 21, GRAY, 2, "rm")
    f.save("10_resources")


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    top, modules, counts, report = elaborate()
    hierarchy(top)
    read_path(modules[top["cells"]["u_dfi_if"]["type"]])
    mapper(modules["lpddr4_addr_mapper"])
    resources(counts)
    with (ROOT / "reports/pnr/rtl_p4_c4.json").open("w", encoding="utf-8", newline="\n") as out:
        json.dump(report, out, indent=2, sort_keys=True)
        out.write("\n")
    print(report["creator"], report["parameters"], sum(counts.values()), "RTLIL cells")
