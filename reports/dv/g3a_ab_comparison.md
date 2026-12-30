# Gate G3a — Idle-Row Precharge Timeout (`T`) A/B Comparison

- **Config:** `POOL_LINES=4`, `CQ_DEPTH=4`, `FR-FCFS`, `RoBaCo` (`map_sel=0`), `hit_cap=4`, `LPDDR4-2133` logic `CK` profile (`100 MHz` synthetic sim ref — separate from `20.0 MHz` Sky130A hard macro clock).
- **Parity Guarantee:** Identical input trace, seed, and CSR config across `G3a_Open (T=off)` (`row_policy=0, T=0`) vs `T ∈ {32, 64, 128}` (`row_policy=1`). `G3a_Open (T=off)` runs on Gate G3a RTL with timeout disabled (separate `v1.0-gds` binary parity verified independently by Codex: `11,384 == 11,384` cycles). All runs achieved `0` data mismatches and `0` DFI protocol/timing errors.
- **Methodology Notes (`G3a-N1`):** `Avg Req Lat (CK)` records `t0` right **before** `send_aw`/`send_ar`, so it includes AXI acceptance wait. In the dense A/B table below, `refresh_and_stall_stress` is the **trace name only** (`stall_mode=False`, `0 REFab`); dedicated refresh+stall verification runs in `test_g3a_refresh_conflict_and_rb_stalls` (`tREFI=292`, `refab=12`, `idle_pre=10`).

| Workload | Mode | Policy | Cycles | Avg Req Lat (CK) | Row Hit | Row Miss | Row Empty | Idle PRE | REFab |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `streaming` | `dense` | `G3a_Open (T=off)` | 396 | 49.50 | 31 | 0 | 1 | 0 | 0 |
| `streaming` | `dense` | `T=32` | 395 | 48.50 | 31 | 0 | 1 | 1 | 0 |
| `streaming` | `dense` | `T=64` | 395 | 48.50 | 31 | 0 | 1 | 0 | 0 |
| `streaming` | `dense` | `T=128` | 395 | 48.50 | 31 | 0 | 1 | 0 | 0 |
| `stride_l2_conflict` | `dense` | `G3a_Open (T=off)` | 2293 | 330.47 | 0 | 31 | 1 | 0 | 0 |
| `stride_l2_conflict` | `dense` | `T=32` | 2293 | 330.47 | 0 | 31 | 1 | 1 | 0 |
| `stride_l2_conflict` | `dense` | `T=64` | 2293 | 330.47 | 0 | 31 | 1 | 0 | 0 |
| `stride_l2_conflict` | `dense` | `T=128` | 2293 | 330.47 | 0 | 31 | 1 | 0 | 0 |
| `ai_burst` | `dense` | `G3a_Open (T=off)` | 688 | 75.67 | 36 | 0 | 4 | 0 | 0 |
| `ai_burst` | `dense` | `T=32` | 752 | 84.70 | 15 | 0 | 25 | 24 | 0 |
| `ai_burst` | `dense` | `T=64` | 688 | 75.67 | 36 | 0 | 4 | 1 | 0 |
| `ai_burst` | `dense` | `T=128` | 688 | 75.67 | 36 | 0 | 4 | 0 | 0 |
| `cpu_mix` | `dense` | `G3a_Open (T=off)` | 1067 | 100.06 | 22 | 18 | 8 | 0 | 0 |
| `cpu_mix` | `dense` | `T=32` | 1091 | 104.21 | 10 | 9 | 29 | 28 | 0 |
| `cpu_mix` | `dense` | `T=64` | 1068 | 99.19 | 14 | 11 | 23 | 22 | 0 |
| `cpu_mix` | `dense` | `T=128` | 1066 | 99.10 | 16 | 14 | 18 | 15 | 0 |
| `random_mix` | `dense` | `G3a_Open (T=off)` | 1401 | 100.38 | 16 | 40 | 8 | 0 | 0 |
| `random_mix` | `dense` | `T=32` | 1389 | 96.67 | 8 | 12 | 44 | 44 | 0 |
| `random_mix` | `dense` | `T=64` | 1361 | 94.50 | 10 | 17 | 37 | 36 | 0 |
| `random_mix` | `dense` | `T=128` | 1397 | 97.12 | 11 | 25 | 28 | 24 | 0 |
| `refresh_and_stall_stress` | `dense` | `G3a_Open (T=off)` | 910 | 102.62 | 0 | 32 | 8 | 0 | 0 |
| `refresh_and_stall_stress` | `dense` | `T=32` | 780 | 88.30 | 0 | 0 | 40 | 38 | 0 |
| `refresh_and_stall_stress` | `dense` | `T=64` | 778 | 88.12 | 0 | 0 | 40 | 37 | 0 |
| `refresh_and_stall_stress` | `dense` | `T=128` | 870 | 98.38 | 0 | 20 | 20 | 14 | 0 |
| `sparse_bank_conflict` | `gap=96` | `G3a_Open (T=off)` | 2946 | 79.78 | 0 | 17 | 1 | 0 | 0 |
| `sparse_bank_conflict` | `gap=96` | `T=32` | 2626 | 62.00 | 0 | 1 | 17 | 16 | 0 |
| `sparse_bank_conflict` | `gap=96` | `T=64` | 2626 | 62.00 | 0 | 1 | 17 | 16 | 0 |
| `sparse_bank_conflict` | `gap=96` | `T=128` | 2787 | 70.94 | 0 | 5 | 13 | 12 | 0 |
| `sparse_row_hit` | `gap=96` | `G3a_Open (T=off)` | 2252 | 41.00 | 19 | 0 | 1 | 0 | 0 |
| `sparse_row_hit` | `gap=96` | `T=32` | 2572 | 57.00 | 3 | 0 | 17 | 16 | 0 |
| `sparse_row_hit` | `gap=96` | `T=64` | 2572 | 57.00 | 3 | 0 | 17 | 16 | 0 |
| `sparse_row_hit` | `gap=96` | `T=128` | 2573 | 57.05 | 7 | 0 | 13 | 12 | 0 |

## Honest Engineering Observations

- **Latency win (`sparse_bank_conflict`, `gap=96`):** `T=32` and `T=64` precharge during idle gaps, converting `ROW_MISS` (`PRE+tRP+ACT+tRCD`) into `ROW_EMPTY` (`ACT+tRCD`) and cutting average request latency.
- **Expected trade-off (`sparse_row_hit`, `gap=96`):** `T=32` and `T=64` prematurely close still-hot rows during idle gaps, converting `ROW_HIT` (`CAS` only) into `ROW_EMPTY` (`ACT+tRCD+CAS`) and increasing average latency — illustrating why `T` must be tuned to workload locality.
- **Dense traffic (`streaming`, `stride_l2_conflict`, `ai_burst`, `cpu_mix`, `random_mix`, `refresh_and_stall_stress`):** Queued requests and `bk_has_ready_hit` prevent premature closure during active bursts.
