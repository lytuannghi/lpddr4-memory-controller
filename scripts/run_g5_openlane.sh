#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
RUN_TAG="${RUN_TAG:-g5_v2_p4c4_20mhz}"
RUNS_HOST="${RUNS_HOST:-$HOME/lpddr4_runs/g5_v2_gds}"
RUN_DIR="$RUNS_HOST/runs/$RUN_TAG"
OUT_DIR="reports/pnr"
[[ -n "$RUN_TAG" && "$RUN_TAG" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "ERROR: Invalid RUN_TAG=$RUN_TAG" >&2; exit 1; }
if [ -e "$RUN_DIR" ]; then
  if [ "${FORCE_CLEAN:-0}" = "1" ]; then
    rm -rf "$RUN_DIR"
  else
    echo "ERROR: $RUN_DIR already exists! Refusing to overwrite (set FORCE_CLEAN=1 or new RUN_TAG)." >&2
    exit 1
  fi
fi
mkdir -p "$RUNS_HOST/runs" "$OUT_DIR"

V2_RTL="rtl/lpddr4_addr_mapper.v rtl/lpddr4_apb_csr.v rtl/lpddr4_axi_v1_if.v rtl/lpddr4_data_pool.v rtl/lpddr4_bank_queue.v rtl/lpddr4_timing_guard.v rtl/lpddr4_refresh_ctrl.v rtl/lpddr4_scheduler.v rtl/lpddr4_dfi_v1_if.v rtl/lpddr4_mc_top.v"

echo "=== [1/4] RECORD FROZEN v2.0 RTL SHA-256 ==="
sha256sum rtl/lpddr4_mc_defs.vh $V2_RTL > "$OUT_DIR/g5_rtl_sha256.txt"
cat "$OUT_DIR/g5_rtl_sha256.txt"

# RUN_DIR already validated & cleaned (if FORCE_CLEAN=1) at script start

cp flow/openlane2/lpddr4_mc_v1_config.json "$RUNS_HOST/config.json"

echo "=== [2/4] RUN FULL OPENLANE 2.3.10 SIGN-OFF (RUN_TAG=$RUN_TAG, 50.0 ns / 20.0 MHz, p4_c4, v2.0) ==="
RAW_LOG="$RUNS_HOST/${RUN_TAG}_openlane.log"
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
  openlane --pdk sky130A --run-tag "$RUN_TAG" /cfg/config.json \
  > "$RAW_LOG" 2>&1 || OL_RC=$?

echo "OPENLANE_RC=$OL_RC"
tail -n 35 "$RAW_LOG"
[ "$OL_RC" -eq 0 ] || { echo "ERROR: OpenLane failed with OL_RC=$OL_RC" >&2; exit "$OL_RC"; }

if [ ! -f "$RUN_DIR/final/metrics.json" ]; then
  echo "ERROR: Missing $RUN_DIR/final/metrics.json (OL_RC=$OL_RC)" >&2
  exit 1
fi

echo "=== [3/4] EXTRACT SIGN-OFF REPORTS & ARTIFACT SHA-256 ==="
python3 scripts/extract_g5_reports.py "$RUN_DIR" "$OUT_DIR" "$OL_RC" "$RUN_TAG"
echo "G5_OPENLANE_COMPLETE (RUN_TAG=$RUN_TAG, OL_RC=$OL_RC)"
