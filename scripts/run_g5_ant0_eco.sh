#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
BASE_TAG="${BASE_TAG:-g5_v2_p4c4_20mhz}"
RUN_TAG="${RUN_TAG:-g5_v2_p4c4_20mhz_ant0}"
RUNS_HOST="${RUNS_HOST:-$HOME/lpddr4_runs/g5_v2_gds}"
BASE_DIR="$RUNS_HOST/runs/$BASE_TAG"
ECO_DIR="$RUNS_HOST/eco_g5_ant0"
RUN_DIR="$RUNS_HOST/runs/$RUN_TAG"
OUT_DIR="reports/pnr"
MAX_ITERS="${MAX_ITERS:-8}"
RESET_ECO="${RESET_ECO:-0}"
[[ "$RUN_TAG" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "ERROR: Invalid RUN_TAG=$RUN_TAG" >&2; exit 1; }
[ "$RUN_TAG" != "$BASE_TAG" ] || { echo "ERROR: RUN_TAG must not equal BASE_TAG=$BASE_TAG" >&2; exit 1; }
if [ -e "$RUN_DIR" ]; then
  if [ "${FORCE_CLEAN:-0}" = "1" ]; then
    rm -rf "$RUN_DIR"
  else
    echo "ERROR: $RUN_DIR already exists! Refusing to overwrite (set FORCE_CLEAN=1)." >&2
    exit 1
  fi
fi
mkdir -p "$OUT_DIR" "$ECO_DIR"

V1_RTL="rtl/lpddr4_addr_mapper.v rtl/lpddr4_apb_csr.v rtl/lpddr4_axi_v1_if.v rtl/lpddr4_data_pool.v rtl/lpddr4_bank_queue.v rtl/lpddr4_timing_guard.v rtl/lpddr4_refresh_ctrl.v rtl/lpddr4_scheduler.v rtl/lpddr4_dfi_v1_if.v rtl/lpddr4_mc_top.v"

echo "=== [1/4] VERIFY FROZEN RTL SHA-256 ==="
sha256sum rtl/lpddr4_mc_defs.vh $V1_RTL > "$OUT_DIR/g5_rtl_sha256.txt"
cat "$OUT_DIR/g5_rtl_sha256.txt"

BASE_PRE_DRT_ODB="$BASE_DIR/38-openroad-repairantennas/1-diodeinsertion/lpddr4_mc_top.odb"
BASE_POST_DRT_ODB="$BASE_DIR/40-openroad-detailedrouting/lpddr4_mc_top.odb"
BASE_ANT_RPT="$BASE_DIR/42-openroad-checkantennas-1/reports/antenna.rpt"
if [ ! -f "$BASE_PRE_DRT_ODB" ] || [ ! -f "$BASE_POST_DRT_ODB" ] || [ ! -f "$BASE_ANT_RPT" ]; then
  echo "ERROR: Missing base ODB or post-DRT antenna report!" >&2
  exit 1
fi

# RUN_DIR already validated & cleaned (if FORCE_CLEAN=1) at script start

echo "=== [2/4] RUN HYBRID ANTENNA-0 ECO LOOP (iter1: global GRT+DRT from r9/38/1; iter2+: incremental FIXED-wire DRT) ==="
SUMMARY_LOG="$ECO_DIR/eco_summary.log"
if [ "$RESET_ECO" != "1" ] && [ -f "$ECO_DIR/iter1.odb" ] && [ -f "$ECO_DIR/iter1_ant.rpt" ] && [ -f "$ECO_DIR/eco_state.json" ]; then
  START_ITER="${START_ITER:-2}"
  PREV_ITER=$((START_ITER - 1))
  ST_ITER=$(python3 -c "import json; print(json.load(open('$ECO_DIR/eco_state.json')).get('iter', -1))")
  if [ "$ST_ITER" -ne "$PREV_ITER" ]; then
    echo "ERROR: eco_state.json iter=$ST_ITER does not match expected checkpoint iter=$PREV_ITER (use matching checkpoint or RESET_ECO=1)!" >&2
    exit 1
  fi
  CUR_ODB="/cfg/eco_g5_ant0/iter${PREV_ITER}.odb"
  CUR_RPT="/cfg/eco_g5_ant0/iter${PREV_ITER}_ant.rpt"
  echo "Resuming from verified iter${PREV_ITER} checkpoint (START_ITER=$START_ITER, MAX_ITERS=$MAX_ITERS)" | tee -a "$SUMMARY_LOG"
else
  START_ITER=1
  rm -rf "$ECO_DIR" && mkdir -p "$ECO_DIR"
  : > "$SUMMARY_LOG"
  CUR_ODB="/cfg/runs/$BASE_TAG/38-openroad-repairantennas/1-diodeinsertion/lpddr4_mc_top.odb"
  CUR_RPT="/cfg/runs/$BASE_TAG/42-openroad-checkantennas-1/reports/antenna.rpt"
fi

WIN_PREFIX=""
CONVERGED=0

for IT in $(seq "$START_ITER" "$MAX_ITERS"); do
  ITER_LOG="$ECO_DIR/iter${IT}.log"
  OUT_PREFIX="/cfg/eco_g5_ant0/iter${IT}"
  if [ "$IT" -eq 1 ]; then
    ECO_MODE="global"
  else
    ECO_MODE="incremental"
  fi
  echo "--- ECO iter=$IT mode=$ECO_MODE (IN_ODB=$CUR_ODB, ANT_RPT_IN=$CUR_RPT) ---" | tee -a "$SUMMARY_LOG"
  docker run --rm \
    --user "$(id -u):$(id -g)" \
    -e HOME=/tmp \
    -e PDK_ROOT=/pdk \
    -e IN_ODB="$CUR_ODB" \
    -e ANT_RPT_IN="$CUR_RPT" \
    -e OUT_PREFIX="$OUT_PREFIX" \
    -e ITER_NUM="$IT" \
    -e ECO_MODE="$ECO_MODE" \
    -e STATE_JSON="/cfg/eco_g5_ant0/eco_state.json" \
    -v "$PWD:/work" \
    -v "$RUNS_HOST:/cfg" \
    -v "$HOME/.volare:/pdk" \
    -w /cfg \
    ghcr.io/efabless/openlane2:2.3.10 \
    openroad -python -exit -no_init -no_splash /work/flow/openlane2/postdrt_ant0_eco.py \
    > "$ITER_LOG" 2>&1

  if [ "$ECO_MODE" = "global" ]; then
    ROUTED=$(grep -oE '\[INFO GRT-0014\] Routed nets: [0-9]+' "$ITER_LOG" | tail -n 1 | awk '{print $NF}' || echo "0")
    echo "  iter=$IT GRT_ROUTED_NETS=$ROUTED" | tee -a "$SUMMARY_LOG"
    if [ "$ROUTED" -lt 37000 ]; then
      echo "ERROR: iter=$IT GRT only routed $ROUTED nets (<37000)!" >&2
      exit 1
    fi
  fi
  grep '\[ANT0_ECO\]' "$ITER_LOG" | tee -a "$SUMMARY_LOG"

  ANT_NETS=$(python3 -c "import json; print(json.load(open('$ECO_DIR/eco_state.json'))['ant_nets'])")
  ANT_PINS=$(python3 -c "import json; print(json.load(open('$ECO_DIR/eco_state.json'))['ant_pins'])")
  DRC_CNT=$(python3 -c "import json; print(json.load(open('$ECO_DIR/eco_state.json'))['drc_cnt'])")
  UNROUTED=$(python3 -c "import json; print(json.load(open('$ECO_DIR/eco_state.json'))['unrouted_nets'])")
  BAD_WT=$(python3 -c "import json; print(json.load(open('$ECO_DIR/eco_state.json'))['bad_wiretype'])")
  if [ "$UNROUTED" -ne 0 ] || [ "$BAD_WT" -ne 0 ] || [ "$DRC_CNT" -ne 0 ]; then
    echo "ERROR: iter=$IT unrouted=$UNROUTED bad_wiretype=$BAD_WT TrDRC=$DRC_CNT!" >&2
    exit 1
  fi

  WIN_PREFIX="$ECO_DIR/iter${IT}"
  if [ "$ANT_NETS" -eq 0 ] && [ "$ANT_PINS" -eq 0 ]; then
    echo "CONVERGED at iter=$IT: ant_nets=0 ant_pins=0 TrDRC=0 unrouted=0" | tee -a "$SUMMARY_LOG"
    CONVERGED=1
    break
  fi

  CUR_ODB="/cfg/eco_g5_ant0/iter${IT}.odb"
  CUR_RPT="/cfg/eco_g5_ant0/iter${IT}_ant.rpt"
done

if [ "$CONVERGED" -ne 1 ]; then
  echo "ERROR: Did not converge to 0/0 antenna within MAX_ITERS=$MAX_ITERS!" >&2
  cp "$SUMMARY_LOG" "$OUT_DIR/g5_ant0_eco.log"
  exit 1
fi

cp "$WIN_PREFIX.odb" "$ECO_DIR/lpddr4_mc_top.odb"
cp "$WIN_PREFIX.def" "$ECO_DIR/lpddr4_mc_top.def"
cp "$WIN_PREFIX.nl.v" "$ECO_DIR/lpddr4_mc_top.nl.v"
cp "$WIN_PREFIX.pnl.v" "$ECO_DIR/lpddr4_mc_top.pnl.v"
cp "$WIN_PREFIX.drc" "$ECO_DIR/final_eco.drc"
cp "$ECO_DIR/iter${IT}.log" "$ECO_DIR/final_eco_iter.log"

echo "=== [3/4] BUILD FRESH POST-ECO INITIAL STATE & RUN FULL OFFICIAL OPENLANE 2.3.10 SIGN-OFF (CheckAntennas-1 -> ReportManufacturability) ==="
python3 - "$BASE_PRE_DRT_ODB" "$ECO_DIR" "$BASE_DIR/41-odb-removeroutingobstructions/state_out.json" "$ECO_DIR/initial_state.json" "flow/openlane2/lpddr4_mc_v1_config.json" "$RUNS_HOST/config_g5_ant0.json" "$ECO_DIR/final_eco_iter.log" <<'PY'
import hashlib, json, pathlib, re, sys
in_odb, eco_dir, src_state, dst_state, src_cfg, dst_cfg, eco_log = [pathlib.Path(x) for x in sys.argv[1:8]]

def sha256(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for ch in iter(lambda: f.read(1 << 20), b""):
            h.update(ch)
    return h.hexdigest()

out_odb = eco_dir / "lpddr4_mc_top.odb"
iter1_odb = eco_dir / "iter1.odb"
out_nl = eco_dir / "lpddr4_mc_top.nl.v"
last_drc = eco_dir / "final_eco.drc"
drc_txt = last_drc.read_text(errors="replace")
real_drc_cnt = len(re.findall(r"^\s*violation type:", drc_txt, re.M))
assert real_drc_cnt == 0, f"ECO final TrDRC report has {real_drc_cnt} violations!"

log_txt = eco_log.read_text(errors="replace")
wl_hits = re.findall(r"Total wire length\s*=\s*([0-9]+)\s*um", log_txt)
via_hits = re.findall(r"Total number of vias\s*=\s*([0-9]+)", log_txt)
real_wl = int(wl_hits[-1]) if wl_hits else None
real_vias = int(via_hits[-1]) if via_hits else None

nl_txt = out_nl.read_text(errors="replace")
real_insts = len(re.findall(r"^\s*sky130_(?:fd|ef)_sc_hd__\S+\s+\S+\s*\(", nl_txt, re.M))

st = json.loads(src_state.read_text())
st["odb"] = "/cfg/eco_g5_ant0/lpddr4_mc_top.odb"
st["def"] = "/cfg/eco_g5_ant0/lpddr4_mc_top.def"
st["nl"] = "/cfg/eco_g5_ant0/lpddr4_mc_top.nl.v"
st["pnl"] = "/cfg/eco_g5_ant0/lpddr4_mc_top.pnl.v"

m = st.setdefault("metrics", {})
for stale_k in ("route__drc_errors", "route__wirelength", "route__vias", "design__instance__count"):
    m.pop(stale_k, None)
m["route__drc_errors"] = real_drc_cnt
if real_wl is not None:
    m["route__wirelength"] = real_wl
if real_vias is not None:
    m["route__vias"] = real_vias
m["design__instance__count"] = real_insts
dst_state.write_text(json.dumps(st, indent=2) + "\n")

meta = (
    f"in_odb={in_odb}\n"
    f"in_odb_sha256={sha256(in_odb)}\n"
    f"iter1_odb={iter1_odb}\n"
    f"iter1_odb_sha256={sha256(iter1_odb) if iter1_odb.is_file() else 'MISSING'}\n"
    f"out_odb={out_odb}\n"
    f"out_odb_sha256={sha256(out_odb)}\n"
    f"last_trdrc_report={last_drc}\n"
    f"real_eco_trdrc_errors={real_drc_cnt}\n"
    f"real_eco_wirelength_um={real_wl}\n"
    f"real_eco_vias={real_vias}\n"
    f"real_eco_nl_instances={real_insts}\n"
)
(eco_dir / "eco_provenance.txt").write_text(meta)
print(meta)

cfg = json.loads(src_cfg.read_text())
die_bbox_str = st["metrics"]["design__die__bbox"]
die_bbox_list = [float(x) for x in str(die_bbox_str).split()]
assert len(die_bbox_list) == 4, f"Unexpected DIE_AREA bbox: {die_bbox_str!r}"
cfg["FP_SIZING"] = "absolute"
cfg["DIE_AREA"] = die_bbox_list
dst_cfg.write_text(json.dumps(cfg, indent=2) + "\n")
print(f"Wrote {dst_state} and {dst_cfg} (DIE_AREA={die_bbox_list!r})")
PY

cat "$ECO_DIR/eco_provenance.txt" >> "$SUMMARY_LOG"
cp "$SUMMARY_LOG" "$OUT_DIR/g5_ant0_eco.log"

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
init_st = State.loads(open('/cfg/eco_g5_ant0/initial_state.json').read())
flow = Classic(cfg, design_dir='/cfg', pdk_root='/pdk', pdk='sky130A')
flow.start(tag='$RUN_TAG', with_initial_state=init_st, frm='OpenROAD.CheckAntennas-1')
" > "$OL_LOG" 2>&1 || OL_RC=$?

echo "OPENLANE_RC=$OL_RC"
tail -n 35 "$OL_LOG"
[ "$OL_RC" -eq 0 ] || { echo "ERROR: OpenLane failed with OL_RC=$OL_RC" >&2; exit "$OL_RC"; }

if [ ! -f "$RUN_DIR/final/metrics.json" ]; then
  echo "ERROR: Missing $RUN_DIR/final/metrics.json (OL_RC=$OL_RC)" >&2
  exit 1
fi

echo "=== [4/4] EXTRACT SIGN-OFF REPORTS & ARTIFACT SHA-256 ==="
python3 scripts/extract_g5_reports.py "$RUN_DIR" "$OUT_DIR" "$OL_RC" "$RUN_TAG"
echo "G5_ANT0_COMPLETE (RUN_TAG=$RUN_TAG, OL_RC=$OL_RC)"

