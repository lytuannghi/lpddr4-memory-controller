#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
RUN_DIR="flow/pilot_tiny_macro/runs/g0_pilot"
PDK_V="$HOME/.volare/sky130A/libs.ref/sky130_fd_sc_hd/verilog"
PDK_LIB="$HOME/.volare/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib"
SYNTH_NL="$RUN_DIR/06-yosys-synthesis/tiny_pipe.nl.v"
POSTROUTE_NL="$RUN_DIR/final/nl/tiny_pipe.nl.v"
SDF_TT="$RUN_DIR/final/sdf/nom_tt_025C_1v80/tiny_pipe__nom_tt_025C_1v80.sdf"
mkdir -p reports/pnr reports/gls

echo "=== [1] VERIFY SDF ARCS & SIGN-OFF METRICS ==="
python3 - <<'PY'
import json, pathlib
m = json.load(open("flow/pilot_tiny_macro/runs/g0_pilot/final/metrics.json"))
keys = [
    "design__instance__count__stdcell", "design__instance__area__stdcell",
    "design__die__area", "design__core__area", "design__instance__utilization",
    "magic__drc_error__count", "klayout__drc_error__count", "design__lvs_error__count",
    "antenna__violating__nets", "antenna__violating__pins", "route__drc_errors",
    "timing__setup__ws", "timing__setup__tns", "timing__setup_vio__count",
    "timing__hold__ws", "timing__hold__tns", "timing__hold_vio__count",
    "power__total",
]
for k in keys:
    print(f"{k} = {m.get(k, 'N/A')}")
PY
grep -E "CELLTYPE|IOPATH|INTERCONNECT|\(SETUP|\(HOLD" "$SDF_TT" | sed -n '1,30p' > reports/gls/g0_pilot_sdf_sample.txt
python3 - <<'PY'
import pathlib, re
t = pathlib.Path("flow/pilot_tiny_macro/runs/g0_pilot/final/sdf/nom_tt_025C_1v80/tiny_pipe__nom_tt_025C_1v80.sdf").read_text()
print("SDF_COUNTS:", {
    "IOPATH": len(re.findall(r"\(IOPATH\b", t)),
    "INTERCONNECT": len(re.findall(r"\(INTERCONNECT\b", t)),
    "SETUP": len(re.findall(r"\(SETUP\b", t)),
    "HOLD": len(re.findall(r"\(HOLD\b", t)),
})
# Also extract _148_ block
m = re.search(r"\(CELL\s*\n\s*\(CELLTYPE \"sky130_fd_sc_hd__dfxtp_1\"\)\s*\n\s*\(INSTANCE _148_\).*?\n \)", t, re.S)
if m:
    pathlib.Path("reports/gls/g0_pilot_ff148_sdf.txt").write_text(m.group(0) + "\n")
    print("--- _148_ SDF ---")
    print(m.group(0))
PY

echo "=== [2] EXTRACT UNTOUCHED USED-CELL TIMING MODELS + SHA256 ==="
python3 - <<'PY'
import pathlib, re, hashlib
nl_text = pathlib.Path("flow/pilot_tiny_macro/runs/g0_pilot/final/nl/tiny_pipe.nl.v").read_text()
used = sorted(set(re.findall(r"\b(sky130_fd_sc_hd__[a-z0-9_]+)\b", nl_text)))
full_v = pathlib.Path.home() / ".volare/sky130A/libs.ref/sky130_fd_sc_hd/verilog/sky130_fd_sc_hd.v"
src = full_v.read_text()
src_sha = hashlib.sha256(src.encode()).hexdigest()

lines = src.splitlines(keepends=True)
extracted = {}
in_func = False
in_mod = False
mod_name = None
buf = []
depth = 0
for line in lines:
    s = line.strip()
    if re.match(r"`ifdef\s+FUNCTIONAL\b", s):
        in_func = True; depth = 1; continue
    if in_func:
        if s.startswith("`ifdef") or s.startswith("`ifndef"):
            depth += 1
        elif s.startswith("`else") and depth == 1:
            in_func = False; continue
        elif s.startswith("`endif"):
            depth -= 1
            if depth == 0:
                in_func = False
        continue
    m = re.match(r"module\s+(sky130_fd_sc_hd__[a-z0-9_]+)\b", s)
    if m and not in_mod:
        in_mod = True; mod_name = m.group(1); buf = ["`timescale 1ns/1ps\n", line]
        continue
    if in_mod:
        buf.append(line)
        if s == "endmodule":
            if mod_name in used:
                extracted[mod_name] = "".join(buf)
            in_mod = False; mod_name = None; buf = []

out = f"// Untouched non-FUNCTIONAL timing cell modules extracted from {full_v}\n"
out += f"// Source SHA256: {src_sha}\n"
for c in sorted(extracted):
    out += f"// CELL: {c}\n" + extracted[c] + "\n"
out += "// Physical-only decap cell (zero logic/timing ports)\nmodule sky130_ef_sc_hd__decap_12();\nendmodule\n"
sub_path = pathlib.Path("/tmp/sky130_tiny_pipe_timing.v")
sub_path.write_text(out)
missing = [c for c in used if c not in extracted]
meta = (
    f"source_verilog={full_v}\n"
    f"source_sha256={src_sha}\n"
    f"extracted_cells={len(extracted)}\n"
    f"missing_cells={missing}\n"
    f"extra_empty_stub=sky130_ef_sc_hd__decap_12\n"
    f"subset_sha256={hashlib.sha256(out.encode()).hexdigest()}\n"
)
pathlib.Path("reports/gls/g0_pilot_timing_subset_meta.txt").write_text(meta)
print(meta)
PY

echo "=== [3] BUILD TRANSPARENT DERIVED SDF (fill header typ where min==max; reorder SETUP before HOLD) ==="
python3 - <<'PY'
import pathlib, re, hashlib, difflib
sdf_path = pathlib.Path("flow/pilot_tiny_macro/runs/g0_pilot/final/sdf/nom_tt_025C_1v80/tiny_pipe__nom_tt_025C_1v80.sdf")
orig = sdf_path.read_text()
orig_sha = hashlib.sha256(orig.encode()).hexdigest()

# 1. Fill missing typ in header (1.800::1.800) -> (1.800:1.800:1.800)
derived = re.sub(r"\((\d+\.\d+)::(\1)\)", r"(\1:\1:\1)", orig)
# 2. Reorder adjacent (HOLD ...) line immediately followed by (SETUP ...) line inside same TIMINGCHECK
lines = derived.splitlines(keepends=True)
out_lines = []
i = 0
swapped = 0
while i < len(lines):
    if "(HOLD " in lines[i]:
        # collect consecutive HOLD lines
        h_blk = []
        while i < len(lines) and "(HOLD " in lines[i]:
            h_blk.append(lines[i]); i += 1
        s_blk = []
        while i < len(lines) and "(SETUP " in lines[i]:
            s_blk.append(lines[i]); i += 1
        if s_blk:
            out_lines.extend(s_blk)
            out_lines.extend(h_blk)
            swapped += len(h_blk)
        else:
            out_lines.extend(h_blk)
    else:
        out_lines.append(lines[i]); i += 1
derived_text = "".join(out_lines)
der_path = pathlib.Path("/tmp/tiny_pipe_nom_tt_reordered.sdf")
der_path.write_text(derived_text)
der_sha = hashlib.sha256(derived_text.encode()).hexdigest()

def counts(t):
    return {
        "IOPATH": len(re.findall(r"\(IOPATH\b", t)),
        "INTERCONNECT": len(re.findall(r"\(INTERCONNECT\b", t)),
        "SETUP": len(re.findall(r"\(SETUP\b", t)),
        "HOLD": len(re.findall(r"\(HOLD\b", t)),
    }
assert counts(orig) == counts(derived_text), f"Arc count mismatch! {counts(orig)} vs {counts(derived_text)}"
diff = "".join(difflib.unified_diff(orig.splitlines(keepends=True), derived_text.splitlines(keepends=True),
                                    fromfile="orig_nom_tt.sdf", tofile="derived_nom_tt.sdf", n=0))
pathlib.Path("reports/gls/g0_pilot_sdf_derived_meta.txt").write_text(
    f"orig_sha256={orig_sha}\nderived_sha256={der_sha}\narc_counts={counts(orig)}\nhold_lines_reordered={swapped}\n"
)
pathlib.Path("reports/gls/g0_pilot_sdf_derived.diff").write_text(diff)
print(f"orig_sha256={orig_sha}")
print(f"derived_sha256={der_sha}")
print(f"hold_lines_reordered={swapped}, arc_counts={counts(derived_text)}")
PY

echo "=== [4] GLS TEST 1: ZERO-DELAY (-DFUNCTIONAL -gno-specify) ==="
iverilog -g2012 -DFUNCTIONAL -gno-specify -o /tmp/g0_zero.vvp \
  "$PDK_V/primitives.v" "$PDK_V/sky130_fd_sc_hd.v" "$POSTROUTE_NL" \
  flow/pilot_tiny_macro/tb_tiny_pipe_gls.v > reports/gls/g0_pilot_zero_delay.log 2>&1
vvp /tmp/g0_zero.vvp >> reports/gls/g0_pilot_zero_delay.log 2>&1
grep -v 'macro UNIT_DELAY undefined' reports/gls/g0_pilot_zero_delay.log

echo "=== [5] GLS TEST 2a: RAW UNTOUCHED SDF (-gspecify -ginterconnect) ==="
iverilog -g2012 -DUSE_SDF -DSDF_PATH="\"$SDF_TT\"" -gspecify -ginterconnect \
  -o /tmp/g0_sdf_raw.vvp "$PDK_V/primitives.v" /tmp/sky130_tiny_pipe_timing.v "$POSTROUTE_NL" \
  flow/pilot_tiny_macro/tb_tiny_pipe_gls.v > reports/gls/g0_pilot_sdf_raw.log 2>&1
vvp /tmp/g0_sdf_raw.vvp >> reports/gls/g0_pilot_sdf_raw.log 2>&1 || true
echo "RAW_SDF_ERRORS=$(grep -c 'SDF ERROR' reports/gls/g0_pilot_sdf_raw.log || true)"
grep -E 'FF148_|GLS_EDGE|GLS_OK|GLS_MISMATCH|GLS_SUMMARY' reports/gls/g0_pilot_sdf_raw.log | sed -n '1,35p'

echo "=== [6] GLS TEST 2b: DERIVED SDF (-gspecify -ginterconnect) ==="
DER_SDF="/tmp/tiny_pipe_nom_tt_reordered.sdf"
iverilog -g2012 -DUSE_SDF -DSDF_PATH="\"$DER_SDF\"" -gspecify -ginterconnect \
  -o /tmp/g0_sdf_der.vvp "$PDK_V/primitives.v" /tmp/sky130_tiny_pipe_timing.v "$POSTROUTE_NL" \
  flow/pilot_tiny_macro/tb_tiny_pipe_gls.v > reports/gls/g0_pilot_sdf_derived.log 2>&1
vvp /tmp/g0_sdf_der.vvp >> reports/gls/g0_pilot_sdf_derived.log 2>&1 || true
echo "DERIVED_SDF_ERRORS=$(grep -c 'SDF ERROR' reports/gls/g0_pilot_sdf_derived.log || true)"
grep -E 'SDF ERROR|SDF WARNING|FF148_|GLS_EDGE|GLS_OK|GLS_MISMATCH|GLS_SUMMARY' reports/gls/g0_pilot_sdf_derived.log | sed -n '1,45p'

echo "=== [7] GLS TEST 3: INTENTIONAL TIMING VIOLATION (DERIVED SDF) ==="
iverilog -g2012 -DUSE_SDF -DVIOLATE_TIMING -DSDF_PATH="\"$DER_SDF\"" -gspecify -ginterconnect \
  -o /tmp/g0_viol.vvp "$PDK_V/primitives.v" /tmp/sky130_tiny_pipe_timing.v "$POSTROUTE_NL" \
  flow/pilot_tiny_macro/tb_tiny_pipe_gls.v > reports/gls/g0_pilot_timing_viol.log 2>&1
vvp /tmp/g0_viol.vvp >> reports/gls/g0_pilot_timing_viol.log 2>&1 || true
echo "VIOL_SDF_ERRORS=$(grep -c 'SDF ERROR' reports/gls/g0_pilot_timing_viol.log || true)"
grep -E 'VIOL_SWEEP|VIOL|GLS_VIOL_END|violation|Timing' reports/gls/g0_pilot_timing_viol.log | grep -v 'contains no simulation tick' | sed -n '1,35p'

run_lec() {
  local LABEL="$1"
  local GATE_V="$2"
  local LOG="$3"
  yosys -ql "$LOG" -p "
    read_verilog flow/pilot_tiny_macro/tiny_pipe.v
    prep -top tiny_pipe
    rename tiny_pipe gold
    design -stash gold
    read_liberty -ignore_miss_func $PDK_LIB
    read_verilog $GATE_V
    prep -top tiny_pipe
    flatten
    opt_clean
    rename tiny_pipe gate
    design -stash gate
    design -copy-from gold -as gold gold
    design -copy-from gate -as gate gate
    equiv_make gold gate equiv
    prep -top equiv
    equiv_simple
    equiv_induct
    equiv_status -assert
  "
  echo "$LABEL=PASS"
}

echo "=== [8] YOSYS LEC 1: RTL <-> SYNTH (06-yosys-synthesis/tiny_pipe.nl.v) ==="
run_lec "LEC_RTL_VS_SYNTH" "$SYNTH_NL" "reports/pnr/g0_lec_rtl_vs_synth.log"

echo "=== [9] YOSYS LEC 2: RTL <-> POSTROUTE (final/nl/tiny_pipe.nl.v) ==="
# Exclude physical-only tap/decap/fill cells for functional equivalence
grep -vE 'sky130_(fd|ef)_sc_hd__(decap|fill|tapvpwrvgnd)' "$POSTROUTE_NL" > /tmp/tiny_pipe_postroute_logic.nl.v
run_lec "LEC_RTL_VS_POSTROUTE" "/tmp/tiny_pipe_postroute_logic.nl.v" "reports/pnr/g0_lec_rtl_vs_postroute.log"

echo "=== G0_GLS_AND_LEC_COMPLETE ==="
