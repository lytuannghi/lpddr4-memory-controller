#!/usr/bin/env python3
"""Targeted post-DRT Liberty Slew/Cap ECO worker for OpenROAD.

Reads a pre-extracted list of Liberty-violating nets across all 9 PVT corners
from VIOL_NETS_TXT, upsizes their driver cells (e.g. _1 -> _4, _2 -> _8) or
inserts a repeater buffer (buf_4) when already strong / high-fanout, legalizes
placement, and runs incremental FIXED-wire detailed_route + check_antennas.
"""
import json
import os
import re

import odb
import openroad
from openroad import Design, Tech

IN_ODB = os.environ["IN_ODB"]
VIOL_NETS_TXT = os.environ["VIOL_NETS_TXT"]
OUT_PREFIX = os.environ["OUT_PREFIX"]
ITER_NUM = int(os.environ.get("ITER_NUM", "1"))
STATE_JSON = os.environ["STATE_JSON"]
os.makedirs(os.path.dirname(OUT_PREFIX), exist_ok=True)


def clamp_to_core(core, x, y):
    margin = 2000
    return (
        max(core.xMin() + margin, min(core.xMax() - margin, int(x))),
        max(core.yMin() + margin, min(core.yMax() - margin, int(y))),
    )


def find_stronger_master(db, master):
    name = master.getName()
    m = re.match(r"^(sky130_fd_sc_hd__[a-z0-9]+_)(\d+)$", name)
    if not m:
        return None
    prefix, cur_d = m.group(1), int(m.group(2))
    # Step up 2x-4x conservatively to avoid congestion while killing slew/cap
    for cand_d in (4, 8, 6, 2, 12, 16):
        if cand_d > cur_d:
            cand = db.findMaster(f"{prefix}{cand_d}")
            if cand is not None:
                return cand
    return None


def main():
    viol_nets = [ln.strip() for ln in open(VIOL_NETS_TXT, encoding="utf-8") if ln.strip()]
    viol_set = set(viol_nets)
    print(f"[DRV_ECO] iter={ITER_NUM} target_viol_nets={len(viol_set)}", flush=True)

    tech = Tech()
    tech.readLef("/pdk/sky130A/libs.ref/sky130_fd_sc_hd/techlef/sky130_fd_sc_hd__nom.tlef")
    for lef in sorted(os.listdir("/pdk/sky130A/libs.ref/sky130_fd_sc_hd/lef")):
        if lef.endswith(".lef"):
            tech.readLef(f"/pdk/sky130A/libs.ref/sky130_fd_sc_hd/lef/{lef}")
    tech.readLiberty("/pdk/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib")

    design = Design(tech)
    design.readDb(IN_ODB)
    db = openroad.get_db()
    block = design.getBlock()
    core = block.getCoreArea()

    if ITER_NUM == 1:
        buf_master = db.findMaster("sky130_fd_sc_hd__buf_4")
    else:
        buf_master = (
            db.findMaster("sky130_fd_sc_hd__buf_12")
            or db.findMaster("sky130_fd_sc_hd__buf_16")
            or db.findMaster("sky130_fd_sc_hd__buf_8")
            or db.findMaster("sky130_fd_sc_hd__buf_4")
        )
    assert buf_master is not None, "Missing sky130_fd_sc_hd__buf_*"

    # Snapshot original placement status so untouched cells stay FIRM
    existing_insts = []
    for inst in block.getInsts():
        orig_st = inst.getPlacementStatus()
        x, y = inst.getLocation()
        existing_insts.append((inst, (x, y, inst.getOrient()), orig_st))
        inst.setPlacementStatus("FIRM")

    dirty_nets = set()
    upsized = 0
    buffered = 0
    unmatched_nets = []

    def find_odb_net(raw_name):
        cands = [raw_name]
        s = raw_name[1:] if raw_name.startswith("\\") else raw_name
        cands.append(s)
        cands.append(s.replace("[", "\\[").replace("]", "\\]"))
        for cand in cands:
            n = block.findNet(cand)
            if n is not None:
                return n
        return None

    for raw_name in viol_nets:
        net = find_odb_net(raw_name)
        if net is None:
            unmatched_nets.append(raw_name)
            continue
        net_name = net.getName()
        if net.isSpecial():
            continue
        drv_iterm = None
        sink_iterms = []
        for it in net.getITerms():
            if it.getIoType() == "OUTPUT":
                drv_iterm = it
            elif it.getIoType() == "INPUT":
                sink_iterms.append(it)
        if drv_iterm is None:
            # Handle primary input port (e.g. clk -> clkbuf_0_clk/A) by inserting a buffer near the BTerm
            bterms = list(net.getBTerms())
            if bterms and len(sink_iterms) >= 1:
                bpins = list(bterms[0].getBPins())
                bb = bpins[0].getBBox() if bpins else None
                px = (bb.xMin() + bb.xMax()) // 2 if bb else (core.xMin() + core.xMax()) // 2
                py = (bb.yMin() + bb.yMax()) // 2 if bb else core.yMin() + 2000
                bx, by = clamp_to_core(core, px, py)
                in_buf_m = db.findMaster("sky130_fd_sc_hd__clkbuf_8") or buf_master
                binst = odb.dbInst.create(block, in_buf_m, f"DRV_ECO_INBUF_{ITER_NUM}_{buffered}")
                binst.setOrient("R0")
                binst.setLocation(bx, by)
                print(f"[DRV_ECO] INBUF {net_name} at ({bx}, {by}) near BTerm bbox=({px}, {py})", flush=True)
                binst.setPlacementStatus("PLACED")
                new_net = odb.dbNet.create(block, f"{net_name}__drv_in_{ITER_NUM}_{buffered}")
                for it in sink_iterms:
                    it.disconnect()
                    it.connect(new_net)
                binst.findITerm("A").connect(net)
                binst.findITerm("X").connect(new_net)
                dirty_nets.add(net_name)
                dirty_nets.add(new_net.getName())
                buffered += 1
            continue
        drv_inst = drv_iterm.getInst()
        drv_master = drv_inst.getMaster()
        dx_drv, dy_drv = drv_inst.getLocation()
        stronger = find_stronger_master(db, drv_master)
        logic_sinks = [it for it in sink_iterms if "diode" not in it.getInst().getMaster().getName()]
        diode_sinks = [it for it in sink_iterms if "diode" in it.getInst().getMaster().getName()]

        if ITER_NUM == 1:
            if stronger is not None and len(sink_iterms) <= 10:
                drv_inst.swapMaster(stronger)
                drv_inst.setPlacementStatus("PLACED")
                upsized += 1
                for it in drv_inst.getITerms():
                    inet = it.getNet()
                    if inet is not None and not inet.isSpecial():
                        dirty_nets.add(inet.getName())
            elif len(sink_iterms) >= 2:
                sx = sum(it.getInst().getLocation()[0] for it in sink_iterms) // len(sink_iterms)
                sy = sum(it.getInst().getLocation()[1] for it in sink_iterms) // len(sink_iterms)
                bx, by = clamp_to_core(core, sx, sy)
                binst = odb.dbInst.create(block, buf_master, f"DRV_ECO_BUF_{ITER_NUM}_{buffered}")
                binst.setOrient(drv_inst.getOrient())
                binst.setLocation(bx, by)
                binst.setPlacementStatus("PLACED")
                new_net = odb.dbNet.create(block, f"{net_name}__drv_eco_{ITER_NUM}_{buffered}")
                half = max(1, len(sink_iterms) // 2)
                for it in sink_iterms[:half]:
                    it.disconnect()
                    it.connect(new_net)
                binst.findITerm("A").connect(net)
                binst.findITerm("X").connect(new_net)
                dirty_nets.add(net_name)
                dirty_nets.add(new_net.getName())
                buffered += 1
        elif stronger is not None and len(logic_sinks) <= 6:
            drv_inst.swapMaster(stronger)
            drv_inst.setPlacementStatus("PLACED")
            upsized += 1
            for it in drv_inst.getITerms():
                inet = it.getNet()
                if inet is not None and not inet.isSpecial():
                    dirty_nets.add(inet.getName())
        elif len(logic_sinks) >= 2:
            # Upsize driver too if possible
            if stronger is not None:
                drv_inst.swapMaster(stronger)
                drv_inst.setPlacementStatus("PLACED")
                upsized += 1
                for it in drv_inst.getITerms():
                    inet = it.getNet()
                    if inet is not None and not inet.isSpecial():
                        dirty_nets.add(inet.getName())
            # Sort logic sinks by distance from driver so only genuinely nearby sinks (<60 um = 60000 DBU) stay on original net
            def dist2_drv(it):
                sx, sy = it.getInst().getLocation()
                return (sx - dx_drv) ** 2 + (sy - dy_drv) ** 2

            logic_by_dist = sorted(logic_sinks, key=dist2_drv)
            near_sinks = [it for it in logic_by_dist if dist2_drv(it) <= 60000 ** 2]
            if not near_sinks:
                near_sinks = [logic_by_dist[0]]
            far_sinks = [it for it in logic_by_dist if it not in near_sinks]
            # Sort far sinks by angle/x around driver and split into small clusters <= 3
            far_sorted = sorted(far_sinks, key=lambda it: (it.getInst().getLocation()[0], it.getInst().getLocation()[1]))
            clusters = [far_sorted[i : i + 3] for i in range(0, len(far_sorted), 3)]
            cluster_nets = [(net, near_sinks)]
            for cl in clusters:
                cx = sum(it.getInst().getLocation()[0] for it in cl) // len(cl)
                cy = sum(it.getInst().getLocation()[1] for it in cl) // len(cl)
                # Place buffer close to driver (1/4 toward cluster centroid) so input slew stays tiny
                bx, by = clamp_to_core(core, (3 * dx_drv + cx) // 4, (3 * dy_drv + cy) // 4)
                binst = odb.dbInst.create(block, buf_master, f"DRV_ECO_BUF_{ITER_NUM}_{buffered}")
                binst.setOrient(drv_inst.getOrient())
                binst.setLocation(bx, by)
                binst.setPlacementStatus("PLACED")
                new_net = odb.dbNet.create(block, f"{net_name}__drv_eco_{ITER_NUM}_{buffered}")
                for it in cl:
                    it.disconnect()
                    it.connect(new_net)
                binst.findITerm("A").connect(net)
                binst.findITerm("X").connect(new_net)
                dirty_nets.add(net_name)
                dirty_nets.add(new_net.getName())
                cluster_nets.append((new_net, cl))
                buffered += 1
            # Keep every local diode paired on the same net as its nearest logic sink!
            for dit in diode_sinks:
                lx, ly = dit.getInst().getLocation()
                best_net = net
                best_d2 = 1 << 60
                for cnet, csinks in cluster_nets:
                    for ls in csinks:
                        sx, sy = ls.getInst().getLocation()
                        d2 = (lx - sx) ** 2 + (ly - sy) ** 2
                        if d2 < best_d2:
                            best_d2 = d2
                            best_net = cnet
                if best_net != net:
                    dit.disconnect()
                    dit.connect(best_net)

    if unmatched_nets:
        raise RuntimeError(f"Unmatched {len(unmatched_nets)} target nets in ODB: {unmatched_nets[:10]}")
    print(f"[DRV_ECO] iter={ITER_NUM} matched={len(viol_set)}/{len(viol_set)} upsized={upsized} buffered={buffered} dirty_nets={len(dirty_nets)}", flush=True)

    has_vpwr = block.findNet("VPWR") is not None
    pwr_net = "VPWR" if has_vpwr else "VDD"
    gnd_net = "VGND" if has_vpwr else "VSS"
    design.evalTclString(f"""
add_global_connection -net {pwr_net} -inst_pattern {{.*}} -pin_pattern {{^{pwr_net}$|^VPB$}} -power
add_global_connection -net {gnd_net} -inst_pattern {{.*}} -pin_pattern {{^{gnd_net}$|^VNB$}} -ground
global_connect
set_placement_padding -masters {{sky130_fd_sc_hd__diode_2}} -right 2
detailed_placement
check_placement -verbose
""")

    for inst, orig_xyo, orig_status in existing_insts:
        inst.setPlacementStatus(orig_status)
        nx, ny = inst.getLocation()
        if (nx, ny, inst.getOrient()) != orig_xyo:
            for it in inst.getITerms():
                inet = it.getNet()
                if inet is not None and not inet.isSpecial():
                    dirty_nets.add(inet.getName())

    for net in block.getNets():
        if net.isSpecial():
            continue
        if net.getName() in dirty_nets:
            w = net.getWire()
            if w is not None:
                odb.dbWire.destroy(w)
            net.clearGuides()
            net.setWireType("ROUTED")
        else:
            net.setWireType("FIXED")

    drc_rpt = f"{OUT_PREFIX}.drc"
    ant_out = f"{OUT_PREFIX}_ant.rpt"
    design.evalTclString(f"""
set_routing_layers -signal met1-met5 -clock met3-met5
set_global_routing_layer_adjustment li1 0.99
set_global_routing_layer_adjustment met1-met5 0.3
global_route -congestion_iterations 50 -verbose
set_thread_count 4
detailed_route -bottom_routing_layer met1 -top_routing_layer met5 -output_drc "{drc_rpt}" -droute_end_iter 64 -or_seed {100 + ITER_NUM} -verbose 1
check_antennas -report_file "{ant_out}"
""")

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
    if unrouted_nets != 0 or bad_wiretype != 0:
        raise RuntimeError(f"DRV ECO failed: unrouted={unrouted_nets} bad_wiretype={bad_wiretype}")

    ant_txt = open(ant_out, encoding="utf-8", errors="replace").read()
    ant_pins = ant_txt.count("(VIOLATED)")
    if not os.path.isfile(drc_rpt):
        raise RuntimeError(f"Missing expected TrDRC report: {drc_rpt}")
    drc_txt = open(drc_rpt, encoding="utf-8", errors="replace").read()
    drc_cnt = len(re.findall(r"^\s*violation type:", drc_txt, re.M))
    if drc_cnt != 0:
        raise RuntimeError(f"DRV ECO failed closed: TrDRC={drc_cnt} != 0 ({drc_rpt})")

    design.writeDb(f"{OUT_PREFIX}.odb")
    design.writeDef(f"{OUT_PREFIX}.def")
    design.evalTclString(f'write_verilog "{OUT_PREFIX}.nl.v"')
    design.evalTclString(f'write_verilog -include_pwr_gnd "{OUT_PREFIX}.pnl.v"')

    st = {
        "iter": ITER_NUM,
        "upsized": upsized,
        "buffered": buffered,
        "dirty_nets": len(dirty_nets),
        "ant_pins": ant_pins,
        "drc_cnt": drc_cnt,
    }
    with open(STATE_JSON, "w", encoding="utf-8") as f:
        json.dump(st, f, indent=2)
    print(f"[DRV_ECO] DONE: {st}", flush=True)


if __name__ == "__main__":
    main()
