#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
mkdir -p reports/dv reports/pnr

V1_RTL=(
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

echo "=== [1/6] VERILATOR LINT (STRICT -Wall, 6 POOL/CQ configs) ==="
: > reports/dv/g3a_verilator_lint.log
for cfg in "2 2" "2 4" "4 2" "4 4" "8 2" "8 4"; do
  set -- $cfg
  PL="$1"; CQ="$2"
  echo "--- Verilator lint POOL_LINES=$PL CQ_DEPTH=$CQ ---" >> reports/dv/g3a_verilator_lint.log
  verilator --lint-only -Wall -Irtl --top-module lpddr4_mc_top \
    -GPOOL_LINES="$PL" -GCQ_DEPTH="$CQ" "${V1_RTL[@]}" \
    >> reports/dv/g3a_verilator_lint.log 2>&1
done
echo "G3A_VERILATOR_LINT=PASS"

echo "=== [2/6] ICARUS -Wall -g2005 -tnull ==="
: > reports/dv/g3a_icarus_lint.log
iverilog -Wall -g2005 -tnull -Irtl -s lpddr4_mc_top "${V1_RTL[@]}" >> reports/dv/g3a_icarus_lint.log 2>&1
iverilog -Wall -g2005 -tnull -Irtl -s lpddr4_dram_model models/lpddr4_dram_model.v >> reports/dv/g3a_icarus_lint.log 2>&1
iverilog -Wall -g2005 -tnull -Irtl -s lpddr4_mc_g1_top \
  rtl/lpddr4_addr_mapper.v rtl/lpddr4_apb_csr.v rtl/lpddr4_axi_if.v rtl/lpddr4_dfi_if.v rtl/lpddr4_mc_g1_top.v \
  >> reports/dv/g3a_icarus_lint.log 2>&1
echo "G3A_ICARUS_LINT=PASS"

echo "=== [3/6] YOSYS HIERARCHY, ZERO-DLATCH & SYNTH CHECK ==="
yosys -ql reports/pnr/g3a_yosys_check.log -p "
  read_verilog -Irtl ${V1_RTL[*]}
  hierarchy -check -top lpddr4_mc_top
  proc
  opt_clean
  check -assert
  select -assert-none t:\$dlatch
  stat
"
echo "G3A_YOSYS_CHECK=PASS"

echo "=== [4/6] SYMBIYOSYS FORMAL (apb_csr, v1_credit, v1_refresh) ==="
: > reports/dv/g3a_formal.log
(
  cd dv/formal
  for sby_f in apb_csr.sby v1_credit.sby v1_refresh.sby; do
    echo "=== SBY $sby_f ==="
    rm -rf "${sby_f%.sby}"
    sby -f "$sby_f"
  done
) >> reports/dv/g3a_formal.log 2>&1
echo "G3A_FORMAL=PASS"

echo "=== [5/6] COCOTB G3A TIMEOUT & A/B WORKLOAD SUITE (p4_c4) ==="
make -C dv/unit -f Makefile.g3a clean >/dev/null 2>&1 || true
make -C dv/unit -f Makefile.g3a POOL_LINES=4 CQ_DEPTH=4 2>&1 | tee reports/dv/g3a_cocotb_timeout.log
grep -q "FAIL=0" reports/dv/g3a_cocotb_timeout.log
grep -q "PASS=7" reports/dv/g3a_cocotb_timeout.log
echo "G3A_COCOTB_TIMEOUT=PASS"

echo "=== [6/6] FULL REGRESSION PARITY (G1 E2E + G2a p4_c4) ==="
: > reports/dv/g3a_regression_parity.log
echo "=== G1 E2E ===" >> reports/dv/g3a_regression_parity.log
make -C dv/unit clean >/dev/null 2>&1 || true
make -C dv/unit 2>&1 | tee /tmp/g3a_g1.log | tee -a reports/dv/g3a_regression_parity.log
grep -qE "TESTS=[0-9]+ PASS=[1-9][0-9]* FAIL=0 SKIP=0" /tmp/g3a_g1.log
echo "=== G2a v1.0 p4_c4 ===" >> reports/dv/g3a_regression_parity.log
make -C dv/unit -f Makefile.g2a clean >/dev/null 2>&1 || true
make -C dv/unit -f Makefile.g2a POOL_LINES=4 CQ_DEPTH=4 2>&1 | tee /tmp/g3a_g2a.log | tee -a reports/dv/g3a_regression_parity.log
grep -qE "TESTS=[0-9]+ PASS=[1-9][0-9]* FAIL=0 SKIP=0" /tmp/g3a_g2a.log
rm -f /tmp/g3a_g1.log /tmp/g3a_g2a.log
echo "G3A_REGRESSION_PARITY=PASS"
echo "=== G3A_VERIFY_COMPLETE ==="
