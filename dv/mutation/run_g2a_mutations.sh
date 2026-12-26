#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
OUT_DIR="reports/dv"
mkdir -p "$OUT_DIR"
SEED="${RANDOM_SEED:-202602}"
PL="${POOL_LINES:-4}"
CQ="${CQ_DEPTH:-4}"

echo "=== [G2a MUTATION SUITE] SEED=$SEED POOL_LINES=$PL CQ_DEPTH=$CQ ==="
SUMMARY="$OUT_DIR/g2a_mutation_summary.md"
cat > "$SUMMARY" <<MD
# Gate G2a — Mutation Testing Summary (4/4)

Exact same build (\`dv/unit/Makefile.g2a\`, \`POOL_LINES=$PL, CQ_DEPTH=$CQ\`), exact same seed (\`RANDOM_SEED=$SEED\`).
Each mutation MUST actually compile, execute Cocotb tests (\`running\` marker present), AND fail on its specific target checker regex (compile/import failures are rejected as \`BUILD_ERROR\`).

| Variant | Result | Killed By (Exact Checker) |
| :--- | :---: | :--- |
MD

run_case() {
  local name="$1"
  local mdef="$2"
  local expect="$3"
  local kill_regex="$4"
  local log="$OUT_DIR/g2a_mut_${name}.log"
  make -C dv/unit -f Makefile.g2a clean >/dev/null 2>&1 || true
  if make -C dv/unit -f Makefile.g2a SIM=verilator POOL_LINES="$PL" CQ_DEPTH="$CQ" RANDOM_SEED="$SEED" MUT_DEFINE="$mdef" > "$log" 2>&1; then
    echo "CASE=$name STATUS=PASSED"
    if [ "$name" = "baseline" ]; then
      if ! grep -q "TESTS=.*PASS=" "$log"; then
        echo "ERROR: baseline exited 0 without Cocotb TESTS summary!" >&2
        exit 1
      fi
      local summary_line
      summary_line=$(grep -E "TESTS=.*PASS=" "$log" | tail -n 1 | tr '|' '/')
      echo "| \`baseline\` (clean) | PASS | Clean baseline ($summary_line) |" >> "$SUMMARY"
    else
      echo "| \`$name\` (\`$mdef\`) | SURVIVED | **FAIL — mutation survived!** |" >> "$SUMMARY"
      echo "ERROR: mutation $name survived!" >&2
      exit 1
    fi
  else
    if [ "$name" = "baseline" ]; then
      echo "ERROR: clean baseline FAILED! Check $log" >&2
      exit 1
    fi
    # Require BOTH that Cocotb actually started running tests AND the specific checker regex matched!
    if ! grep -qiE "running test_|TESTS=" "$log"; then
      echo "ERROR: mutation $name failed before running tests (BUILD_ERROR)! Check $log" >&2
      exit 1
    fi
    local killer
    killer=$(grep -E "$kill_regex" "$log" | tail -n 1 | tr '|' '/' | cut -c1-140 || true)
    if [ -z "$killer" ]; then
      echo "ERROR: mutation $name failed, but NOT by expected checker /$kill_regex/! Check $log" >&2
      exit 1
    fi
    echo "CASE=$name STATUS=KILLED ($killer)"
    echo "| \`$name\` (\`$mdef\`) | **KILLED** | \`$expect\`: $killer |" >> "$SUMMARY"
  fi
}

run_case "baseline"     ""                "clean"                                  ""
run_case "drop_credit"  "MUT_DROP_CREDIT" "pool credit / timeout AssertionError" "AssertionError:.*(timeout|credit|Expected 4 Bs drained)"
run_case "trcd_minus1"  "MUT_TRCD_MINUS1" "DFIMonitor tRCD checker"                "tRCD\((RD|WR)\) vio"
run_case "kill_refab"   "MUT_KILL_REFAB"  "REFab deadline / watchdog AssertionError" "AssertionError:.*(REF|watchdog|ref_cnt|deadline)"
run_case "invert_wstrb" "MUT_INVERT_WSTRB" "AXI readback data/byte-enable checker" "mismatch|B2B RD mismatch|RAW mismatch"

echo "=== G2A_MUTATIONS_COMPLETE (4/4 KILLED) ==="
cat "$SUMMARY"
