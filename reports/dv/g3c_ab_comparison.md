# Gate G3c — `REFab` vs `REFpb` A/B Comparison

- **Config:** `p4_c4` (`POOL_LINES=4, CQ_DEPTH=4`), `FR-FCFS`, `hit_cap=4`, `ROBACO`, `T=64`, `hi_wm=2, lo_wm=0, idle_drain=1`, `tRFCab=192`, `tRFCpb=96`, seed `202603`.
- **Clean isolation:** Both `REFab` and `REFpb` execute on the **same `G3c` RTL (`IP_VERSION = 0x0002_0003`)**, toggling **ONLY `CSR_REF_CFG_1[0]`** with identical traces and all other CSRs held constant.
- **Measurement notes:** `Avg`/`Max Req Lat` measured from `t0` before `send_aw`/`send_ar` to `B`/`RLAST` handshake (cycles). `Overlap Ops` counts non-refresh `ACT`/`PRE`/`RD`/`WR` commands to other banks strictly inside an active `tRFCpb` window. `refresh_and_stall_stress` runs with `stall_mode=True` (`BREADY`/`RREADY` backpressure).
- **Finite-window honesty note:** Because `REFab` fires once per full `tREFI`, the shorter traces (`multi_bank_stream_long @ 4164`, `random_mix`, `cpu_mix`, `ai_burst`, and `refresh_and_stall_stress` at `tREFI=1600`) complete before any `REFab` triggers (`REFab=0`). In `REFpb` mode, `tREFIpb = floor(tREFI/8)` is the **upper bound** between two consecutive single-bank `REFpb` commands (actual spacing can be shorter due to early quiesce reload upon command fire, e.g., `29` `REFpb` in `4,139 CK` at `tREFI=1600` or `~119 CK` idle spacing). Therefore **only `multi_bank_stream_long @ tREFI=1600` (`2 REFab` vs `29 REFpb`) directly compares active refresh overhead** (`4,342 → 4,139 cyc`, avg `108.4 → 101.8 CK`, max tail `429 → 263 CK` `-38.7%`, `338` overlap ops).

| Workload | `tREFI` | Mode | Reqs | Total Cyc | Avg Lat (CK) | Max Lat (CK) | `REFab` | `REFpb` | Overlap Ops (`tRFCpb`) | Hit/Miss/Empty |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `multi_bank_stream_long` | 4164 | `REFab` | 192 | 3863 | 96.8 | 162 | 0 | 0 | 0 | 0/0/192 |
| `multi_bank_stream_long` | 4164 | `REFpb` | 192 | 3941 | 97.9 | 263 | 0 | 8 | 99 | 8/1/183 |
| `multi_bank_stream_long` | 1600 | `REFab` | 192 | 4342 | 108.4 | 429 | 2 | 0 | 0 | 1/0/191 |
| `multi_bank_stream_long` | 1600 | `REFpb` | 192 | 4139 | 101.8 | 263 | 0 | 29 | 338 | 11/2/179 |
| `random_mix` | 1600 | `REFab` | 64 | 1517 | 109.1 | 253 | 0 | 0 | 0 | 11/16/37 |
| `random_mix` | 1600 | `REFpb` | 64 | 1622 | 115.6 | 255 | 0 | 12 | 111 | 9/16/39 |
| `cpu_mix` | 1600 | `REFab` | 48 | 1103 | 105.5 | 231 | 0 | 0 | 0 | 13/10/25 |
| `cpu_mix` | 1600 | `REFpb` | 48 | 1343 | 130.5 | 289 | 0 | 10 | 79 | 11/11/26 |
| `ai_burst` | 1600 | `REFab` | 40 | 688 | 75.7 | 108 | 0 | 0 | 0 | 36/0/4 |
| `ai_burst` | 1600 | `REFpb` | 40 | 887 | 99.8 | 290 | 0 | 6 | 39 | 23/0/17 |
| `refresh_and_stall_stress` | 1600 | `REFab` | 40 | 877 | 95.4 | 163 | 0 | 0 | 0 | 0/0/40 |
| `refresh_and_stall_stress` | 1600 | `REFpb` | 40 | 965 | 108.1 | 266 | 0 | 7 | 69 | 0/2/38 |
