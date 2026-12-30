#!/usr/bin/env bash
set -euo pipefail
trap 'pkill -P $$ 2>/dev/null || true' EXIT

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
RUNS_HOST="${RUNS_HOST:-$HOME/lpddr4_runs/g5_v2_gds}"
RUN_TAG="${RUN_TAG:-g5_v2_p4c4_20mhz_ant0}"
SYNTH_RUN_TAG="${SYNTH_RUN_TAG:-g5_v2_p4c4_20mhz}"
RUN_DIR="${RUN_DIR:-$RUNS_HOST/runs/$RUN_TAG}"
SYNTH_DIR="${SYNTH_DIR:-$RUNS_HOST/runs/$SYNTH_RUN_TAG}"
OUT_DIR="reports/pnr"
PDK_LIB="$HOME/.volare/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib"
SYNTH_NL=$(ls -1 "$RUN_DIR"/*-yosys-synthesis/lpddr4_mc_top.nl.v 2>/dev/null | tail -n 1 || true)
if [ -z "$SYNTH_NL" ]; then
  SYNTH_NL=$(ls -1 "$SYNTH_DIR"/*-yosys-synthesis/lpddr4_mc_top.nl.v | tail -n 1)
fi
POSTROUTE_NL="$RUN_DIR/final/nl/lpddr4_mc_top.nl.v"
TMP_DIR="${TMP_DIR:-$RUNS_HOST/lec_cec_tmp}"
mkdir -p "$OUT_DIR" "$TMP_DIR"

V1_RTL="rtl/lpddr4_addr_mapper.v rtl/lpddr4_apb_csr.v rtl/lpddr4_axi_v1_if.v rtl/lpddr4_data_pool.v rtl/lpddr4_bank_queue.v rtl/lpddr4_timing_guard.v rtl/lpddr4_refresh_ctrl.v rtl/lpddr4_scheduler.v rtl/lpddr4_dfi_v1_if.v rtl/lpddr4_mc_top.v"

echo "=== Generating Golden RTL JSON ($RUN_TAG) ==="
( ulimit -v 3500000; yosys -q -p "
read_verilog -Irtl $V1_RTL
chparam -set POOL_LINES 4 -set CQ_DEPTH 4 lpddr4_mc_top
synth -noabc -flatten -top lpddr4_mc_top
dffunmap
opt_clean
setundef -zero -undriven -init
write_json $TMP_DIR/gold.json
" )

run_cec() {
  local LABEL="$1"
  local GATE_V="$2"
  local SUM_OUT="$3"
  local EXTRA_META="$4"

  echo "=== $LABEL (100% FF-keypoint cut + Berkeley ABC cec) ==="
  local GATE_SHA
  GATE_SHA=$(sha256sum "$GATE_V" | awk '{print $1}')

  ( ulimit -v 3500000; yosys -q -p "
read_liberty -ignore_miss_func $PDK_LIB
read_verilog $GATE_V
prep -top lpddr4_mc_top
flatten
techmap
dffunmap
opt_clean
setundef -zero -undriven -init
write_json $TMP_DIR/${LABEL}_gate.json
" )

  local KP_LOG="$TMP_DIR/${LABEL}_keypoint.txt"
  python3 flow/syn_lec/keypoint_cec.py \
    "$TMP_DIR/gold.json" \
    "$TMP_DIR/${LABEL}_gate.json" \
    "$TMP_DIR/${LABEL}_gold_cut.json" \
    "$TMP_DIR/${LABEL}_gate_cut.json" \
    "$TMP_DIR/${LABEL}_gate_mut.json" \
    "$LABEL" | tee "$KP_LOG"

  ( ulimit -v 3500000; yosys -q -p "read_json $TMP_DIR/${LABEL}_gold_cut.json; opt_clean; aigmap; opt_clean; write_blif -impltf $TMP_DIR/${LABEL}_gold_cut.blif" )
  ( ulimit -v 3500000; yosys -q -p "read_json $TMP_DIR/${LABEL}_gate_cut.json; opt_clean; aigmap; opt_clean; write_blif -impltf $TMP_DIR/${LABEL}_gate_cut.blif" )
  ( ulimit -v 3500000; yosys -q -p "read_json $TMP_DIR/${LABEL}_gate_mut.json; opt_clean; aigmap; opt_clean; write_blif -impltf $TMP_DIR/${LABEL}_gate_mut.blif" )

  local POS_LOG="$TMP_DIR/${LABEL}_abc_pos.log"
  local NEG_LOG="$TMP_DIR/${LABEL}_abc_neg.log"
  ( ulimit -v 3500000; yosys-abc -c "cec $TMP_DIR/${LABEL}_gold_cut.blif $TMP_DIR/${LABEL}_gate_cut.blif" ) > "$POS_LOG" 2>&1
  ( ulimit -v 3500000; yosys-abc -c "cec $TMP_DIR/${LABEL}_gold_cut.blif $TMP_DIR/${LABEL}_gate_mut.blif" ) > "$NEG_LOG" 2>&1

  local POS_LINE NEG_LINE
  POS_LINE=$(grep -E "Networks are (equivalent|NOT EQUIVALENT)" "$POS_LOG" | tail -n 1 || true)
  NEG_LINE=$(grep -E "Networks are (equivalent|NOT EQUIVALENT)" "$NEG_LOG" | tail -n 1 || true)

  echo "POS: $POS_LINE"
  echo "NEG: $NEG_LINE"

  if ! echo "$POS_LINE" | grep -q "Networks are equivalent\."; then
    echo "ERROR: $LABEL positive ABC cec check FAILED: $POS_LINE" >&2
    cat "$POS_LOG" >&2
    exit 1
  fi
  if ! echo "$NEG_LINE" | grep -qi "NOT EQUIVALENT"; then
    echo "ERROR: $LABEL negative mutation sanity check FAILED: $NEG_LINE" >&2
    cat "$NEG_LOG" >&2
    exit 1
  fi

  {
    echo "# Gate G5 (v2.0) — Formal LEC Summary ($LABEL)"
    echo "method=FF-keypoint cut (1:1 bijection) + Berkeley ABC cec (with CTS clk polarity audit + non-vacuous mutation)"
    echo "run_tag=$RUN_TAG"
    echo "gate_netlist=$GATE_V"
    echo "gate_netlist_sha256=$GATE_SHA"
    if [ -n "$EXTRA_META" ]; then
      printf "%s\n" "$EXTRA_META"
    fi
    cat "$KP_LOG"
    echo "abc_cec_positive=$POS_LINE"
    echo "abc_cec_negative_mutation=$NEG_LINE"
    echo "status=PASS"
    echo "--- Raw ABC Positive Log ---"
    cat "$POS_LOG"
    echo "--- Raw ABC Negative Mutation Log ---"
    cat "$NEG_LOG"
  } > "$SUM_OUT"
  echo "$LABEL=PASS"
}

run_cec "g5_lec_rtl_vs_synth" "$SYNTH_NL" "$OUT_DIR/g5_lec_rtl_vs_synth_summary.txt" ""

POSTROUTE_LOGIC="$TMP_DIR/lpddr4_mc_top_postroute_logic.nl.v"
grep -vE 'sky130_(fd|ef)_sc_hd__(decap|fill|tapvpwrvgnd|diode)' "$POSTROUTE_NL" > "$POSTROUTE_LOGIC"
FULL_CELLS=$(grep -cE '^[[:space:]]*sky130_(fd|ef)_sc_hd__' "$POSTROUTE_NL" || true)
LOGIC_CELLS=$(grep -cE '^[[:space:]]*sky130_(fd|ef)_sc_hd__' "$POSTROUTE_LOGIC" || true)
STRIPPED_CELLS=$((FULL_CELLS - LOGIC_CELLS))
POST_SHA=$(sha256sum "$POSTROUTE_NL" | awk '{print $1}')
POST_META=$(printf "orig_postroute_netlist=%s\norig_postroute_sha256=%s\nfull_nl_cells=%s\nlogic_nl_cells=%s\nstripped_physical_only_cells=%s" \
  "$POSTROUTE_NL" "$POST_SHA" "$FULL_CELLS" "$LOGIC_CELLS" "$STRIPPED_CELLS")

run_cec "g5_lec_rtl_vs_postroute" "$POSTROUTE_LOGIC" "$OUT_DIR/g5_lec_rtl_vs_postroute_summary.txt" "$POST_META"

rm -rf "$TMP_DIR"
echo "=== g5_lec_COMPLETE ==="

