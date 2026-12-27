#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
RUN_TAG="${RUN_TAG:-g2b_v1_p4c4_20mhz_r7}"
RUN_DIR="${RUN_DIR:-$HOME/lpddr4_runs/g2b_v1_gds/runs/$RUN_TAG}"
TMP_DIR="$HOME/lpddr4_runs/g2b_v1_gds/gls_tmp"
OUT_DIR="reports/gls"
PDK_V="$HOME/.volare/sky130A/libs.ref/sky130_fd_sc_hd/verilog"
POSTROUTE_NL="$RUN_DIR/final/nl/lpddr4_mc_top.nl.v"
LOGIC_NL="$TMP_DIR/lpddr4_mc_top_gls_logic.nl.v"
SDF_TT="$RUN_DIR/final/sdf/nom_tt_025C_1v80/lpddr4_mc_top__nom_tt_025C_1v80.sdf"
mkdir -p "$TMP_DIR" "$OUT_DIR"

echo "=== [1/5] EXTRACT UNTOUCHED USED-CELL TIMING MODELS + SHA-256 ==="
python3 - "$POSTROUTE_NL" "$TMP_DIR" "$OUT_DIR" <<'PY'
import hashlib, pathlib, re, sys
nl_path, tmp_dir, out_dir = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3])
nl_text = nl_path.read_text(errors="replace")
used = sorted(set(re.findall(r"\b(sky130_fd_sc_hd__[a-z0-9_]+)\b", nl_text)))
ef_used = sorted(set(re.findall(r"\b(sky130_ef_sc_hd__[a-z0-9_]+)\b", nl_text)))
full_v = pathlib.Path.home() / ".volare/sky130A/libs.ref/sky130_fd_sc_hd/verilog/sky130_fd_sc_hd.v"
src = full_v.read_text()
src_sha = hashlib.sha256(src.encode()).hexdigest()

extracted = {}
in_func = False; in_mod = False; mod_name = None; buf = []; depth = 0
for line in src.splitlines(keepends=True):
    s = line.strip()
    if re.match(r"`ifdef\s+FUNCTIONAL\b", s):
        in_func = True; depth = 1; continue
    if in_func:
        if s.startswith("`ifdef") or s.startswith("`ifndef"): depth += 1
        elif s.startswith("`else") and depth == 1: in_func = False; continue
        elif s.startswith("`endif"):
            depth -= 1
            if depth == 0: in_func = False
        continue
    m = re.match(r"module\s+(sky130_fd_sc_hd__[a-z0-9_]+)\b", s)
    if m and not in_mod:
        in_mod = True; mod_name = m.group(1); buf = ["`timescale 1ns/1ps\n", line]; continue
    if in_mod:
        buf.append(line)
        if s == "endmodule":
            if mod_name in used: extracted[mod_name] = "".join(buf)
            in_mod = False; mod_name = None; buf = []

out = f"// Untouched non-FUNCTIONAL timing cell modules extracted from {full_v}\n// Source SHA256: {src_sha}\n"
for c in sorted(extracted):
    out += f"// CELL: {c}\n" + extracted[c] + "\n"
for ec in ef_used:
    out += f"// Physical-only EF cell (zero logic/timing ports)\nmodule {ec}();\nendmodule\n"
sub_path = tmp_dir / "sky130_g2b_timing.v"
sub_path.write_text(out)
missing = [c for c in used if c not in extracted]
meta = (
    f"source_verilog={full_v}\n"
    f"source_sha256={src_sha}\n"
    f"used_fd_cells={len(used)}\n"
    f"extracted_fd_cells={len(extracted)}\n"
    f"missing_cells={missing}\n"
    f"ef_empty_stubs={ef_used}\n"
    f"subset_sha256={hashlib.sha256(out.encode()).hexdigest()}\n"
)
(out_dir / "g2b_timing_subset_meta.txt").write_text(meta)
print(meta)
assert not missing, f"Missing timing models: {missing}"
PY

echo "=== [2/5] STRIP ZERO-LOGIC PHYSICAL CELLS (FOR SDF TEST 2/3) & BUILD TRANSPARENT DERIVED CELL-DELAY TT SDF ==="
# Keep Test 1 on full unmodified POSTROUTE_NL; Test 2/3 strip ONLY zero-logic physical-only cells
# (keep conb_1 tie cells, all buffers, CTS clock buffers, FFs, and all logic cells!)
grep -vE 'sky130_(fd|ef)_sc_hd__(decap|fill|tapvpwrvgnd|diode)' "$POSTROUTE_NL" > "$LOGIC_NL"
ORIG_CELLS=$(grep -cE 'sky130_(fd|ef)_sc_hd__' "$POSTROUTE_NL" || true)
LOGIC_CELLS=$(grep -cE 'sky130_(fd|ef)_sc_hd__' "$LOGIC_NL" || true)
STRIPPED_CELLS=$((ORIG_CELLS - LOGIC_CELLS))
echo "full_nl_cells=$ORIG_CELLS logic_nl_cells=$LOGIC_CELLS stripped_physical_only_cells=$STRIPPED_CELLS"

MON_FF=$(python3 - "$SDF_TT" "$LOGIC_NL" "$TMP_DIR" "$OUT_DIR" "$ORIG_CELLS" "$LOGIC_CELLS" "$STRIPPED_CELLS" <<'PY'
import hashlib, pathlib, re, sys
sdf_path, nl_path, tmp_dir, out_dir = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3]), pathlib.Path(sys.argv[4])
orig_cells, logic_cells, stripped_cells = sys.argv[5], sys.argv[6], sys.argv[7]
orig = sdf_path.read_text()
orig_sha = hashlib.sha256(orig.encode()).hexdigest()

# 1) Fix VOLTAGE/TEMPERATURE "::" header syntax for Icarus 14.0
derived, hdr_fixed = re.subn(
    r"(\((?:VOLTAGE|TEMPERATURE)\s+)(\d+\.\d+)::(\2\))",
    lambda m: f"{m.group(1)}{m.group(2)}:{m.group(2)}:{m.group(2)})",
    orig,
)
assert hdr_fixed == 2, f"Expected 2 header lines fixed, got {hdr_fixed}"

# 2) Drop ONLY the top-level (CELL (CELLTYPE "lpddr4_mc_top") ...) INTERCONNECT container block
#    to avoid Icarus 14.0 O(N^2) $sdf_annotate hang and empty (DELAY (ABSOLUTE )) syntax error.
lines = derived.splitlines(keepends=True)
filtered = []
i = 0
removed_top_cell_lines = 0
while i < len(lines):
    if '(CELLTYPE "lpddr4_mc_top")' in lines[i]:
        # Backtrack opening " (CELL" line already appended
        depth = 0
        if filtered and re.match(r"^\s*\(CELL\s*$", filtered[-1]):
            popped = filtered.pop()
            removed_top_cell_lines += 1
            depth += popped.count("(") - popped.count(")")
        depth += lines[i].count("(") - lines[i].count(")")
        removed_top_cell_lines += 1
        i += 1
        while i < len(lines) and depth > 0:
            depth += lines[i].count("(") - lines[i].count(")")
            removed_top_cell_lines += 1
            i += 1
        continue
    filtered.append(lines[i])
    i += 1
assert removed_top_cell_lines > 0, "Failed to locate top-level lpddr4_mc_top CELL block"

# 3) Reorder (SETUP ...) before (HOLD ...) inside every TIMINGCHECK block (G0.4 Icarus 14.0 rule)
out_lines = []; i = 0; swapped = 0
while i < len(filtered):
    if "(HOLD " in filtered[i]:
        h_blk = []
        while i < len(filtered) and "(HOLD " in filtered[i]: h_blk.append(filtered[i]); i += 1
        s_blk = []
        while i < len(filtered) and "(SETUP " in filtered[i]: s_blk.append(filtered[i]); i += 1
        if s_blk:
            out_lines.extend(s_blk); out_lines.extend(h_blk); swapped += len(h_blk)
        else:
            out_lines.extend(h_blk)
    else:
        out_lines.append(filtered[i]); i += 1

der_text = "".join(out_lines)
der_path = tmp_dir / "lpddr4_mc_top_nom_tt_cellonly_reordered.sdf"
der_path.write_text(der_text)
der_sha = hashlib.sha256(der_text.encode()).hexdigest()

def counts(t):
    return {k: len(re.findall(rf"\({k}\b", t)) for k in ("IOPATH", "INTERCONNECT", "SETUP", "HOLD")}
c_orig = counts(orig); c_der = counts(der_text)
assert c_der["IOPATH"] == c_orig["IOPATH"], f"IOPATH mismatch: {c_orig} vs {c_der}"
assert c_der["SETUP"] == c_orig["SETUP"], f"SETUP mismatch: {c_orig} vs {c_der}"
assert c_der["HOLD"] == c_orig["HOLD"], f"HOLD mismatch: {c_orig} vs {c_der}"
assert c_der["INTERCONNECT"] == 0, f"Expected 0 INTERCONNECT in cell-delay SDF, got {c_der['INTERCONNECT']}"

nl_txt = nl_path.read_text(errors="replace")
m_ff = re.search(r"sky130_fd_sc_hd__dfxtp_\d+\s+(_\d+_)\s*\(", nl_txt)
ff_inst = m_ff.group(1) if m_ff else ""
meta = (
    f"orig_sdf={sdf_path}\n"
    f"orig_sha256={orig_sha}\n"
    f"derived_sdf={der_path}\n"
    f"derived_sha256={der_sha}\n"
    f"header_lines_fixed={hdr_fixed}\n"
    f"hold_lines_reordered={swapped}\n"
    f"removed_top_cell_lines={removed_top_cell_lines}\n"
    f"orig_arc_counts={c_orig}\n"
    f"derived_arc_counts={c_der}\n"
    f"full_nl_cells={orig_cells}\n"
    f"gls_logic_nl_cells={logic_cells}\n"
    f"stripped_physical_only_cells={stripped_cells}\n"
    f"interconnect_scope=OMITTED_IN_ICARUS_GLS (O(N^2) $sdf_annotate hang on 103k cells x 140k interconnects; covered by 9-corner OpenSTA SPEF sign-off)\n"
    f"mon_ff_inst={ff_inst}\n"
)
(out_dir / "g2b_sdf_derived_meta.txt").write_text(meta)
print(ff_inst)
PY
)
echo "MON_FF=$MON_FF"

echo "=== [3/5] GLS TEST 1: ZERO-DELAY ON FULL UNMODIFIED NETLIST (-DFUNCTIONAL -gno-specify) ==="
ZERO_LOG="$OUT_DIR/g2b_gls_zero_delay.log"
iverilog -g2012 -Irtl -DFUNCTIONAL -gno-specify -DMON_FF_INST="$MON_FF" -o "$TMP_DIR/g2b_zero.vvp" \
  "$PDK_V/primitives.v" "$PDK_V/sky130_fd_sc_hd.v" "$POSTROUTE_NL" \
  models/lpddr4_dram_model.v flow/gls/tb_g2b_mc_gls.v > "$ZERO_LOG" 2>&1
stdbuf -oL -eL vvp "$TMP_DIR/g2b_zero.vvp" >> "$ZERO_LOG" 2>&1
grep -q "GLS_SUMMARY: status=PASS" "$ZERO_LOG"
tail -n 20 "$ZERO_LOG"

echo "=== [4/5] GLS TEST 2: DERIVED CELL-DELAY TT SDF ON LOGIC+CTS NETLIST (-gspecify) ==="
DER_SDF="$TMP_DIR/lpddr4_mc_top_nom_tt_cellonly_reordered.sdf"
DER_RAW="$TMP_DIR/g2b_gls_sdf_derived_raw.log"
DER_SUM="$OUT_DIR/g2b_gls_sdf_derived_summary.txt"
iverilog -g2012 -Irtl -DUSE_SDF -DSDF_PATH="\"$DER_SDF\"" -DMON_FF_INST="$MON_FF" \
  -gspecify -o "$TMP_DIR/g2b_sdf_der.vvp" \
  "$PDK_V/primitives.v" "$TMP_DIR/sky130_g2b_timing.v" "$LOGIC_NL" \
  models/lpddr4_dram_model.v flow/gls/tb_g2b_mc_gls.v > "$DER_RAW" 2>&1
stdbuf -oL -eL vvp "$TMP_DIR/g2b_sdf_der.vvp" >> "$DER_RAW" 2>&1
{
  echo "# Gate G2b — Derived Cell-Delay TT SDF GLS Summary (Icarus 14.0)"
  echo "run_tag=$RUN_TAG"
  echo "full_raw_log_vm=$DER_RAW"
  echo "gls_level=Delay-annotated cell-delay GLS (IOPATH+SETUP, full CTS clock tree) + positive SETUP checks (Icarus 14.0); INTERCONNECT & negative HOLD covered by 9-corner OpenSTA SPEF sign-off"
  echo "sdf_syntax_errors=$(grep -c 'SDF parsed with syntax errors' "$DER_RAW" || true)"
  echo "vpi_neg_hold_lines=$(grep -c 'SETUPHOLD limit update did not take effect' "$DER_RAW" || true)"
  echo "chosen_val_undef=$(grep -c 'Chosen value not defined' "$DER_RAW" || true)"
  echo "setup_violations=$(grep -c 'Timing violation:.*setup' "$DER_RAW" || true)"
  echo "--- Key Events ---"
  grep -E "GLS_INFO|MON_FF_CK2Q|GLS_TOP_EDGE|GLS_RESET_OK|GLS_B_OK|GLS_R_OK|GLS_REF_OK|GLS_REF_FAIL|GLS_MISMATCH|GLS_TIMEOUT|GLS_SUMMARY" "$DER_RAW" | head -n 60 || true
} > "$DER_SUM"
cat "$DER_SUM"
grep -q "GLS_SUMMARY: status=PASS" "$DER_RAW"

echo "=== [5/5] GLS TEST 3: INTENTIONAL SETUP TIMING VIOLATION (DERIVED CELL-DELAY SDF) ==="
VIOL_RAW="$TMP_DIR/g2b_gls_timing_viol_raw.log"
VIOL_SUM="$OUT_DIR/g2b_gls_timing_viol_summary.txt"
iverilog -g2012 -Irtl -DUSE_SDF -DVIOLATE_TIMING -DSDF_PATH="\"$DER_SDF\"" -DMON_FF_INST="$MON_FF" \
  -gspecify -o "$TMP_DIR/g2b_viol.vvp" \
  "$PDK_V/primitives.v" "$TMP_DIR/sky130_g2b_timing.v" "$LOGIC_NL" \
  models/lpddr4_dram_model.v flow/gls/tb_g2b_mc_gls.v > "$VIOL_RAW" 2>&1
stdbuf -oL -eL vvp "$TMP_DIR/g2b_viol.vvp" >> "$VIOL_RAW" 2>&1
{
  echo "# Gate G2b — Intentional Setup Timing Violation Summary (Icarus 14.0)"
  echo "run_tag=$RUN_TAG"
  echo "full_raw_log_vm=$VIOL_RAW"
  echo "sdf_syntax_errors=$(grep -c 'SDF parsed with syntax errors' "$VIOL_RAW" || true)"
  echo "vpi_neg_hold_lines=$(grep -c 'SETUPHOLD limit update did not take effect' "$VIOL_RAW" || true)"
  echo "setup_violations=$(grep -c 'Timing violation:.*setup' "$VIOL_RAW" || true)"
  echo "--- First Timing Violations ---"
  grep -E "Timing violation:|GLS_VIOL_END" "$VIOL_RAW" | head -n 30 || true
} > "$VIOL_SUM"
cat "$VIOL_SUM"
grep -q "Timing violation:.*setup" "$VIOL_RAW"
echo "=== G2B_GLS_COMPLETE ==="
