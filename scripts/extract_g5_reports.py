#!/usr/bin/env python3
"""Extract curated lean Gate G5 (v2.0) OpenLane 2.3.10 sign-off reports.

Attempt 2 enhancements (closing Codex G5-F2 and G5-F3):
- Parses checks.rpt across all 9 corners for Max Cap, Max Slew, AND Max Fanout violations
- Breaks down electrical violations on worst corner (max_ss_100C_1v60) by CTS / Data / Antenna Diode
- Reports exact worst measured values vs SDC limits
- Counts exact cell categories from final/nl/lpddr4_mc_top.nl.v (logic/CTS, antenna diodes, decap/fill/tap)
- Verifies every unconstrained endpoint across all 9 corners is driven by a constant conb_1 tie cell
- Labels Fmax explicitly as Estimated Fmax alongside Verified Sign-Off Clock
- Includes manufacturability.rpt in sign-off extract
"""
import glob
import hashlib
import json
import os
import pathlib
import re
import shutil
import sys


EXPECTED_CONST_TIES = {
    "pready": "1",
    "pslverr": "0",
    "s_axi_bresp[0]": "0",
    "s_axi_rresp[0]": "0",
}


def parse_liberty_limits(lib_path):
    """Parse per-(cell, pin) max_transition and max_capacitance from Liberty."""
    limits = {}
    if not lib_path or not os.path.isfile(lib_path):
        return limits
    cur_cell = None
    cur_pin = None
    depth = 0
    cell_depth = None
    pin_depth = None
    re_cell = re.compile(r'^\s*cell\s*\(\s*"?([^")\s]+)"?\s*\)\s*\{')
    re_pin = re.compile(r'^\s*pin\s*\(\s*"?([^")\s]+)"?\s*\)\s*\{')
    re_mt = re.compile(r'\bmax_transition\s*:\s*([0-9.eE+-]+)\s*;')
    re_mc = re.compile(r'\bmax_capacitance\s*:\s*([0-9.eE+-]+)\s*;')
    with open(lib_path, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            mc = re_cell.match(line)
            if mc and cell_depth is None:
                cur_cell = mc.group(1)
                cell_depth = depth + 1
            else:
                mp = re_pin.match(line)
                if mp and cell_depth is not None and pin_depth is None:
                    cur_pin = mp.group(1)
                    pin_depth = depth + 1
            if cur_cell and cur_pin:
                mt = re_mt.search(line)
                if mt:
                    limits.setdefault((cur_cell, cur_pin), {})["max_transition"] = float(mt.group(1))
                mcap = re_mc.search(line)
                if mcap:
                    limits.setdefault((cur_cell, cur_pin), {})["max_capacitance"] = float(mcap.group(1))
            depth += line.count("{") - line.count("}")
            if pin_depth is not None and depth < pin_depth:
                cur_pin = None
                pin_depth = None
            if cell_depth is not None and depth < cell_depth:
                cur_cell = None
                cell_depth = None
    return limits


def parse_checks_rpt(path, corner, inst_cell=None, lib_limits=None):
    if not path or not os.path.isfile(path):
        raise FileNotFoundError(f"Missing checks.rpt for corner {corner}: {path}")
    res = {
        "max_slew": {"total": 0, "clk": 0, "antenna": 0, "data": 0, "lib_vio": 0, "lib_vio_diode": 0, "lib_vio_other": 0, "lib_worst": None, "worst_pin": None, "worst_limit": None, "worst_val": None, "worst_slack": None},
        "max_cap": {"total": 0, "clk": 0, "antenna": 0, "data": 0, "lib_vio": 0, "lib_vio_diode": 0, "lib_vio_other": 0, "lib_worst": None, "worst_pin": None, "worst_limit": None, "worst_val": None, "worst_slack": None},
        "max_fanout": {"total": 0, "clk": 0, "antenna": 0, "data": 0, "worst_pin": None, "worst_limit": None, "worst_val": None, "worst_slack": None},
        "unconstrained": [],
        "summary_counts": {},
    }
    txt = pathlib.Path(path).read_text(encoding="utf-8", errors="replace")
    cur = None
    in_uncon = False
    saw_check_setup = False
    for line in txt.splitlines():
        s = line.strip()
        m_sum = re.match(r"^max (slew|fanout|cap) violation count (\d+)$", s)
        if m_sum:
            key = {"slew": "max_slew", "fanout": "max_fanout", "cap": "max_cap"}[m_sum.group(1)]
            res["summary_counts"][key] = int(m_sum.group(2))
            cur = None
            continue
        if s.startswith("check_setup "):
            saw_check_setup = True
            cur, in_uncon = None, False
            continue
        if s == "max slew":
            cur, in_uncon = "max_slew", False
            continue
        if s == "max capacitance":
            cur, in_uncon = "max_cap", False
            continue
        if s == "max fanout":
            cur, in_uncon = "max_fanout", False
            continue
        if s == "unconstrained endpoints":
            cur, in_uncon = None, True
            continue
        if s.startswith("Warning: There are ") and "unconstrained endpoints" in s:
            in_uncon = True
            continue
        if in_uncon:
            if not s or s.startswith("---") or s.startswith("check_") or s.startswith("max "):
                if res["unconstrained"]:
                    in_uncon = False
                continue
            if re.match(r"^[A-Za-z_][A-Za-z0-9_\[\]/\.]*$", s):
                res["unconstrained"].append(s)
            else:
                in_uncon = False
            continue
        if cur and "(VIOLATED)" in line:
            bucket = res[cur]
            bucket["total"] += 1
            is_ant = ("ANTENNA" in line or "diode" in line)
            if "clk" in line:
                bucket["clk"] += 1
            elif is_ant:
                bucket["antenna"] += 1
            else:
                bucket["data"] += 1
            parts = s.split()
            if len(parts) >= 4:
                pin, lim, val, slk = parts[0], parts[1], parts[2], parts[3]
                try:
                    val_f = float(val)
                    slk_f = float(slk)
                    if bucket["worst_slack"] is None or slk_f < bucket["worst_slack"]:
                        bucket["worst_pin"] = pin
                        bucket["worst_limit"] = lim
                        bucket["worst_val"] = val
                        bucket["worst_slack"] = slk_f
                    if cur in ("max_slew", "max_cap") and inst_cell and lib_limits and "/" in pin:
                        inst_n, pin_n = pin.rsplit("/", 1)
                        ctype = inst_cell.get(inst_n)
                        if ctype:
                            lk = "max_transition" if cur == "max_slew" else "max_capacitance"
                            lval = lib_limits.get((ctype, pin_n), {}).get(lk)
                            if lval is not None and val_f > lval:
                                bucket["lib_vio"] += 1
                                if is_ant or ctype.startswith("sky130_fd_sc_hd__diode"):
                                    bucket["lib_vio_diode"] += 1
                                else:
                                    bucket["lib_vio_other"] += 1
                                lslk = lval - val_f
                                if bucket["lib_worst"] is None or lslk < bucket["lib_worst"][3]:
                                    bucket["lib_worst"] = (pin, val_f, lval, lslk)
                except ValueError:
                    pass

    for req_k in ("max_slew", "max_fanout", "max_cap"):
        if req_k not in res["summary_counts"]:
            raise RuntimeError(f"Corner {corner} checks.rpt missing summary marker for {req_k}")
        if res[req_k]["total"] != res["summary_counts"][req_k]:
            raise RuntimeError(
                f"Corner {corner} {req_k} row count mismatch: parsed={res[req_k]['total']} vs summary={res['summary_counts'][req_k]}"
            )
    if not saw_check_setup:
        raise RuntimeError(f"Corner {corner} checks.rpt missing check_setup section")
    return res


def analyze_postroute_nl(nl_path, uncon_endpoints):
    stats = {"total_cells": 0, "logic_and_cts": 0, "antenna_diodes": 0, "decap_fill_tap": 0, "ties": {}, "inst_cell": {}}
    if not nl_path or not os.path.isfile(nl_path):
        return stats
    txt = pathlib.Path(nl_path).read_text(encoding="utf-8", errors="replace")
    inst_pat = re.compile(r"^\s*(sky130_(?:fd|ef)_sc_hd__([a-z0-9_]+))\s+(\S+)\s*\(", re.M)
    conb_drivers = {}  # net -> (inst, pin, const_val)
    for m in inst_pat.finditer(txt):
        full_cell = m.group(1)
        cell_base = m.group(2)
        inst_name = m.group(3)
        stats["inst_cell"][inst_name] = full_cell
        stats["total_cells"] += 1
        if cell_base.startswith("diode"):
            stats["antenna_diodes"] += 1
        elif cell_base.startswith(("decap", "fill", "tapvpwrvgnd")):
            stats["decap_fill_tap"] += 1
        else:
            stats["logic_and_cts"] += 1
        if cell_base == "conb_1":
            # Grab body until ");"
            end_idx = txt.find(");", m.end())
            body = txt[m.end():end_idx] if end_idx != -1 else ""
            for pin_name, val in (("HI", "1"), ("LO", "0")):
                pm = re.search(rf"\.{pin_name}\s*\(\s*([^)\s]+)\s*\)", body)
                if pm:
                    conb_drivers[pm.group(1)] = (inst_name, pin_name, val)

    # Also trace simple assign statements if any (e.g. assign pready = _net_;)
    assigns = dict(re.findall(r"^\s*assign\s+(\S+)\s*=\s*([^;\s]+)\s*;", txt, re.M))

    for ep in uncon_endpoints:
        cur = ep
        seen = set()
        found = None
        while cur not in seen:
            seen.add(cur)
            if cur in conb_drivers:
                found = conb_drivers[cur]
                break
            if cur in assigns:
                cur = assigns[cur]
                continue
            # Also handle escaped net names or direct buffer? Check conb directly first.
            break
        stats["ties"][ep] = found
    return stats


def main():
    run_dir = sys.argv[1] if len(sys.argv) > 1 else "flow/openlane2/runs/g5_v2_p4c4_20mhz_r8"
    out_dir = sys.argv[2] if len(sys.argv) > 2 else "reports/pnr"
    ol_rc = int(sys.argv[3]) if len(sys.argv) > 3 else 0
    run_tag = sys.argv[4] if len(sys.argv) > 4 else "g5_v2_p4c4_20mhz_r8"
    if ol_rc != 0:
        sys.stderr.write(f"ERROR: Refusing to extract reports for non-zero ol_rc={ol_rc}!\n")
        sys.exit(ol_rc)

    os.makedirs(out_dir, exist_ok=True)
    metrics_src = os.path.join(run_dir, "final", "metrics.json")
    m = json.load(open(metrics_src, "r", encoding="utf-8"))
    shutil.copy2(metrics_src, os.path.join(out_dir, "g5_v2_metrics.json"))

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

    pathlib.Path(os.path.join(out_dir, "g5_v2_final_files.txt")).write_text("\n".join(files_lines) + "\n", encoding="utf-8", newline="\n")
    pathlib.Path(os.path.join(out_dir, "g5_v2_artifacts_sha256.txt")).write_text("\n".join(sha_lines) + "\n", encoding="utf-8", newline="\n")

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

    nl_path = os.path.join(run_dir, "final", "nl", "lpddr4_mc_top.nl.v")
    if not os.path.isfile(nl_path):
        raise FileNotFoundError(f"Missing post-route netlist: {nl_path}")
    # Parse NL once with empty list, then resolve ties after reading checks.rpt
    nl_stats = analyze_postroute_nl(nl_path, [])

    lib_dir = os.path.expanduser("~/.volare/sky130A/libs.ref/sky130_fd_sc_hd/lib")
    lib_pvt_limits = {
        "tt": parse_liberty_limits(os.path.join(lib_dir, "sky130_fd_sc_hd__tt_025C_1v80.lib")),
        "ss": parse_liberty_limits(os.path.join(lib_dir, "sky130_fd_sc_hd__ss_100C_1v60.lib")),
        "ff": parse_liberty_limits(os.path.join(lib_dir, "sky130_fd_sc_hd__ff_n40C_1v95.lib")),
    }

    sta_dirs = sorted(glob.glob(os.path.join(run_dir, "*-openroad-stapostpnr")))
    if not sta_dirs:
        raise FileNotFoundError(f"Missing *-openroad-stapostpnr directory under {run_dir}")
    sta_dir = sta_dirs[-1]
    corner_checks = {}
    all_uncon = set()
    for c in corners:
        chk_path = os.path.join(sta_dir, c, "checks.rpt")
        pvt = "ss" if "_ss_" in c else ("ff" if "_ff_" in c else "tt")
        parsed = parse_checks_rpt(
            chk_path,
            c,
            inst_cell=nl_stats["inst_cell"],
            lib_limits=lib_pvt_limits[pvt],
        )
        cap_m = m.get(f"design__max_cap_violation__count__corner:{c}")
        slew_m = m.get(f"design__max_slew_violation__count__corner:{c}")
        if cap_m is not None and int(cap_m) != parsed["max_cap"]["total"]:
            raise RuntimeError(f"Corner {c} max_cap mismatch: metrics.json={cap_m} vs checks.rpt={parsed['max_cap']['total']}")
        if slew_m is not None and int(slew_m) != parsed["max_slew"]["total"]:
            raise RuntimeError(f"Corner {c} max_slew mismatch: metrics.json={slew_m} vs checks.rpt={parsed['max_slew']['total']}")
        unexpected_uncon = sorted(set(parsed["unconstrained"]) - set(EXPECTED_CONST_TIES.keys()))
        if unexpected_uncon:
            raise RuntimeError(f"Corner {c} has unexpected unconstrained endpoints: {unexpected_uncon}")
        corner_checks[c] = parsed
        all_uncon.update(parsed["unconstrained"])

    nl_stats = analyze_postroute_nl(nl_path, sorted(all_uncon))

    # Manufacturability status
    mfg_files = sorted(glob.glob(os.path.join(run_dir, "*-misc-reportmanufacturability", "manufacturability.rpt")))
    if not mfg_files:
        raise FileNotFoundError(f"Missing manufacturability.rpt under {run_dir}")
    mfg_text = pathlib.Path(mfg_files[-1]).read_text(encoding="utf-8", errors="replace").strip()

    fmax_line = (
        f"- **Estimated Fmax (from worst-corner setup slack):** **`{fmax_mhz:.2f} MHz`** (`{clk_period_ns - float(worst_setup_ws):.3f} ns` critical path @ `max_ss_100C_1v60`)"
        if fmax_mhz is not None
        else "- **Estimated Fmax (from worst-corner setup slack):** N/A"
    )

    rtl_rev = os.environ.get("G5_RTL_REV", "4b56a4c / c5ad748" if run_tag.startswith("g6_") else "7419ea6 / 061da1d")
    rtl_sha_file = os.environ.get("G5_RTL_SHA_FILE", "g5_rtl_sha256.txt")
    md = [
        f"# Gate G5 (`v2.0`) — Hard Macro Sign-Off Summary (`p4_c4`, Sky130A `{clk_mhz:.1f} MHz / {clk_period_ns:.1f} ns`)",
        "",
        f"- **Run Tag:** `{run_tag}` (`openlane_rc={ol_rc}`)",
        "- **PDK / Tool:** `sky130A` (`sky130_fd_sc_hd`), `ghcr.io/efabless/openlane2:2.3.10`",
        f"- **Verified Sign-Off Clock:** **`{clk_mhz:.1f} MHz` (`{clk_period_ns:.1f} ns`)** — *Logic CK (`LPDDR4-2133`) & synthetic `100 MHz` workload ref kept strictly separate.*",
        fmax_line,
        f"- **RTL Config:** `POOL_LINES=4, CQ_DEPTH=4` (`v2.0` `IP_VERSION=0x0002_0004`, `{rtl_rev}`; `{rtl_sha_file}`)",
        "",
        "## 1. Physical & Verification Sign-Off Gates",
        "",
        "| Metric | Value | Gate Target |",
        "| :--- | :---: | :---: |",
        f"| Stdcell Count (OpenLane) | {m.get('design__instance__count__stdcell')} | — |",
        f"| Post-Route NL Cells (Total / Logic+CTS / Diode / Decap+Fill+Tap) | {nl_stats['total_cells']} / {nl_stats['logic_and_cts']} / {nl_stats['antenna_diodes']} / {nl_stats['decap_fill_tap']} | — |",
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
        "## 2. 9-Corner Post-P&R STA & Electrical DRC Table",
        "",
        "| Corner | Setup WS (`ns`) | Setup TNS (`ns`) | Setup Vio | Hold WS (`ns`) | Hold TNS (`ns`) | Hold Vio | Max Cap Vio (SDC) | Max Slew Vio (SDC) | Max Fanout Vio | Lib Slew/Cap Vio |",
        "| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
    ]
    for c in corners:
        chk = corner_checks[c]
        cap_v = m.get(f"design__max_cap_violation__count__corner:{c}")
        slew_v = m.get(f"design__max_slew_violation__count__corner:{c}")
        fan_v = chk["max_fanout"]["total"]
        lib_sv = chk["max_slew"]["lib_vio"]
        lib_cv = chk["max_cap"]["lib_vio"]
        md.append(
            f"| `{c}` | {m.get(f'timing__setup__ws__corner:{c}')} | {m.get(f'timing__setup__tns__corner:{c}')} | {m.get(f'timing__setup_vio__count__corner:{c}')} "
            f"| {m.get(f'timing__hold__ws__corner:{c}')} | {m.get(f'timing__hold__tns__corner:{c}')} | {m.get(f'timing__hold_vio__count__corner:{c}')} "
            f"| {cap_v} | {slew_v} | {fan_v} | {lib_sv} / {lib_cv} |"
        )

    wc = corner_checks["max_ss_100C_1v60"]
    slew_lw = f"`{wc['max_slew']['lib_worst'][0]}` (`{wc['max_slew']['lib_worst'][1]:.6f} / {wc['max_slew']['lib_worst'][2]:.6f}`)" if wc["max_slew"]["lib_worst"] else "none"
    cap_lw = f"`{wc['max_cap']['lib_worst'][0]}` (`{wc['max_cap']['lib_worst'][1]:.6f} / {wc['max_cap']['lib_worst'][2]:.6f}`)" if wc["max_cap"]["lib_worst"] else "none"
    md.extend([
        "",
        "## 3. Worst-Corner (`max_ss_100C_1v60`) Electrical Violation Breakdown (SDC vs Liberty)",
        "",
        "| Check (SDC Limit) | Total | CTS (`clk`) | Data | Antenna Diode | Worst Pin | Measured / Limit (Slack) |",
        "| :--- | :---: | :---: | :---: | :---: | :--- | :---: |",
        f"| Max Slew (`0.75 ns`) | {wc['max_slew']['total']} | {wc['max_slew']['clk']} | {wc['max_slew']['data']} | {wc['max_slew']['antenna']} | `{wc['max_slew']['worst_pin']}` | `{wc['max_slew']['worst_val']} / {wc['max_slew']['worst_limit']}` (`{wc['max_slew']['worst_slack']}`) |",
        f"| Max Cap (`0.20 pF`) | {wc['max_cap']['total']} | {wc['max_cap']['clk']} | {wc['max_cap']['data']} | {wc['max_cap']['antenna']} | `{wc['max_cap']['worst_pin']}` | `{wc['max_cap']['worst_val']} / {wc['max_cap']['worst_limit']}` (`{wc['max_cap']['worst_slack']}`) |",
        f"| Max Fanout (`10`) | {wc['max_fanout']['total']} | {wc['max_fanout']['clk']} | {wc['max_fanout']['data']} | {wc['max_fanout']['antenna']} | `{wc['max_fanout']['worst_pin']}` | `{wc['max_fanout']['worst_val']} / {wc['max_fanout']['worst_limit']}` (`{wc['max_fanout']['worst_slack']}`) |",
        "",
        f"- **Liberty-exceeding Slew Pins (`sky130_fd_sc_hd__ss_100C_1v60.lib`):** **`{wc['max_slew']['lib_vio']}`** (Diode: `{wc['max_slew']['lib_vio_diode']}`, Non-Diode: `{wc['max_slew']['lib_vio_other']}`) — worst: {slew_lw}",
        f"- **Liberty-exceeding Cap Pins (`sky130_fd_sc_hd__ss_100C_1v60.lib`):** **`{wc['max_cap']['lib_vio']}`** (Diode: `{wc['max_cap']['lib_vio_diode']}`, Non-Diode: `{wc['max_cap']['lib_vio_other']}`) — worst: {cap_lw}",
        "",
        "## 4. Unconstrained Endpoint Audit (All 9 Corners)",
        "",
        "| Endpoint | Corners Unconstrained | Driver Cell / Pin | Constant Value | Status |",
        "| :--- | :---: | :--- | :---: | :---: |",
    ])
    dyn_err = False
    for ep in sorted(all_uncon):
        c_cnt = sum(1 for c in corners if ep in corner_checks[c]["unconstrained"])
        tie = nl_stats["ties"].get(ep)
        exp_val = EXPECTED_CONST_TIES.get(ep)
        if tie is not None and exp_val is not None and tie[2] == exp_val and c_cnt == len(corners):
            inst, pin, val = tie
            md.append(f"| `{ep}` | {c_cnt}/9 | `{inst}.{pin}` (`conb_1`) | `{val}` | CONSTANT_TIE_OK |")
        else:
            dyn_err = True
            md.append(f"| `{ep}` | {c_cnt}/9 | `{tie}` | `exp={exp_val}` | **UNCONSTRAINED_ERROR** |")
    if not all_uncon:
        md.append("| (none) | 0/9 | — | — | CLEAN |")

    pathlib.Path(os.path.join(out_dir, "g5_v2_sta_9corner_summary.md")).write_text("\n".join(md) + "\n", encoding="utf-8", newline="\n")

    ext = []
    ant_post = sorted(glob.glob(os.path.join(run_dir, "*-openroad-checkantennas-1", "reports", "antenna_summary.rpt")))
    if not ant_post:
        ant_post = sorted(glob.glob(os.path.join(run_dir, "*-openroad-checkantennas*", "reports", "antenna_summary.rpt")))

    for label, pat, mode in [
        ("STAPostPNR summary.rpt", "*-openroad-stapostpnr/summary.rpt", "tail"),
        ("STAPostPNR min.rpt (worst hold)", "*-openroad-stapostpnr/max_ff_n40C_1v95/min.rpt", "head_viol"),
        ("Magic DRC report", "*-magic-drc/reports/drc_violations.magic.rpt", "tail"),
        ("KLayout DRC log tail", "*-klayout-drc/klayout-drc.log", "tail"),
        ("Netgen LVS summary", "*-netgen-lvs/reports/lvs.netgen.rpt", "tail"),
        ("Manufacturability report", "*-misc-reportmanufacturability/manufacturability.rpt", "tail"),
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
    ext.append("=== OpenROAD checks.rpt Unconstrained Endpoints (max_ss_100C_1v60) ===")
    for ep in sorted(all_uncon):
        ext.append(f"  {ep} -> {nl_stats['ties'].get(ep)}")
    ext.append("")
    pathlib.Path(os.path.join(out_dir, "g5_v2_signoff_extract.txt")).write_text("\n".join(ext) + "\n", encoding="utf-8", newline="\n")

    print("\n".join(md))
    print("\n=== Manufacturability ===\n" + mfg_text)
    if dyn_err:
        sys.stderr.write("ERROR: Found dynamic unconstrained endpoint(s)!\n")
        sys.exit(2)


if __name__ == "__main__":
    main()

