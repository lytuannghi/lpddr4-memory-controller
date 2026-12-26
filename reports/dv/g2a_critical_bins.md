# Gate G2a — Critical Reachable Bins Matrix (Attempt 2)

Summary: **`21/21` critical reachable bins HIT** across Cocotb (`p4_c4` + targeted `p4_c2`), SymbiYosys formal, Siemens Questa 2025.2 UVM/SVA, public workloads, and 4/4 mutations.
Note: `g2a_questa_sva_fail.log` and `g2a_questa_early_bvalid_fail.log` are negative tests (`cov_merge=EXCLUDE_NEGATIVE`) confirming checker sensitivity, NOT merged into functional coverage.

| Bin ID | Category | Reachable Scenario | Denom | Status (Observed) | Source Log |
| :--- | :--- | :--- | :---: | :---: | :--- |
| `BIN-POOL-01` | Pool/Credit | Simultaneous accept + retire + pool full backpressure | 1/1 | HIT (PASS) | `g2a_cocotb_v1.log` |
| `BIN-POOL-02` | Pool/Credit | Simultaneous AW+AR accept & dual-free B+RLAST same edge | 1/1 | HIT (PASS) | `g2a_cocotb_v1.log` |
| `BIN-POOL-03` | Pool/Credit | Formal credit invariant + dual-free + ghost age_q | 6/6 covers | HIT (6 covers) | `g2a_formal_credit.log` |
| `BIN-POOL-04` | Pool/Credit | Targeted p4_c2 anti-deadlock behind missing-W AW | 1/1 | HIT (PASS) | `g2a_cocotb_p4c2_antideadlock.log` |
| `BIN-HAZ-01` | Hazard/Order | RAW behind missing-W AW + independent RD bypass | 1/1 | HIT (PASS) | `g2a_cocotb_v1.log` |
| `BIN-HAZ-02` | Hazard/Order | WAR + WAW + partial WSTRB + 256-beat SLVERR both dirs | 1/1 | HIT (PASS) | `g2a_cocotb_v1.log` |
| `BIN-HAZ-03` | Hazard/Order | Same-ID good -> SLVERR -> good (WR + RD) | 1/1 | HIT (PASS) | `g2a_cocotb_v1.log` |
| `BIN-HAZ-04` | Hazard/Order | Wrap-free 18-error intervening same-ID ordering | 1/1 | HIT (PASS) | `g2a_cocotb_v1.log` |
| `BIN-HAZ-05` | Hazard/Order | Continuous SLVERR stream no starvation (RD+WR+LEN255) | 1/1 | HIT (PASS) | `g2a_cocotb_v1.log` |
| `BIN-SCH-01` | Scheduler | FCFS vs FR-FCFS across 6 workloads incl. random & ref/stall | 12/12 runs | HIT (12 runs) | `g2a_v1_workloads.md` |
| `BIN-SCH-02` | Scheduler | Intra-bank fairness hit_cap contrast (0 vs 2) | 2/2 | HIT (cap=0/2 contrast) | `g2a_v1_workloads.md` |
| `BIN-SCH-03` | Scheduler | All 8 banks x 2 rows exercised in Questa UVM | 4/4 groups | HIT (wr=24 rd=18 b0_3=25 b4_7=17 row0=24 row1=18 refab=11 cov_act=45 cov_wr=24 cov_rd=18 cov_refab=11) | `g2a_questa_pass1.log` |
| `BIN-TIM-01` | Timing | Zero-gap back-to-back 8+8 bursts (tCCD=8, 32 consec beats) | 2/2 dirs | HIT (PASS) | `g2a_cocotb_v1.log` |
| `BIN-TIM-02` | Timing | tFAW binding profile (tRRD=4, tFAW=100, ACT5-ACT1>=100) | 1/1 | HIT (PASS) | `g2a_cocotb_v1.log` |
| `BIN-TIM-03` | Timing | Questa DFI SVA+proc timing clean & negative SVA non-vacuous | 2/2 | HIT (0 clean / 112 neg) | `g2a_questa_pass1.log`, `g2a_questa_sva_fail.log` |
| `BIN-TIM-04` | Timing | Early BVALID negative test (same-cycle W7 + BVALID) | 1/1 | HIT (B_BEFORE_W7 caught) | `g2a_questa_early_bvalid_fail.log` |
| `BIN-REF-01` | Refresh | Closed-form min_tREFI pre-lock check (N-1 rej, N/N+1 RD+WR FCFS/FR) | 2/2 profiles | HIT (PASS) | `g2a_cocotb_v1.log` |
| `BIN-REF-02` | Refresh | Independent DFI watchdog under R/B/missing-W stalls + neg +1 CK | 1/1 | HIT (PASS) | `g2a_cocotb_v1.log` |
| `BIN-REF-03` | Refresh | Warm reset preserves locked short tREFI=180 | 1/1 | HIT (PASS) | `g2a_cocotb_v1.log` |
| `BIN-REF-04` | Refresh | Formal pipelined abstract envelope BMC + 3 covers | 3/3 covers | HIT (3 covers) | `g2a_formal_refresh.log` |
| `BIN-MUT-01` | Mutation | 4/4 mutants killed on exact AssertionError/checker regex | 4/4 | HIT (4/4 killed) | `g2a_mutation_summary.md` |
