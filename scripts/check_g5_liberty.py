#!/usr/bin/env python3
import json
import os
import pathlib
import sys

from scripts.extract_g5_reports import analyze_postroute_nl, parse_checks_rpt, parse_liberty_limits

tag = sys.argv[1] if len(sys.argv) > 1 else "g5_v2_p4c4_20mhz_drv1"
runs_host = pathlib.Path(os.environ.get("RUNS_HOST", str(pathlib.Path.home() / "lpddr4_runs" / "g5_v2_gds")))
rd = runs_host / "runs" / tag
nl = rd / "final" / "nl" / "lpddr4_mc_top.nl.v"
sta = sorted(rd.glob("*-openroad-stapostpnr"))[-1]
m = json.loads((rd / "final" / "metrics.json").read_text())
ic = analyze_postroute_nl(str(nl), [])["inst_cell"]
ld = pathlib.Path.home() / ".volare/sky130A/libs.ref/sky130_fd_sc_hd/lib"
pvt = {
    "tt": parse_liberty_limits(str(ld / "sky130_fd_sc_hd__tt_025C_1v80.lib")),
    "ss": parse_liberty_limits(str(ld / "sky130_fd_sc_hd__ss_100C_1v60.lib")),
    "ff": parse_liberty_limits(str(ld / "sky130_fd_sc_hd__ff_n40C_1v95.lib")),
}
print(
    f"TAG={tag} ANT_PINS={m.get('antenna__violating__pins')} "
    f"SETUP={m.get('timing__setup__ws')} HOLD={m.get('timing__hold__ws')}"
)
corners = [
    "nom_tt_025C_1v80", "nom_ss_100C_1v60", "nom_ff_n40C_1v95",
    "min_tt_025C_1v80", "min_ss_100C_1v60", "min_ff_n40C_1v95",
    "max_tt_025C_1v80", "max_ss_100C_1v60", "max_ff_n40C_1v95",
]
tot_s, tot_c = 0, 0
for c in corners:
    k = "ss" if "_ss_" in c else ("ff" if "_ff_" in c else "tt")
    p = parse_checks_rpt(str(sta / c / "checks.rpt"), c, ic, pvt[k])
    ls, lc = p["max_slew"]["lib_vio"], p["max_cap"]["lib_vio"]
    tot_s += ls
    tot_c += lc
    print(f"  {c}: lib_slew={ls} lib_cap={lc} worst_s={p['max_slew']['lib_worst']} worst_c={p['max_cap']['lib_worst']}")
print(f"TOTAL_LIB_VIO: slew={tot_s} cap={tot_c}")
