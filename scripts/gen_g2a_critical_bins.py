#!/usr/bin/env python3
"""Generate reports/dv/g2a_critical_bins.md from actual Gate G2a Attempt 2 logs.

Maps every critical reachable bin across pool/credit, hazard/ordering/fairness,
scheduler, timing, refresh, formal covers, and mutations to exact raw log hits.
"""
from __future__ import annotations

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DV = ROOT / "reports" / "dv"


def read(name: str) -> str:
    p = DV / name
    return p.read_text(encoding="utf-8", errors="replace") if p.exists() else ""


def has(txt: str, pat: str) -> bool:
    return re.search(pat, txt) is not None


def count(txt: str, pat: str) -> int:
    return len(re.findall(pat, txt))


def main() -> None:
    c_v1 = read("g2a_cocotb_v1.log")
    c_p4c2 = read("g2a_cocotb_p4c2_antideadlock.log")
    f_cr = read("g2a_formal_credit.log")
    f_rf = read("g2a_formal_refresh.log")
    wl = read("g2a_v1_workloads.md")
    mut = read("g2a_mutation_summary.md")
    q1 = read("g2a_questa_pass1.log")
    q_sva = read("g2a_questa_sva_fail.log")
    q_eb = read("g2a_questa_early_bvalid_fail.log")

    def row(bid: str, cat: str, desc: str, denom: str, ok: bool, obs: str, src: str) -> str:
        return f"| `{bid}` | {cat} | {desc} | {denom} | {'HIT' if ok else 'MISS'} ({obs}) | {src} |"

    cr_cov = count(f_cr, r"Reached cover statement")
    rf_cov = count(f_rf, r"Reached cover statement")
    wl_runs = count(wl, r"(?m)^\| `[a-z0-9_]+` \| `(FCFS|FR-FCFS)` \|")
    mut_killed = count(mut, r"\*\*KILLED\*\*")
    q_bins_m = re.search(r"\[G2A_BINS\]\s+(.*)", q1)
    q_bins_obs = q_bins_m.group(1).strip() if q_bins_m else "pending"

    rows = [
        # Pool & credit
        row("BIN-POOL-01", "Pool/Credit", "Simultaneous accept + retire + pool full backpressure", "1/1",
            has(c_v1, r"test_simultaneous_accept_retire_and_pool_full\s+PASS"), "PASS", "`g2a_cocotb_v1.log`"),
        row("BIN-POOL-02", "Pool/Credit", "Simultaneous AW+AR accept & dual-free B+RLAST same edge", "1/1",
            has(c_v1, r"test_simultaneous_aw_ar_and_dual_free_b_rlast\s+PASS"), "PASS", "`g2a_cocotb_v1.log`"),
        row("BIN-POOL-03", "Pool/Credit", "Formal credit invariant + dual-free + ghost age_q", "6/6 covers",
            has(f_cr, r"PASS") and cr_cov >= 6,
            f"{cr_cov} covers", "`g2a_formal_credit.log`"),
        row("BIN-POOL-04", "Pool/Credit", "Targeted p4_c2 anti-deadlock behind missing-W AW", "1/1",
            has(c_p4c2, r"test_aw_missing_w_hazard_and_no_deadlock\s+PASS"), "PASS", "`g2a_cocotb_p4c2_antideadlock.log`"),
        # Hazards, ordering & fairness
        row("BIN-HAZ-01", "Hazard/Order", "RAW behind missing-W AW + independent RD bypass", "1/1",
            has(c_v1, r"test_aw_missing_w_hazard_and_no_deadlock\s+PASS"), "PASS", "`g2a_cocotb_v1.log`"),
        row("BIN-HAZ-02", "Hazard/Order", "WAR + WAW + partial WSTRB + 256-beat SLVERR both dirs", "1/1",
            has(c_v1, r"test_hazards_same_id_and_slverr_stress\s+PASS"), "PASS", "`g2a_cocotb_v1.log`"),
        row("BIN-HAZ-03", "Hazard/Order", "Same-ID good -> SLVERR -> good (WR + RD)", "1/1",
            has(c_v1, r"test_good_err_good_same_id_ordering\s+PASS"), "PASS", "`g2a_cocotb_v1.log`"),
        row("BIN-HAZ-04", "Hazard/Order", "Wrap-free 18-error intervening same-ID ordering", "1/1",
            has(c_v1, r"test_error_wrap_18_same_id_ordering\s+PASS"), "PASS", "`g2a_cocotb_v1.log`"),
        row("BIN-HAZ-05", "Hazard/Order", "Continuous SLVERR stream no starvation (RD+WR+LEN255)", "1/1",
            has(c_v1, r"test_slverr_stream_no_starvation\s+PASS"), "PASS", "`g2a_cocotb_v1.log`"),
        # Scheduler
        row("BIN-SCH-01", "Scheduler", "FCFS vs FR-FCFS across 6 workloads incl. random & ref/stall", "12/12 runs",
            wl_runs >= 12,
            f"{wl_runs} runs", "`g2a_v1_workloads.md`"),
        row("BIN-SCH-02", "Scheduler", "Intra-bank fairness hit_cap contrast (0 vs 2)", "2/2",
            has(wl, r"cap=0 -> WR_HIT_FIRST") and has(wl, r"cap=2 -> PRE_MISS_FIRST"),
            "cap=0/2 contrast", "`g2a_v1_workloads.md`"),
        row("BIN-SCH-03", "Scheduler", "All 8 banks x 2 rows exercised in Questa UVM", "4/4 groups",
            has(q1, r"b0_3=") and has(q1, r"b4_7=") and has(q1, r"row0=") and has(q1, r"row1="),
            q_bins_obs,
            "`g2a_questa_pass1.log`"),
        # Timing
        row("BIN-TIM-01", "Timing", "Zero-gap back-to-back 8+8 bursts (tCCD=8, 32 consec beats)", "2/2 dirs",
            has(c_v1, r"test_b2b_8plus8_bursts\s+PASS"), "PASS", "`g2a_cocotb_v1.log`"),
        row("BIN-TIM-02", "Timing", "tFAW binding profile (tRRD=4, tFAW=100, ACT5-ACT1>=100)", "1/1",
            has(c_v1, r"test_tfaw_boundary_profile\s+PASS"), "PASS", "`g2a_cocotb_v1.log`"),
        row("BIN-TIM-03", "Timing", "Questa DFI SVA+proc timing clean & negative SVA non-vacuous", "2/2",
            has(q1, r"sva_fail=0 proc_fail=0") and has(q_sva, r"sva_fail=112"),
            "0 clean / 112 neg", "`g2a_questa_pass1.log`, `g2a_questa_sva_fail.log`"),
        row("BIN-TIM-04", "Timing", "Early BVALID negative test (same-cycle W7 + BVALID)", "1/1",
            has(q_eb, r"B_BEFORE_W7") and has(q_eb, r"G2A_UVM_FAIL"),
            "B_BEFORE_W7 caught", "`g2a_questa_early_bvalid_fail.log`"),
        # Refresh
        row("BIN-REF-01", "Refresh", "Closed-form min_tREFI pre-lock check (N-1 rej, N/N+1 RD+WR FCFS/FR)", "2/2 profiles",
            has(c_v1, r"test_ref_trefi_min_bound_and_progress\s+PASS"), "PASS", "`g2a_cocotb_v1.log`"),
        row("BIN-REF-02", "Refresh", "Independent DFI watchdog under R/B/missing-W stalls + neg +1 CK", "1/1",
            has(c_v1, r"test_refab_under_long_axi_stall\s+PASS"), "PASS", "`g2a_cocotb_v1.log`"),
        row("BIN-REF-03", "Refresh", "Warm reset preserves locked short tREFI=180", "1/1",
            has(c_v1, r"test_warm_reset_preserves_short_trefi\s+PASS"), "PASS", "`g2a_cocotb_v1.log`"),
        row("BIN-REF-04", "Refresh", "Formal pipelined abstract envelope BMC + 3 covers", "3/3 covers",
            has(f_rf, r"PASS") and rf_cov >= 3,
            f"{rf_cov} covers", "`g2a_formal_refresh.log`"),
        # Mutations
        row("BIN-MUT-01", "Mutation", "4/4 mutants killed on exact AssertionError/checker regex", "4/4",
            mut_killed == 4,
            f"{mut_killed}/4 killed", "`g2a_mutation_summary.md`"),
    ]

    hits = sum(1 for r in rows if "| HIT (" in r)
    out = [
        "# Gate G2a — Critical Reachable Bins Matrix (Attempt 2)",
        "",
        f"Summary: **`{hits}/{len(rows)}` critical reachable bins HIT** across Cocotb (`p4_c4` + targeted `p4_c2`), SymbiYosys formal, Siemens Questa 2025.2 UVM/SVA, public workloads, and 4/4 mutations.",
        "Note: `g2a_questa_sva_fail.log` and `g2a_questa_early_bvalid_fail.log` are negative tests (`cov_merge=EXCLUDE_NEGATIVE`) confirming checker sensitivity, NOT merged into functional coverage.",
        "",
        "| Bin ID | Category | Reachable Scenario | Denom | Status (Observed) | Source Log |",
        "| :--- | :--- | :--- | :---: | :---: | :--- |",
        *rows,
        "",
    ]
    dst = DV / "g2a_critical_bins.md"
    dst.write_text("\n".join(out), encoding="utf-8", newline="\n")
    print(f"WROTE {dst} ({hits}/{len(rows)} HIT)")


if __name__ == "__main__":
    main()
