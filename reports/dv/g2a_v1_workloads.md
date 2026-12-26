# Gate G2a — Public Synthetic Workloads (`FCFS` vs `FR-FCFS`)

Synthetic clock reference: `100 MHz` (`10 ns`/cycle, ideal peak `0.8 GB/s`); scales linearly to physical Sky130A `50 MHz` (`20.0 ns`/cycle, ideal peak `0.4 GB/s`). Driver backlog: `outstanding <= 3`. Denominator uses frozen `PERF_CYCLES` snapshot.
Intra-bank fairness `hit_cap` observation (bank 0 miss vs hit contention): `cap=0 -> WR_HIT_FIRST`, `cap=2 -> PRE_MISS_FIRST`.

| Workload | Mode | Cycles | RD | WR | Hit | Miss | Empty | REFab | Ref Stall Cyc | AXI Stall Cyc | BW (`GB/s` @100M) | p95 Lat | Worst Lat |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `streaming` | `FCFS` | 473 | 16 | 16 | 31 | 0 | 1 | 0 | 0 | 0 | 0.4330 | 66 | 70 |
| `streaming` | `FR-FCFS` | 473 | 16 | 16 | 31 | 0 | 1 | 0 | 0 | 0 | 0.4330 | 66 | 70 |
| `stride_l2_conflict` | `FCFS` | 2295 | 16 | 16 | 0 | 31 | 1 | 0 | 0 | 0 | 0.0892 | 234 | 252 |
| `stride_l2_conflict` | `FR-FCFS` | 2295 | 16 | 16 | 0 | 31 | 1 | 0 | 0 | 0 | 0.0892 | 234 | 252 |
| `ai_burst` | `FCFS` | 912 | 24 | 16 | 36 | 0 | 4 | 0 | 0 | 0 | 0.2807 | 79 | 103 |
| `ai_burst` | `FR-FCFS` | 888 | 24 | 16 | 36 | 0 | 4 | 0 | 0 | 0 | 0.2883 | 71 | 101 |
| `cpu_mix` | `FCFS` | 1886 | 28 | 20 | 22 | 18 | 8 | 0 | 0 | 0 | 0.1629 | 141 | 181 |
| `cpu_mix` | `FR-FCFS` | 1640 | 28 | 20 | 22 | 18 | 8 | 0 | 0 | 0 | 0.1873 | 119 | 160 |
| `random_mix` | `FCFS` | 2814 | 29 | 35 | 15 | 41 | 8 | 0 | 0 | 0 | 0.1456 | 164 | 215 |
| `random_mix` | `FR-FCFS` | 2116 | 29 | 35 | 16 | 40 | 8 | 0 | 0 | 0 | 0.1936 | 112 | 200 |
| `refresh_and_stall_stress` | `FCFS` | 1958 | 24 | 16 | 0 | 0 | 40 | 13 | 299 | 54 | 0.1307 | 154 | 176 |
| `refresh_and_stall_stress` | `FR-FCFS` | 2295 | 24 | 16 | 0 | 0 | 40 | 13 | 299 | 59 | 0.1115 | 178 | 181 |
