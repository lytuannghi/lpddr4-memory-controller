# Gate G2a — Mutation Testing Summary (4/4)

Exact same build (`dv/unit/Makefile.g2a`, `POOL_LINES=4, CQ_DEPTH=4`), exact same seed (`RANDOM_SEED=202602`).
Each mutation MUST actually compile, execute Cocotb tests (`running` marker present), AND fail on its specific target checker regex (compile/import failures are rejected as `BUILD_ERROR`).

| Variant | Result | Killed By (Exact Checker) |
| :--- | :---: | :--- |
| `baseline` (clean) | PASS | Clean baseline (                                                        ** TESTS=13 PASS=13 FAIL=0 SKIP=0                                        326310.01           0.98     334159.55  **) |
| `drop_credit` (`MUT_DROP_CREDIT`) | **KILLED** | `pool credit / timeout AssertionError`:                                                         AssertionError: AW handshake timeout addr=0x2000 |
| `trcd_minus1` (`MUT_TRCD_MINUS1`) | **KILLED** | `DFIMonitor tRCD checker`:                                                          +  where ['tRCD(WR) vio b1 c=80: 19<20', 'tRCD(WR) vio b1 c=231: 19<20', 'tRCD(WR)  |
| `kill_refab` (`MUT_KILL_REFAB`) | **KILLED** | `REFab deadline / watchdog AssertionError`:                                                         AssertionError: default/FCFS: 1st REFab missing at tREFI=282 |
| `invert_wstrb` (`MUT_INVERT_WSTRB`) | **KILLED** | `AXI readback data/byte-enable checker`:                                                         AssertionError: RD mismatch addr=0x1000 got=00000000000000000000000000000000 exp=636 |
