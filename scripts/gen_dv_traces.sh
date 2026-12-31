#!/usr/bin/env bash
# Regenerate all 7 simulation VCDs and 2 SymbiYosys formal cover VCDs from a clean checkout.
set -euo pipefail
# Force sequential make; Cocotb's Makefile.inc races on parallel MAKEFLAGS (sim: _rm_results regression).
unset MAKEFLAGS MFLAGS

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRATCH_DIR="${SCRATCH_DIR:-/tmp/dv_gallery_scratch}"
TRACES_DIR="${TRACES_DIR:-${SCRATCH_DIR}/traces}"
FORMAL_DIR="${FORMAL_DIR:-${SCRATCH_DIR}/formal}"
WORK_HEAD="${SCRATCH_DIR}/work_head"
WORK_BEFORE="${SCRATCH_DIR}/work_a81223d"

mkdir -p "${TRACES_DIR}" "${FORMAL_DIR}" "${WORK_HEAD}" "${WORK_BEFORE}"

git -C "${REPO_ROOT}" -c core.autocrlf=false archive HEAD | tar -x -C "${WORK_HEAD}"
git -C "${REPO_ROOT}" -c core.autocrlf=false archive a81223d | tar -x -C "${WORK_BEFORE}"

cd "${WORK_HEAD}/dv/unit"
rm -rf sim_build dump.vcd

make -f Makefile.g2a VERILATOR_TRACE=1 COCOTB_TEST_FILTER=test_b2b_8plus8_bursts
mv dump.vcd "${TRACES_DIR}/axi_burst8.vcd"

make -f Makefile.g2a VERILATOR_TRACE=1 COCOTB_TEST_FILTER=test_refab_under_long_axi_stall
mv dump.vcd "${TRACES_DIR}/backpressure.vcd"

make -f Makefile.g2a VERILATOR_TRACE=1 COCOTB_TEST_FILTER=test_frfcfs_vs_fcfs_and_intrabank_fairness
mv dump.vcd "${TRACES_DIR}/multibank_sched.vcd"

make -f Makefile.g3c VERILATOR_TRACE=1 COCOTB_TEST_FILTER=test_g3c_concurrent_other_bank_access_during_refpb
mv dump.vcd "${TRACES_DIR}/refpb_overlap.vcd"

make -f Makefile.g3d VERILATOR_TRACE=1 COCOTB_TEST_FILTER=test_g3d_newest_older_write_overlapping_masks
mv dump.vcd "${TRACES_DIR}/w2r_fwd.vcd"

make -f Makefile.axi_fairness VERILATOR_TRACE=1 COCOTB_TEST_FILTER=test_axi_adm_r_fill_rready_alt_starvation
mv dump.vcd "${TRACES_DIR}/axi_starvation_after.vcd"

# Before-fix baseline (a81223d) using the same fairness stimulus (must fail with STARVATION)
cp -f "${WORK_HEAD}/dv/unit/test_axi_adm_fairness.py" "${WORK_BEFORE}/dv/unit/test_axi_adm_fairness.py"
cp -f "${WORK_HEAD}/dv/unit/Makefile.axi_fairness" "${WORK_BEFORE}/dv/unit/Makefile.axi_fairness"
cd "${WORK_BEFORE}/dv/unit"
rm -rf sim_build dump.vcd
set +e
make -f Makefile.axi_fairness VERILATOR_TRACE=1 COCOTB_TEST_FILTER=test_axi_adm_r_fill_rready_alt_starvation > "${TRACES_DIR}/axi_starvation_before.log" 2>&1
BEFORE_RC=$?
set -e
if [ "${BEFORE_RC}" -eq 0 ] || ! grep -q "AssertionError: STARVATION.*0 AW admitted" "${TRACES_DIR}/axi_starvation_before.log"; then
  echo "ERROR: Expected a81223d starvation failure (rc!=0 and STARVATION message), got rc=${BEFORE_RC}" >&2
  exit 1
fi
mv dump.vcd "${TRACES_DIR}/axi_starvation_before.vcd"

# Formal cover VCD witnesses (SymbiYosys) - copy only VCDs without deleting user FORMAL_DIR
cd "${WORK_HEAD}/dv/formal"
sby -f v1_credit.sby cover
sby -f v2_refpb.sby cover
mkdir -p "${FORMAL_DIR}/v1_credit_cover/engine_0" "${FORMAL_DIR}/v2_refpb_cover/engine_0"
cp -f v1_credit_cover/engine_0/trace*.vcd "${FORMAL_DIR}/v1_credit_cover/engine_0/"
cp -f v2_refpb_cover/engine_0/trace*.vcd "${FORMAL_DIR}/v2_refpb_cover/engine_0/"

echo "DV_TRACES_READY -> ${TRACES_DIR} & ${FORMAL_DIR}"
echo "Render command:"
echo "  TRACES_DIR=${TRACES_DIR} FORMAL_DIR=${FORMAL_DIR} python3 ${REPO_ROOT}/scripts/render_g6_dv_views.py"
