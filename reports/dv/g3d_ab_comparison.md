# Gate G3d — Byte-Accurate W2R Forwarding A/B Comparison

- **Config:** `p4_c4` (`POOL_LINES=4, CQ_DEPTH=4`), `FR-FCFS`, `hit_cap=4`, `ROBACO`, `T=64`, `hi_wm=2, lo_wm=0, idle_drain=1`, `REFpb` (`tREFI=4164, tRFCpb=96`), seed `202603`.
- **Clean isolation:** Both `FWD_OFF` and `FWD_ON` execute on the **same `G3d` RTL (`IP_VERSION = 0x0002_0004`)**, toggling **ONLY `CSR_POLICY_CFG_1[9]`** with identical timing, traces, and policies.
- **Measurement notes:** `Avg Req Lat` measured from `t0` before `send_aw`/`send_ar` to `B`/`RLAST` handshake (cycles). `DFI RD + W2R Fwd == Total RD` holds identically across every row. Note `random_mix` shows a minor `+48 cyc` (`+3.0%`) scheduling-order ripple when `1` forwarded read bypasses `bank_queue` and alters subsequent bank `ACT/PRE` ordering (`9/15/40 → 8/16/39`); `raw_producer_consumer` sees **`-23.7%` cycles, `-27.3%` avg latency, and `-34.4%` DFI reads (`32 → 21`)**.

| Workload | Mode | Reqs | Total Cyc | Avg Lat (CK) | DFI `RD` | `W2R Fwd` | Hit/Miss/Empty |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `raw_producer_consumer` | `FWD_OFF` | 64 | 1449 | 103.8 | 32 | 0 | 42/0/22 |
| `raw_producer_consumer` | `FWD_ON` | 64 | 1105 | 75.5 | 21 | 11 | 32/0/21 |
| `cpu_mix` | `FWD_OFF` | 48 | 1195 | 115.2 | 28 | 0 | 13/10/25 |
| `cpu_mix` | `FWD_ON` | 48 | 1116 | 103.5 | 26 | 2 | 12/10/24 |
| `random_mix` | `FWD_OFF` | 64 | 1587 | 114.5 | 29 | 0 | 9/15/40 |
| `random_mix` | `FWD_ON` | 64 | 1635 | 118.2 | 28 | 1 | 8/16/39 |
| `streaming` | `FWD_OFF` | 32 | 395 | 48.5 | 16 | 0 | 31/0/1 |
| `streaming` | `FWD_ON` | 32 | 395 | 48.5 | 16 | 0 | 31/0/1 |
| `ai_burst` | `FWD_OFF` | 40 | 719 | 79.6 | 24 | 0 | 32/0/8 |
| `ai_burst` | `FWD_ON` | 40 | 719 | 79.6 | 24 | 0 | 32/0/8 |
