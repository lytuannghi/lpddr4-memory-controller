#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
RUNS_HOST="${RUNS_HOST:-$HOME/lpddr4_runs/g5_v2_gds}"
RUN_TAG="${RUN_TAG:-g5_v2_p4c4_20mhz_drv1}"
SYNTH_RUN_TAG="${SYNTH_RUN_TAG:-g5_v2_p4c4_20mhz}"
RUN_DIR="$RUNS_HOST/runs/$RUN_TAG"
OUT_DIR="reports/pnr"
[[ "$RUN_TAG" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "ERROR: Invalid RUN_TAG=$RUN_TAG" >&2; exit 1; }
if [ -e "$RUN_DIR" ]; then
  if [ "${FORCE_CLEAN:-0}" = "1" ]; then
    rm -rf "$RUN_DIR"
  else
    echo "ERROR: $RUN_DIR already exists! Set FORCE_CLEAN=1 to overwrite." >&2
    exit 1
  fi
fi
mkdir -p "$OUT_DIR"

echo "=== [1/4] LOCATE OR EXTRACT BASELINE SYNTH NL FOR LEC & RECORD RTL SHA-256 ==="
SYNTH_NL="$RUNS_HOST/runs/$SYNTH_RUN_TAG/02-yosys-synthesis/lpddr4_mc_top.nl.v"
if [ ! -f "$SYNTH_NL" ]; then
  if [ -f "$RUNS_HOST/runs/$SYNTH_RUN_TAG.tar.gz" ]; then
    tar -xzf "$RUNS_HOST/runs/$SYNTH_RUN_TAG.tar.gz" -C "$RUNS_HOST/runs" "$SYNTH_RUN_TAG/02-yosys-synthesis/lpddr4_mc_top.nl.v"
  else
    echo "ERROR: Missing $SYNTH_NL (and no tarball). From clean source, run in order:" >&2
    echo "  1) bash scripts/run_g5_openlane.sh" >&2
    echo "  2) bash scripts/run_g5_ant0_eco.sh" >&2
    echo "  3) bash scripts/run_g5_drv_eco.sh   # drv0 (DRV_ITER=1)" >&2
    echo "  4) BASE_TAG=g5_v2_p4c4_20mhz_drv0 RUN_TAG=g5_v2_p4c4_20mhz_drv1 ECO_DIR=\$HOME/lpddr4_runs/g5_v2_gds/eco_g5_drv1 ECO_SUB=eco_g5_drv1 DRV_ITER=2 ANT_ITER_BASE=20 BASE_ODB=\$HOME/lpddr4_runs/g5_v2_gds/eco_g5_drv0/drv0_ant3.odb BASE_ODB_REL=/cfg/eco_g5_drv0/drv0_ant3.odb BASE_STATE=\$HOME/lpddr4_runs/g5_v2_gds/eco_g5_drv0/initial_state.json bash scripts/run_g5_drv_eco.sh" >&2
    echo "  (See README.md Section 5.2 for REUSE_ANT_STATE=1 iter21 replay and standalone run_g5_drv1_final.sh usage.)" >&2
    exit 1
  fi
fi
V2_RTL="rtl/lpddr4_addr_mapper.v rtl/lpddr4_apb_csr.v rtl/lpddr4_axi_v1_if.v rtl/lpddr4_data_pool.v rtl/lpddr4_bank_queue.v rtl/lpddr4_timing_guard.v rtl/lpddr4_refresh_ctrl.v rtl/lpddr4_scheduler.v rtl/lpddr4_dfi_v1_if.v rtl/lpddr4_mc_top.v"
sha256sum rtl/lpddr4_mc_defs.vh $V2_RTL > "$OUT_DIR/g5_rtl_sha256.txt"

echo "=== [2/4] RUN FULL OPENLANE 2.3.10 SIGN-OFF (g5_v2_p4c4_20mhz_drv1) ==="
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
init_st = State.loads(open('/cfg/eco_g5_drv1/initial_state.json').read())
flow = Classic(cfg, design_dir='/cfg', pdk_root='/pdk', pdk='sky130A')
flow.start(tag='$RUN_TAG', with_initial_state=init_st, frm='OpenROAD.CheckAntennas-1')
" > "$OL_LOG" 2>&1 || OL_RC=$?

echo "OPENLANE_RC=$OL_RC"
tail -n 30 "$OL_LOG"
[ "$OL_RC" -eq 0 ] || { echo "ERROR: OpenLane failed with OL_RC=$OL_RC" >&2; exit 1; }
[ -f "$RUN_DIR/final/metrics.json" ] || { echo "ERROR: Missing final/metrics.json" >&2; exit 1; }

echo "=== [3/4] EXTRACT SIGN-OFF REPORTS & 9-CORNER LIBERTY AUDIT ==="
python3 scripts/extract_g5_reports.py "$RUN_DIR" "$OUT_DIR" "$OL_RC" "$RUN_TAG"
PYTHONPATH=. python3 scripts/check_g5_liberty.py "$RUN_TAG" | tee "$OUT_DIR/g5_liberty_9corner.txt"
grep -q "TOTAL_LIB_VIO: slew=0 cap=0" "$OUT_DIR/g5_liberty_9corner.txt"
python3 - "$RUN_DIR/final/metrics.json" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
for k in (
    "route__drc_errors", "magic__drc_error__count", "klayout__drc_error__count",
    "design__xor_difference__count", "design__lvs_error__count",
    "antenna__violating__nets", "antenna__violating__pins",
):
    assert int(m.get(k, -1)) == 0, f"Sign-off gate failed: {k}={m.get(k)}"
assert float(m["timing__setup__ws"]) >= 0 and float(m["timing__hold__ws"]) >= 0
print("G5_SIGNOFF_METRICS_VERIFIED_0_ERRORS")
PY

echo "=== [4/4] RUN FORMAL LEC (2 NETLISTS + MUTATION) & 3-MODE GLS ==="
RUN_TAG="$RUN_TAG" SYNTH_RUN_TAG="$SYNTH_RUN_TAG" RUN_DIR="$RUN_DIR" bash flow/syn_lec/run_g5_lec.sh
RUN_TAG="$RUN_TAG" RUN_DIR="$RUN_DIR" bash flow/gls/run_g5_gls.sh
echo "G5_ALL_COMPLETE (RUN_TAG=$RUN_TAG, OL_RC=$OL_RC)"
