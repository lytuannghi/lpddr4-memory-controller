# Gate G4 — Questa 2025.2 UVM 1.2 + SVA Bundle Manifest

- **Simulator:** Siemens QuestaSim-64 `2025.2` (`UVM 1.2`, `QUESTA_UVM-1.2.3`) on EDA Playground (`+UVM_TESTNAME=g2a_test +ntb_random_seed=202604`)
- **Wrapper files (`design.sv` & `testbench.sv`):**
  - `design.sv`:
    ```systemverilog
    `include "dut_part1.sv"
    `include "dut_part2.sv"
    ```
  - `testbench.sv`:
    ```systemverilog
    `include "tb_part1.sv"
    `include "tb_part2.sv"
    ```
- **Exact Byte Sizes & SHA-256 (`scripts/pack_g4_uvm.py`):**
  - `dut_part1.sv` (`69,177` B): `16d0de8cff157c92127d98223bdf386bc4642226198105feb1b37f4d747b0b91`
  - `dut_part2.sv` (`61,652` B): `a178b84dd56df74de9a1f9acad6447f9a6621d68f0508aa7912fe03f990cb93d`
  - `tb_part1.sv` (`61,850` B): `89dd40370b8f98d6f88f39bf936535ed09ffca6ee83687379cc4fd5ca980cd25`
  - `tb_part2.sv` (`39,351` B): `a197069671ce402677435e99c8e03b16e2fced5bf1086ff82b1380ec44d3cfc5`
  - Combined `design.sv` (`130,830` B): `9e2490d082313e708c40ceb3428388e447937be7472ea0e21183eb08d092c8f4`
  - Combined `testbench.sv` (`101,202` B): `658539b3af42fe5f6104bc953eaa8dbc002e0125a840336782b5dcad4b321dca`
- **Runs:**
  1. `reports/dv/g4_questa_pass1.log`: `G4_UVM_PASS`, `0` Errors/Warnings, `sb_pass=79/79`, `sva_fail=0`, `proc_fail=0`, `dram_err=0`, `cov_refab=10`, `cov_refpb=21`, `csr_fwd=1`, `csr_wd=22`, `csr_idle_pre=22`.
  2. `reports/dv/g4_questa_sva_fail.log` (`+define+INJECT_SVA_FAIL`, `cov_merge=EXCLUDE_NEGATIVE`): `232` `[SVA_FAIL][CONCURRENT]` hits, `G4_UVM_FAIL`.
  3. `reports/dv/g4_questa_early_bvalid_fail.log` (`+define+INJECT_EARLY_BVALID`, `cov_merge=EXCLUDE_NEGATIVE`): `7` `UVM_ERROR`s (`[B_BEFORE_W7] 3`, `[B_EARLY_UNEXP] 1`, `[B_STAB] 3`), `G4_UVM_FAIL`.
