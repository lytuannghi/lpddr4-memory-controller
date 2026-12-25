#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
RUN_TAG="${RUN_TAG:-g0_pilot_repro}"
HOST_RUNS_ROOT="${HOST_RUNS_ROOT:-$HOME/lpddr4_runs/pilot_tiny_macro}"
RUN_DIR="$HOST_RUNS_ROOT/$RUN_TAG"
mkdir -p "$HOST_RUNS_ROOT" reports/dv reports/pnr reports/gls

echo "=== [1/5] ENV CHECK ==="
bash scripts/check_env.sh > reports/g0_env_versions.txt 2>&1
grep -q "CHECK_ENV_COMPLETE" reports/g0_env_versions.txt
echo "ENV_CHECK=PASS"

echo "=== [2/5] VERILATOR LINT ==="
verilator --lint-only -Wall flow/pilot_tiny_macro/tiny_pipe.v > reports/dv/g0_verilator_lint.log 2>&1
echo "LINT=PASS"

echo "=== [3/5] COCOTB + VERILATOR SMOKE ==="
make -C flow/pilot_tiny_macro clean >/dev/null 2>&1 || true
make -C flow/pilot_tiny_macro SIM=verilator RANDOM_SEED=12345 > reports/dv/g0_cocotb_verilator_smoke.log 2>&1
echo "COCOTB_VERILATOR=PASS"

echo "=== [4/5] SYMBIYOSYS BOUNDED FORMAL SMOKE ==="
(cd flow/pilot_tiny_macro && sby -f tiny_pipe.sby) > reports/dv/g0_sby_smoke.log 2>&1
echo "SBY_FORMAL=PASS"

echo "=== [5/5] OPENLANE 2.3.10 TINY-MACRO P&R (RUN_TAG=$RUN_TAG -> $HOST_RUNS_ROOT) ==="
if [ -e "$RUN_DIR" ]; then
  echo "ERROR: $RUN_DIR already exists; refusing to delete. Pass a fresh RUN_TAG=<new_tag>." >&2
  exit 1
fi
docker run --rm \
  --user "$(id -u):$(id -g)" \
  -e HOME=/tmp \
  -e PDK_ROOT=/pdk \
  -v "$PWD:/work" \
  -v "$HOST_RUNS_ROOT:/work/flow/pilot_tiny_macro/runs" \
  -v "$HOME/.volare:/pdk" \
  -w /work/flow/pilot_tiny_macro \
  ghcr.io/efabless/openlane2:2.3.10 \
  openlane --pdk sky130A --run-tag "$RUN_TAG" config.json > "reports/pnr/${RUN_TAG}_openlane.log" 2>&1
echo "OPENLANE2_PILOT=PASS ($RUN_TAG)"

ls -la "$RUN_DIR/final" > "reports/pnr/${RUN_TAG}_final_files.txt"
cp "$RUN_DIR/final/metrics.json" "reports/pnr/${RUN_TAG}_metrics.json"
echo "=== G0_RUN_SCRIPT_DONE (RUN_TAG=$RUN_TAG) ==="
