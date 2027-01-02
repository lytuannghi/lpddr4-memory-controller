#!/usr/bin/env bash
# Reproducible local Verilator 5.055 (2-state UVM_NO_DPI) UVM 1.2 runner for Gate G8..G10.
# Requires external UVM 1.2 source directory passed via UVM_SRC=/path/to/uvm-1.2/src.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

: "${UVM_SRC:?Set UVM_SRC to an external UVM 1.2 src directory (e.g. UVM_SRC=/path/to/uvm/src)}"
OUT_DIR="${OUT_DIR:-$ROOT/build/v21_verilator_run}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

python3 scripts/pack_v21_uvm_compact.py
MANIFEST="$ROOT/build/v21_uvm_compact/sha256.txt"
BUILD_TAG="$(python3 -c "from pathlib import Path; import sys; sys.path.insert(0,'scripts'); from merge_v21_g10_coverage import build_tag_from_manifest; print(build_tag_from_manifest(Path('${MANIFEST}')))")"

verilator --binary -j 2 --top-module tb_v21_uvm \
  --timescale 1ns/1ps --timing --assert --coverage-user -Wno-fatal -DUVM_NO_DPI \
  -I"$UVM_SRC" "$UVM_SRC/uvm_pkg.sv" \
  build/v21_uvm_compact/design.sv build/v21_uvm_compact/testbench.sv \
  --Mdir "$OUT_DIR/obj_dir" -CFLAGS "-O0" -MAKEFLAGS "OPT_FAST=-O0 OPT_SLOW=-O0"

BIN="$OUT_DIR/obj_dir/Vtb_v21_uvm"
run_sim() {
  local log="$1"; shift
  ( cd "$OUT_DIR" && timeout 140 "$BIN" "$@" > "$log" 2>&1 )
}

run_sim "$OUT_DIR/seed_202604_r1.log" +UVM_TESTNAME=v21_g10_test +BUILD_TAG="$BUILD_TAG" +verilator+seed+202604 +ntb_random_seed=202604 +UVM_NO_RELNOTES
run_sim "$OUT_DIR/seed_202604_r2.log" +UVM_TESTNAME=v21_g10_test +BUILD_TAG="$BUILD_TAG" +verilator+seed+202604 +ntb_random_seed=202604 +UVM_NO_RELNOTES
run_sim "$OUT_DIR/seed_202605.log"    +UVM_TESTNAME=v21_g10_test +BUILD_TAG="$BUILD_TAG" +verilator+seed+202605 +ntb_random_seed=202605 +UVM_NO_RELNOTES
run_sim "$OUT_DIR/seed_914731.log"    +UVM_TESTNAME=v21_g10_test +BUILD_TAG="$BUILD_TAG" +verilator+seed+914731 +ntb_random_seed=914731 +UVM_NO_RELNOTES
run_sim "$OUT_DIR/neg_sva.log"        +UVM_TESTNAME=v21_g10_test +BUILD_TAG="$BUILD_TAG" +verilator+seed+202604 +ntb_random_seed=202604 +INJECT_SVA_FAIL_RT +UVM_NO_RELNOTES
run_sim "$OUT_DIR/neg_bvalid.log"     +UVM_TESTNAME=v21_g10_test +BUILD_TAG="$BUILD_TAG" +verilator+seed+202604 +ntb_random_seed=202604 +INJECT_EARLY_BVALID_RT +UVM_NO_RELNOTES

python3 scripts/check_v21_verilator_log.py --require-g9 \
  --pass-logs "$OUT_DIR/seed_202604_r1.log" "$OUT_DIR/seed_202604_r2.log" "$OUT_DIR/seed_202605.log" "$OUT_DIR/seed_914731.log" \
  --same-seed "$OUT_DIR/seed_202604_r1.log" "$OUT_DIR/seed_202604_r2.log" \
  --diff-seed "$OUT_DIR/seed_202604_r1.log" "$OUT_DIR/seed_202605.log" \
  --neg-sva "$OUT_DIR/neg_sva.log" \
  --neg-bvalid "$OUT_DIR/neg_bvalid.log" \
  --self-test "$OUT_DIR/seed_202604_r1.log"

python3 scripts/merge_v21_g10_coverage.py \
  --manifest "$MANIFEST" \
  --logs "$OUT_DIR/seed_202604_r1.log" "$OUT_DIR/seed_202605.log" "$OUT_DIR/seed_914731.log" \
  --min-valid-pct 95.0 \
  --out-report "$OUT_DIR/coverage_report.md" \
  --self-test
