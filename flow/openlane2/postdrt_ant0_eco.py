#!/usr/bin/env python3
"""Single-iteration deterministic incremental FIXED-wire OpenROAD Antenna-0 ECO worker.

Run in a FRESH openroad -python process per iteration (no stale memory/guides!):
    openroad -python -exit -no_init -no_splash /work/flow/openlane2/postdrt_ant0_eco.py

Env vars:
    IN_ODB       : input routed ODB (iter 1: r9/40 post-DRT ODB; iter 2+: eco_iter{k-1}.odb)
    ANT_RPT_IN   : antenna report to fix (iter 1: r9/42 post-DRT report; iter 2+: prev iter{k-1}_ant.rpt)
    OUT_PREFIX   : e.g. /cfg/eco_r9_ant0/iter2
    ITER_NUM     : 1, 2, ...
    STATE_JSON   : persistent JSON tracking repaired_diode / repaired_buf across iterations
    ECO_MODE     : "global" (iter 1: r9/38/1 + global_route + 1-thread DRT, exact iter1 repro)
                   or "incremental" (default; iter 2+: FIRM existing cells + FIXED clean wires + 4-thread DRT)
"""
import json
import os
import re
import sys

import odb
import openroad
from openroad import Design, Tech

IN_ODB = os.environ["IN_ODB"]
ANT_RPT_IN = os.environ["ANT_RPT_IN"]
OUT_PREFIX = os.environ["OUT_PREFIX"]
ITER_NUM = int(os.environ.get("ITER_NUM", "1"))
STATE_JSON = os.environ["STATE_JSON"]
ECO_MODE = os.environ.get("ECO_MODE", "incremental").strip().lower()
if ECO_MODE not in ("global", "incremental"):
    raise RuntimeError(f"Unsupported ECO_MODE={ECO_MODE!r} (expected 'global' or 'incremental')")
UPPER_LAYERS = {"via3", "met4", "via4", "met5"}
os.makedirs(os.path.dirname(OUT_PREFIX), exist_ok=True)


def parse_antenna_rpt(path):
    viols = []
    cur_net = cur_inst = cur_pin = cur_layer = None
    re_net = re.compile(r"^Net:\s+(\S+)")
    re_pin = re.compile(r"^\s*Pin:\s+(\S+)/([^/\s]+)\s+\(")
    re_lay = re.compile(r"^\s*Layer:\s+(\S+)")
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            mn = re_net.match(line)
            if mn:
                cur_net = mn.group(1)
                cur_inst = cur_pin = cur_layer = None
                continue
            mp = re_pin.match(line)
            if mp:
                cur_inst, cur_pin = mp.group(1), mp.group(2)
                cur_layer = None
                continue
            ml = re_lay.match(line)
            if ml:
                cur_layer = ml.group(1)
                continue
            if "(VIOLATED)" in line and cur_net and cur_inst and cur_pin and cur_layer:
                viols.append((cur_net, cur_inst, cur_pin, cur_layer))
    return list(dict.fromkeys(viols))


def parse_trdrc_count(path):
    if not os.path.isfile(path):
        raise RuntimeError(f"Missing expected TrDRC report: {path}")
    txt = open(path, "r", encoding="utf-8", errors="replace").read()
    return len(re.findall(r"^\s*violation type:", txt, re.M))


def clamp_to_core(core, x, y):
    margin = 2000
    xmin, xmax = core.xMin() + margin, core.xMax() - margin
    ymin, ymax = core.yMin() + margin, core.yMax() - margin
    return max(xmin, min(xmax, int(x))), max(ymin, min(ymax, int(y)))


def get_iterm_center(iterm, fallback_inst):
    bb = iterm.getBBox()
    if bb is not None and (bb.xMax() > bb.xMin() or bb.yMax() > bb.yMin()):
        return (bb.xMin() + bb.xMax()) // 2, (bb.yMin() + bb.yMax()) // 2
    return fallback_inst.getLocation()


def find_driver_center(net, fallback_xy):
    for it in net.getITerms():
        if it.isOutputSignal():
            return get_iterm_center(it, it.getInst())
    for bt in net.getBTerms():
        if bt.getIoType() == "INPUT":
            bb = bt.getBBox()
            if bb is not None and (bb.xMax() > bb.xMin() or bb.yMax() > bb.yMin()):
                return (bb.xMin() + bb.xMax()) // 2, (bb.yMin() + bb.yMax()) // 2
    return fallback_xy


def main():
    if os.path.isfile(STATE_JSON):
        st = json.load(open(STATE_JSON, "r", encoding="utf-8"))
        repaired_diode = {tuple(x) for x in st.get("repaired_diode", [])}
        repaired_buf = {tuple(x) for x in st.get("repaired_buf", [])}
        cum_diodes = int(st.get("cum_diodes", 0))
        cum_bufs = int(st.get("cum_bufs", 0))
    else:
        repaired_diode, repaired_buf, cum_diodes, cum_bufs = set(), set(), 0, 0

    viols_in = parse_antenna_rpt(ANT_RPT_IN)
    if not viols_in:
        raise RuntimeError(f"Expected non-empty antenna violations in {ANT_RPT_IN}")
    pin_layers = {}
    for n, i, p, l in viols_in:
        pin_layers.setdefault((n, i, p), set()).add(l)
    print(
        f"[ANT0_ECO] iter={ITER_NUM} INPUT rpt={ANT_RPT_IN} "
        f"nets={len({v[0] for v in viols_in})} pins={len(pin_layers)} rows={len(viols_in)}",
        flush=True,
    )

    tech = Tech()
    design = Design(tech)
    design.readDb(IN_ODB)
    db = openroad.get_db()
    block = design.getBlock()
    core = block.getCoreArea()

    diode_master = db.findMaster("sky130_fd_sc_hd__diode_2")
    buf_master = db.findMaster("sky130_fd_sc_hd__buf_4")
    if diode_master is None or buf_master is None:
        raise RuntimeError("Missing diode_2 or buf_4 master in ODB!")

    # Snapshot every existing instance's placement. In incremental mode, freeze PLACED
    # cells as FIRM so detailed_placement ONLY legalizes newly inserted ECO cells.
    existing_insts = []
    for inst in block.getInsts():
        x, y = inst.getLocation()
        orient = inst.getOrient()
        status = inst.getPlacementStatus()
        existing_insts.append((inst, (x, y, orient), status))
        if ECO_MODE == "incremental" and status == "PLACED":
            inst.setPlacementStatus("FIRM")

    diodes_it = 0
    bufs_it = 0
    dirty_nets = set()
    missing = []
    for idx, (nname, iname, pname) in enumerate(sorted(pin_layers.keys())):
        layers = pin_layers[(nname, iname, pname)]
        net = block.findNet(nname) or block.findNet(nname.replace("[", r"\[").replace("]", r"\]"))
        inst = block.findInst(iname) or block.findInst(iname.replace("[", r"\[").replace("]", r"\]"))
        if net is None or inst is None:
            missing.append((nname, iname, pname))
            continue
        iterm = inst.findITerm(pname)
        if iterm is None:
            missing.append((nname, iname, pname))
            continue

        dirty_nets.add(net.getName())
        px, py = get_iterm_center(iterm, inst)
        orient = inst.getOrient()
        is_clk = (net.getSigType() == "CLOCK")
        has_upper = any(l in UPPER_LAYERS for l in layers)
        key = (nname, iname, pname)

        use_buf = (not is_clk) and (key not in repaired_buf) and (has_upper or (key in repaired_diode))
        if use_buf:
            if has_upper:
                dx, dy = find_driver_center(net, (px, py))
                bx, by = clamp_to_core(core, (dx + px) // 2, (dy + py) // 2)
            else:
                bx, by = clamp_to_core(core, px, py)
            binst = odb.dbInst.create(block, buf_master, f"ANT_ECO_B_{ITER_NUM}_{idx}")
            binst.setOrient(orient)
            binst.setLocation(bx, by)
            binst.setPlacementStatus("PLACED")
            new_net = odb.dbNet.create(block, f"ant_eco_net_{ITER_NUM}_{idx}")
            dirty_nets.add(new_net.getName())
            iterm.disconnect()
            iterm.connect(new_net)
            binst.findITerm("A").connect(net)
            binst.findITerm("X").connect(new_net)

            dinst = odb.dbInst.create(block, diode_master, f"ANT_ECO_BD_{ITER_NUM}_{idx}")
            dinst.setOrient(orient)
            dinst.setLocation(bx, by)
            dinst.setPlacementStatus("PLACED")
            dinst.findITerm("DIODE").connect(net)
            diodes_it += 1

            if has_upper:
                vx, vy = clamp_to_core(core, px, py)
                d2inst = odb.dbInst.create(block, diode_master, f"ANT_ECO_VD_{ITER_NUM}_{idx}")
                d2inst.setOrient(orient)
                d2inst.setLocation(vx, vy)
                d2inst.setPlacementStatus("PLACED")
                d2inst.findITerm("DIODE").connect(new_net)
                diodes_it += 1

            repaired_buf.add(key)
            bufs_it += 1
        else:
            off = 0 if key not in repaired_diode else (1400 * ((-1) ** ITER_NUM))
            dx, dy = clamp_to_core(core, px + off, py)
            dinst = odb.dbInst.create(block, diode_master, f"ANT_ECO_D_{ITER_NUM}_{idx}")
            dinst.setOrient(orient)
            dinst.setLocation(dx, dy)
            dinst.setPlacementStatus("PLACED")
            dinst.findITerm("DIODE").connect(net)
            repaired_diode.add(key)
            diodes_it += 1

    if missing:
        raise RuntimeError(f"Failed to match {len(missing)} violating pins in ODB: {missing[:10]}")

    cum_diodes += diodes_it
    cum_bufs += bufs_it
    print(
        f"[ANT0_ECO] iter={ITER_NUM} applied diodes={diodes_it} bufs={bufs_it} "
        f"(cum diodes={cum_diodes} bufs={cum_bufs})",
        flush=True,
    )

    # Legalize ONLY newly inserted ECO cells (existing cells are FIRM/LOCKED)
    design.evalTclString("""
add_global_connection -net VPWR -inst_pattern {.*} -pin_pattern {^VPWR$|^VPB$} -power
add_global_connection -net VGND -inst_pattern {.*} -pin_pattern {^VGND$|^VNB$} -ground
global_connect
set_placement_padding -masters {sky130_fd_sc_hd__diode_2} -right 2
detailed_placement
check_placement -verbose
""")

    # Restore original PlacementStatus and defensively catch any moved existing instance
    moved_existing_insts = 0
    for inst, orig_xyo, orig_status in existing_insts:
        if ECO_MODE == "incremental":
            inst.setPlacementStatus(orig_status)
        nx, ny = inst.getLocation()
        norient = inst.getOrient()
        if (nx, ny, norient) != orig_xyo:
            moved_existing_insts += 1
            for it in inst.getITerms():
                inet = it.getNet()
                if inet is not None and not inet.isSpecial():
                    dirty_nets.add(inet.getName())

    drc_rpt = f"{OUT_PREFIX}.drc"
    ant_out = f"{OUT_PREFIX}_ant.rpt"
    out_odb = f"{OUT_PREFIX}.odb"
    out_def = f"{OUT_PREFIX}.def"
    out_nl = f"{OUT_PREFIX}.nl.v"
    out_pnl = f"{OUT_PREFIX}.pnl.v"

    if ECO_MODE == "global":
        # Exact iter1 reproduction path: clear ALL non-special wires + guides, run full GRT + 1-thread DRT
        cleared_wires = 0
        frozen_nets = 0
        for net in block.getNets():
            if not net.isSpecial():
                w = net.getWire()
                if w is not None:
                    odb.dbWire.destroy(w)
                    cleared_wires += 1
                net.clearGuides()
        print(
            f"[ANT0_ECO] iter={ITER_NUM} mode=global moved_existing_insts={moved_existing_insts} "
            f"dirty_nets={len(dirty_nets)} cleared_wires={cleared_wires} frozen_nets=0",
            flush=True,
        )
        design.evalTclString(f"""
set_routing_layers -signal met1-met5 -clock met3-met5
set_global_routing_layer_adjustment li1 0.99
set_global_routing_layer_adjustment met1-met5 0.3
global_route -congestion_iterations 50 -verbose
detailed_route -bottom_routing_layer met1 -top_routing_layer met5 -output_drc "{drc_rpt}" -droute_end_iter 64 -or_seed {42 + ITER_NUM} -verbose 1
""")
    else:
        # Freeze ALL clean nets as FIXED and rip up wires ONLY on dirty_nets
        cleared_wires = 0
        frozen_nets = 0
        for net in block.getNets():
            if net.isSpecial():
                continue
            net.clearGuides()
            if net.getName() in dirty_nets:
                w = net.getWire()
                if w is not None:
                    odb.dbWire.destroy(w)
                    cleared_wires += 1
                net.setWireType("ROUTED")
            else:
                net.setWireType("FIXED")
                frozen_nets += 1
        print(
            f"[ANT0_ECO] iter={ITER_NUM} mode=incremental moved_existing_insts={moved_existing_insts} "
            f"dirty_nets={len(dirty_nets)} cleared_wires={cleared_wires} frozen_nets={frozen_nets}",
            flush=True,
        )
        design.evalTclString(f"""
set_thread_count 4
set_routing_layers -signal met1-met5 -clock met3-met5
detailed_route -bottom_routing_layer met1 -top_routing_layer met5 -output_drc "{drc_rpt}" -droute_end_iter 64 -or_seed {42 + ITER_NUM} -verbose 1
""")

    # Restore wireType=ROUTED on every non-special net and verify routing completeness
    unrouted_nets = 0
    bad_wiretype = 0
    for net in block.getNets():
        if net.isSpecial():
            continue
        net.setWireType("ROUTED")
        if net.getWireType() != "ROUTED":
            bad_wiretype += 1
        if (len(net.getITerms()) + len(net.getBTerms())) >= 2 and net.getWire() is None:
            unrouted_nets += 1

    design.evalTclString(f"""
check_antennas -report_file "{ant_out}"
write_db "{out_odb}"
write_def "{out_def}"
write_verilog "{out_nl}"
write_verilog -include_pwr_gnd "{out_pnl}"
""")

    drc_cnt = parse_trdrc_count(drc_rpt)
    viols_out = parse_antenna_rpt(ant_out)
    out_nets = sorted({v[0] for v in viols_out})
    out_pins = sorted({(v[0], v[1], v[2]) for v in viols_out})
    lay_counts = {}
    for _, _, _, lay in viols_out:
        lay_counts[lay] = lay_counts.get(lay, 0) + 1

    print(
        f"[ANT0_ECO] iter={ITER_NUM} RESULT: TrDRC={drc_cnt} unrouted={unrouted_nets} bad_wiretype={bad_wiretype} "
        f"ant_nets={len(out_nets)} ant_pins={len(out_pins)} ant_rows={len(viols_out)} layers={lay_counts}",
        flush=True,
    )

    with open(STATE_JSON, "w", encoding="utf-8") as f:
        json.dump(
            {
                "iter": ITER_NUM,
                "drc_cnt": drc_cnt,
                "unrouted_nets": unrouted_nets,
                "bad_wiretype": bad_wiretype,
                "moved_existing_insts": moved_existing_insts,
                "dirty_nets": len(dirty_nets),
                "frozen_nets": frozen_nets,
                "ant_nets": len(out_nets),
                "ant_pins": len(out_pins),
                "ant_rows": len(viols_out),
                "layers": lay_counts,
                "cum_diodes": cum_diodes,
                "cum_bufs": cum_bufs,
                "repaired_diode": sorted([list(x) for x in repaired_diode]),
                "repaired_buf": sorted([list(x) for x in repaired_buf]),
            },
            f,
            indent=2,
        )

    if unrouted_nets != 0:
        raise RuntimeError(f"iter={ITER_NUM} left {unrouted_nets} unrouted non-special nets!")
    if bad_wiretype != 0:
        raise RuntimeError(f"iter={ITER_NUM} left {bad_wiretype} nets not restored to ROUTED!")
    if drc_cnt != 0:
        raise RuntimeError(f"iter={ITER_NUM} produced non-zero TrDRC={drc_cnt}!")


if __name__ == "__main__":
    main()
