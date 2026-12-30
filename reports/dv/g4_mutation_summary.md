# Gate G4 — Full Mutation Testing Summary (5/5 on v2.0 RTL)

Exact same v2.0 RTL (`IP_VERSION=0x0002_0004`, `POOL_LINES=4, CQ_DEPTH=4`), seed `RANDOM_SEED=202604`.
Each mutation MUST compile, execute Cocotb tests, exit nonzero (`MUT_RC!=0`), AND match its specific target checker regex (compile/import failures are rejected as `BUILD_ERROR`).

| # | Variant | Makefile | Result | Killed By (Exact Checker) |
| :-: | :--- | :--- | :---: | :--- |
| - | `baseline` (clean) | `Makefile.g2a` | PASS | Clean baseline (                                                        ** TESTS=13 PASS=13 FAIL=0 SKIP=0                                        326310.01           1.17     279990.04  **) |
| 1 | `drop_credit` (`MUT_DROP_CREDIT`) | `Makefile.g2a` | **KILLED** (rc=2) | `pool credit / timeout AssertionError`:                                                         AssertionError: AW handshake timeout addr=0x2000 |
| 2 | `trcd_minus1` (`MUT_TRCD_MINUS1`) | `Makefile.g2a` | **KILLED** (rc=2) | `DFIMonitor tRCD checker`:                                                          +  where ['tRCD(WR) vio b1 c=80: 19<20', 'tRCD(WR) vio b1 c=231: 19<20', 'tRCD(WR)  |
| 3 | `kill_refab` (`MUT_KILL_REFAB`) | `Makefile.g2a` | **KILLED** (rc=2) | `REFab deadline / watchdog AssertionError`:                                                         AssertionError: default/FCFS: 1st REFab missing at tREFI=282 |
| 4 | `invert_wstrb` (`MUT_INVERT_WSTRB`) | `Makefile.g2a` | **KILLED** (rc=2) | `AXI readback data/byte-enable checker`:                                                         AssertionError: RD mismatch addr=0x1000 got=00000000000000000000000000000000 exp=636 |
| 5 | `w2r_oldest` (`-DMUT_W2R_OLDEST`) | `Makefile.g3d` | **KILLED** (rc=2) | `W2R overlap byte mismatch AssertionError`:                                                         AssertionError: OVERLAP_BYTE_MISMATCH (2way_overlap): bytes=[16, 17, 18, 19, 20, 21, |
