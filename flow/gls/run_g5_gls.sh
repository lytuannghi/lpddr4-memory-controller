#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
RUNS_HOST="${RUNS_HOST:-$HOME/lpddr4_runs/g5_v2_gds}"
RUN_TAG="${RUN_TAG:-g5_v2_p4c4_20mhz_ant0}"
RUN_DIR="${RUN_DIR:-$RUNS_HOST/runs/$RUN_TAG}"
TMP_DIR="${TMP_DIR:-$RUNS_HOST/gls_tmp}"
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
sub_path = tmp_dir / "sky130_g5_timing.v"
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
(out_dir / "g5_timing_subset_meta.txt").write_text(meta)
print(meta)
assert not missing, f"Missing timing models: {missing}"
PY

echo "=== [2/5] STRIP ZERO-LOGIC PHYSICAL CELLS (FOR SDF TEST 2/3) & BUILD TRANSPARENT DERIVED CELL-DELAY TT SDF ==="
grep -vE 'sky130_(fd|ef)_sc_hd__(decap|fill|tapvpwrvgnd|diode)' "$POSTROUTE_NL" > "$LOGIC_NL"
ORIG_CELLS=$(grep -cE 'sky130_(fd|ef)_sc_hd__' "$POSTROUTE_NL" || true)
LOGIC_CELLS=$(grep -cE 'sky130_(fd|ef)_sc_hd__' "$LOGIC_NL" || true)
STRIPPED_CELLS=$((ORIG_CELLS - LOGIC_CELLS))
echo "full_nl_cells=$ORIG_CELLS logic_nl_cells=$LOGIC_CELLS stripped_physical_only_cells=$STRIPPED_CELLS"

INFO=$(python3 - "$SDF_TT" "$LOGIC_NL" "$TMP_DIR" "$OUT_DIR" "$ORIG_CELLS" "$LOGIC_CELLS" "$STRIPPED_CELLS" <<'PY'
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
lines = derived.splitlines(keepends=True)
filtered = []
i = 0
removed_top_cell_lines = 0
while i < len(lines):
    if '(CELLTYPE "lpddr4_mc_top")' in lines[i]:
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
assert ff_inst, "Failed to locate dfxtp instance for MON_FF"

# Parse TIMESCALE from derived SDF and convert to ps multiplier
tm = re.search(r"\(\s*TIMESCALE\s+([0-9.]+)\s*(s|ms|us|ns|ps|fs)\s*\)", der_text)
assert tm, "Failed to parse (TIMESCALE ...) from derived SDF"
unit_to_ps = {"s": 1e12, "ms": 1e9, "us": 1e6, "ns": 1e3, "ps": 1.0, "fs": 1e-3}
ts_ps = float(tm.group(1)) * unit_to_ps[tm.group(2)]
assert ts_ps > 0, f"Invalid TIMESCALE value: {tm.group(0)}"

# Extract MON_FF's exact rising & falling IOPATH CLK/posedge CLK -> Q delay in ps from derived SDF
cell_pat = re.compile(rf"\(INSTANCE\s+{re.escape(ff_inst)}\s*\)(.*?)(?=\(CELL\s|\Z)", re.S)
cm = cell_pat.search(der_text)
assert cm, f"Failed to locate MON_FF {ff_inst} in derived SDF"
im = re.search(r"\(IOPATH\s+(?:\(posedge\s+CLK\)|CLK)\s+Q\s+\(([^)]+)\)\s+\(([^)]+)\)\)", cm.group(1))
assert im, f"Failed to parse IOPATH [posedge] CLK Q for MON_FF {ff_inst}"
def typ_ps(triple):
    parts = triple.split(":")
    assert len(parts) == 3, f"Expected min:typ:max SDF triple, got {triple!r}"
    val_s = parts[1].strip() or parts[0].strip() or parts[2].strip()
    return int(round(float(val_s) * ts_ps))
rise_ps = typ_ps(im.group(1))
fall_ps = typ_ps(im.group(2))

meta = (
    f"orig_sdf={sdf_path}\n"
    f"orig_sha256={orig_sha}\n"
    f"derived_sdf={der_path}\n"
    f"derived_sha256={der_sha}\n"
    f"sdf_timescale={tm.group(1)}{tm.group(2)} ({ts_ps} ps)\n"
    f"header_lines_fixed={hdr_fixed}\n"
    f"hold_lines_reordered={swapped}\n"
    f"removed_top_cell_lines={removed_top_cell_lines}\n"
    f"orig_arc_counts={c_orig}\n"
    f"derived_arc_counts={c_der}\n"
    f"full_nl_cells={orig_cells}\n"
    f"gls_logic_nl_cells={logic_cells}\n"
    f"stripped_physical_only_cells={stripped_cells}\n"
    f"interconnect_scope=OMITTED_IN_ICARUS_GLS (O(N^2) $sdf_annotate hang on 100k+ cells x 140k interconnects; covered by 9-corner OpenSTA SPEF sign-off)\n"
    f"mon_ff_inst={ff_inst}\n"
    f"mon_ff_sdf_rise_ps={rise_ps}\n"
    f"mon_ff_sdf_fall_ps={fall_ps}\n"
)
(out_dir / "g5_sdf_derived_meta.txt").write_text(meta)
print(f"{ff_inst} {rise_ps} {fall_ps}")
PY
)
MON_FF=$(echo "$INFO" | awk '{print $1}')
MON_RISE_PS=$(echo "$INFO" | awk '{print $2}')
MON_FALL_PS=$(echo "$INFO" | awk '{print $3}')
echo "MON_FF=$MON_FF (SDF rise=${MON_RISE_PS}ps fall=${MON_FALL_PS}ps)"

echo "=== [3/5] GLS TEST 1: ZERO-DELAY ON FULL UNMODIFIED NETLIST (-DFUNCTIONAL -gno-specify) ==="
ZERO_LOG="$OUT_DIR/g5_gls_zero_delay.log"
iverilog -g2012 -Irtl -DFUNCTIONAL -gno-specify -DMON_FF_INST="$MON_FF" -o "$TMP_DIR/g5_zero.vvp" \
  "$PDK_V/primitives.v" "$PDK_V/sky130_fd_sc_hd.v" "$POSTROUTE_NL" \
  models/lpddr4_dram_model.v flow/gls/tb_g5_mc_gls.v > "$ZERO_LOG" 2>&1
stdbuf -oL -eL vvp "$TMP_DIR/g5_zero.vvp" >> "$ZERO_LOG" 2>&1
grep -qE "GLS_SUMMARY: status=PASS checks=47 mismatches=0 dram_err=0 ref_cnt=[0-9]+ ref_max_gap=[0-9]+ v2_fwd=[1-9][0-9]* v2_refpb=[1-9][0-9]*" "$ZERO_LOG"
tail -n 20 "$ZERO_LOG"

echo "=== [4/5] GLS TEST 2: DERIVED CELL-DELAY TT SDF ON LOGIC+CTS NETLIST (-gspecify) ==="
DER_SDF="$TMP_DIR/lpddr4_mc_top_nom_tt_cellonly_reordered.sdf"
DER_RAW="$TMP_DIR/g5_gls_sdf_derived_raw.log"
DER_SUM="$OUT_DIR/g5_gls_sdf_derived_summary.txt"
iverilog -g2012 -Irtl -DUSE_SDF -DSDF_PATH="\"$DER_SDF\"" -DMON_FF_INST="$MON_FF" \
  -gspecify -o "$TMP_DIR/g5_sdf_der.vvp" \
  "$PDK_V/primitives.v" "$TMP_DIR/sky130_g5_timing.v" "$LOGIC_NL" \
  models/lpddr4_dram_model.v flow/gls/tb_g5_mc_gls.v > "$DER_RAW" 2>&1
stdbuf -oL -eL vvp "$TMP_DIR/g5_sdf_der.vvp" >> "$DER_RAW" 2>&1

SYN_ERR=$(grep -c 'SDF parsed with syntax errors' "$DER_RAW" || true)
VPI_NEG=$(grep -c 'SETUPHOLD limit update did not take effect' "$DER_RAW" || true)
CHOSEN_UNDEF=$(grep -c 'Chosen value not defined' "$DER_RAW" || true)
SETUP_VIO=$(grep -c 'Timing violation:.*setup' "$DER_RAW" || true)

CK2Q_MATCH=$(python3 - "$DER_RAW" "$MON_RISE_PS" "$MON_FALL_PS" <<'PY'
import pathlib, re, sys
raw = pathlib.Path(sys.argv[1]).read_text(errors="replace")
rise_ps, fall_ps = int(sys.argv[2]), int(sys.argv[3])
m = re.search(r"MON_FF_CK2Q:\s+t=\d+ps\s+Q=([01])\s+delta=(\d+)ps", raw)
if not m:
    print("FAIL (missing MON_FF_CK2Q)")
    sys.exit(1)
qval, obs = int(m.group(1)), int(m.group(2))
exp = rise_ps if qval == 1 else fall_ps
diff = abs(obs - exp)
if diff > 5:
    print(f"FAIL (Q={qval} obs={obs}ps vs sdf={exp}ps diff={diff}ps > 5ps)")
    sys.exit(1)
print(f"PASS (Q={qval} obs={obs}ps vs sdf={exp}ps diff={diff}ps)")
PY
)

{
  echo "# Gate G5 — Derived Cell-Delay TT SDF GLS Summary (Icarus 14.0)"
  echo "run_tag=$RUN_TAG"
  echo "full_raw_log_vm=$DER_RAW"
  echo "gls_level=Delay-annotated cell-delay GLS (IOPATH+SETUP, full CTS clock tree) + positive SETUP checks (Icarus 14.0); INTERCONNECT & negative HOLD covered by 9-corner OpenSTA SPEF sign-off"
  echo "sdf_syntax_errors=$SYN_ERR"
  echo "vpi_neg_hold_lines=$VPI_NEG"
  echo "chosen_val_undef=$CHOSEN_UNDEF"
  echo "setup_violations=$SETUP_VIO"
  echo "mon_ff_ck2q_match=$CK2Q_MATCH"
  echo "--- Key Events ---"
  grep -E "GLS_INFO|MON_FF_CK2Q|GLS_TOP_EDGE|GLS_RESET_OK|GLS_B_OK|GLS_R_OK|GLS_REF_OK|GLS_REF_FAIL|GLS_V2_FEAT_OK|GLS_V2_FEAT_FAIL|GLS_MISMATCH|GLS_TIMEOUT|GLS_SUMMARY" "$DER_RAW" | head -n 60 || true
} > "$DER_SUM"
cat "$DER_SUM"

# Strict Test 2 assertions (closing G5-F4)
[ "$SYN_ERR" -eq 0 ] || { echo "ERROR: Test 2 sdf_syntax_errors=$SYN_ERR != 0" >&2; exit 1; }
[ "$CHOSEN_UNDEF" -eq 0 ] || { echo "ERROR: Test 2 chosen_val_undef=$CHOSEN_UNDEF != 0" >&2; exit 1; }
[ "$SETUP_VIO" -eq 0 ] || { echo "ERROR: Test 2 setup_violations=$SETUP_VIO != 0" >&2; exit 1; }
grep -qE "GLS_SUMMARY: status=PASS checks=47 mismatches=0 dram_err=0 ref_cnt=[0-9]+ ref_max_gap=[0-9]+ v2_fwd=[1-9][0-9]* v2_refpb=[1-9][0-9]*" "$DER_RAW" || { echo "ERROR: Test 2 GLS_SUMMARY did not pass 47/47 + v2_fwd/v2_refpb!" >&2; exit 1; }
echo "$CK2Q_MATCH" | grep -q "^PASS " || { echo "ERROR: Test 2 MON_FF_CK2Q check failed: $CK2Q_MATCH" >&2; exit 1; }

echo "=== [5/5] GLS TEST 3: INTENTIONAL SETUP TIMING VIOLATION (DERIVED CELL-DELAY SDF) ==="
VIOL_RAW="$TMP_DIR/g5_gls_timing_viol_raw.log"
VIOL_SUM="$OUT_DIR/g5_gls_timing_viol_summary.txt"
iverilog -g2012 -Irtl -DUSE_SDF -DVIOLATE_TIMING -DSDF_PATH="\"$DER_SDF\"" -DMON_FF_INST="$MON_FF" \
  -gspecify -o "$TMP_DIR/g5_viol.vvp" \
  "$PDK_V/primitives.v" "$TMP_DIR/sky130_g5_timing.v" "$LOGIC_NL" \
  models/lpddr4_dram_model.v flow/gls/tb_g5_mc_gls.v > "$VIOL_RAW" 2>&1
stdbuf -oL -eL vvp "$TMP_DIR/g5_viol.vvp" >> "$VIOL_RAW" 2>&1

V_SYN_ERR=$(grep -c 'SDF parsed with syntax errors' "$VIOL_RAW" || true)
V_VPI_NEG=$(grep -c 'SETUPHOLD limit update did not take effect' "$VIOL_RAW" || true)
V_SETUP_VIO=$(grep -c 'Timing violation:.*setup' "$VIOL_RAW" || true)

RESOLVED_OUT=$(python3 - "$VIOL_RAW" "$POSTROUTE_NL" <<'PY'
import pathlib, re, sys
raw = pathlib.Path(sys.argv[1]).read_text(errors="replace")
nl = pathlib.Path(sys.argv[2]).read_text(errors="replace")
scopes = sorted(set(re.findall(r"Timing violation:.*setup.*scope=tb_g5_mc_gls\.u_dut\.(\S+)", raw)))
if not scopes:
    print("target_hit=FAIL (0 violated scopes)")
    sys.exit(1)
resolved = []
hit_target = False
for inst in scopes:
    m = re.search(rf"sky130_fd_sc_hd__\S+\s+{re.escape(inst)}\s*\((.*?)\);", nl, re.S)
    qnet = "(not_found)"
    if m:
        qm = re.search(r"\.Q\s*\(\s*([^)\s]+)\s*\)", m.group(1))
        if qm:
            qnet = qm.group(1)
    if "u_axi_if" in qnet or "u_apb_csr" in qnet:
        hit_target = True
    resolved.append(f"  {inst} -> {qnet}")
print(f"target_hit={'PASS' if hit_target else 'FAIL'}")
print("--- Resolved Violated FF -> Q Net ---")
print("\n".join(resolved[:30]))
if not hit_target:
    sys.exit(1)
PY
)

{
  echo "# Gate G5 — Intentional Setup Timing Violation Summary (Icarus 14.0)"
  echo "run_tag=$RUN_TAG"
  echo "full_raw_log_vm=$VIOL_RAW"
  echo "sdf_syntax_errors=$V_SYN_ERR"
  echo "vpi_neg_hold_lines=$V_VPI_NEG"
  echo "setup_violations=$V_SETUP_VIO"
  echo "$RESOLVED_OUT"
  echo "--- First Timing Violations ---"
  grep -E "Timing violation:|GLS_VIOL_END" "$VIOL_RAW" | head -n 30 || true
} > "$VIOL_SUM"
cat "$VIOL_SUM"

# Strict Test 3 assertions (closing G5-F4)
[ "$V_SYN_ERR" -eq 0 ] || { echo "ERROR: Test 3 sdf_syntax_errors=$V_SYN_ERR != 0" >&2; exit 1; }
[ "$V_SETUP_VIO" -gt 0 ] || { echo "ERROR: Test 3 setup_violations=$V_SETUP_VIO == 0" >&2; exit 1; }
echo "$RESOLVED_OUT" | grep -q "^target_hit=PASS$" || { echo "ERROR: Test 3 did not hit u_axi_if/u_apb_csr target FF!" >&2; exit 1; }
echo "=== g5_gls_COMPLETE ==="

