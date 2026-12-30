#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/eda_venv/bin:$HOME/oss-cad-suite/bin:$PATH"
mkdir -p reports/dv reports/pnr

V1_RTL=(
  rtl/lpddr4_addr_mapper.v
  rtl/lpddr4_apb_csr.v
  rtl/lpddr4_axi_v1_if.v
  rtl/lpddr4_data_pool.v
  rtl/lpddr4_bank_queue.v
  rtl/lpddr4_timing_guard.v
  rtl/lpddr4_refresh_ctrl.v
  rtl/lpddr4_scheduler.v
  rtl/lpddr4_dfi_v1_if.v
  rtl/lpddr4_mc_top.v
)

echo "=== [1/7] VERILATOR LINT (STRICT -Wall, 6 POOL/CQ configs) ==="
: > reports/dv/g3d_verilator_lint.log
for cfg in "2 2" "2 4" "4 2" "4 4" "8 2" "8 4"; do
  set -- $cfg
  PL="$1"; CQ="$2"
  echo "--- Verilator lint POOL_LINES=$PL CQ_DEPTH=$CQ ---" >> reports/dv/g3d_verilator_lint.log
  verilator --lint-only -Wall -Irtl --top-module lpddr4_mc_top \
    -GPOOL_LINES="$PL" -GCQ_DEPTH="$CQ" "${V1_RTL[@]}" \
    >> reports/dv/g3d_verilator_lint.log 2>&1
done
echo "G3D_VERILATOR_LINT=PASS"

echo "=== [2/7] ICARUS -Wall -g2005 -tnull ==="
: > reports/dv/g3d_icarus_lint.log
iverilog -Wall -g2005 -tnull -Irtl -s lpddr4_mc_top "${V1_RTL[@]}" >> reports/dv/g3d_icarus_lint.log 2>&1
iverilog -Wall -g2005 -tnull -Irtl -s lpddr4_dram_model models/lpddr4_dram_model.v >> reports/dv/g3d_icarus_lint.log 2>&1
iverilog -Wall -g2005 -tnull -Irtl -s lpddr4_mc_g1_top \
  rtl/lpddr4_addr_mapper.v rtl/lpddr4_apb_csr.v rtl/lpddr4_axi_if.v rtl/lpddr4_dfi_if.v rtl/lpddr4_mc_g1_top.v \
  >> reports/dv/g3d_icarus_lint.log 2>&1
echo "G3D_ICARUS_LINT=PASS"

echo "=== [3/7] YOSYS HIERARCHY, ZERO-DLATCH & SYNTH CHECK ==="
yosys -ql reports/pnr/g3d_yosys_check.log -p "
  read_verilog -Irtl ${V1_RTL[*]}
  hierarchy -check -top lpddr4_mc_top
  proc
  opt_clean
  check -assert
  select -assert-none t:\$dlatch
  stat
"
echo "G3D_YOSYS_CHECK=PASS"

echo "=== [4/7] SYMBIYOSYS FORMAL (apb_csr, v1_credit, v1_refresh, v2_refpb) ==="
: > reports/dv/g3d_formal.log
(
  cd dv/formal
  for sby_f in apb_csr.sby v1_credit.sby v1_refresh.sby v2_refpb.sby; do
    echo "=== SBY $sby_f ==="
    rm -rf "${sby_f%.sby}"
    sby -f "$sby_f"
  done
) >> reports/dv/g3d_formal.log 2>&1
echo "G3D_FORMAL=PASS"

echo "=== [5/7] COCOTB G3D W2R FORWARDING & A/B SUITE (p4_c4) ==="
make -C dv/unit -f Makefile.g3d clean >/dev/null 2>&1 || true
make -C dv/unit -f Makefile.g3d POOL_LINES=4 CQ_DEPTH=4 2>&1 | tee reports/dv/g3d_cocotb_w2r_fwd.log
grep -q "FAIL=0" reports/dv/g3d_cocotb_w2r_fwd.log
grep -q "PASS=7" reports/dv/g3d_cocotb_w2r_fwd.log
echo "G3D_COCOTB_W2R_FWD=PASS"

echo "=== [6/7] MUTATION #5: MUT_W2R_OLDEST (STRICT PARSER: MUT_RC!=0 + EXACT OVERLAP_BYTE_MISMATCH + FAIL=1) ==="
make -C dv/unit -f Makefile.g3d clean >/dev/null 2>&1 || true
set +e
COCOTB_TEST_FILTER=test_g3d_newest_older_write_overlapping_masks \
  make -C dv/unit -f Makefile.g3d POOL_LINES=4 CQ_DEPTH=4 EXTRA_DEFINES=-DMUT_W2R_OLDEST \
  2>&1 | tee reports/dv/g3d_mut5_w2r_oldest.log
MUT_RC=${PIPESTATUS[0]}
set -e
echo "MUT5_RC=$MUT_RC" >> reports/dv/g3d_mut5_w2r_oldest.log
python3 - << 'PY'
import re, sys
from pathlib import Path

def check_mut5(text: str, rc: int) -> None:
    if rc == 0:
        raise AssertionError(f"Expected nonzero MUT_RC, got {rc}")
    if not re.search(r"AssertionError:\s+OVERLAP_BYTE_MISMATCH\s+\((2way|3way)_overlap\):\s+bytes=\[[0-9]+", text):
        raise AssertionError("Missing exact OVERLAP_BYTE_MISMATCH AssertionError on overlapping bytes")
    if not re.search(r"test_g3d_w2r_fwd\.test_g3d_newest_older_write_overlapping_masks\s+FAIL", text):
        raise AssertionError("Target test did not report FAIL status")
    if not re.search(r"TESTS=1\s+PASS=0\s+FAIL=1\s+SKIP=0", text):
        raise AssertionError("Expected exact summary TESTS=1 PASS=0 FAIL=1 SKIP=0")

# Self-test: parser MUST reject positive PASS log & unrelated failure log
for bad_name, bad_txt, bad_rc in [
    ("positive_log", "OVERLAP_BYTE_MISMATCH\ntest_g3d_w2r_fwd.test_g3d_newest_older_write_overlapping_masks PASS\nTESTS=1 PASS=1 FAIL=0 SKIP=0", 0),
    ("unrelated_fail", "AssertionError: Timeout\ntest_g3d_w2r_fwd.test_g3d_newest_older_write_overlapping_masks FAIL\nTESTS=1 PASS=0 FAIL=1 SKIP=0", 2),
]:
    try:
        check_mut5(bad_txt, bad_rc)
    except AssertionError:
        continue
    raise AssertionError(f"Parser failed to reject {bad_name}!")

raw = Path("reports/dv/g3d_mut5_w2r_oldest.log").read_text(encoding="utf-8", errors="replace")
m_rc = re.search(r"^MUT5_RC=([0-9]+)$", raw, re.M)
assert m_rc is not None, "Missing MUT5_RC marker"
check_mut5(raw, int(m_rc.group(1)))
print(f"MUT5_PARSER_OK: MUT5_RC={m_rc.group(1)}, negative self-tests rejected (positive & unrelated fail)")
PY
echo "G3D_MUT5_KILLED=PASS"

echo "=== [7/7] FULL REGRESSION PARITY (G1 + G2a + G3a + G3b + G3c p4_c4) ==="
: > reports/dv/g3d_regression_parity.log
echo "=== G1 E2E ===" >> reports/dv/g3d_regression_parity.log
make -C dv/unit clean >/dev/null 2>&1 || true
make -C dv/unit 2>&1 | tee /tmp/g3d_g1.log | tee -a reports/dv/g3d_regression_parity.log
grep -qE "TESTS=[0-9]+ PASS=[1-9][0-9]* FAIL=0 SKIP=0" /tmp/g3d_g1.log
echo "=== G2a v1.0 p4_c4 ===" >> reports/dv/g3d_regression_parity.log
make -C dv/unit -f Makefile.g2a clean >/dev/null 2>&1 || true
make -C dv/unit -f Makefile.g2a POOL_LINES=4 CQ_DEPTH=4 2>&1 | tee /tmp/g3d_g2a.log | tee -a reports/dv/g3d_regression_parity.log
grep -qE "TESTS=[0-9]+ PASS=[1-9][0-9]* FAIL=0 SKIP=0" /tmp/g3d_g2a.log
echo "=== G3a p4_c4 ===" >> reports/dv/g3d_regression_parity.log
make -C dv/unit -f Makefile.g3a clean >/dev/null 2>&1 || true
make -C dv/unit -f Makefile.g3a POOL_LINES=4 CQ_DEPTH=4 2>&1 | tee /tmp/g3d_g3a.log | tee -a reports/dv/g3d_regression_parity.log
grep -qE "TESTS=[0-9]+ PASS=[1-9][0-9]* FAIL=0 SKIP=0" /tmp/g3d_g3a.log
echo "=== G3b p4_c4 ===" >> reports/dv/g3d_regression_parity.log
make -C dv/unit -f Makefile.g3b clean >/dev/null 2>&1 || true
make -C dv/unit -f Makefile.g3b POOL_LINES=4 CQ_DEPTH=4 2>&1 | tee /tmp/g3d_g3b.log | tee -a reports/dv/g3d_regression_parity.log
grep -qE "TESTS=[0-9]+ PASS=[1-9][0-9]* FAIL=0 SKIP=0" /tmp/g3d_g3b.log
echo "=== G3c p4_c4 ===" >> reports/dv/g3d_regression_parity.log
make -C dv/unit -f Makefile.g3c clean >/dev/null 2>&1 || true
make -C dv/unit -f Makefile.g3c POOL_LINES=4 CQ_DEPTH=4 2>&1 | tee /tmp/g3d_g3c.log | tee -a reports/dv/g3d_regression_parity.log
grep -qE "TESTS=[0-9]+ PASS=[1-9][0-9]* FAIL=0 SKIP=0" /tmp/g3d_g3c.log
rm -f /tmp/g3d_g1.log /tmp/g3d_g2a.log /tmp/g3d_g3a.log /tmp/g3d_g3b.log /tmp/g3d_g3c.log
echo "G3D_REGRESSION_PARITY=PASS"
echo "=== G3D_VERIFY_COMPLETE ==="
