# Gate G4 Rerun Summary (Post-AXI-Arbiter Fix `4b56a4c` / `381c4e6`)

Executed on EDA VM (`/home/student/lpddr4_work`) and Private EDA Playground (Siemens QuestaSim `2025.2`, UVM 1.2 + SVA) using the updated `rtl/lpddr4_axi_v1_if.v` (`4b56a4c`). Historical `G4` evidence (`061da1d`, `reports/codex_audits/G4_codex_audit.md`) remains preserved separately.

| Check | Result | Details / Evidence |
| :--- | :---: | :--- |
| Verilator `-Wall` (6 `POOL/CQ` configs) | **PASS** | `2x2`, `2x4`, `4x2`, `4x4`, `8x2`, `8x4` (`G4_VERILATOR_LINT=PASS`) |
| Icarus `-Wall -g2005 -tnull` | **PASS** | `lpddr4_mc_top`, `lpddr4_dram_model`, `lpddr4_mc_g1_top` (`G4_ICARUS_LINT=PASS`) |
| Yosys Hierarchy & Zero-Latch | **PASS** | `0 $dlatch` (`G4_YOSYS_CHECK=PASS`) |
| SymbiYosys Bounded Formal (`4×2`) | **PASS** | `apb_csr`, `v1_credit` (`cfg_w2r_fwd_en=0`), `v1_refresh`, `v2_refpb`: `8/8` BMC+cover (`20` cover hits) |
| Cocotb Full Regression | **PASS** | **`51/51`** (`g1`: `6/6`, `g2a`: `13/13`, `g3a`: `8/8`, `g3b`: `9/9`, `g3c`: `8/8`, `g3d`: `7/7`) |
| AXI Admission Fairness Regression | **PASS** | **`4/4`** (`reports/dv/g6_axi_fairness_after.log`, `max_gap=1`, vs `FAIL 2/4` on `a81223d` in `g6_axi_fairness_before.log`) |
| Mutation Suite (`SEED=202604`) | **PASS** | **`5/5 KILLED`** (`drop_credit`, `trcd_minus1`, `kill_refab`, `invert_wstrb`, `w2r_oldest`) |
| Public Workloads (`7` workloads, `v2.0`) | **PASS** | `reports/dv/g4_phase0_v1_v2_comparison.md` (`0` diff lines vs `061da1d`; `G3d` `raw_producer_consumer FWD_OFF` shifted `1449 → 1448 cyc`, `FWD_ON` unchanged `1105 cyc`) |
| QuestaSim `2025.2` UVM 1.2 + SVA (Private) | **PASS** | `reports/dv/g6_questa_pass1.log`: `79/79` `G4_UVM_PASS`, `UVM_ERROR=0`, `cg_cov=100.00`, `trace_hash=0xe72787dd` (`b_stall=6`, `r_stall=6`) |
| QuestaSim `2025.2` Negative SVA | **CAUGHT** | `reports/dv/g6_questa_sva_fail.log`: `232` `[SVA_FAIL][CONCURRENT]` lines (`sva_fail=232`, `G4_UVM_FAIL`) |
| QuestaSim `2025.2` Negative UVM | **CAUGHT** | `reports/dv/g6_questa_early_bvalid_fail.log`: `7` `UVM_ERROR`s (`[B_BEFORE_W7]`, `[B_EARLY_UNEXP]`, `[B_STAB]`, `G4_UVM_FAIL`) |
