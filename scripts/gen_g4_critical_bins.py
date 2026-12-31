#!/usr/bin/env python3
"""Generate reports/dv/g4_critical_bins.md from actual Gate G4 logs.

Includes strict adversarial-resistant parsers for Formal (8 unique SBY tasks,
zero FAIL), Questa PASS (exact [G4_SUMMARY] & [G4_BINS] counters, zero FAIL),
and Questa Negative fault-injection logs (exact runtime diagnostic lines).
Runs built-in negative self-tests on every invocation.
"""
from __future__ import annotations

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DV = ROOT / "reports" / "dv"

EXPECTED_SBY_TASKS = {
    "apb_csr_bmc",
    "apb_csr_cover",
    "v1_credit_bmc",
    "v1_credit_cover",
    "v1_refresh_bmc",
    "v1_refresh_cover",
    "v2_refpb_bmc",
    "v2_refpb_cover",
}


def read(name: str) -> str:
    p = DV / name
    return p.read_text(encoding="utf-8", errors="replace") if p.exists() else ""


def has(txt: str, pat: str) -> bool:
    return re.search(pat, txt) is not None


def count(txt: str, pat: str) -> int:
    return len(re.findall(pat, txt))


def check_formal(frm: str) -> tuple[bool, set[str], int]:
    if not frm or re.search(r"DONE \(FAIL|ERROR:", frm):
        return False, set(), 0
    # Match SBY task lines like: SBY 12:34:56 [v1_credit_bmc] DONE (PASS, rc=0)
    tasks = re.findall(r"\[([a-z0-9_]+)\]\s+DONE \(PASS, rc=0\)", frm)
    if len(tasks) != len(EXPECTED_SBY_TASKS) or set(tasks) != EXPECTED_SBY_TASKS:
        return False, set(tasks), 0
    cov_hits = count(frm, r"Reached cover statement")
    return True, set(tasks), cov_hits


def check_questa_pass(q1: str) -> tuple[bool, str]:
    if not q1:
        return False, "Questa upload pending user approval"
    if "G4_UVM_FAIL" in q1 or "G4_UVM_PASS" not in q1:
        return False, "FAIL_MARKER_PRESENT"
    m_sum = re.search(
        r"\[G4_SUMMARY\]\s+ver=0x([0-9a-fA-F]+)\s+sb_pass=(\d+)\s+exp_pass=(\d+)\s+"
        r"sb_mismatch=(\d+)\s+mon_err=(\d+)\s+pending=(\d+)\s+aw_q=(\d+)\s+w_b=(\d+)\s+r_b=(\d+)\s+"
        r"b_stall=(\d+)\s+r_stall=(\d+)\s+uvm_err=(\d+)\s+sva_fail=(\d+)\s+proc_fail=(\d+)\s+dram_err=(\d+)",
        q1,
    )
    m_bin = re.search(
        r"\[G4_BINS\]\s+wr=(\d+)\s+rd=(\d+)\s+b0_3=(\d+)\s+b4_7=(\d+)\s+row0=(\d+)\s+row1=(\d+)\s+"
        r"refab=(\d+)\s+refpb=(\d+)\s+cov_act=(\d+)\s+cov_wr=(\d+)\s+cov_rd=(\d+)\s+"
        r"cov_refab=(\d+)\s+cov_refpb=(\d+)\s+csr_refpb=(\d+)\s+csr_fwd=(\d+)",
        q1,
    )
    if not m_sum or not m_bin:
        return False, "MISSING_SUMMARY_OR_BINS"
    ver = m_sum.group(1).lower()
    sb_pass, exp_pass = int(m_sum.group(2)), int(m_sum.group(3))
    zero_fields = [int(m_sum.group(i)) for i in range(4, 10)] + [int(m_sum.group(i)) for i in range(12, 16)]
    b_stall, r_stall = int(m_sum.group(10)), int(m_sum.group(11))
    b0_3, b4_7, row0, row1 = int(m_bin.group(3)), int(m_bin.group(4)), int(m_bin.group(5)), int(m_bin.group(6))
    cov_refab, cov_refpb, csr_refpb, csr_fwd = (
        int(m_bin.group(12)),
        int(m_bin.group(13)),
        int(m_bin.group(14)),
        int(m_bin.group(15)),
    )
    ok = (
        ver == "00020004"
        and sb_pass > 0
        and sb_pass == exp_pass
        and all(v == 0 for v in zero_fields)
        and b_stall > 0
        and r_stall > 0
        and min(b0_3, b4_7, row0, row1, cov_refab, cov_refpb, csr_refpb, csr_fwd) > 0
    )
    return ok, m_bin.group(0).replace("[G4_BINS] ", "")


def check_questa_neg_sva(q_sva: str) -> bool:
    if not q_sva or "G4_UVM_PASS" in q_sva or "G4_UVM_FAIL" not in q_sva:
        return False
    return bool(
        re.search(r"\[SVA_FAIL\]\[CONCURRENT\] cmd_valid with NOP", q_sva)
        and re.search(r"sva_fail=[1-9]\d*", q_sva)
    )


def check_questa_neg_eb(q_eb: str) -> bool:
    if not q_eb or "G4_UVM_PASS" in q_eb or "G4_UVM_FAIL" not in q_eb:
        return False
    return bool(
        re.search(r"UVM_ERROR\s+[^\r\n]*@[^\r\n]*\[B_BEFORE_W7\]", q_eb)
        and re.search(r"uvm_err=[1-9]\d*", q_eb)
    )


def run_parser_self_tests() -> None:
    # 1) Reject repeated + failed formal tasks
    bad_frm = "\n".join(["[v1_credit_cover] DONE (PASS, rc=0)"] * 7 + ["[v1_credit_bmc] DONE (FAIL, rc=2)"])
    assert not check_formal(bad_frm)[0], "Self-test failed: accepted repeated/failed SBY tasks"
    # 2) Reject polluted Questa PASS log with nonzero error counters or G4_UVM_FAIL
    bad_q1 = (
        "[G4_SUMMARY] ver=0x00020004 sb_pass=10 exp_pass=10 sb_mismatch=1 mon_err=2 pending=0 "
        "aw_q=0 w_b=0 r_b=0 b_stall=1 r_stall=1 uvm_err=1 sva_fail=0 proc_fail=0 dram_err=0\n"
        "[G4_BINS] wr=5 rd=5 b0_3=5 b4_7=5 row0=5 row1=5 refab=1 refpb=1 cov_act=5 cov_wr=5 "
        "cov_rd=5 cov_refab=1 cov_refpb=1 csr_refpb=1 csr_fwd=1\nG4_UVM_PASS\nG4_UVM_FAIL\n"
    )
    assert not check_questa_pass(bad_q1)[0], "Self-test failed: accepted polluted Questa PASS log"
    # 3) Reject 'no B_BEFORE_W7' without UVM_ERROR [B_BEFORE_W7] diagnostic
    bad_eb = "Note: no B_BEFORE_W7 observed\nuvm_err=0\nG4_UVM_FAIL\n"
    assert not check_questa_neg_eb(bad_eb), "Self-test failed: accepted fake B_BEFORE_W7 text"


def check_axi_fairness(txt: str) -> tuple[bool, str]:
    """Verify g6_axi_fairness_after.log passed 4/4 with max_gap<=1 on both R and W phases."""
    if not txt:
        return False, "MISSING"
    if not has(txt, r"TESTS=4\s+PASS=4\s+FAIL=0\s+SKIP=0"):
        return False, "FAIL"
    r0 = re.search(r"CASE_A_R_FILL_ALT\s+phase=0\b.*?\bmax_aw_gap=(\d+)", txt)
    r1 = re.search(r"CASE_A_R_FILL_ALT\s+phase=1\b.*?\bmax_aw_gap=(\d+)", txt)
    w0 = re.search(r"CASE_B_W_FILL_ALT\s+phase=0\b.*?\bmax_ar_gap=(\d+)", txt)
    w1 = re.search(r"CASE_B_W_FILL_ALT\s+phase=1\b.*?\bmax_ar_gap=(\d+)", txt)
    if not (r0 and r1 and w0 and w1):
        return False, "MISSING_PHASES"
    gaps = [int(m.group(1)) for m in (r0, r1, w0, w1)]
    if max(gaps) > 1:
        return False, f"GAP_EXCEEDED({max(gaps)})"
    if not (has(txt, r"SINGLE_REQ_PASS") and has(txt, r"SLVERR_AND_RESET_PASS")):
        return False, "MISSING_SUBTESTS"
    return True, "4/4 PASS, max_gap=1"


def main() -> None:
    run_parser_self_tests()
    assert not check_axi_fairness("")[0], "Self-test failed: accepted empty fairness log"
    assert not check_axi_fairness("TESTS=4 PASS=2 FAIL=2 SKIP=0")[0], "Self-test failed: accepted FAIL=2"
    bad_gap = (
        "CASE_A_R_FILL_ALT phase=0 max_aw_gap=2\nCASE_A_R_FILL_ALT phase=1 max_aw_gap=1\n"
        "CASE_B_W_FILL_ALT phase=0 max_ar_gap=1\nCASE_B_W_FILL_ALT phase=1 max_ar_gap=1\n"
        "SINGLE_REQ_PASS\nSLVERR_AND_RESET_PASS\nTESTS=4 PASS=4 FAIL=0 SKIP=0\n"
    )
    assert not check_axi_fairness(bad_gap)[0], "Self-test failed: accepted max_gap=2"

    reg = read("g6_g4_full_regression.log")
    frm = read("g6_g4_formal.log")
    mut = read("g6_g4_mutation_summary.md")
    wl = read("g4_phase0_v1_v2_comparison.md")
    wl_raw = read("g6_g4_workloads.log")
    q1 = read("g6_questa_pass1.log")
    q_sva = read("g6_questa_sva_fail.log")
    q_eb = read("g6_questa_early_bvalid_fail.log")
    axi_fair = read("g6_axi_fairness_after.log")

    def row(bid: str, cat: str, desc: str, denom: str, ok: bool, obs: str, src: str, pending: bool = False) -> str:
        st = "HIT" if ok else ("PENDING" if pending else "MISS")
        return f"| `{bid}` | {cat} | {desc} | {denom} | {st} ({obs}) | {src} |"

    frm_ok, frm_tasks, frm_cov = check_formal(frm)
    q1_ok, q_bins_obs = check_questa_pass(q1)
    q_sva_ok = check_questa_neg_sva(q_sva)
    q_eb_ok = check_questa_neg_eb(q_eb)
    axi_ok, axi_obs = check_axi_fairness(axi_fair)
    mut_killed = count(mut, r"\*\*KILLED\*\*")
    wl_rows = count(wl_raw, r"RAW_WL wl=")

    rows = [
        # Pool & Credit (v1.0 preserved in v2.0)
        row("BIN-POOL-01", "Pool/Credit", "Simultaneous accept + retire + pool full backpressure", "1/1",
            has(reg, r"test_simultaneous_accept_retire_and_pool_full\s+PASS"), "PASS", "`g6_g4_full_regression.log`"),
        row("BIN-POOL-02", "Pool/Credit", "Concurrent AW/AR requests (single accept/cycle) & dual-free B+RLAST same edge", "1/1",
            has(reg, r"test_simultaneous_aw_ar_and_dual_free_b_rlast\s+PASS"), "PASS", "`g6_g4_full_regression.log`"),
        row("BIN-POOL-03", "Pool/Credit", "Formal credit invariant + dual-free + ghost age_q (cfg_w2r_fwd_en=0)", "2/2 BMC+cov",
            frm_ok and {"v1_credit_bmc", "v1_credit_cover"}.issubset(frm_tasks), "BMC+cover PASS", "`g6_g4_formal.log`"),
        # Hazards & Ordering (v1.0 preserved in v2.0)
        row("BIN-HAZ-01", "Hazard/Order", "RAW behind missing-W AW + independent RD bypass", "1/1",
            has(reg, r"test_aw_missing_w_hazard_and_no_deadlock\s+PASS"), "PASS", "`g6_g4_full_regression.log`"),
        row("BIN-HAZ-02", "Hazard/Order", "WAR + WAW + partial WSTRB + 256-beat SLVERR both dirs", "1/1",
            has(reg, r"test_hazards_same_id_and_slverr_stress\s+PASS"), "PASS", "`g6_g4_full_regression.log`"),
        row("BIN-HAZ-03", "Hazard/Order", "Same-ID good -> SLVERR -> good + wrap-free 18-err + no starvation", "3/3",
            has(reg, r"test_good_err_good_same_id_ordering\s+PASS")
            and has(reg, r"test_error_wrap_18_same_id_ordering\s+PASS")
            and has(reg, r"test_slverr_stream_no_starvation\s+PASS"), "3/3 PASS", "`g6_g4_full_regression.log`"),
        # Timing & Refresh (v1.0 preserved in v2.0)
        row("BIN-TIM-01", "Timing", "Zero-gap B2B 8+8 bursts (tCCD=8) + tFAW binding profile", "2/2",
            has(reg, r"test_b2b_8plus8_bursts\s+PASS") and has(reg, r"test_tfaw_boundary_profile\s+PASS"),
            "2/2 PASS", "`g6_g4_full_regression.log`"),
        row("BIN-REF-01", "Refresh/AB", "Closed-form min_tREFI pre-lock + stall watchdog + warm reset", "3/3",
            has(reg, r"test_ref_trefi_min_bound_and_progress\s+PASS")
            and has(reg, r"test_refab_under_long_axi_stall\s+PASS")
            and has(reg, r"test_warm_reset_preserves_short_trefi\s+PASS"), "3/3 PASS", "`g6_g4_full_regression.log`"),
        # G3a: Idle-Row Precharge Timeout T
        row("BIN-G3A-01", "Timeout T", "Exact T=64/65 AR boundary (T-2/T-1/>=T) + early/late-W AW hit protect", "2/2",
            has(reg, r"test_g3a_boundary_t_minus1_t_t_plus1\s+PASS")
            and has(reg, r"test_g3a_aw_early_vs_late_wdata\s+PASS"), "2/2 PASS", "`g6_g4_full_regression.log`"),
        row("BIN-G3A-02", "Timeout T", "T=1 zero-thrash + WR->PRE=38/tRAS=45 + contention + ref/stall + A/B", "6/6",
            has(reg, r"test_g3a_t_off_parity\s+PASS")
            and has(reg, r"test_g3a_min_t_no_thrash_and_timing_guards\s+PASS")
            and has(reg, r"test_g3a_contention_no_phantom_count\s+PASS")
            and has(reg, r"test_g3a_refresh_conflict_and_rb_stalls\s+PASS")
            and has(reg, r"test_g3a_reset_and_csr_lock\s+PASS")
            and has(reg, r"test_g3a_ab_workloads\s+PASS"), "6/6 PASS", "`g6_g4_full_regression.log`"),
        # G3b: Write-Drain Threshold + idle_drain
        row("BIN-G3B-01", "Write Drain", "Disabled/FCFS parity + watermarks + ready-WR vs incomplete-AW & issued-WR + idle_drain", "4/4",
            has(reg, r"test_g3b_disabled_parity_and_fcfs\s+PASS")
            and has(reg, r"test_g3b_watermark_boundaries\s+PASS")
            and has(reg, r"test_g3b_count_separation_aw_and_issued\s+PASS")
            and has(reg, r"test_g3b_idle_drain_on_vs_off\s+PASS"), "4/4 PASS", "`g6_g4_full_regression.log`"),
        row("BIN-G3B-02", "Write Drain", "Codex Case A/B starvation rescue + hazards/bp + REFab dominance + CSR/warm-rst + A/B", "5/5",
            has(reg, r"test_g3b_codex_continuous_streams\s+PASS")
            and has(reg, r"test_g3b_hazards_and_backpressure\s+PASS")
            and has(reg, r"test_g3b_refresh_deadline_stress\s+PASS")
            and has(reg, r"test_g3b_csr_lock_warm_reset_snapshot\s+PASS")
            and has(reg, r"test_g3b_ab_workloads\s+PASS"), "5/5 PASS", "`g6_g4_full_regression.log`"),
        # G3c: Per-Bank Refresh REFpb
        row("BIN-G3C-01", "Refresh/PB", "REFab parity + REFpb idle wrap 7->0 + pre-lock min_pb_period_17 + tRFCpb/tRRD", "4/4",
            has(reg, r"test_g3c_refab_default_parity\s+PASS")
            and has(reg, r"test_g3c_idle_window_full_rotation_and_wrap\s+PASS")
            and has(reg, r"test_g3c_csr_lock_min_trefi_and_warm_reset\s+PASS")
            and has(reg, r"test_g3c_timing_guards_trp_trfcpb_trrd_both_dirs\s+PASS"), "4/4 PASS", "`g6_g4_full_regression.log`"),
        row("BIN-G3C-02", "Refresh/PB", "7-bank overlap + prolonged stall + neg watchdog + A/B REFab vs REFpb", "4/4",
            has(reg, r"test_g3c_concurrent_other_bank_access_during_refpb\s+PASS")
            and has(reg, r"test_g3c_prolonged_traffic_and_stall_stress\s+PASS")
            and has(reg, r"test_g3c_negative_watchdog_check\s+PASS")
            and has(reg, r"test_g3c_ab_refab_vs_refpb\s+PASS"), "4/4 PASS", "`g6_g4_full_regression.log`"),
        # G3d: Byte-Accurate W2R Forwarding
        row("BIN-G3D-01", "W2R Fwd", "Newest-older-write 2way/3way overlapping masks + partial union fallback", "2/2",
            has(reg, r"test_g3d_newest_older_write_overlapping_masks\s+PASS")
            and has(reg, r"test_g3d_partial_union_safe_fallback\s+PASS"), "2/2 PASS", "`g6_g4_full_regression.log`"),
        row("BIN-G3D-02", "W2R Fwd", "WAR + incomplete W2 protection + slot reuse/same-ID/REFpb + A/B", "4/4",
            has(reg, r"test_g3d_war_and_incomplete_w2_protection\s+PASS")
            and has(reg, r"test_g3d_slot_reuse_same_id_and_refpb_stress\s+PASS")
            and has(reg, r"test_g3d_csr_lock_warm_reset_snapshot\s+PASS")
            and has(reg, r"test_g3d_ab_w2r_fwd_off_vs_on\s+PASS"), "4/4 PASS", "`g6_g4_full_regression.log`"),
        # Formal (4 harnesses x 2 = 8/8)
        row("BIN-FRM-01", "Formal", "4 harnesses x (BMC + cover) = 8/8 unique tasks (apb_csr, v1_credit[fwd=0], v1_refresh, v2_refpb)", "8/8",
            frm_ok, f"{len(frm_tasks)}/8 PASS, {frm_cov} cover hits", "`g6_g4_formal.log`"),
        # Workloads & Mutations
        row("BIN-WL-01", "Workloads", "7 Public workloads on v2.0 + 2 raw_producer_consumer v2-off runs", "9/9 runs",
            wl_rows == 9 and has(wl, r"`random_mix`"), f"{wl_rows}/9 RAW_WL", "`g6_g4_workloads.log`, `g4_phase0_v1_v2_comparison.md`"),
        row("BIN-MUT-01", "Mutation", "5/5 Mutants killed (drop_credit, trcd_minus1, kill_refab, invert_wstrb, w2r_oldest)", "5/5",
            mut_killed == 5, f"{mut_killed}/5 KILLED", "`g6_g4_mutation_summary.md`"),
        # Questa UVM 1.2 + SVA + 4-state/X
        row("BIN-UVM-01", "Questa/UVM", "v2.0 UVM 1.2 + 4-state/X + b0_3/b4_7 + row0/row1 + REFab + REFPB + W2R_FWD + B/R stalls", "1/1",
            q1_ok, q_bins_obs, "`g6_questa_pass1.log`", pending=not bool(q1)),
        # AXI Admission Fairness
        row("BIN-AXI-01", "AXI Arbiter", "Registered AW/AR fairness across pool-full & periodic RREADY/BREADY phases + single-req + SLVERR/reset", "4/4",
            axi_ok, axi_obs, "`g6_axi_fairness_after.log`"),
    ]

    neg_rows = [
        row("NEG-SVA-01", "Negative/SVA", "INJECT_SVA_FAIL catches [SVA_FAIL][CONCURRENT] non-vacuously (`cov_merge=EXCLUDE_NEGATIVE`)", "1/1",
            q_sva_ok, "caught" if q_sva_ok else ("Questa pending" if not q_sva else "PARSER_REJECTED"), "`g6_questa_sva_fail.log`", pending=not bool(q_sva)),
        row("NEG-UVM-01", "Negative/UVM", "INJECT_EARLY_BVALID catches UVM_ERROR [B_BEFORE_W7] (`cov_merge=EXCLUDE_NEGATIVE`)", "1/1",
            q_eb_ok, "caught" if q_eb_ok else ("Questa pending" if not q_eb else "PARSER_REJECTED"), "`g6_questa_early_bvalid_fail.log`", pending=not bool(q_eb)),
    ]

    hits = sum(1 for r in rows if "| HIT (" in r)
    pend = sum(1 for r in rows if "| PENDING (" in r)
    neg_hits = sum(1 for r in neg_rows if "| HIT (" in r)
    neg_pend = sum(1 for r in neg_rows if "| PENDING (" in r)

    out = [
        "# Gate G4 — Critical Reachable Scenario Bins Matrix (`v2.0`, `IP_VERSION=0x0002_0004`)",
        "",
        f"Functional Reachable Bins: **`{hits}/{len(rows)}` HIT** (`{pend}` pending Questa upload approval).",
        f"Negative Checker Qualification (`cov_merge=EXCLUDE_NEGATIVE`, NOT counted in functional bins): **`{neg_hits}/{len(neg_rows)}` HIT** (`{neg_pend}` pending Questa).",
        "",
        "## 1. Functional Critical Reachable Scenario Bins",
        "",
        "| Bin ID | Category | Reachable Scenario | Denom | Status (Observed) | Source Log |",
        "| :--- | :--- | :--- | :---: | :---: | :--- |",
        *rows,
        "",
        "## 2. Negative Checker Qualification (`cov_merge=EXCLUDE_NEGATIVE`)",
        "",
        "| Check ID | Category | Fault Injection Scenario | Denom | Status (Observed) | Source Log |",
        "| :--- | :--- | :--- | :---: | :---: | :--- |",
        *neg_rows,
        "",
    ]
    dst = DV / "g4_critical_bins.md"
    dst.write_text("\n".join(out), encoding="utf-8", newline="\n")
    print(f"WROTE {dst} ({hits}/{len(rows)} func HIT, {pend} func PENDING; {neg_hits}/{len(neg_rows)} neg HIT; self-tests OK)")


if __name__ == "__main__":
    main()
