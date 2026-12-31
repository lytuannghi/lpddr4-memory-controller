# Gate G3d — Byte-Accurate W2R Forwarding A/B Comparison

- **Config:** `p4_c4` (`POOL_LINES=4, CQ_DEPTH=4`), `FR-FCFS`, `hit_cap=4`, `ROBACO`, `T=64`, `hi_wm=2, lo_wm=0, idle_drain=1`, `REFpb` (`tREFI=4164, tRFCpb=96`), seed `202603`.
- **Clean isolation:** Both `FWD_OFF` and `FWD_ON` execute on the **same `G3d` RTL (`IP_VERSION = 0x0002_0004`)**, toggling **ONLY `CSR_POLICY_CFG_1[9]`** with identical timing, traces, and policies.
- **Measurement notes:** `Avg Req Lat` measured from `t0` before `send_aw`/`send_ar` to `B`/`RLAST` handshake (cycles). `DFI RD + W2R Fwd == Total RD` holds identically across every row.

| Workload | Mode | Reqs | Total Cyc | Avg Lat (CK) | DFI `RD` | `W2R Fwd` | Hit/Miss/Empty |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `raw_producer_consumer` | `FWD_OFF` | 64 | 1448 | 103.9 | 32 | 0 | 42/0/22 |
| `raw_producer_consumer` | `FWD_ON` | 64 | 1105 | 75.5 | 21 | 11 | 32/0/21 |
| `cpu_mix` | `FWD_OFF` | 48 | 1197 | 115.4 | 28 | 0 | 13/10/25 |
| `cpu_mix` | `FWD_ON` | 48 | 1117 | 103.5 | 26 | 2 | 12/10/24 |
| `random_mix` | `FWD_OFF` | 64 | 1701 | 121.9 | 29 | 0 | 9/17/38 |
| `random_mix` | `FWD_ON` | 64 | 1701 | 121.9 | 29 | 0 | 9/17/38 |
| `streaming` | `FWD_OFF` | 32 | 395 | 48.3 | 16 | 0 | 31/0/1 |
| `streaming` | `FWD_ON` | 32 | 395 | 48.3 | 16 | 0 | 31/0/1 |
| `ai_burst` | `FWD_OFF` | 40 | 719 | 79.3 | 24 | 0 | 33/0/7 |
| `ai_burst` | `FWD_ON` | 40 | 719 | 79.3 | 24 | 0 | 33/0/7 |
