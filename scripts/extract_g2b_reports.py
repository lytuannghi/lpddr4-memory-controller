#!/usr/bin/env python3
"""Extract curated lean Gate G2b OpenLane 2.3.10 sign-off reports."""
import glob
import hashlib
import json
import os
import pathlib
import shutil
import sys

run_dir = sys.argv[1] if len(sys.argv) > 1 else "flow/openlane2/runs/g2b_v1_p4c4_25mhz"
out_dir = sys.argv[2] if len(sys.argv) > 2 else "reports/pnr"
ol_rc = int(sys.argv[3]) if len(sys.argv) > 3 else 0
run_tag = sys.argv[4] if len(sys.argv) > 4 else "g2b_v1_p4c4_25mhz"

os.makedirs(out_dir, exist_ok=True)
metrics_src = os.path.join(run_dir, "final", "metrics.json")
m = json.load(open(metrics_src, "r", encoding="utf-8"))
shutil.copy2(metrics_src, os.path.join(out_dir, "g2b_v1_metrics.json"))

# Final files manifest + SHA-256 of major artifacts
final_root = pathlib.Path(run_dir) / "final"
files_lines = []
sha_lines = []
exts = (".gds", ".lef", ".lib", ".spef", ".sdf", ".nl.v", ".pnl.v")
for p in sorted(final_root.rglob("*")):
    if p.is_file():
        rel = p.relative_to(final_root.parent).as_posix()
        sz = p.stat().st_size
        files_lines.append(f"{sz:>12d}  {rel}")
        if any(rel.endswith(e) for e in exts):
            h = hashlib.sha256()
            with open(p, "rb") as f:
                for chunk in iter(lambda: f.read(1 << 20), b""):
                    h.update(chunk)
            sha_lines.append(f"{h.hexdigest()}  {rel}")

pathlib.Path(os.path.join(out_dir, "g2b_v1_final_files.txt")).write_text("\n".join(files_lines) + "\n", encoding="utf-8", newline="\n")
pathlib.Path(os.path.join(out_dir, "g2b_v1_artifacts_sha256.txt")).write_text("\n".join(sha_lines) + "\n", encoding="utf-8", newline="\n")

resolved_path = os.path.join(run_dir, "resolved.json")
clk_period_ns = 50.0
if os.path.isfile(resolved_path):
    try:
        clk_period_ns = float(json.load(open(resolved_path, "r", encoding="utf-8")).get("CLOCK_PERIOD", 50.0))
    except Exception:
        pass
clk_mhz = 1000.0 / clk_period_ns if clk_period_ns > 0 else 0.0
worst_setup_ws = m.get("timing__setup__ws")
fmax_mhz = (1000.0 / (clk_period_ns - float(worst_setup_ws))) if (worst_setup_ws is not None and (clk_period_ns - float(worst_setup_ws)) > 0) else None

corners = [
    "nom_tt_025C_1v80", "nom_ss_100C_1v60", "nom_ff_n40C_1v95",
    "min_tt_025C_1v80", "min_ss_100C_1v60", "min_ff_n40C_1v95",
    "max_tt_025C_1v80", "max_ss_100C_1v60", "max_ff_n40C_1v95",
]

fmax_line = f"- **Post-Layout Worst-Corner `Fmax`:** **`{fmax_mhz:.2f} MHz`** (`{clk_period_ns - float(worst_setup_ws):.3f} ns` critical path @ `max_ss_100C_1v60`)" if fmax_mhz is not None else "- **Post-Layout Worst-Corner `Fmax`:** N/A"

md = [
    f"# Gate G2b — `v1.0` Hard Macro Sign-Off Summary (`p4_c4`, Sky130A `{clk_mhz:.1f} MHz / {clk_period_ns:.1f} ns`)",
    "",
    f"- **Run Tag:** `{run_tag}` (`openlane_rc={ol_rc}`)",
    "- **PDK / Tool:** `sky130A` (`sky130_fd_sc_hd`), `ghcr.io/efabless/openlane2:2.3.10`",
    f"- **Physical Clock:** **`{clk_mhz:.1f} MHz` (`{clk_period_ns:.1f} ns`)** — *Logic CK (`LPDDR4-2133`) & synthetic `100 MHz` workload ref kept strictly separate.*",
    fmax_line,
    "- **RTL Config:** `POOL_LINES=4, CQ_DEPTH=4` (frozen `df7c399` RTL; `g2b_rtl_sha256.txt`)",
    "",
    "## 1. Physical & Verification Sign-Off Gates",
    "",
    "| Metric | Value | Gate Target |",
    "| :--- | :---: | :---: |",
    f"| Stdcell Count | {m.get('design__instance__count__stdcell')} | — |",
    f"| Stdcell Area (`µm²`) | {m.get('design__instance__area__stdcell')} | — |",
    f"| Die Area (`µm²`) | {m.get('design__die__area')} | — |",
    f"| Core Area (`µm²`) | {m.get('design__core__area')} | — |",
    f"| Core Utilization | {round(m.get('design__instance__utilization', 0)*100, 2)}% | — |",
    f"| Total Power (`W`) | {m.get('power__total')} | — |",
    f"| Route DRC Errors | {m.get('route__drc_errors')} | `0` |",
    f"| Magic DRC Errors | {m.get('magic__drc_error__count')} | `0` |",
    f"| KLayout DRC Errors | {m.get('klayout__drc_error__count')} | `0` |",
    f"| KLayout XOR Diffs | {m.get('design__xor_difference__count')} | `0` |",
    f"| Netgen LVS Errors | {m.get('design__lvs_error__count')} | `0` |",
    f"| Antenna Violating Nets | {m.get('antenna__violating__nets')} | `0` |",
    f"| Antenna Violating Pins | {m.get('antenna__violating__pins')} | `0` |",
    f"| Overall Setup WNS / TNS (`ns`) | {m.get('timing__setup__ws')} / {m.get('timing__setup__tns')} | `>=0 / 0` |",
    f"| Overall Hold WNS / TNS (`ns`) | {m.get('timing__hold__ws')} / {m.get('timing__hold__tns')} | `>=0 / 0` |",
    "",
    "## 2. 9-Corner Post-P&R STA Table",
    "",
    "| Corner | Setup WS (`ns`) | Setup TNS (`ns`) | Setup Vio | Hold WS (`ns`) | Hold TNS (`ns`) | Hold Vio | Max Cap Vio | Max Slew Vio |",
    "| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
]
for c in corners:
    md.append(
        f"| `{c}` | {m.get(f'timing__setup__ws__corner:{c}')} | {m.get(f'timing__setup__tns__corner:{c}')} | {m.get(f'timing__setup_vio__count__corner:{c}')} "
        f"| {m.get(f'timing__hold__ws__corner:{c}')} | {m.get(f'timing__hold__tns__corner:{c}')} | {m.get(f'timing__hold_vio__count__corner:{c}')} "
        f"| {m.get(f'design__max_cap_violation__count__corner:{c}')} | {m.get(f'design__max_slew_violation__count__corner:{c}')} |"
    )

pathlib.Path(os.path.join(out_dir, "g2b_v1_sta_9corner_summary.md")).write_text("\n".join(md) + "\n", encoding="utf-8", newline="\n")

ext = []
# Final post-repair antenna report (prefer -1 post-repair step)
ant_post = sorted(glob.glob(os.path.join(run_dir, "*-openroad-checkantennas-1", "reports", "antenna_summary.rpt")))
if not ant_post:
    ant_post = sorted(glob.glob(os.path.join(run_dir, "*-openroad-checkantennas*", "reports", "antenna_summary.rpt")))

for label, pat, mode in [
    ("STAPostPNR summary.rpt", "*-openroad-stapostpnr/summary.rpt", "tail"),
    ("STAPostPNR min.rpt (worst hold)", "*-openroad-stapostpnr/max_ff_n40C_1v95/min.rpt", "head_viol"),
    ("Magic DRC report", "*-magic-drc/reports/drc_violations.magic.rpt", "tail"),
    ("KLayout DRC log tail", "*-klayout-drc/klayout-drc.log", "tail"),
    ("Netgen LVS summary", "*-netgen-lvs/reports/lvs.netgen.rpt", "tail"),
]:
    files = sorted(glob.glob(os.path.join(run_dir, pat)))
    ext.append(f"=== {label} ===")
    if files:
        lines = pathlib.Path(files[-1]).read_text(encoding="utf-8", errors="replace").splitlines()
        ext.append(f"(source: {files[-1]}, total_lines={len(lines)})")
        if mode == "head_viol":
            idx = next((i for i, l in enumerate(lines) if "slack (VIOLATED)" in l), None)
            if idx is not None:
                ext.extend(lines[max(0, idx - 30) : min(len(lines), idx + 5)])
            else:
                ext.extend(lines[:40])
        else:
            ext.extend(lines[-45:] if len(lines) > 45 else lines)
    else:
        ext.append("(not found)")
    ext.append("")

ext.append("=== OpenROAD Post-Repair Antenna summary ===")
if ant_post:
    lines = pathlib.Path(ant_post[-1]).read_text(encoding="utf-8", errors="replace").splitlines()
    ext.append(f"(source: {ant_post[-1]}, total_lines={len(lines)})")
    ext.extend(lines[:60])
else:
    ext.append("(not found)")
ext.append("")
pathlib.Path(os.path.join(out_dir, "g2b_v1_signoff_extract.txt")).write_text("\n".join(ext) + "\n", encoding="utf-8", newline="\n")
print("\n".join(md))
