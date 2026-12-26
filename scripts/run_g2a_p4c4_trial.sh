#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
LIB="$HOME/.volare/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib"
OUT_DIR="reports/pnr"
WORK_TMP="$HOME/lpddr4_runs/g2a_sweep_v5"
RUNS_HOST="$HOME/lpddr4_runs/g2a_trial_v5"
mkdir -p "$OUT_DIR" "$WORK_TMP/logs" "$RUNS_HOST"

V1_RTL="rtl/lpddr4_addr_mapper.v rtl/lpddr4_apb_csr.v rtl/lpddr4_axi_v1_if.v rtl/lpddr4_data_pool.v rtl/lpddr4_bank_queue.v rtl/lpddr4_timing_guard.v rtl/lpddr4_refresh_ctrl.v rtl/lpddr4_scheduler.v rtl/lpddr4_dfi_v1_if.v rtl/lpddr4_mc_top.v"

echo "=== [0/3] RECORD ATTEMPT 2 RTL SHA-256 ==="
sha256sum rtl/lpddr4_mc_defs.vh $V1_RTL > "$OUT_DIR/g2a_sweep_rtl_sha256.txt"

echo "=== [1/3] YOSYS SKY130 SYNTH (6/6, Attempt 2 RTL) ==="
for cfg in "2 2" "2 4" "4 2" "4 4" "8 2" "8 4"; do
  set -- $cfg
  PL="$1"; CQ="$2"
  TAG="p${PL}_c${CQ}"
  LOG="$WORK_TMP/logs/g2a_synth_${TAG}.log"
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
done

echo "=== [2/3] OPENLANE 2.3.10 TRIAL GRT+STA FOR LOCKED p4_c4 (20.0 ns / 50 MHz) ==="
TAG="g2a_grt_p4_c4"
CFG_DIR="$WORK_TMP/ol_${TAG}"
RUN_DIR="$RUNS_HOST/$TAG"
rm -rf "$RUN_DIR" "$CFG_DIR"
mkdir -p "$CFG_DIR"
python3 - "$CFG_DIR/config.json" <<'PY'
import json, sys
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
    "SYNTH_PARAMETERS": ["POOL_LINES=4", "CQ_DEPTH=4"],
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
json.dump(d, open(sys.argv[1], "w"), indent=2)
PY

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

echo "=== [3/3] PARSE ATTEMPT 2 p4_c4 + 6/6 YOSYS + LABEL BASELINE 5 ROWS ==="
python3 - "$RUN_DIR" "$WORK_TMP/logs" "$OUT_DIR" "$OL_RC" <<'PY'
import glob, json, os, re, sys
run_dir, synth_dir, out_dir, ol_rc = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])

sha_map = {}
for line in open(os.path.join(out_dir, "g2a_sweep_rtl_sha256.txt")):
    p = line.strip().split()
    if len(p) == 2:
        sha_map[p[1]] = p[0]

# Parse 6/6 Attempt 2 Yosys synths
yosys_rows = []
for pl, cq in [(2,2),(2,4),(4,2),(4,4),(8,2),(8,4)]:
    sp = os.path.join(synth_dir, f"g2a_synth_p{pl}_c{cq}.log")
    txt = open(sp, errors="replace").read()
    cells = re.findall(r"^\s*(\d+)\s+[\d.E+\-]+\s+cells\s*$", txt, re.MULTILINE)
    area = re.findall(r"Chip area for module '\\lpddr4_mc_top':\s+([\d.]+)", txt)
    seq = re.findall(r"of which used for sequential elements:\s+([\d.]+)\s+\(([\d.]+)%\)", txt)
    tail = txt.split("=== lpddr4_mc_top ===")[-1] if "=== lpddr4_mc_top ===" in txt else txt[-8000:]
    ffs = re.findall(r"^\s*(\d+)\s+[\d.E+\-]+\s+(sky130_fd_sc_hd__e?df[^\s]+)\s*$", tail, re.MULTILINE)
    yosys_rows.append({
        "pool_lines": pl, "cq_depth": cq, "effective_bank_depth": min(cq, pl),
        "note": "CQ_DEPTH > POOL_LINES (capped effectively by POOL_LINES)" if cq > pl else "ok",
        "cells": int(cells[-1]) if cells else None,
        "flip_flops": sum(int(c) for c, _ in ffs),
        "cell_area_um2": float(area[-1]) if area else None,
        "seq_area_pct": float(seq[-1][1]) if seq else None,
    })

# Parse fresh Attempt 2 p4_c4 OpenLane metrics
m = {"run_tag": "g2a_grt_p4_c4", "openlane_rc": ol_rc, "sta_corner": "nom_tt_025C_1v80 (Attempt 2 v5)"}
sta3 = sorted(glob.glob(os.path.join(run_dir, "*-openroad-stamidpnr-3", "state_out.json")))
if sta3:
    sm = json.load(open(sta3[-1])).get("metrics", {})
    m["design__instance__count__stdcell"] = sm.get("design__instance__count__stdcell")
    m["design__die__area"] = sm.get("design__die__area")
    util = sm.get("design__instance__utilization")
    m["design__instance__utilization_pct"] = round(util * 100.0, 2) if isinstance(util, (int, float)) else None
    m["timing__setup__ws__tt"] = sm.get("timing__setup__ws__corner:nom_tt_025C_1v80")
    m["timing__setup__tns__tt"] = sm.get("timing__setup__tns__corner:nom_tt_025C_1v80")
    m["timing__hold__ws__tt"] = sm.get("timing__hold__ws__corner:nom_tt_025C_1v80")
    m["timing__hold__tns__tt"] = sm.get("timing__hold__tns__corner:nom_tt_025C_1v80")
grt_logs = sorted(glob.glob(os.path.join(run_dir, "*-openroad-globalrouting", "openroad-globalrouting.log")))
if grt_logs:
    gtxt = open(grt_logs[-1], errors="replace").read()
    wl = re.findall(r"\[(?:INFO\s+)?GRT-0018\]\s+Total wirelength:\s+(\d+)\s+um", gtxt)
    if wl:
        m["grt__wirelength_um"] = int(wl[-1])
    sec = gtxt.split("GRT-0096] Final congestion report")[-1] if "GRT-0096] Final congestion report" in gtxt else ""
    tot = re.search(r"^\s*Total\s+.*?\s+(\d+)\s*/\s*(\d+)\s*/\s*(\d+)\s*$", sec, re.MULTILINE)
    if tot:
        m["grt__overflow__total"] = int(tot.group(3))
        m["grt__overflow__detail"] = f"{tot.group(1)}/{tot.group(2)}/{tot.group(3)}"
log_txt = open(os.path.join(out_dir, "g2a_grt_p4_c4_openlane.log"), errors="replace").read()
m["grt_sta_status"] = "PASS" if (ol_rc == 0 and bool(sta3) and "grt__overflow__total" in m and "grt__wirelength_um" in m) else "FAILED"
json.dump(m, open(os.path.join(out_dir, "g2a_grt_p4_c4_metrics.json"), "w"), indent=2)

# Merge with 5 exploratory Attempt 1 rows (explicitly labeled!)
prev_path = os.path.join(out_dir, "g2a_sky130_sweep.json")
prev_trials = json.load(open(prev_path)).get("openlane_grt_trials", {}) if os.path.exists(prev_path) else {}
trials = {}
for pl, cq in [(2,2),(2,4),(4,2),(4,4),(8,2),(8,4)]:
    tag = f"g2a_grt_p{pl}_c{cq}"
    if tag == "g2a_grt_p4_c4":
        trials[tag] = {
            "source_build": "Attempt 2 (g2a_trial_v5)",
            "stdcell_count": m.get("design__instance__count__stdcell"),
            "die_area_um2": m.get("design__die__area"),
            "core_util_pct": m.get("design__instance__utilization_pct"),
            "sta_corner": m["sta_corner"],
            "setup_ws_ns": m.get("timing__setup__ws__tt"),
            "setup_tns_ns": m.get("timing__setup__tns__tt"),
            "hold_ws_ns": m.get("timing__hold__ws__tt"),
            "wirelength_um": m.get("grt__wirelength_um"),
            "grt_overflow": m.get("grt__overflow__total"),
            "grt_overflow_detail": m.get("grt__overflow__detail"),
            "grt_sta_status": m["grt_sta_status"],
            "openlane_rc": m["openlane_rc"],
        }
    else:
        pt = dict(prev_trials.get(tag, {}))
        pt["source_build"] = "Attempt 1 baseline (520a212 / g2a_trial_v4)"
        trials[tag] = pt

out = {"rtl_sha256": sha_map, "yosys_sweep": yosys_rows, "openlane_grt_trials": trials}
json.dump(out, open(prev_path, "w"), indent=2)

md = [
    "# Gate G2a — Sky130A 6-Config Sweep & Attempt 2 Locked `p4_c4` Re-Run",
    "",
    "Target clock: `50 MHz` (`20.0 ns`, honest Sky130A physical clock target; Logic CK LPDDR4-2133 & `100 MHz` synthetic workload ref kept separate).",
    "- **Yosys 6/6:** Freshly re-synthesized on Attempt 2 RTL (`g2a_sweep_rtl_sha256.txt`).",
    "- **OpenLane 2.3.10 GRT+STA (`--to OpenROAD.STAMidPNR-3`, `nom_tt_025C_1v80` TT estimate):** Locked **`g2a_grt_p4_c4`** freshly re-run on Attempt 2 RTL (`g2a_trial_v5`); the other 5 exploratory rows are explicitly retained from Attempt 1 (`520a212 / g2a_trial_v4`).",
    "",
    "## 1. Yosys Sky130 Synthesis Sweep (6/6 — Attempt 2 RTL)",
    "",
    "| `POOL_LINES` | `CQ_DEPTH` | Eff. Bank Depth | Cells | FFs (Total) | Cell Area (`µm²`) | Seq Area (%) | Note |",
    "| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :--- |",
]
for r in yosys_rows:
    md.append(f"| `{r['pool_lines']}` | `{r['cq_depth']}` | `{r['effective_bank_depth']}` | {r['cells']} | {r['flip_flops']} | {r['cell_area_um2']} | {r['seq_area_pct']} | {r['note']} |")
md += [
    "",
    "## 2. OpenLane 2.3.10 Trial Global Route + Post-GRT STA (`nom_tt_025C_1v80` TT estimate)",
    "",
    "| Run Tag | Build | Status | Stdcells | Die Area (`µm²`) | Util (%) | Setup WS TT (`ns`) | Hold WS TT (`ns`) | GRT Wirelen (`µm`) | GRT Overflow |",
    "| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
]
for tag, t in trials.items():
    md.append(f"| `{tag}` | {t.get('source_build','?')} | `{t.get('grt_sta_status','?')}` | {t.get('stdcell_count')} | {t.get('die_area_um2')} | {t.get('core_util_pct')} | {t.get('setup_ws_ns')} | {t.get('hold_ws_ns')} | {t.get('wirelength_um')} | {t.get('grt_overflow')} ({t.get('grt_overflow_detail')}) |")
open(os.path.join(out_dir, "g2a_sky130_sweep.md"), "w").write("\n".join(md) + "\n")
print("\n".join(md))
PY
echo "G2A_P4C4_V5_COMPLETE"
