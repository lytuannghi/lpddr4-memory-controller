#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
BASE_TAG="${BASE_TAG:-g5_v2_p4c4_20mhz_ant0}"
RUN_TAG="${RUN_TAG:-g5_v2_p4c4_20mhz_drv0}"
RUNS_HOST="${RUNS_HOST:-$HOME/lpddr4_runs/g5_v2_gds}"
BASE_DIR="$RUNS_HOST/runs/$BASE_TAG"
ECO_DIR="${ECO_DIR:-$RUNS_HOST/eco_g5_drv0}"
ECO_SUB="${ECO_SUB:-eco_g5_drv0}"
DRV_ITER="${DRV_ITER:-1}"
ANT_ITER_BASE="${ANT_ITER_BASE:-10}"
TO_STEP="${TO_STEP:-}"
RUN_DIR="$RUNS_HOST/runs/$RUN_TAG"
OUT_DIR="reports/pnr"
[[ "$RUN_TAG" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "ERROR: Invalid RUN_TAG=$RUN_TAG" >&2; exit 1; }
[ "$RUN_TAG" != "$BASE_TAG" ] || { echo "ERROR: RUN_TAG must not equal BASE_TAG=$BASE_TAG" >&2; exit 1; }
if [ -e "$RUN_DIR" ]; then
  if [ "${FORCE_CLEAN:-0}" = "1" ]; then
    rm -rf "$RUN_DIR"
  else
    echo "ERROR: $RUN_DIR already exists! Refusing to reuse stale run (set FORCE_CLEAN=1 or new RUN_TAG)." >&2
    exit 1
  fi
fi
mkdir -p "$OUT_DIR" "$ECO_DIR"

BASE_ODB="${BASE_ODB:-$RUNS_HOST/eco_g5_ant0/lpddr4_mc_top.odb}"
BASE_STATE="${BASE_STATE:-$RUNS_HOST/eco_g5_ant0/initial_state.json}"
STA_DIR=$(ls -1d "$BASE_DIR"/*-openroad-stapostpnr | tail -n 1)
if [ ! -f "$BASE_ODB" ] || [ ! -f "$BASE_STATE" ] || [ ! -d "$STA_DIR" ]; then
  echo "ERROR: Missing $BASE_ODB, $BASE_STATE, or $STA_DIR!" >&2
  exit 1
fi
BASE_ODB_REL="${BASE_ODB_REL:-/cfg/eco_g5_ant0/lpddr4_mc_top.odb}"

echo "=== [1/4] EXTRACT UNION OF LIBERTY-VIOLATING NETS ACROSS ALL 9 CORNERS ==="
python3 - "$STA_DIR" "$BASE_DIR/final/nl/lpddr4_mc_top.nl.v" "$ECO_DIR/viol_nets.txt" <<'PY'
import pathlib, re, sys
from scripts.extract_g5_reports import analyze_postroute_nl, parse_liberty_limits, parse_checks_rpt

sta_dir = pathlib.Path(sys.argv[1])
nl_path = pathlib.Path(sys.argv[2])
out_txt = pathlib.Path(sys.argv[3])

nl_stats = analyze_postroute_nl(str(nl_path), [])
inst_cell = nl_stats["inst_cell"]
lib_dir = pathlib.Path.home() / ".volare/sky130A/libs.ref/sky130_fd_sc_hd/lib"
lib_pvt = {
    "tt": parse_liberty_limits(str(lib_dir / "sky130_fd_sc_hd__tt_025C_1v80.lib")),
    "ss": parse_liberty_limits(str(lib_dir / "sky130_fd_sc_hd__ss_100C_1v60.lib")),
    "ff": parse_liberty_limits(str(lib_dir / "sky130_fd_sc_hd__ff_n40C_1v95.lib")),
}

# Build pin->net map from post-route NL
pin_to_net = {}
nl_txt = nl_path.read_text(errors="replace")
cur_inst = None
for m in re.finditer(r"^\s*sky130_(?:fd|ef)_sc_hd__\S+\s+(\S+)\s*\((.*?)\)\s*;", nl_txt, re.S | re.M):
    inst = m.group(1)
    body = m.group(2)
    for pm in re.finditer(r"\.(\w+)\s*\(\s*([^)\s]+)\s*\)", body):
        pin_to_net[(inst, pm.group(1))] = pm.group(2)

viol_nets = set()
corners = [
    "nom_tt_025C_1v80", "nom_ss_100C_1v60", "nom_ff_n40C_1v95",
    "min_tt_025C_1v80", "min_ss_100C_1v60", "min_ff_n40C_1v95",
    "max_tt_025C_1v80", "max_ss_100C_1v60", "max_ff_n40C_1v95",
]
for c in corners:
    pvt = "ss" if "_ss_" in c else ("ff" if "_ff_" in c else "tt")
    lims = lib_pvt[pvt]
    rpt = sta_dir / c / "checks.rpt"
    sec = None
    for line in rpt.read_text(errors="replace").splitlines():
        s = line.strip()
        if s.startswith("max slew"): sec = "slew"; continue
        if s.startswith("max capacitance"): sec = "cap"; continue
        if s.startswith("max fanout") or s.startswith("unconstrained"): sec = None; continue
        if sec in ("slew", "cap"):
            mm = re.match(r"^(\S+)/([^/\s]+)\s+([0-9.eE+-]+)\s+([0-9.eE+-]+)\s+([0-9.eE+-]+)\s+\(VIOLATED\)", s)
            if mm:
                inst, pin, _lim, val = mm.group(1), mm.group(2), float(mm.group(3)), float(mm.group(4))
                cell = inst_cell.get(inst)
                key = (cell, pin) if cell else None
                if key and key in lims:
                    lk = "max_transition" if sec == "slew" else "max_capacitance"
                    if lk in lims[key] and val > lims[key][lk] + 1e-9:
                        net = pin_to_net.get((inst, pin))
                        if net:
                            viol_nets.add(net)

out_txt.write_text("\n".join(sorted(viol_nets)) + "\n", encoding="utf-8")
print(f"EXTRACTED_LIBERTY_VIOL_NETS={len(viol_nets)}")
PY

if [ "${SKIP_DRV:-0}" != "1" ]; then
echo "=== [2/4] RUN TARGETED POST-DRT LIBERTY DRV ECO ==="
docker run --rm \
  --user "$(id -u):$(id -g)" \
  -e HOME=/tmp \
  -e PDK_ROOT=/pdk \
  -e IN_ODB="$BASE_ODB_REL" \
  -e VIOL_NETS_TXT="/cfg/$ECO_SUB/viol_nets.txt" \
  -e OUT_PREFIX="/cfg/$ECO_SUB/drv0" \
  -e ITER_NUM="$DRV_ITER" \
  -e STATE_JSON="/cfg/$ECO_SUB/drv0_state.json" \
  -v "$PWD:/work" \
  -v "$RUNS_HOST:/cfg" \
  -v "$HOME/.volare:/pdk" \
  -w /cfg \
  ghcr.io/efabless/openlane2:2.3.10 \
  openroad -python -exit -no_init -no_splash /work/flow/openlane2/postdrt_liberty_eco.py \
  > "$ECO_DIR/drv0_eco.log" 2>&1
cat "$ECO_DIR/drv0_state.json"
fi

CUR_ODB_REL="/cfg/$ECO_SUB/drv0.odb"
CUR_DEF_REL="/cfg/$ECO_SUB/drv0.def"
CUR_NL_REL="/cfg/$ECO_SUB/drv0.nl.v"
CUR_PNL_REL="/cfg/$ECO_SUB/drv0.pnl.v"
CUR_DRC_HOST="$ECO_DIR/drv0.drc"
CUR_NL_HOST="$ECO_DIR/drv0.nl.v"
CUR_LOG_HOST="$ECO_DIR/drv0_eco.log"

ANT_PINS=$(python3 -c "import json; print(json.load(open('$ECO_DIR/drv0_state.json'))['ant_pins'])")
if [ "$ANT_PINS" -gt 0 ]; then
  echo "=== [2b/4] CLEAN UP $ANT_PINS RESIDUAL ANTENNA PINS VIA INCREMENTAL ANT0 ECO ==="
  if [ "${REUSE_ANT_STATE:-0}" = "1" ]; then
    [ -f "$ECO_DIR/ant_cleanup_state.json" ] || { echo "ERROR: REUSE_ANT_STATE=1 requires existing $ECO_DIR/ant_cleanup_state.json" >&2; exit 1; }
    if [ -n "${EXPECTED_REPLAY_KEY:-}" ]; then
      python3 - "$ECO_DIR/ant_cleanup_state.json" "$ECO_DIR/drv0_ant.rpt" "$EXPECTED_REPLAY_KEY" <<'PY'
import json, pathlib, re, sys
st = json.loads(pathlib.Path(sys.argv[1]).read_text())
rpt_lines = pathlib.Path(sys.argv[2]).read_text(errors="replace").splitlines()
exp = tuple(sys.argv[3].split("/"))
assert len(exp) == 3, f"Bad EXPECTED_REPLAY_KEY={sys.argv[3]!r}"
repaired = {tuple(x) for x in st.get("repaired_diode", [])}
repaired_buf = {tuple(x) for x in st.get("repaired_buf", [])}
assert exp in repaired, f"FAIL-CLOSED: {exp} not in repaired_diode={sorted(repaired)}"
assert exp not in repaired_buf, f"FAIL-CLOSED: {exp} already in repaired_buf (must replay from 4a state)"
viols = set()
cur_net = cur_inst = cur_pin = None
for line in rpt_lines:
    mn = re.match(r"^Net:\s+(\S+)", line)
    if mn: cur_net, cur_inst, cur_pin = mn.group(1), None, None; continue
    mp = re.match(r"^\s*Pin:\s+(\S+)/([^/\s]+)\s+\(", line)
    if mp: cur_inst, cur_pin = mp.group(1), mp.group(2); continue
    if "(VIOLATED)" in line and cur_net and cur_inst and cur_pin:
        viols.add((cur_net, cur_inst, cur_pin))
assert exp in viols, f"FAIL-CLOSED: {exp} not in VIOLATED tuples of {sys.argv[2]}"
print(f"REPLAY_STATE_VERIFIED={sys.argv[3]}")
PY
    fi
  else
    rm -f "$ECO_DIR/ant_cleanup_state.json"
  fi
  CUR_ANT_IN="/cfg/$ECO_SUB/drv0_ant.rpt"
  for AIT in 1 2 3 4; do
    docker run --rm \
      --user "$(id -u):$(id -g)" \
      -e HOME=/tmp \
      -e PDK_ROOT=/pdk \
      -e IN_ODB="$CUR_ODB_REL" \
      -e ANT_RPT_IN="$CUR_ANT_IN" \
      -e OUT_PREFIX="/cfg/$ECO_SUB/drv0_ant${AIT}" \
      -e ITER_NUM="$((ANT_ITER_BASE + AIT))" \
      -e ECO_MODE="incremental" \
      -e STATE_JSON="/cfg/$ECO_SUB/ant_cleanup_state.json" \
      -v "$PWD:/work" \
      -v "$RUNS_HOST:/cfg" \
      -v "$HOME/.volare:/pdk" \
      -w /cfg \
      ghcr.io/efabless/openlane2:2.3.10 \
      openroad -python -exit -no_init -no_splash /work/flow/openlane2/postdrt_ant0_eco.py \
      > "$ECO_DIR/drv0_ant${AIT}.log" 2>&1
    CUR_ODB_REL="/cfg/$ECO_SUB/drv0_ant${AIT}.odb"
    CUR_DEF_REL="/cfg/$ECO_SUB/drv0_ant${AIT}.def"
    CUR_NL_REL="/cfg/$ECO_SUB/drv0_ant${AIT}.nl.v"
    CUR_PNL_REL="/cfg/$ECO_SUB/drv0_ant${AIT}.pnl.v"
    CUR_ANT_IN="/cfg/$ECO_SUB/drv0_ant${AIT}_ant.rpt"
    CUR_DRC_HOST="$ECO_DIR/drv0_ant${AIT}.drc"
    CUR_NL_HOST="$ECO_DIR/drv0_ant${AIT}.nl.v"
    CUR_LOG_HOST="$ECO_DIR/drv0_ant${AIT}.log"
    ANT_PINS=$(python3 -c "import json; print(json.load(open('$ECO_DIR/ant_cleanup_state.json'))['ant_pins'])")
    echo "  ant_cleanup iter=$AIT ant_pins=$ANT_PINS"
    if [ "$ANT_PINS" -eq 0 ]; then
      break
    fi
  done
fi
[ "$ANT_PINS" -eq 0 ] || { echo "ERROR: ant_pins=$ANT_PINS != 0 after cleanup!" >&2; exit 1; }

echo "=== [3/4] RUN OFFICIAL OPENLANE 2.3.10 SIGN-OFF (CheckAntennas-1 -> ReportManufacturability) ==="
python3 - "$ECO_DIR" "$BASE_STATE" "$ECO_DIR/initial_state.json" "$CUR_ODB_REL" "$CUR_DEF_REL" "$CUR_NL_REL" "$CUR_PNL_REL" "$CUR_DRC_HOST" "$CUR_NL_HOST" "$CUR_LOG_HOST" <<'PY'
import json, pathlib, re, sys
eco_dir, src_state, dst_state = [pathlib.Path(x) for x in sys.argv[1:4]]
odb_rel, def_rel, nl_rel, pnl_rel = sys.argv[4:8]
drc_rpt, nl_host, log_host = [pathlib.Path(x) for x in sys.argv[8:11]]
assert drc_rpt.is_file(), f"Missing TrDRC report: {drc_rpt}"
real_drc = len(re.findall(r"^\s*violation type:", drc_rpt.read_text(errors="replace"), re.M))
assert real_drc == 0, f"DRV ECO TrDRC={real_drc} != 0"

log_txt = log_host.read_text(errors="replace")
wl_hits = re.findall(r"Total wire length\s*=\s*([0-9]+)\s*um", log_txt)
via_hits = re.findall(r"Total number of vias\s*=\s*([0-9]+)", log_txt)

st = json.loads(src_state.read_text())
st["odb"] = odb_rel
st["def"] = def_rel
st["nl"]  = nl_rel
st["pnl"] = pnl_rel
nl_txt = nl_host.read_text(errors="replace")
insts = len(re.findall(r"^\s*sky130_(?:fd|ef)_sc_hd__\S+\s+\S+\s*\(", nl_txt, re.M))
m = st.setdefault("metrics", {})
m["design__instance__count"] = insts
m["route__drc_errors"] = real_drc
if wl_hits: m["route__wirelength"] = int(wl_hits[-1])
if via_hits: m["route__vias"] = int(via_hits[-1])
dst_state.write_text(json.dumps(st, indent=2) + "\n")
PY

# RUN_DIR already validated & cleaned (if FORCE_CLEAN=1) at script start

OL_LOG="$RUNS_HOST/${RUN_TAG}_openlane.log"
OL_RC=0
docker run --rm \
  --user "$(id -u):$(id -g)" \
  -e HOME=/tmp \
  -e PDK_ROOT=/pdk \
  -v "$PWD:/work" \
  -v "$RUNS_HOST:/cfg" \
  -v "$HOME/.volare:/pdk" \
  -w /cfg \
  ghcr.io/efabless/openlane2:2.3.10 \
  python3 -c "
import json
from openlane.flows.classic import Classic
from openlane.state.state import State
cfg = json.load(open('/cfg/config_g5_ant0.json'))
init_st = State.loads(open('/cfg/$ECO_SUB/initial_state.json').read())
flow = Classic(cfg, design_dir='/cfg', pdk_root='/pdk', pdk='sky130A')
kw = {'tag': '$RUN_TAG', 'with_initial_state': init_st, 'frm': 'OpenROAD.CheckAntennas-1'}
if '$TO_STEP':
    kw['to'] = '$TO_STEP'
flow.start(**kw)
" > "$OL_LOG" 2>&1 || OL_RC=$?

echo "OPENLANE_RC=$OL_RC"
tail -n 35 "$OL_LOG"
[ "$OL_RC" -eq 0 ] || { echo "ERROR: OpenLane failed with OL_RC=$OL_RC" >&2; exit "$OL_RC"; }

if [ -z "$TO_STEP" ]; then
  [ -f "$RUN_DIR/final/metrics.json" ] || { echo "ERROR: Missing $RUN_DIR/final/metrics.json" >&2; exit 1; }
  echo "=== [4/4] EXTRACT SIGN-OFF REPORTS & 9-CORNER LIBERTY AUDIT ==="
  python3 scripts/extract_g5_reports.py "$RUN_DIR" "$OUT_DIR" "$OL_RC" "$RUN_TAG"
fi
echo "G5_DRV0_COMPLETE (RUN_TAG=$RUN_TAG, OL_RC=$OL_RC)"
