# Gate G2a — Mutation Testing Summary (4/4)

Exact same build (`dv/unit/Makefile.g2a`, `POOL_LINES=4, CQ_DEPTH=4`), exact same seed (`RANDOM_SEED=202602`).
Each mutation MUST actually compile, execute Cocotb tests (`running` marker present), AND fail on its specific target checker regex (compile/import failures are rejected as `BUILD_ERROR`).

| Variant | Result | Killed By (Exact Checker) |
| :--- | :---: | :--- |
| `baseline` (clean) | PASS | Clean baseline (                                                        ** TESTS=11 PASS=11 FAIL=0 SKIP=0                                        175250.01           0.72     242519.68  **) |
| `drop_credit` (`MUT_DROP_CREDIT`) | **KILLED** | `pool credit / deadlock timeout checker`:                                                         ** test_g2a_v1.test_aw_missing_w_hazard_and_no_deadlock        FAIL       21550.00   |
| `trcd_minus1` (`MUT_TRCD_MINUS1`) | **KILLED** | `DFIMonitor tRCD checker`:                                                          +  where ['tRCD(WR) vio b0 c=195: 19<20'] = <test_g2a_v1.DFIMonitor object at 0x757 |
| `kill_refab` (`MUT_KILL_REFAB`) | **KILLED** | `REFab deadline checker`:                                                         AssertionError: REF deadline warning asserted under stall! err_status=0x8 |
| `invert_wstrb` (`MUT_INVERT_WSTRB`) | **KILLED** | `AXI readback data/byte-enable checker`:                                                         AssertionError: RD mismatch addr=0x2000 got=00000000000000005555555555555555 exp=555 |
