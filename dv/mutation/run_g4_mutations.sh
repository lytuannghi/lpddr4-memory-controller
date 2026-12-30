#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
OUT_DIR="reports/dv"
mkdir -p "$OUT_DIR"
SEED="${RANDOM_SEED:-202604}"
PL="${POOL_LINES:-4}"
CQ="${CQ_DEPTH:-4}"

echo "=== [G4 MUTATION SUITE 5/5] SEED=$SEED POOL_LINES=$PL CQ_DEPTH=$CQ ==="
SUMMARY="$OUT_DIR/g4_mutation_summary.md"
cat > "$SUMMARY" <<MD
# Gate G4 — Full Mutation Testing Summary (5/5 on v2.0 RTL)

Exact same v2.0 RTL (\`IP_VERSION=0x0002_0004\`, \`POOL_LINES=$PL, CQ_DEPTH=$CQ\`), seed \`RANDOM_SEED=$SEED\`.
Each mutation MUST compile, execute Cocotb tests, exit nonzero (\`MUT_RC!=0\`), AND match its specific target checker regex (compile/import failures are rejected as \`BUILD_ERROR\`).

| # | Variant | Makefile | Result | Killed By (Exact Checker) |
| :-: | :--- | :--- | :---: | :--- |
MD

run_case() {
  local idx="$1"
  local name="$2"
  local mk="$3"
  local filter="$4"
  local mdef="$5"
  local expect="$6"
  local kill_regex="$7"
  local log="$OUT_DIR/g4_mut_${name}.log"
  make -C dv/unit -f "$mk" clean >/dev/null 2>&1 || true
  set +e
  if [ -n "$filter" ]; then
    COCOTB_TEST_FILTER="$filter" make -C dv/unit -f "$mk" SIM=verilator POOL_LINES="$PL" CQ_DEPTH="$CQ" RANDOM_SEED="$SEED" MUT_DEFINE="$mdef" EXTRA_DEFINES="$mdef" > "$log" 2>&1
  else
    make -C dv/unit -f "$mk" SIM=verilator POOL_LINES="$PL" CQ_DEPTH="$CQ" RANDOM_SEED="$SEED" MUT_DEFINE="$mdef" EXTRA_DEFINES="$mdef" > "$log" 2>&1
  fi
  local rc=$?
  set -e
  echo "MUT_RC=$rc" >> "$log"
  if [ "$rc" -eq 0 ]; then
    echo "CASE=$name STATUS=PASSED (rc=0)"
    if [ "$name" = "baseline" ]; then
      if ! grep -q "TESTS=.*PASS=" "$log"; then
        echo "ERROR: baseline exited 0 without Cocotb TESTS summary!" >&2
        exit 1
      fi
      local summary_line
      summary_line=$(grep -E "TESTS=.*PASS=" "$log" | tail -n 1 | tr '|' '/')
      echo "| $idx | \`baseline\` (clean) | \`$mk\` | PASS | Clean baseline ($summary_line) |" >> "$SUMMARY"
    else
      echo "| $idx | \`$name\` (\`$mdef\`) | \`$mk\` | SURVIVED | **FAIL — mutation survived!** |" >> "$SUMMARY"
      echo "ERROR: mutation $name survived!" >&2
      exit 1
    fi
  else
    if [ "$name" = "baseline" ]; then
      echo "ERROR: clean baseline FAILED! Check $log" >&2
      exit 1
    fi
    if ! grep -qE "TESTS=[0-9]+ PASS=[0-9]+ FAIL=[1-9][0-9]*" "$log"; then
      echo "ERROR: mutation $name did not report FAIL>=1 in Cocotb summary! Check $log" >&2
      exit 1
    fi
    local killer
    killer=$(grep -E "$kill_regex" "$log" | tail -n 1 | tr '|' '/' | cut -c1-140 || true)
    if [ -z "$killer" ]; then
      echo "ERROR: mutation $name failed, but NOT by expected checker /$kill_regex/! Check $log" >&2
      exit 1
    fi
    echo "CASE=$name STATUS=KILLED (rc=$rc: $killer)"
    echo "| $idx | \`$name\` (\`$mdef\`) | \`$mk\` | **KILLED** (rc=$rc) | \`$expect\`: $killer |" >> "$SUMMARY"
  fi
}

run_case "-" "baseline"     "Makefile.g2a" ""                                          ""                 "clean"                                    ""
run_case "1" "drop_credit"  "Makefile.g2a" ""                                          "MUT_DROP_CREDIT"  "pool credit / timeout AssertionError"     "AssertionError:.*(timeout|credit|Expected 4 Bs drained)"
run_case "2" "trcd_minus1"  "Makefile.g2a" ""                                          "MUT_TRCD_MINUS1"  "DFIMonitor tRCD checker"                  "tRCD\((RD|WR)\) vio"
run_case "3" "kill_refab"   "Makefile.g2a" ""                                          "MUT_KILL_REFAB"   "REFab deadline / watchdog AssertionError" "AssertionError:.*(REF|watchdog|ref_cnt|deadline)"
run_case "4" "invert_wstrb" "Makefile.g2a" ""                                          "MUT_INVERT_WSTRB" "AXI readback data/byte-enable checker"    "AssertionError:.*(mismatch|B2B RD mismatch|RAW mismatch)"
run_case "5" "w2r_oldest"   "Makefile.g3d" "test_g3d_newest_older_write_overlapping_masks" "-DMUT_W2R_OLDEST" "W2R overlap byte mismatch AssertionError" "AssertionError:\s+OVERLAP_BYTE_MISMATCH\s+\((2way|3way)_overlap\):\s+bytes=\[[0-9]+"

echo "=== G4_MUTATIONS_COMPLETE (5/5 KILLED) ==="
cat "$SUMMARY"
