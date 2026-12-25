#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
mkdir -p reports/dv reports/pnr

echo "=== [1/5] VERILATOR LINT (ALL G1 RTL - STRICT -Wall) ==="
verilator --lint-only -Wall -Irtl \
  rtl/lpddr4_addr_mapper.v \
  rtl/lpddr4_apb_csr.v \
  rtl/lpddr4_axi_if.v \
  rtl/lpddr4_dfi_if.v \
  rtl/lpddr4_mc_g1_top.v \
  > reports/dv/g1_verilator_lint.log 2>&1
echo "G1_LINT=PASS"

echo "=== [2/5] YOSYS SYNTH CHECK (lpddr4_mc_g1_top) ==="
yosys -ql reports/pnr/g1_yosys_synth_check.log -p "
  read_verilog -Irtl rtl/lpddr4_addr_mapper.v rtl/lpddr4_apb_csr.v rtl/lpddr4_axi_if.v rtl/lpddr4_dfi_if.v rtl/lpddr4_mc_g1_top.v
  hierarchy -check -top lpddr4_mc_g1_top
  proc; opt; check -assert
  stat
"
echo "G1_YOSYS_CHECK=PASS"

echo "=== [3/5] FORMAL: addr_mapper (bijection + inverse + distinct modes) ==="
(cd dv/formal && sby -f addr_mapper.sby) > reports/dv/g1_formal_addr_mapper.log 2>&1
echo "G1_FORMAL_MAPPER=PASS"

echo "=== [4/5] FORMAL: apb_csr (lock + warm-reset + W1C priority) ==="
(cd dv/formal && sby -f apb_csr.sby) > reports/dv/g1_formal_apb_csr.log 2>&1
echo "G1_FORMAL_CSR=PASS"

echo "=== [5/5] COCOTB + VERILATOR G1 E2E SUITE ==="
make -C dv/unit clean >/dev/null 2>&1 || true
make -C dv/unit SIM=verilator RANDOM_SEED=202601 > reports/dv/g1_cocotb_e2e.log 2>&1
echo "G1_COCOTB_E2E=PASS"
echo "=== G1_TESTS_COMPLETE ==="
