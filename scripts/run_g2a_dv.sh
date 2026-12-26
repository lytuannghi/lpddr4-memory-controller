#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
mkdir -p reports/dv
PL="${POOL_LINES:-4}"
CQ="${CQ_DEPTH:-2}"
SEED="${RANDOM_SEED:-202602}"

echo "=== [1/3] FORMAL: v1_credit (POOL_LINES=4, depth=7, BMC + cover) ==="
(cd dv/formal && sby -f v1_credit.sby) > reports/dv/g2a_formal_credit.log 2>&1
echo "G2A_FORMAL_CREDIT=PASS"

echo "=== [2/3] FORMAL: v1_refresh (compositional abstract harness, depth=40, BMC + cover) ==="
(cd dv/formal && sby -f v1_refresh.sby) > reports/dv/g2a_formal_refresh.log 2>&1
echo "G2A_FORMAL_REFRESH=PASS"

echo "=== [3/3] COCOTB + VERILATOR G2a SUITE (POOL_LINES=$PL CQ_DEPTH=$CQ SEED=$SEED) ==="
make -C dv/unit -f Makefile.g2a clean >/dev/null 2>&1 || true
make -C dv/unit -f Makefile.g2a SIM=verilator POOL_LINES="$PL" CQ_DEPTH="$CQ" RANDOM_SEED="$SEED" > reports/dv/g2a_cocotb_v1.log 2>&1
echo "G2A_COCOTB_V1=PASS"
echo "=== G2A_DV_COMPLETE ==="
