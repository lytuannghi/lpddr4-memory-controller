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

echo "=== [1/3] VERILATOR LINT (STRICT -Wall, POOL_LINES=4, CQ_DEPTH=2 & 2/4/8) ==="
: > reports/dv/g2a_verilator_lint.log
for cfg in "2 2" "2 4" "4 2" "4 4" "8 2" "8 4"; do
  set -- $cfg
  PL="$1"; CQ="$2"
  echo "--- Verilator lint POOL_LINES=$PL CQ_DEPTH=$CQ ---" >> reports/dv/g2a_verilator_lint.log
  verilator --lint-only -Wall -Irtl --top-module lpddr4_mc_top \
    -GPOOL_LINES="$PL" -GCQ_DEPTH="$CQ" "${V1_RTL[@]}" \
    >> reports/dv/g2a_verilator_lint.log 2>&1
done
echo "G2A_VERILATOR_LINT=PASS"

echo "=== [2/3] ICARUS -Wall -g2005 -tnull ==="
: > reports/dv/g2a_icarus_lint.log
iverilog -Wall -g2005 -tnull -Irtl -s lpddr4_mc_top "${V1_RTL[@]}" >> reports/dv/g2a_icarus_lint.log 2>&1
iverilog -Wall -g2005 -tnull -Irtl -s lpddr4_dram_model models/lpddr4_dram_model.v >> reports/dv/g2a_icarus_lint.log 2>&1
iverilog -Wall -g2005 -tnull -Irtl -s lpddr4_mc_g1_top \
  rtl/lpddr4_addr_mapper.v rtl/lpddr4_apb_csr.v rtl/lpddr4_axi_if.v rtl/lpddr4_dfi_if.v rtl/lpddr4_mc_g1_top.v \
  >> reports/dv/g2a_icarus_lint.log 2>&1
echo "G2A_ICARUS_LINT=PASS"

echo "=== [3/3] YOSYS HIERARCHY, ZERO-DLATCH & SYNTH CHECK ==="
yosys -ql reports/pnr/g2a_yosys_check.log -p "
  read_verilog -Irtl ${V1_RTL[*]}
  hierarchy -check -top lpddr4_mc_top
  proc
  opt_clean
  check -assert
  select -assert-none t:\$dlatch
  stat
"
echo "G2A_YOSYS_CHECK=PASS"
