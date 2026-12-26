# Gate G2a — Attempt 1 (`520a212`) vs Attempt 2 Before/After Summary

Addresses all 4 findings from Codex `FAIL_GATE | G2a attempt 1 | 520a2125cf8dac6f1bbda27c9ce0666cd7e27dc5` (`reports/codex_audits/G2a_codex_audit.md`).

| Finding | Severity | Attempt 1 (`520a212`) | Attempt 2 Fix & Fresh Evidence |
| :--- | :---: | :--- | :--- |
| **`G2a-F1`** (`REQ-V1-REF/POOL`) | HIGH | Refresh livelock with spec-legal `tREFI=270/280` (`12 ACT, 13 REF, 0 RD` in `3200 CK`). No HW check before `CTRL.lock`. | Added closed-form 17-bit `min_trefi_17` pre-lock check in `lpddr4_apb_csr.v` (`CHECK_REF_MIN=1` on `lpddr4_mc_top.v`, `0` default for G1; zero hardcoded `281`). Rejects `tREFI < min_trefi_17` (`STATUS[0]=0`, `ERR_STATUS[0]=1`). Verified in `test_ref_trefi_min_bound_and_progress` (`g2a_cocotb_v1.log`): `default N=282` (rejects `270/280/281`) & `alt N=113` (rejects `112`); `N/N+1` pass `RD+WR` under both `FCFS`/`FR-FCFS` with independent deadline watchdog. |
| **`G2a-F2`** (`REQ-V1-POOL`) | HIGH | Strict `SLVERR`-first launch caused complete starvation of `OKAY` under continuous `SLVERR` (`599 SLVERR, 0 OKAY` RD; `595 B SLVERR, 0 OKAY` WR). | Added bounded 1:1 registered fair arbitration (`b_prefer_good_q`, `r_prefer_good_q`, `+2` FFs) between eligible `OKAY` and `SLVERR` per channel in `lpddr4_axi_v1_if.v`, preserving same-ID bitmaps, handshake stability, and non-interleaved `R`. Verified in `test_slverr_stream_no_starvation` (`g2a_cocotb_v1.log`): both `RD` and `WR` `OKAY` complete while `ID2 SLVERR` stream pumps (`LEN=0`, `LEN=255` + `BREADY`/`RREADY` stalls). |
| **`G2a-F3`** (Deadline & §5 Bins) | HIGH | `v1_refresh.sv` used combo `cmd_fire` and ghost reset to `0` (`<=T` loophole); Cocotb only counted REFs; `cg_axi` lacked critical bins matrix. | Upgraded `v1_refresh.sv` to real 1-stage registered `cmd_fire` pipeline (`D-2` reload) with tight ghost reset to `1` (`!(cmd_fire && REFab) -> cycles_since_ref < P_TREFI`, `BMC=42, cover=62`, `g2a_formal_refresh.log`). Added independent `DFIRefreshWatchdog` inside `DFIMonitor` (`R`/`B`/missing-`W` stalls, `refab_cnt=8, max_gap=166/180`, negative `+1 CK` & silence self-test PASS). Built `reports/dv/g2a_critical_bins.md` via `scripts/gen_g2a_critical_bins.py`: **`21/21` critical reachable bins HIT**. |
| **`G2a-F4`** (DV/Repro Quality) | MEDIUM | UVM checked `B` only at handshake (missed same-cycle `W7+BVALID`); mutation regex matched test name `deadlock`; default `CQ=2`; workloads had `REFab=stall=0`; `pack_g2a_uvm.py` hashed LF while writing CRLF; spec conflated lint warnings. | `g2a_uvm_tb.sv`: added `OBS_B_FIRST` (`w7_cyc < b_first_cyc`), expanded `trace_hash`, added `+define+INJECT_EARLY_BVALID` (`g2a_questa_early_bvalid_fail.log` caught `B_BEFORE_W7` `cyc=169, w7_cyc=169` + `B_STAB`). `run_g2a_mutations.sh`: default `CQ=4`, strict `AssertionError:` filter (`4/4 KILLED`). `run_g2a_dv.sh` & `Makefile.g2a`: default `CQ=4` + targeted `g2a_cocotb_p4c2_antideadlock.log` PASS. `g2a_v1_workloads.md`: added `random_mix` (`FR-FCFS +33.0%` BW, p95 `164->112`) & `refresh_and_stall_stress` (`REFab=13, Ref Stall Cyc=299, AXI Stall Cyc=54/59`). `pack_g2a_uvm.py`: strict LF + hashes actual on-disk bytes (`96,112 B` / `88,622 B`). `spec/LPDDR4_MC_ARCH_SPEC.md` §7: separated Verilator `0` warnings vs Icarus `68` `@*` sensitivity warnings. |

## Freshly Re-Bound Evidence Summary (Attempt 2 Build)

- **G1 Regression (`scripts/run_g1_tests.sh`):** 5/5 PASS (`G1_LINT`, `G1_YOSYS_CHECK`, `G1_FORMAL_MAPPER`, `G1_FORMAL_CSR`, `G1_COCOTB_E2E`).
- **G2a Lint (`scripts/run_g2a_lint.sh`):** Verilator `-Wall` 6/6 (`0` warnings), Icarus (`0` errors, `68` benign `@*` warnings), Yosys (`0 $dlatch`).
- **Formal (`bitwuzla`):** `v1_credit` PASS (`depth=7`, 6 covers), `v1_refresh` PASS (pipelined `cmd_fire` abstract envelope, `BMC=42`, `cover=62`, 3 covers).
- **Cocotb (`Verilator`, `SEED=202602`):** `p4_c4` `TESTS=13 PASS=13 FAIL=0` + `p4_c2` anti-deadlock PASS.
- **Mutations (`p4_c4`, strict `AssertionError:` filter):** `4/4 KILLED` (`drop_credit`, `trcd_minus1`, `kill_refab`, `invert_wstrb`).
- **Siemens Questa 2025.2 (`UVM 1.2 + SVA`, EDA Playground):**
  - `design.sv`: `96,112 B` LF, `sha256=bc29430a73ca977807f833c5093d9b85e5edc7d25393a77f81f18d39bf31b775`
  - `testbench.sv`: `88,622 B` LF, `sha256=9d1d330fdd715614853d462254445706013a451ce3ecc190660347f44964d4b3`
  - `PASS1` & `PASS2_REPLAY`: `G2A_UVM_PASS`, identical `trace_hash=0x03b7df0d`, `sb_pass=42/42`, `sva_fail=0, proc_fail=0, uvm_err=0, b_stall=6, r_stall=6, cg_cov=100.00`.
  - `SVA_FAIL`: `112/112` `[SVA_FAIL][CONCURRENT]`, `G2A_UVM_FAIL` (`cov_merge=EXCLUDE_NEGATIVE`).
  - `EARLY_BVALID_FAIL`: `B_BEFORE_W7` (`2` errors, `cyc=169, w7_cyc=169`) + `B_STAB` (`1`), `G2A_UVM_FAIL` (`cov_merge=EXCLUDE_NEGATIVE`).
- **Sky130A (`50 MHz / 20.0 ns` trial, `g2a_trial_v5`):**
  - Locked `p4_c4` delta (`v4 -> v5`): synth cells `26,678 -> 27,549` (`+871`), FFs `4,526 -> 4,528` (`+2`), stdcells `49,541 -> 50,100`, die area `1,045,830 -> 1,055,350 µm²`, util `37.70% -> 37.47%`, TT setup WS `+6.33824 -> +4.85582 ns` (due to combinational `min_trefi_17` pre-lock check; still generous TT margin!), TT hold WS `+0.306707 -> +0.300683 ns`, GRT WL `2,794,500 -> 2,753,865 µm`, GRT overflow `0 (0/0/0)`.
  - 6/6 Yosys synths freshly re-run on Attempt 2 RTL; other 5 exploratory OpenLane rows explicitly marked Attempt 1 baseline (`520a212 / g2a_trial_v4`).
