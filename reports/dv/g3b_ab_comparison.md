# Gate G3b — Write-Drain Threshold & `idle_drain` A/B Comparison

- **Config:** `p4_c4` (`POOL_LINES=4, CQ_DEPTH=4`), `FR-FCFS`, `hit_cap=4`, `ROBACO`, `tREFI=4164`, seed `202603`
- **Write-Drain params (when active):** `drain_cap=4`, `starve_cap=16` (`lo_wm=0`)
- **5-way isolation:** `T=64` is held constant across `G3a_T64`, `G3b_Thresh`, `G3b_IdleOnly`, and `G3b_ThreshIdle`; `v1_Open` provides the `T=0, WD=off` baseline. All 5 configurations execute on the **same `G3b` RTL (`IP_VERSION = 0x0002_0002`)** with features toggled via CSR (not separate frozen `v1.0`/`G3a` binaries).
- **Measurement notes:** `Avg Req Lat` is measured from `t0` just before `send_aw`/`send_ar` to `B`/`RLAST` handshake (cycles). `Turns` = DFI `R2W + W2R` direction switches observed on `RisingEdge`. In dense workloads, `refresh_and_stall_stress` executes with `stall_mode=True` (`BREADY`/`RREADY` backpressure) and `tREFI=4164` (`0 REFab`); dedicated short-`tREFI` stress (`tREFI=282`, `30 REFab`) runs separately in `test_g3b_refresh_deadline_stress`. Exact cycle deltas vs independent Icarus runs may differ by a few cycles due to stimulus injection phase.

## 1. 5-Way Workload A/B Matrix

| Workload | Config | Reqs | Total Cyc | Avg Req Lat (CK) | Hit/Miss/Empty | Idle PRE | WR Drain | R2W / W2R (Turns) |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `streaming` | `v1_Open` | 32 | 396 | 49.5 | 31/0/1 | 0 | 0 | 0/1 (1) |
| `streaming` | `G3a_T64` | 32 | 395 | 48.5 | 31/0/1 | 0 | 0 | 0/1 (1) |
| `streaming` | `G3b_Thresh` | 32 | 405 | 50.3 | 31/0/1 | 0 | 4 | 0/1 (1) |
| `streaming` | `G3b_IdleOnly` | 32 | 395 | 48.5 | 31/0/1 | 0 | 16 | 0/1 (1) |
| `streaming` | `G3b_ThreshIdle` | 32 | 395 | 48.5 | 31/0/1 | 0 | 16 | 0/1 (1) |
| `stride_l2_conflict` | `v1_Open` | 32 | 2293 | 330.5 | 0/31/1 | 0 | 0 | 0/1 (1) |
| `stride_l2_conflict` | `G3a_T64` | 32 | 2293 | 330.5 | 0/31/1 | 0 | 0 | 0/1 (1) |
| `stride_l2_conflict` | `G3b_Thresh` | 32 | 2303 | 331.9 | 0/31/1 | 0 | 16 | 1/2 (3) |
| `stride_l2_conflict` | `G3b_IdleOnly` | 32 | 2059 | 303.5 | 4/23/5 | 0 | 16 | 3/4 (7) |
| `stride_l2_conflict` | `G3b_ThreshIdle` | 32 | 2293 | 330.4 | 0/31/1 | 0 | 16 | 1/2 (3) |
| `ai_burst` | `v1_Open` | 40 | 688 | 75.7 | 36/0/4 | 0 | 0 | 7/8 (15) |
| `ai_burst` | `G3a_T64` | 40 | 688 | 75.7 | 36/0/4 | 1 | 0 | 7/8 (15) |
| `ai_burst` | `G3b_Thresh` | 40 | 698 | 76.9 | 36/0/4 | 1 | 2 | 7/8 (15) |
| `ai_burst` | `G3b_IdleOnly` | 40 | 777 | 87.8 | 28/0/12 | 9 | 16 | 9/8 (17) |
| `ai_burst` | `G3b_ThreshIdle` | 40 | 688 | 75.7 | 36/0/4 | 1 | 16 | 7/8 (15) |
| `cpu_mix` | `v1_Open` | 48 | 1067 | 100.1 | 22/18/8 | 0 | 0 | 6/7 (13) |
| `cpu_mix` | `G3a_T64` | 48 | 1068 | 99.2 | 14/11/23 | 22 | 0 | 7/8 (15) |
| `cpu_mix` | `G3b_Thresh` | 48 | 1133 | 106.3 | 13/10/25 | 23 | 18 | 7/7 (14) |
| `cpu_mix` | `G3b_IdleOnly` | 48 | 1290 | 121.8 | 9/10/29 | 27 | 20 | 9/10 (19) |
| `cpu_mix` | `G3b_ThreshIdle` | 48 | 1103 | 105.5 | 13/10/25 | 21 | 20 | 7/7 (14) |
| `random_mix` | `v1_Open` | 64 | 1401 | 100.4 | 16/40/8 | 0 | 0 | 12/12 (24) |
| `random_mix` | `G3a_T64` | 64 | 1361 | 94.5 | 10/17/37 | 36 | 0 | 12/13 (25) |
| `random_mix` | `G3b_Thresh` | 64 | 1655 | 118.0 | 10/17/37 | 36 | 34 | 7/7 (14) |
| `random_mix` | `G3b_IdleOnly` | 64 | 1499 | 106.7 | 9/16/39 | 37 | 35 | 13/13 (26) |
| `random_mix` | `G3b_ThreshIdle` | 64 | 1517 | 109.1 | 11/16/37 | 33 | 35 | 7/7 (14) |
| `refresh_and_stall_stress` | `v1_Open` | 40 | 945 | 106.4 | 0/32/8 | 0 | 0 | 12/12 (24) |
| `refresh_and_stall_stress` | `G3a_T64` | 40 | 796 | 90.7 | 0/0/40 | 37 | 0 | 8/8 (16) |
| `refresh_and_stall_stress` | `G3b_Thresh` | 40 | 877 | 95.5 | 0/0/40 | 39 | 12 | 7/8 (15) |
| `refresh_and_stall_stress` | `G3b_IdleOnly` | 40 | 838 | 95.6 | 0/0/40 | 37 | 16 | 11/11 (22) |
| `refresh_and_stall_stress` | `G3b_ThreshIdle` | 40 | 877 | 95.4 | 0/0/40 | 39 | 16 | 7/8 (15) |
| `rw_turnaround_mix` | `v1_Open` | 64 | 1105 | 78.3 | 60/0/4 | 0 | 0 | 10/10 (20) |
| `rw_turnaround_mix` | `G3a_T64` | 64 | 1128 | 79.6 | 54/0/10 | 6 | 0 | 12/12 (24) |
| `rw_turnaround_mix` | `G3b_Thresh` | 64 | 1160 | 81.6 | 60/0/4 | 0 | 34 | 15/15 (30) |
| `rw_turnaround_mix` | `G3b_IdleOnly` | 64 | 1178 | 82.4 | 55/0/9 | 7 | 34 | 15/15 (30) |
| `rw_turnaround_mix` | `G3b_ThreshIdle` | 64 | 1150 | 80.8 | 60/0/4 | 0 | 34 | 15/15 (30) |
| `sparse_bank_conflict` | `v1_Open` | 18 | 2946 | 79.8 | 0/17/1 | 0 | 0 | 4/4 (8) |
| `sparse_bank_conflict` | `G3a_T64` | 18 | 2626 | 62.0 | 0/1/17 | 16 | 0 | 4/4 (8) |
| `sparse_bank_conflict` | `G3b_Thresh` | 18 | 2764 | 70.2 | 0/1/17 | 16 | 2 | 4/4 (8) |
| `sparse_bank_conflict` | `G3b_IdleOnly` | 18 | 2626 | 62.0 | 0/1/17 | 16 | 6 | 4/4 (8) |
| `sparse_bank_conflict` | `G3b_ThreshIdle` | 18 | 2626 | 62.0 | 0/1/17 | 16 | 6 | 4/4 (8) |

## 2. Codex Continuous-Stream Starvation Stress (`p4_c4`, `FR-FCFS`, `T=off`, `tREFI=61440`)

- **Case A:** 96 continuous writes (`addr=4096+(n%3)*4096+(n//3)*64`, `ID=n%8`); 1 read (`addr=0, ID=8`) injected after WR #6.
- **Case B:** 96 continuous reads (`addr=0, ID=8+n%8`); 1 write (`AW 4096, ID=0 + 8W`) injected after RD #6.

| Mode | Case A `AR→RD` (CK) | WR Before RD | Case B `WLAST→WR` (CK) | RD Before WR (`RD` after `WLAST`) |
| :--- | :---: | :---: | :---: | :---: |
| `G3a_base(hi=0,lo=0,idle=0)` | 988 | 96/96 | 1263 | 96/96 (89) |
| `G3b(hi=1,lo=0,idle=0)` | 36 | 7/96 | 23 | 7/96 (0) |
| `G3b(hi=1,lo=0,idle=1)` | 36 | 7/96 | 23 | 7/96 (0) |
| `G3b(hi=2,lo=0,idle=0)` | 66 | 9/96 | 245 | 23/96 (16) |
| `G3b(hi=2,lo=1,idle=0)` | 50 | 7/96 | 245 | 23/96 (16) |
| `G3b(hi=2,lo=0,idle=1)` | 66 | 9/96 | 245 | 23/96 (16) |
| `G3b(hi=0,lo=0,idle=1)` | 26 | 6/96 | 245 | 23/96 (16) |
