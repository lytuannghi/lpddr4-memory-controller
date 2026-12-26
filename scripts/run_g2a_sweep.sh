#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
LIB="$HOME/.volare/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib"
OUT_DIR="reports/pnr"
WORK_TMP="$HOME/lpddr4_runs/g2a_sweep_v4"
RUNS_HOST="$HOME/lpddr4_runs/g2a_trial_v4"
mkdir -p "$OUT_DIR" "$WORK_TMP" "$RUNS_HOST"

V1_RTL="rtl/lpddr4_addr_mapper.v rtl/lpddr4_apb_csr.v rtl/lpddr4_axi_v1_if.v rtl/lpddr4_data_pool.v rtl/lpddr4_bank_queue.v rtl/lpddr4_timing_guard.v rtl/lpddr4_refresh_ctrl.v rtl/lpddr4_scheduler.v rtl/lpddr4_dfi_v1_if.v rtl/lpddr4_mc_top.v"

echo "=== [0/2] RECORD RTL SOURCE SHA-256 ==="
sha256sum rtl/lpddr4_mc_defs.vh $V1_RTL > "$OUT_DIR/g2a_sweep_rtl_sha256.txt"

echo "=== [1/2] YOSYS SKY130 SYNTH SWEEP (ALL 6 CONFIGS - LEAN SUMMARIES) ==="
JSON_TMP="$WORK_TMP/sweep_rows.jsonl"
LOG_BIG_DIR="$WORK_TMP/logs"
mkdir -p "$LOG_BIG_DIR"
: > "$JSON_TMP"

for cfg in "2 2" "2 4" "4 2" "4 4" "8 2" "8 4"; do
  set -- $cfg
  PL="$1"; CQ="$2"
  TAG="p${PL}_c${CQ}"
  LOG="$LOG_BIG_DIR/g2a_synth_${TAG}.log"
  SUM="$OUT_DIR/g2a_synth_${TAG}_summary.txt"
  echo "--- Synthesizing $TAG (POOL_LINES=$PL, CQ_DEPTH=$CQ) ---"
  yosys -ql "$LOG" -p "
    read_verilog -Irtl $V1_RTL
    chparam -set POOL_LINES $PL -set CQ_DEPTH $CQ lpddr4_mc_top
    hierarchy -check -top lpddr4_mc_top
    synth -top lpddr4_mc_top
    dfflibmap -liberty $LIB
    abc -D 20000 -liberty $LIB
    opt_clean -purge
    flatten
    stat -liberty $LIB
    ltp -noff
  "
  tail -n 120 "$LOG" > "$SUM"
  python3 - "$PL" "$CQ" "$LOG" "$JSON_TMP" <<'PY'
import json, re, sys
pl, cq, log_path, out_path = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3], sys.argv[4]
txt = open(log_path, "r", errors="replace").read()
cells = re.findall(r"^\s*(\d+)\s+[\d.E+\-]+\s+cells\s*$", txt, re.MULTILINE)
area  = re.findall(r"Chip area for module '\\lpddr4_mc_top':\s+([\d.]+)", txt)
ffs   = re.findall(r"^\s*(\d+)\s+[\d.E+\-]+\s+sky130_fd_sc_hd__e?df[^\s]+", txt, re.MULTILINE)
ltp   = re.findall(r"Longest topological path in lpddr4_mc_top \(length=(\d+)\)", txt)
row = {
    "pool_lines": pl,
    "cq_depth": cq,
    "effective_bank_depth": min(cq, pl),
    "note": "CQ_DEPTH > POOL_LINES (capped effectively by POOL_LINES)" if cq > pl else "ok",
    "cells": int(cells[-1]) if cells else None,
    "flip_flops": sum(int(x) for x in ffs),
    "cell_area_um2": float(area[-1]) if area else None,
    "longest_topo_path": int(ltp[-1]) if ltp else None,
}
with open(out_path, "a") as f:
    f.write(json.dumps(row) + "\n")
print("  SUMMARY:", row)
PY
done

echo "=== [2/2] OPENLANE 2.3.10 TRIAL GLOBAL ROUTE + STA (ALL 6 CONFIGS) ==="
for cfg in "2 2" "2 4" "4 2" "4 4" "8 2" "8 4"; do
  set -- $cfg
  PL="$1"; CQ="$2"
  TAG="g2a_grt_p${PL}_c${CQ}"
  CFG_DIR="$WORK_TMP/ol_${TAG}"
  RUN_DIR="$RUNS_HOST/$TAG"
  if [ -e "$RUN_DIR" ]; then
    echo "Skipping existing run $RUN_DIR"
    continue
  fi
  mkdir -p "$CFG_DIR"
  python3 - "$CFG_DIR/config.json" "$PL" "$CQ" <<'PY'
import json, sys
out, pl, cq = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
files = [
    "lpddr4_addr_mapper.v", "lpddr4_apb_csr.v", "lpddr4_axi_v1_if.v",
    "lpddr4_data_pool.v", "lpddr4_bank_queue.v", "lpddr4_timing_guard.v",
    "lpddr4_refresh_ctrl.v", "lpddr4_scheduler.v", "lpddr4_dfi_v1_if.v",
    "lpddr4_mc_top.v",
]
d = {
    "DESIGN_NAME": "lpddr4_mc_top",
    "VERILOG_FILES": [f"/work/rtl/{f}" for f in files],
    "VERILOG_INCLUDE_DIRS": ["/work/rtl"],
    "SYNTH_PARAMETERS": [f"POOL_LINES={pl}", f"CQ_DEPTH={cq}"],
    "CLOCK_PORT": "clk",
    "CLOCK_PERIOD": 20.0,
    "FP_CORE_UTIL": 30,
    "PL_TARGET_DENSITY_PCT": 42,
    "RUN_LINTER": False,
    "RUN_KLAYOUT_DRC": False,
    "RUN_KLAYOUT_XOR": False,
    "RUN_MAGIC_DRC": False,
    "RUN_LVS": False,
    "RUN_ANTENNA_REPAIR": False,
    "RUN_HEURISTIC_DIODE_INSERTION": False,
    "GRT_ALLOW_CONGESTION": True,
}
json.dump(d, open(out, "w"), indent=2)
PY
  echo "--- Running OpenLane 2 trial GRT+STA: $TAG ---"
  OL_RC=0
  docker run --rm \
    --user "$(id -u):$(id -g)" \
    -e HOME=/tmp \
    -e PDK_ROOT=/pdk \
    -v "$PWD:/work" \
    -v "$CFG_DIR:/cfg" \
    -v "$RUNS_HOST:/cfg/runs" \
    -v "$HOME/.volare:/pdk" \
    -w /cfg \
    ghcr.io/efabless/openlane2:2.3.10 \
    openlane --pdk sky130A --run-tag "$TAG" --to OpenROAD.STAMidPNR-3 config.json \
    > "$OUT_DIR/${TAG}_openlane.log" 2>&1 || OL_RC=$?

  # Strictly verify run-tag completion, exit code, GRT congestion report, and STAMidPNR-3 TT corner metrics
  python3 - "$RUN_DIR" "$OUT_DIR/${TAG}_metrics.json" "$OUT_DIR/${TAG}_openlane.log" "$OL_RC" "$TAG" <<'PY'
import glob, json, os, re, sys
run_dir, dst, logp, ol_rc, tag = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), sys.argv[5]
m = {"run_tag": tag, "openlane_rc": ol_rc, "sta_corner": "nom_tt_025C_1v80 (trial estimate)"}

# Read exact post-GRT STAMidPNR-3 state_out.json.metrics (never merge stale pre-route SS corners!)
sta3_states = sorted(glob.glob(os.path.join(run_dir, "*-openroad-stamidpnr-3", "state_out.json")))
if sta3_states:
    sm = json.load(open(sta3_states[-1])).get("metrics", {})
    m["design__instance__count__stdcell"] = sm.get("design__instance__count__stdcell")
    m["design__die__area"] = sm.get("design__die__area")
    util = sm.get("design__instance__utilization")
    m["design__instance__utilization_pct"] = round(util * 100.0, 2) if isinstance(util, (int, float)) else None
    m["timing__setup__ws__tt"] = sm.get("timing__setup__ws__corner:nom_tt_025C_1v80")
    m["timing__setup__tns__tt"] = sm.get("timing__setup__tns__corner:nom_tt_025C_1v80")
    m["timing__hold__ws__tt"] = sm.get("timing__hold__ws__corner:nom_tt_025C_1v80")
    m["timing__hold__tns__tt"] = sm.get("timing__hold__tns__corner:nom_tt_025C_1v80")

# Parse exact [GRT-0096] Final congestion report Total line and [GRT-0018] Total wirelength
grt_logs = sorted(glob.glob(os.path.join(run_dir, "*-openroad-globalrouting", "openroad-globalrouting.log")))
if grt_logs:
    gtxt = open(grt_logs[-1], "r", errors="replace").read()
    wl = re.findall(r"\[(?:INFO\s+)?GRT-0018\]\s+Total wirelength:\s+(\d+)\s+um", gtxt)
    if wl:
        m["grt__wirelength_um"] = int(wl[-1])
    sec = gtxt.split("GRT-0096] Final congestion report")[-1] if "GRT-0096] Final congestion report" in gtxt else ""
    tot = re.search(r"^\s*Total\s+.*?\s+(\d+)\s*/\s*(\d+)\s*/\s*(\d+)\s*$", sec, re.MULTILINE)
    if tot:
        m["grt__overflow__total"] = int(tot.group(3))
        m["grt__overflow__detail"] = f"{tot.group(1)}/{tot.group(2)}/{tot.group(3)}"

log_txt = open(logp, "r", errors="replace").read() if os.path.exists(logp) else ""
has_sta3 = bool(sta3_states) and bool(re.search(r"OpenROAD\.STAMidPNR-3", log_txt))
m["grt_sta_status"] = "PASS" if (ol_rc == 0 and has_sta3 and "grt__overflow__total" in m) else "FAILED"
json.dump(m, open(dst, "w"), indent=2)
print("  TRIAL:", tag, "status=", m["grt_sta_status"], "rc=", ol_rc,
      "cells=", m.get("design__instance__count__stdcell"),
      "util%=", m.get("design__instance__utilization_pct"),
      "setup_tt=", m.get("timing__setup__ws__tt"), "hold_tt=", m.get("timing__hold__ws__tt"),
      "wl=", m.get("grt__wirelength_um"), "ovf=", m.get("grt__overflow__total"))
PY
done

python3 - "$JSON_TMP" "$OUT_DIR/g2a_sweep_rtl_sha256.txt" "$OUT_DIR/g2a_sky130_sweep.json" "$OUT_DIR/g2a_sky130_sweep.md" <<'PY'
import glob, json, os, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
sha_map = {}
for line in open(sys.argv[2]):
    parts = line.strip().split()
    if len(parts) == 2:
        sha_map[parts[1]] = parts[0]

trials = {}
for mp in sorted(glob.glob("reports/pnr/g2a_grt_*_metrics.json")):
    tag = os.path.basename(mp).replace("_metrics.json", "")
    m = json.load(open(mp))
    trials[tag] = {
        "stdcell_count": m.get("design__instance__count__stdcell"),
        "die_area_um2": m.get("design__die__area"),
        "core_util_pct": m.get("design__instance__utilization_pct"),
        "sta_corner": m.get("sta_corner", "nom_tt_025C_1v80"),
        "setup_ws_ns": m.get("timing__setup__ws__tt"),
        "setup_tns_ns": m.get("timing__setup__tns__tt"),
        "hold_ws_ns": m.get("timing__hold__ws__tt"),
        "wirelength_um": m.get("grt__wirelength_um"),
        "grt_overflow": m.get("grt__overflow__total"),
        "grt_overflow_detail": m.get("grt__overflow__detail"),
        "grt_sta_status": m.get("grt_sta_status", "FAILED"),
        "openlane_rc": m.get("openlane_rc"),
    }
out = {"rtl_sha256": sha_map, "yosys_sweep": rows, "openlane_grt_trials": trials}
json.dump(out, open(sys.argv[3], "w"), indent=2)

md = [
    "# Gate G2a — Sky130A Full 6-Config Sweep (`POOL_LINES × CQ_DEPTH`)",
    "",
    "Target clock: `50 MHz` (`20.0 ns`, honest Sky130A 130 nm physical clock target; Logic CK LPDDR4-2133 profile kept separate!), PDK: `sky130A` (`sky130_fd_sc_hd__tt_025C_1v80.lib`).",
    "All 6 configs synthesized (lean summaries in `g2a_synth_*_summary.txt`, full logs kept in VM outside git) AND trial global-routed + post-GRT STA (`--to OpenROAD.STAMidPNR-3`, **`nom_tt_025C_1v80` TT estimate only — full 9-corner sign-off in G2b**) with source SHA-256 recorded in `g2a_sweep_rtl_sha256.txt`.",
    "",
    "## 1. Yosys Sky130 Synthesis Sweep (6/6)",
    "",
    "| `POOL_LINES` | `CQ_DEPTH` | Eff. Bank Depth | Cells | FFs | Cell Area (`µm²`) | Longest Topo Path | Note |",
    "| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :--- |",
]
for r in rows:
    md.append(f"| `{r['pool_lines']}` | `{r['cq_depth']}` | `{r['effective_bank_depth']}` | {r['cells']} | {r['flip_flops']} | {r['cell_area_um2']} | {r['longest_topo_path']} | {r['note']} |")

md += [
    "",
    "## 2. OpenLane 2.3.10 Trial Global Route + Post-GRT STA (`nom_tt_025C_1v80` TT estimate, 6/6)",
    "",
    "| Run Tag | Status | Stdcells | Die Area (`µm²`) | Util (%) | Setup WS TT (`ns`) | Hold WS TT (`ns`) | GRT Wirelen (`µm`) | GRT Overflow |",
    "| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
]
for tag, t in trials.items():
    md.append(f"| `{tag}` | `{t['grt_sta_status']}` | {t['stdcell_count']} | {t['die_area_um2']} | {t['core_util_pct']} | {t['setup_ws_ns']} | {t['hold_ws_ns']} | {t['wirelength_um']} | {t['grt_overflow']} ({t['grt_overflow_detail']}) |")

open(sys.argv[4], "w").write("\n".join(md) + "\n")
print("WROTE", sys.argv[3], "and", sys.argv[4])
PY
echo "G2A_SWEEP_V2_COMPLETE"
