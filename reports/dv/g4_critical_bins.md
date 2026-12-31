# Gate G4 — Critical Reachable Scenario Bins Matrix (`v2.0`, `IP_VERSION=0x0002_0004`)

Functional Reachable Bins: **`21/21` HIT** (`0` pending Questa upload approval; updated post-`4b56a4c` AXI arbiter fix, see `reports/dv/g6_g4_rerun_summary.md`). Historical `061da1d` `20/20` verdict is archived in `reports/codex_audits/G4_codex_audit.md`.
Negative Checker Qualification (`cov_merge=EXCLUDE_NEGATIVE`, NOT counted in functional bins): **`2/2` HIT** (`0` pending Questa).

## 1. Functional Critical Reachable Scenario Bins

| Bin ID | Category | Reachable Scenario | Denom | Status (Observed) | Source Log |
| :--- | :--- | :--- | :---: | :---: | :--- |
| `BIN-POOL-01` | Pool/Credit | Simultaneous accept + retire + pool full backpressure | 1/1 | HIT (PASS) | `g4_full_regression.log` |
| `BIN-POOL-02` | Pool/Credit | Concurrent AW/AR requests (single accept/cycle) & dual-free B+RLAST same edge | 1/1 | HIT (PASS) | `g4_full_regression.log` |
| `BIN-POOL-03` | Pool/Credit | Formal credit invariant + dual-free + ghost age_q (cfg_w2r_fwd_en=0) | 2/2 BMC+cov | HIT (BMC+cover PASS) | `g4_formal.log` |
| `BIN-HAZ-01` | Hazard/Order | RAW behind missing-W AW + independent RD bypass | 1/1 | HIT (PASS) | `g4_full_regression.log` |
| `BIN-HAZ-02` | Hazard/Order | WAR + WAW + partial WSTRB + 256-beat SLVERR both dirs | 1/1 | HIT (PASS) | `g4_full_regression.log` |
| `BIN-HAZ-03` | Hazard/Order | Same-ID good -> SLVERR -> good + wrap-free 18-err + no starvation | 3/3 | HIT (3/3 PASS) | `g4_full_regression.log` |
| `BIN-TIM-01` | Timing | Zero-gap B2B 8+8 bursts (tCCD=8) + tFAW binding profile | 2/2 | HIT (2/2 PASS) | `g4_full_regression.log` |
| `BIN-REF-01` | Refresh/AB | Closed-form min_tREFI pre-lock + stall watchdog + warm reset | 3/3 | HIT (3/3 PASS) | `g4_full_regression.log` |
| `BIN-G3A-01` | Timeout T | Exact T=64/65 AR boundary (T-2/T-1/>=T) + early/late-W AW hit protect | 2/2 | HIT (2/2 PASS) | `g4_full_regression.log` |
| `BIN-G3A-02` | Timeout T | T=1 zero-thrash + WR->PRE=38/tRAS=45 + contention + ref/stall + A/B | 6/6 | HIT (6/6 PASS) | `g4_full_regression.log` |
| `BIN-G3B-01` | Write Drain | Disabled/FCFS parity + watermarks + ready-WR vs incomplete-AW & issued-WR + idle_drain | 4/4 | HIT (4/4 PASS) | `g4_full_regression.log` |
| `BIN-G3B-02` | Write Drain | Codex Case A/B starvation rescue + hazards/bp + REFab dominance + CSR/warm-rst + A/B | 5/5 | HIT (5/5 PASS) | `g4_full_regression.log` |
| `BIN-G3C-01` | Refresh/PB | REFab parity + REFpb idle wrap 7->0 + pre-lock min_pb_period_17 + tRFCpb/tRRD | 4/4 | HIT (4/4 PASS) | `g4_full_regression.log` |
| `BIN-G3C-02` | Refresh/PB | 7-bank overlap + prolonged stall + neg watchdog + A/B REFab vs REFpb | 4/4 | HIT (4/4 PASS) | `g4_full_regression.log` |
| `BIN-G3D-01` | W2R Fwd | Newest-older-write 2way/3way overlapping masks + partial union fallback | 2/2 | HIT (2/2 PASS) | `g4_full_regression.log` |
| `BIN-G3D-02` | W2R Fwd | WAR + incomplete W2 protection + slot reuse/same-ID/REFpb + A/B | 4/4 | HIT (4/4 PASS) | `g4_full_regression.log` |
| `BIN-FRM-01` | Formal | 4 harnesses x (BMC + cover) = 8/8 unique tasks (apb_csr, v1_credit[fwd=0], v1_refresh, v2_refpb) | 8/8 | HIT (8/8 PASS, 20 cover hits) | `g4_formal.log` |
| `BIN-WL-01` | Workloads | 7 Public workloads on v2.0 + 2 raw_producer_consumer v2-off runs | 9/9 runs | HIT (9/9 RAW_WL) | `g4_workloads.log`, `g4_phase0_v1_v2_comparison.md` |
| `BIN-MUT-01` | Mutation | 5/5 Mutants killed (drop_credit, trcd_minus1, kill_refab, invert_wstrb, w2r_oldest) | 5/5 | HIT (5/5 KILLED) | `g4_mutation_summary.md` |
| `BIN-UVM-01` | Questa/UVM | v2.0 UVM 1.2 + 4-state/X + b0_3/b4_7 + row0/row1 + REFab + REFPB + W2R_FWD + B/R stalls | 1/1 | HIT (wr=45 rd=34 b0_3=47 b4_7=32 row0=44 row1=35 refab=10 refpb=21 cov_act=33 cov_wr=22 cov_rd=14 cov_refab=10 cov_refpb=21 csr_refpb=21 csr_fwd=1 csr_wd=22 csr_idle_pre=22, `trace_hash=0xe72787dd`) | `g6_questa_pass1.log` |
| `BIN-AXI-01` | AXI Arbiter | Registered AW/AR fairness across pool-full & periodic RREADY/BREADY phases + single-req + SLVERR/reset | 4/4 | HIT (4/4 PASS, `max_gap=1`) | `g6_axi_fairness_after.log` |

## 2. Negative Checker Qualification (`cov_merge=EXCLUDE_NEGATIVE`)

| Check ID | Category | Fault Injection Scenario | Denom | Status (Observed) | Source Log |
| :--- | :--- | :--- | :---: | :---: | :--- |
| `NEG-SVA-01` | Negative/SVA | INJECT_SVA_FAIL catches [SVA_FAIL][CONCURRENT] non-vacuously (`cov_merge=EXCLUDE_NEGATIVE`) | 1/1 | HIT (232 lines caught) | `g6_questa_sva_fail.log` |
| `NEG-UVM-01` | Negative/UVM | INJECT_EARLY_BVALID catches UVM_ERROR [B_BEFORE_W7] (`cov_merge=EXCLUDE_NEGATIVE`) | 1/1 | HIT (7 errors caught) | `g6_questa_early_bvalid_fail.log` |
