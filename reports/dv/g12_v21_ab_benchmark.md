# Gate G12 Controlled A/B Benchmarks (`v2.1` DV on `v2.0` `p4_c4` RTL)

All runs execute on the **same frozen `v2.0` RTL (`lpddr4_mc_top`, `POOL_LINES=4`, `CQ_DEPTH=4`, `FR-FCFS`)**, with identical request traces, seed (`202604`), and phase-aligned backpressure (`dv/unit/test_v21_ab_bench.py`, `reports/dv/g12_v21_ab_bench.log`).

## 1. Isolated Idle-Row Precharge Timeout A/B (`OFF` vs `T=64`)

Only `CSR_POLICY_CFG_0` (`0` vs `64`) and `row_policy` (`0` OPEN vs `1` TIMEOUT) differ; `w2r_fwd=0`, `wr_drain=0`, `refpb_en=0`, `tREFI=4164`.

| Workload | `T=0` Cycles | `T=64` Cycles | Cycle Delta | `T=0` Mean Lat | `T=64` Mean Lat | `T=64` Idle Precharges |
|---|---:|---:|---:|---:|---:|---:|
| `ai_burst` | 887 | 1,068 | **+20.4%** (regression) | 55.4 | 60.3 | 23 |
| `cpu_mix` | 1,639 | 1,749 | **+6.7%** (regression) | 72.2 | 75.1 | 31 |
| `random_mix` | 2,115 | 2,037 | **−3.7%** (improvement) | 74.0 | 70.3 | 47 |

- **Observation:** Aggressive idle-row precharge (`T=64`) reduces total cycles on `random_mix` (`−3.7%`, `p95` `112 -> 99`), but hurts bursty/reuse workloads (`ai_burst` `+20.4%`, `cpu_mix` `+6.7%`) by closing open rows that would otherwise hit (`hit` dropped `36 -> 15` on `ai_burst`, `22 -> 8` on `cpu_mix`).

## 2. Equal-Budget `REFab` vs `REFpb` A/B (`tREFI_per_bank = 1440`)

Both runs use `refresh_and_stall_stress` with identical phase-aligned `BREADY`/`RREADY` stalls (`(cycle - case_start) % 17` and `% 13`), `tREFI = 1440`, synthetic `tRFCab = 24`, synthetic `tRFCpb = 12` (`tREFIpb = floor(1440 / 8) = 180`), and `T = 0`. Note that while both configure the same `tREFI` (`1440` per bank), `REFpb` is issued per bank (`13` `REFpb` commands vs `1` `REFab` command during the ~1.7k-cycle window).

| Mode | Cycles | `REFab` | `REFpb` | Mean Lat | `p95` Lat | Worst Lat |
|---|---:|---:|---:|---:|---:|---:|
| `REFab` (`refpb_en=0`) | 1,683 | 1 | 0 | 95.3 | 125 | 145 |
| `REFpb` (`refpb_en=1`) | 1,717 | 0 | 13 | 91.8 | 160 | 163 |

- **Observation:** At equal configured `tREFI = 1440` per bank, `REFpb` improved mean latency (`95.3 -> 91.8` cycles, `−3.7%`) by overlapping single-bank refreshes with other banks, while `REFpb` increased total completion cycles slightly (`1,683 -> 1,717`, `+2.0%`) and tail latency (`p95` `125 -> 160`) due to `13` individual `REFpb` events vs `1` `REFab` event in this window.

## 3. Isolated Write-to-Read Forwarding A/B (`g6_g3d_ab_comparison.md`)

On the archived 64-request `raw_producer_consumer` trace (`seed 202603`, same `v2.0` RTL, changing only `CSR_POLICY_CFG_1[9]`):
- Cycles: `1,448 -> 1,105` (**−23.7%**)
- Mean latency: `103.9 -> 75.5` cycles (**−27.3%**)
- DFI reads: `32 -> 21` (**−34.4%**)
