#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
mkdir -p reports/dv reports/pnr reports/gls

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

echo "=== [5/5] OPENLANE 2.3.10 TINY-MACRO P&R ==="
rm -rf flow/pilot_tiny_macro/runs/g0_pilot
docker run --rm \
  --user "$(id -u):$(id -g)" \
  -v "$PWD:/work" \
  -v "$HOME/.volare:/pdk" \
  -e PDK_ROOT=/pdk \
  -w /work/flow/pilot_tiny_macro \
  ghcr.io/efabless/openlane2:2.3.10 \
  openlane --pdk sky130A --run-tag g0_pilot config.json > reports/pnr/g0_pilot_openlane.log 2>&1
echo "OPENLANE2_PILOT=PASS"

echo "=== [POST] EQY LEC CHECK (RTL <-> SYNTH NETLIST) ==="
RUN_DIR="flow/pilot_tiny_macro/runs/g0_pilot"
ls -la "$RUN_DIR/final" > reports/pnr/g0_pilot_final_files.txt
cp "$RUN_DIR/final/metrics.json" reports/pnr/g0_pilot_metrics.json
SYNTH_NL=$(ls "$RUN_DIR/final/nl/"*.nl.v | head -n 1)
echo "SYNTH_NL=$SYNTH_NL"
# Build minimal blackbox-free functional cell stub list for EQY using Sky130 functional verilog
python3 - <<PYEOF
import pathlib
run_dir = pathlib.Path("$RUN_DIR")
nl = next((run_dir / "final" / "nl").glob("*.nl.v"))
work = pathlib.Path("flow/pilot_tiny_macro/eqy_work")
work.mkdir(exist_ok=True)
(work / "tiny_pipe.eqy").write_text(f"""[gold]
read_verilog ../tiny_pipe.v
prep -top tiny_pipe

[gate]
read_verilog -sv -DFUNCTIONAL $HOME/.volare/sky130A/libs.ref/sky130_fd_sc_hd/verilog/primitives.v
read_verilog -sv -DFUNCTIONAL $HOME/.volare/sky130A/libs.ref/sky130_fd_sc_hd/verilog/sky130_fd_sc_hd.v
read_verilog ../../{"/".join(nl.parts[-4:])}
prep -top tiny_pipe

[strategy simple]
use sat
depth 6
""")
PYEOF
echo "=== G0_RUN_SCRIPT_DONE ==="
