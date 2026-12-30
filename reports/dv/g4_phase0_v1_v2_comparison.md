# Gate G4 — `v1.0` (`FCFS` vs `FR-FCFS`) vs `v2.0` (`T=64 + WD + REFpb + W2R_FWD`) Public Workloads

Synthetic clock reference: `100 MHz` (`10 ns`/cycle, ideal peak `0.8 GB/s`); scales linearly to physical Sky130A `20.0 MHz` (`50 ns`/cycle, `v1.0 GDS` sign-off). Driver backlog: `outstanding <= 3`.
- **Baselines:** First 6 workloads' `v1.0 FCFS` and `v1.0 FR-FCFS` come from `reports/dv/g2a_v1_workloads.md` (`v1.0` archived); `raw_producer_consumer` baselines are `v2-off` (`0x0002_0004` with `v2.0` features disabled). Note: Phase 0 was external DRAMSim3/gem5 exploration (not RTL-equivalent) and is kept separate.
- **Driver Limitation (`FWD=0` here):** For parity with `G2a`, this driver drains pending same-line `B` responses before issuing `AR`, so `W2R_FWD` is not triggered in this table (`fwd=0`). Overlapping `W2R_FWD` speedup (`-23.7%` cycles, `-27.3%` avg latency, `11` forwards on `raw_producer_consumer`) is measured in `reports/dv/g3d_ab_comparison.md`.
- **Refresh Budget Note:** `refresh_and_stall_stress` runs `tREFI=180` (`REFab`) in `v1.0` vs `tREFI=1440` (`tREFIpb=180`, `tRFCpb=12`) in `v2.0` (`8x` lower per-bank refresh frequency); its delta is NOT an apples-to-apples per-bank refresh speedup.
- **`v2.0` Config:** `FR-FCFS`, `T=64`, `WD (hi=3, lo=1, idle=1, cap=3, starve=8)`, `W2R_FWD=1`, and `REFpb` enabled on `refresh_and_stall_stress`.

| Workload | `v1.0 FCFS` / `v2-off` Cyc (BW `GB/s`) | `v1.0 FR-FCFS` / `v2-off` Cyc (BW `GB/s`) | `v2.0` Cyc (BW `GB/s`) | `v2.0` vs `v1.0 FR` | `v2.0` p95 / Worst Lat | `v2.0` Events (`REFab/REFpb/IdlePre/WD/FWD`) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| `streaming` | 473 (0.4330) | 473 (0.4330) | **472 (0.4339)** | -0.2% | 66 / 70 | 0/0/0/16/0 |
| `stride_l2_conflict` | 2295 (0.0892) | 2295 (0.0892) | **2294 (0.0893)** | -0.0% | 234 / 429 | 0/0/0/16/0 |
| `ai_burst` | 912 (0.2807) | 888 (0.2883) | **1092 (0.2344)** | +23.0% | 69 / 88 | 0/0/23/16/0 |
| `cpu_mix` | 1886 (0.1629) | 1640 (0.1873) | **1735 (0.1771)** | +5.8% | 119 / 183 | 0/0/29/20/0 |
| `random_mix` | 2814 (0.1456) | 2116 (0.1936) | **2061 (0.1987)** | -2.6% | 108 / 201 | 0/0/48/35/0 |
| `refresh_and_stall_stress` | 1958 (0.1307) | 2295 (0.1115) | **1377 (0.1859)** | -40.0% | 112 / 183 | 0/12/37/16/0 |
| `raw_producer_consumer` | 2641 (0.1551) | 2641 (0.1551) | **3201 (0.1280)** | +21.2% | 52 / 52 | 0/0/31/32/0 |
