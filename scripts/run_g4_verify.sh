#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
mkdir -p reports/dv reports/pnr

V2_RTL=(
  rtl/lpddr4_addr_mapper.v
  rtl/lpddr4_apb_csr.v
  rtl/lpddr4_axi_v1_if.v
  rtl/lpddr4_data_pool.v
  rtl/lpddr4_bank_queue.v
  rtl/lpddr4_timing_guard.v
  rtl/lpddr4_refresh_ctrl.v
  rtl/lpddr4_scheduler.v
  rtl/lpddr4_dfi_v1_if.v
  rtl/lpddr4_mc_top.v
)

echo "=== [1/7] VERILATOR LINT (STRICT -Wall, 6 POOL/CQ configs) ==="
: > reports/dv/g4_verilator_lint.log
for cfg in "2 2" "2 4" "4 2" "4 4" "8 2" "8 4"; do
  set -- $cfg
  PL="$1"; CQ="$2"
  echo "--- Verilator lint POOL_LINES=$PL CQ_DEPTH=$CQ ---" >> reports/dv/g4_verilator_lint.log
  verilator --lint-only -Wall -Irtl --top-module lpddr4_mc_top \
    -GPOOL_LINES="$PL" -GCQ_DEPTH="$CQ" "${V2_RTL[@]}" \
    >> reports/dv/g4_verilator_lint.log 2>&1
done
echo "G4_VERILATOR_LINT=PASS"

echo "=== [2/7] ICARUS -Wall -g2005 -tnull ==="
: > reports/dv/g4_icarus_lint.log
iverilog -Wall -g2005 -tnull -Irtl -s lpddr4_mc_top "${V2_RTL[@]}" >> reports/dv/g4_icarus_lint.log 2>&1
iverilog -Wall -g2005 -tnull -Irtl -s lpddr4_dram_model models/lpddr4_dram_model.v >> reports/dv/g4_icarus_lint.log 2>&1
iverilog -Wall -g2005 -tnull -Irtl -s lpddr4_mc_g1_top \
  rtl/lpddr4_addr_mapper.v rtl/lpddr4_apb_csr.v rtl/lpddr4_axi_if.v rtl/lpddr4_dfi_if.v rtl/lpddr4_mc_g1_top.v \
  >> reports/dv/g4_icarus_lint.log 2>&1
echo "G4_ICARUS_LINT=PASS"

echo "=== [3/7] YOSYS HIERARCHY, ZERO-DLATCH & SYNTH CHECK ==="
yosys -ql reports/pnr/g4_yosys_check.log -p "
  read_verilog -Irtl ${V2_RTL[*]}
  hierarchy -check -top lpddr4_mc_top
  proc
  opt_clean
  check -assert
  select -assert-none t:\$dlatch
  stat
"
echo "G4_YOSYS_CHECK=PASS"

echo "=== [4/7] SYMBIYOSYS FORMAL (4/4: apb_csr, v1_credit, v1_refresh, v2_refpb) ==="
: > reports/dv/g4_formal.log
(
  cd dv/formal
  for sby_f in apb_csr.sby v1_credit.sby v1_refresh.sby v2_refpb.sby; do
    echo "=== SBY $sby_f ==="
    rm -rf "${sby_f%.sby}"
    sby -f "$sby_f"
  done
) >> reports/dv/g4_formal.log 2>&1
echo "G4_FORMAL=PASS"

echo "=== [5/7] FULL V2.0 COCOTB REGRESSION (G1+G2a+G3a+G3b+G3c+G3d = 51/51) ==="
: > reports/dv/g4_full_regression.log
run_mk() {
  local label="$1"
  local mk="$2"
  local exp_pass="$3"
  echo "=== $label ($mk) ===" >> reports/dv/g4_full_regression.log
  make -C dv/unit -f "$mk" clean >/dev/null 2>&1 || true
  make -C dv/unit -f "$mk" POOL_LINES=4 CQ_DEPTH=4 2>&1 | tee /tmp/g4_mk.log | tee -a reports/dv/g4_full_regression.log
  grep -qE "TESTS=$exp_pass PASS=$exp_pass FAIL=0 SKIP=0" /tmp/g4_mk.log
}
echo "=== G1 E2E ===" >> reports/dv/g4_full_regression.log
make -C dv/unit clean >/dev/null 2>&1 || true
make -C dv/unit 2>&1 | tee /tmp/g4_mk.log | tee -a reports/dv/g4_full_regression.log
grep -qE "TESTS=6 PASS=6 FAIL=0 SKIP=0" /tmp/g4_mk.log
run_mk "G2a v1.0 p4_c4" "Makefile.g2a" 13
run_mk "G3a T-timeout p4_c4" "Makefile.g3a" 8
run_mk "G3b WR-drain p4_c4" "Makefile.g3b" 9
run_mk "G3c REFpb p4_c4" "Makefile.g3c" 8
run_mk "G3d W2R-fwd p4_c4" "Makefile.g3d" 7
rm -f /tmp/g4_mk.log
echo "G4_FULL_REGRESSION=PASS (51/51)"

echo "=== [6/7] 5/5 MUTATION SUITE ON V2.0 ==="
bash dv/mutation/run_g4_mutations.sh
echo "G4_MUTATIONS=PASS (5/5)"

echo "=== [7/7] V2.0 PUBLIC WORKLOADS (Phase 0 vs v1.0 vs v2.0) ==="
make -C dv/unit -f Makefile.g4 clean >/dev/null 2>&1 || true
make -C dv/unit -f Makefile.g4 POOL_LINES=4 CQ_DEPTH=4 2>&1 | tee reports/dv/g4_workloads.log
grep -q "TESTS=1 PASS=1 FAIL=0 SKIP=0" reports/dv/g4_workloads.log
echo "G4_WORKLOADS=PASS"

echo "=== G4_VERIFY_COMPLETE ==="
