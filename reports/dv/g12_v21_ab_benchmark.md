# Gate G12 Controlled A/B Benchmarks (`v2.1` DV on `v2.0` `p4_c4` RTL)

All runs execute on the **same frozen `v2.0` RTL (`lpddr4_mc_top`, `POOL_LINES=4`, `CQ_DEPTH=4`, `FR-FCFS`)**, with `cocotb RANDOM_SEED=202604` and generator default seeds (`ai_burst=303`, `cpu_mix=404`, `random_mix=505`, `refresh_and_stall_stress=606` at `models/public_workloads.py:68,82,105,125`), identical request traces, and phase-aligned backpressure (`dv/unit/test_v21_ab_bench.py`, `reports/dv/g12_v21_ab_bench.log`). `p95` is computed as `lat_sorted[int(0.95 * (len(lat_sorted) - 1))]`.

## 1. Isolated Idle-Row Precharge Timeout A/B (`OFF` vs `T=64`)

Only `CSR_POLICY_CFG_0` (`0` vs `64`) and `row_policy` (`0` OPEN vs `1` TIMEOUT) differ; `WD=0` (`wr_drain=0`), `FWD=0` (`w2r_fwd=0`), `refpb_en=0`, `tREFI=4164`.

| Workload | `T=0` Cycles | `T=64` Cycles | Cycle Delta | `T=0` Mean Lat | `T=64` Mean Lat | `T=64` Idle Precharges |
|---|---:|---:|---:|---:|---:|---:|
| `ai_burst` | 887 | 1,068 | **+20.4%** (regression) | 55.4 | 60.3 | 23 |
| `cpu_mix` | 1,639 | 1,749 | **+6.7%** (regression) | 72.2 | 75.1 | 31 |
| `random_mix` | 2,115 | 2,037 | **−3.7%** (improvement) | 74.0 | 70.3 | 47 |

- **Observation:** With `T=64` (and `WD=0`, `FWD=0`), `random_mix` completed in **−3.7%** fewer cycles (`2,115 -> 2,037`, `p95` `112 -> 99`), while `ai_burst` (**+20.4%**, `887 -> 1,068`) and `cpu_mix` (**+6.7%**, `1,639 -> 1,749`) regressed (`hit` dropped `36 -> 15` on `ai_burst`, `22 -> 8` on `cpu_mix`).

## 2. Equal-Configured `tREFI` `REFab` vs `REFpb` A/B (`tREFI = 1440` per bank)

Both runs use `refresh_and_stall_stress` (`seed=606`) with identical phase-aligned `BREADY`/`RREADY` stalls (`(cycle - case_start) % 17` and `% 13`), `tREFI = 1440`, synthetic `tRFCab = 24`, synthetic `tRFCpb = 12` (`tREFIpb = floor(1440 / 8) = 180`), `T = 0`, `WD = 0`, `FWD = 0`. Both share the configured `tREFI` (`1440` per bank), while `REFpb` issued `13` per-bank refresh commands vs `1` `REFab` command during the ~1.7k-cycle window.

| Mode | Cycles | `REFab` | `REFpb` | Mean Lat | `p95` Lat | Worst Lat |
|---|---:|---:|---:|---:|---:|---:|
| `REFab` (`refpb_en=0`) | 1,683 | 1 | 0 | 95.3 | 125 | 145 |
| `REFpb` (`refpb_en=1`) | 1,717 | 0 | 13 | 91.8 | 160 | 163 |

- **Observation:** At equal configured `tREFI = 1440`, `REFpb` measured **−3.7%** lower mean latency (`95.3 -> 91.8` cycles), **+2.0%** higher total cycles (`1,683 -> 1,717`), and higher tail latency (`p95` `125 -> 160`, `worst` `145 -> 163`).

## 3. Separate Archived Forwarding A/B (`g6_g3d_ab_comparison.md`)

On the separate archived 64-request `raw_producer_consumer` trace (`seed 202603`, same `v2.0` RTL, changing only `CSR_POLICY_CFG_1[9]`):
- Cycles: `1,448 -> 1,105` (**−23.7%**)
- Mean latency: `103.9 -> 75.5` cycles (**−27.3%**)
- DFI reads: `32 -> 21` (**−34.4%**)
