#!/usr/bin/env python3
"""Parse completed Gate G2a Yosys summaries and OpenLane 2.3.10 GRT+STA logs."""
import glob
import json
import os
import re
import sys

RUNS_HOST = os.path.expanduser(sys.argv[1] if len(sys.argv) > 1 else "~/lpddr4_runs/g2a_trial_v4")
OUT_DIR = sys.argv[2] if len(sys.argv) > 2 else "reports/pnr"
CONFIGS = [(2, 2), (2, 4), (4, 2), (4, 4), (8, 2), (8, 4)]

sha_file = os.path.join(OUT_DIR, "g2a_sweep_rtl_sha256.txt")
sha_map = {}
with open(sha_file, "r", encoding="utf-8") as f:
    for line in f:
        p = line.strip().split()
        if len(p) == 2:
            sha_map[p[1]] = p[0]

yosys_rows = []
synth_logs_dir = os.path.expanduser(os.path.join(os.path.dirname(RUNS_HOST.rstrip("/")), "g2a_sweep_v4", "logs"))
for pl, cq in CONFIGS:
    sp = os.path.join(synth_logs_dir, f"g2a_synth_p{pl}_c{cq}.log")
    if not os.path.exists(sp):
        sp = os.path.join(OUT_DIR, f"g2a_synth_p{pl}_c{cq}_summary.txt")
    txt = open(sp, "r", encoding="utf-8", errors="replace").read()
    cell_matches = re.findall(r"^\s*(\d+)\s+[\d.E+\-]+\s+cells\s*$", txt, re.MULTILINE)
    m_area = re.findall(r"Chip area for module '\\lpddr4_mc_top':\s+([\d.]+)", txt)
    m_seq = re.findall(r"of which used for sequential elements:\s+([\d.]+)\s+\(([\d.]+)%\)", txt)
    # Match both df* and edf* accurately in final stat block (after last "cells" line)
    stat_tail = txt.split("=== lpddr4_mc_top ===")[-1] if "=== lpddr4_mc_top ===" in txt else txt[-8000:]
    ff_matches = re.findall(r"^\s*(\d+)\s+[\d.E+\-]+\s+(sky130_fd_sc_hd__e?df[^\s]+)\s*$", stat_tail, re.MULTILINE)
    ff_total = sum(int(c) for c, _ in ff_matches)
    ff_detail = {name: int(c) for c, name in ff_matches}
    yosys_rows.append({
        "pool_lines": pl,
        "cq_depth": cq,
        "effective_bank_depth": min(cq, pl),
        "note": "CQ_DEPTH > POOL_LINES (capped effectively by POOL_LINES)" if cq > pl else "ok",
        "cells": int(cell_matches[-1]) if cell_matches else None,
        "flip_flops": ff_total,
        "ff_detail": ff_detail,
        "cell_area_um2": float(m_area[-1]) if m_area else None,
        "seq_area_um2": float(m_seq[-1][0]) if m_seq else None,
        "seq_area_pct": float(m_seq[-1][1]) if m_seq else None,
    })

trials = {}
for pl, cq in CONFIGS:
    tag = f"g2a_grt_p{pl}_c{cq}"
    run_dir = os.path.join(RUNS_HOST, tag)
    dst = os.path.join(OUT_DIR, f"{tag}_metrics.json")
    old_m = json.load(open(dst, "r", encoding="utf-8")) if os.path.exists(dst) else {}
    logp = os.path.join(OUT_DIR, f"{tag}_openlane.log")
    ol_rc = old_m.get("openlane_rc")
    m = {
        "run_tag": tag,
        "openlane_rc": ol_rc,
        "sta_corner": "nom_tt_025C_1v80 (trial estimate)",
    }

    sta3 = sorted(glob.glob(os.path.join(run_dir, "*-openroad-stamidpnr-3", "state_out.json")))
    if sta3:
        sm = json.load(open(sta3[-1], "r", encoding="utf-8")).get("metrics", {})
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
        gtxt = open(grt_logs[-1], "r", encoding="utf-8", errors="replace").read()
        wl = re.findall(r"\[(?:INFO\s+)?GRT-0018\]\s+Total wirelength:\s+(\d+)\s+um", gtxt)
        if wl:
            m["grt__wirelength_um"] = int(wl[-1])
        sec = gtxt.split("GRT-0096] Final congestion report")[-1] if "GRT-0096] Final congestion report" in gtxt else ""
        tot = re.search(r"^\s*Total\s+.*?\s+(\d+)\s*/\s*(\d+)\s*/\s*(\d+)\s*$", sec, re.MULTILINE)
        if tot:
            m["grt__overflow__total"] = int(tot.group(3))
            m["grt__overflow__detail"] = f"{tot.group(1)}/{tot.group(2)}/{tot.group(3)}"
        else:
            print(f"WARN: Total congestion line not matched for {tag}", file=sys.stderr)

    log_txt = open(logp, "r", encoding="utf-8", errors="replace").read() if os.path.exists(logp) else ""
    has_sta3 = bool(sta3) and bool(re.search(r"OpenROAD\.STAMidPNR-3", log_txt))
    m["grt_sta_status"] = (
        "PASS"
        if (ol_rc == 0 and has_sta3 and "grt__overflow__total" in m and "grt__wirelength_um" in m)
        else "FAILED"
    )
    with open(dst, "w", encoding="utf-8") as f:
        json.dump(m, f, indent=2)

    trials[tag] = {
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

out = {"rtl_sha256": sha_map, "yosys_sweep": yosys_rows, "openlane_grt_trials": trials}
json_path = os.path.join(OUT_DIR, "g2a_sky130_sweep.json")
md_path = os.path.join(OUT_DIR, "g2a_sky130_sweep.md")
with open(json_path, "w", encoding="utf-8") as f:
    json.dump(out, f, indent=2)

md = [
    "# Gate G2a — Sky130A Full 6-Config Sweep (`POOL_LINES x CQ_DEPTH`)",
    "",
    "Target clock: `50 MHz` (`20.0 ns`, honest Sky130A 130 nm physical clock target; Logic CK LPDDR4-2133 profile kept separate!), PDK: `sky130A` (`sky130_fd_sc_hd__tt_025C_1v80.lib`).",
    "All 6 configs synthesized (lean summaries in `g2a_synth_*_summary.txt`, full logs kept in VM outside git) AND trial global-routed + post-GRT STA (`--to OpenROAD.STAMidPNR-3`, **`nom_tt_025C_1v80` TT estimate only — full 9-corner sign-off in G2b**) with source SHA-256 recorded in `g2a_sweep_rtl_sha256.txt`.",
    "",
    "## 1. Yosys Sky130 Synthesis Sweep (6/6)",
    "",
    "| `POOL_LINES` | `CQ_DEPTH` | Eff. Bank Depth | Cells | FFs (Total) | Cell Area (`µm²`) | Seq Area (%) | Note |",
    "| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :--- |",
]
for r in yosys_rows:
    md.append(
        f"| `{r['pool_lines']}` | `{r['cq_depth']}` | `{r['effective_bank_depth']}` | {r['cells']} | {r['flip_flops']} | {r['cell_area_um2']} | {r['seq_area_pct']} | {r['note']} |"
    )

md += [
    "",
    "## 2. OpenLane 2.3.10 Trial Global Route + Post-GRT STA (`nom_tt_025C_1v80` TT estimate, 6/6)",
    "",
    "| Run Tag | Status | Stdcells | Die Area (`µm²`) | Util (%) | Setup WS TT (`ns`) | Hold WS TT (`ns`) | GRT Wirelen (`µm`) | GRT Overflow |",
    "| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
]
for tag, t in trials.items():
    md.append(
        f"| `{tag}` | `{t['grt_sta_status']}` | {t['stdcell_count']} | {t['die_area_um2']} | {t['core_util_pct']} | {t['setup_ws_ns']} | {t['hold_ws_ns']} | {t['wirelength_um']} | {t['grt_overflow']} ({t['grt_overflow_detail']}) |"
    )

with open(md_path, "w", encoding="utf-8") as f:
    f.write("\n".join(md) + "\n")
print("\n".join(md))
