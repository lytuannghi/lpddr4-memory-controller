#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
mkdir -p reports/dv
PL="${POOL_LINES:-4}"
CQ="${CQ_DEPTH:-4}"
SEED="${RANDOM_SEED:-202602}"

echo "=== [1/4] FORMAL: v1_credit (POOL_LINES=4, depth=7, BMC + cover) ==="
(cd dv/formal && sby -f v1_credit.sby) > reports/dv/g2a_formal_credit.log 2>&1
echo "G2A_FORMAL_CREDIT=PASS"

echo "=== [2/4] FORMAL: v1_refresh (pipelined cmd_fire abstract envelope, BMC=42 + cover=62) ==="
(cd dv/formal && sby -f v1_refresh.sby) > reports/dv/g2a_formal_refresh.log 2>&1
echo "G2A_FORMAL_REFRESH=PASS"

echo "=== [3/4] COCOTB + VERILATOR G2a SUITE (POOL_LINES=$PL CQ_DEPTH=$CQ SEED=$SEED) ==="
make -C dv/unit -f Makefile.g2a clean >/dev/null 2>&1 || true
make -C dv/unit -f Makefile.g2a SIM=verilator POOL_LINES="$PL" CQ_DEPTH="$CQ" RANDOM_SEED="$SEED" > reports/dv/g2a_cocotb_v1.log 2>&1
echo "G2A_COCOTB_V1=PASS"

echo "=== [4/4] COCOTB TARGETED p4_c2 ANTI-DEADLOCK CHECK ==="
make -C dv/unit -f Makefile.g2a clean >/dev/null 2>&1 || true
make -C dv/unit -f Makefile.g2a SIM=verilator POOL_LINES=4 CQ_DEPTH=2 RANDOM_SEED="$SEED" \
  COCOTB_TEST_FILTER=test_aw_missing_w_hazard_and_no_deadlock > reports/dv/g2a_cocotb_p4c2_antideadlock.log 2>&1
echo "G2A_COCOTB_P4C2_ANTIDEADLOCK=PASS"
echo "=== G2A_DV_COMPLETE ==="
