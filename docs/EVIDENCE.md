# Verification and implementation evidence

[Project overview](../README.md) · [Reproduction guide](REPRODUCE.md) · [Requirement traceability](../spec/RTM.md)

## Which run backs the README?

The latest hardware results use [RTL `4b56a4c`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/4b56a4c), IP version `0x0002_0004`, four shared slots and four queue entries per bank. Check the [11-file source manifest](../reports/pnr/g6_rtl_sha256.txt) before comparing runs. Each linked commit identifies the checkpoint under review. Documentation and archived results can land after the RTL revision.

| Question | Evidence |
|---|---|
| Did the AXI arbitration fix restore progress? | [Before](../reports/dv/g6_axi_fairness_before.log) · [After](../reports/dv/g6_axi_fairness_after.log) · [Testbench](../dv/unit/test_axi_adm_fairness.py) |
| What did the integrated regression exercise? | [Summary](../reports/dv/g6_g4_rerun_summary.md) · [51 cocotb cases](../reports/dv/g6_g4_full_regression.log) · [Formal](../reports/dv/g6_g4_formal.log) · [Mutations](../reports/dv/g6_g4_mutation_summary.md) |
| What did Questa check? | [Bundle hashes](../reports/dv/g6_uvm_compact_sha256.txt) · [Passing run](../reports/dv/g6_questa_pass1.log) · [Injected SVA failure](../reports/dv/g6_questa_sva_fail.log) · [Early BVALID](../reports/dv/g6_questa_early_bvalid_fail.log) |
| What did `v2.1` UVM & Coverage check? | [`v21_uvm_tb.sv`](../dv/uvm/v21_uvm_tb.sv) · [G10 coverage (28/28)](../reports/dv/g10_coverage_report.md) · [G10 hashes](../reports/dv/g10_v21_uvm_compact_sha256.txt) · [Seed 202604](../reports/dv/g10_verilator_seed202604.log) · [Neg SVA](../reports/dv/g10_verilator_sva_fail.log) · [Neg BVALID](../reports/dv/g10_verilator_early_bvalid_fail.log) |
| What did `v2.1` Formal `w2r_fwd` check? | [Harness](../dv/formal/w2r_fwd_formal.sv) · [BMC+Cover log](../reports/dv/g11_w2r_fwd_sby.log) · [`MUT_W2R_OLDEST` log](../reports/dv/g11_w2r_fwd_mut_sby.log) |
| Which results support performance claims? | [Controlled `v2.1` A/B](../reports/dv/g12_v21_ab_benchmark.md) · [Integrated `v2.0` workloads](../reports/dv/g4_phase0_v1_v2_comparison.md) · [Isolated forwarding rerun](../reports/dv/g6_g3d_ab_comparison.md) |
| What passed physical checks? | [Nine corners](../reports/pnr/g6_v2_sta_9corner_summary.md) · [Liberty limits](../reports/pnr/g6_v2_liberty_9corner.txt) · [Run metrics](../reports/pnr/g6_v2_metrics.json) · [Artifact hashes](../reports/pnr/g6_v2_artifacts_sha256.txt) |
| Which netlists match the RTL? | [Synthesis](../reports/pnr/g6_lec_rtl_vs_synth_summary.txt) · [Post-route](../reports/pnr/g6_lec_rtl_vs_postroute_summary.txt) |
| Which timing effects were simulated? | [Zero delay](../reports/gls/g6_gls_zero_delay.log) · [Derived SDF](../reports/gls/g6_sdf_derived_meta.txt) · [Cell delays](../reports/gls/g6_gls_sdf_derived_summary.txt) · [Injected setup violation](../reports/gls/g6_gls_timing_viol_summary.txt) |

## Gate history

G0–G6 are internal project milestones. The audit links record AI-assisted engineering reviews. Use the simulation and EDA reports for measured results. G4 and G5 precede the AXI fix. The reruns below supersede them for the current RTL.

| Milestone | Scope and records |
|---|---|
| **G0**<br>[`5bcb1d3`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/5bcb1d3e0f626465a5521c777eef51423c4546da) | Environment and SDF pilot<br>[Audit](../reports/codex_audits/G0_codex_audit.md) · [Pilot results](../reports/pnr/g0_pilot_summary.md) |
| **G1**<br>[`ca25fb2`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/ca25fb2f867cbbc4badcad86ac60c6104894a053) | RTL baseline and mapper checks<br>[Audit](../reports/codex_audits/G1_codex_audit.md) · [End-to-end log](../reports/dv/g1_cocotb_e2e.log) |
| **G2a**<br>[`df7c399`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/df7c3995e125ef8f0f2dd41701204c7c83509420) | Scheduling, hazards and UVM<br>[Audit](../reports/codex_audits/G2a_codex_audit.md) · [Verification matrix](../reports/dv/g2a_critical_bins.md) |
| **G2b**<br>[`d81d00a`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/d81d00a967629edd19415f871b523843566b5453) | Sky130A v1.0 hard macro<br>[Audit](../reports/codex_audits/G2b_codex_audit.md) · [STA](../reports/pnr/g2b_v1_sta_9corner_summary.md) |
| **G3a**<br>[`20f2232`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/20f2232d55d5531b33935942cfe8817a589f618f) | Idle precharge<br>[Audit](../reports/codex_audits/G3a_codex_audit.md) · [Comparison](../reports/dv/g3a_ab_comparison.md) |
| **G3b**<br>[`0f95bd7`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/0f95bd70f71e09b4adec71991d7aeb7caa44663e) | Write draining<br>[Audit](../reports/codex_audits/G3b_codex_audit.md) · [Comparison](../reports/dv/g3b_ab_comparison.md) |
| **G3c**<br>[`442e3b4`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/442e3b45c814f9bed1d0e00005aa1824bec318f6) | Per-bank refresh<br>[Audit](../reports/codex_audits/G3c_codex_audit.md) · [Comparison](../reports/dv/g3c_ab_comparison.md) |
| **G3d**<br>[`7419ea6`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/7419ea6916718a904b694bd28453bfbb9a8e3dd7) | Forwarding and mutant 5<br>[Audit](../reports/codex_audits/G3d_codex_audit.md) · [Comparison](../reports/dv/g3d_ab_comparison.md) |
| **G4**<br>[`061da1d`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/061da1dd9cb602e5e64f020924233d5cda0c25a0) | First integrated v2.0 regression<br>[Audit](../reports/codex_audits/G4_codex_audit.md) · [Mutations](../reports/dv/g4_mutation_summary.md) · [Benchmarks](../reports/dv/g4_phase0_v1_v2_comparison.md) |
| **G5**<br>[`cad0c62`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/cad0c625c5bbe6ebc78e85039f1b172be24d2d9e) | First v2.0 implementation<br>[Audit](../reports/codex_audits/G5_codex_audit.md) · [STA](../reports/pnr/g5_v2_sta_9corner_summary.md) · [Equivalence](../reports/pnr/g5_lec_rtl_vs_postroute_summary.txt) |
| **G6**<br>[`267a49c`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/267a49cdc656b391012e0ae0a78db0252bbbaa56) | Initial clean checkout<br>[Audit](../reports/codex_audits/G6_codex_audit.md) · [Traceability](../spec/RTM.md) · [Specification](../spec/LPDDR4_MC_ARCH_SPEC.md) |
| **G6-Fix**<br>[`381c4e6`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/381c4e69d267917124f53dcd123d562376e1d228) | AXI admission and script guards<br>[Audit](../reports/codex_audits/G6_items1_3_codex_review.md) · [Before](../reports/dv/g6_axi_fairness_before.log) · [After](../reports/dv/g6_axi_fairness_after.log) · [Negative tests](../reports/dv/g6_script_neg_test.log) |
| **G4-Rerun**<br>[`c5ad748`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/c5ad7485e38b29bbf23744b0da602e7861810049) | Post-fix regression and Questa<br>[Audit](../reports/codex_audits/G6_g4_rerun_codex_audit.md) · [Results](../reports/dv/g6_g4_rerun_summary.md) · [Matrix](../reports/dv/g4_critical_bins.md) · [Questa](../reports/dv/g6_questa_pass1.log) |
| **G5-Rerun**<br>[`6439ffd`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/6439ffdfb7f054d7749bc36793e2ca981f019337) | Post-fix hard macro<br>[Audit](../reports/codex_audits/G6_g5_rerun_codex_audit.md) · [STA](../reports/pnr/g6_v2_sta_9corner_summary.md) · [Equivalence](../reports/pnr/g6_lec_rtl_vs_postroute_summary.txt) · [GLS](../reports/gls/g6_gls_sdf_derived_summary.txt) |
| **G6-Final**<br>[`ad31985`](https://github.com/lytuannghi/lpddr4-memory-controller/commit/ad319856000205eae2e57dc83de17348f6de9a71) | Final clean checkout (`v2.0`)<br>[Audit](../reports/codex_audits/G6_final_codex_audit.md) · [Replay](../reports/dv/g6_clean_checkout_repro.log) · [Public safety](../reports/dv/g6_public_safety_audit.log) |
| **G7** (`v2.1`) | CI `p4_c4` unification + Cocotb/Icarus `4/4` fairness + `2/2` forwarding smoke<br>[Audit](../reports/codex_audits/G7_codex_audit.md) · [VM CI smoke](../reports/dv/g7_ci_smoke_vm.log) |
| **G8** (`v2.1`) | Reusable AXI4 UVM 1.2 agent + per-ID scoreboard (Verilator 5.055 2-state `UVM_NO_DPI`)<br>[Audit](../reports/codex_audits/G8_codex_audit.md) · [Hashes](../reports/dv/g8_v21_uvm_compact_sha256.txt) · [Pass1](../reports/dv/g8_verilator_pass1.log) |
| **G9** (`v2.1`) | Concurrent 4-outstanding + `AW/W` skew + random stalls + non-blocking `AR(Y)` + fail-closed checker<br>[Audit](../reports/codex_audits/G9_codex_audit.md) · [Hashes](../reports/dv/g9_v21_uvm_compact_sha256.txt) · [Seed 202604](../reports/dv/g9_verilator_seed202604_run1.log) |
| **G10** (`v2.1`) | Fixed 28-bin observation coverage (`28/28` across 3 seeds, `143/143` each; `rf_ab`/`rf_pb` cmd counts)<br>[Audit](../reports/codex_audits/G10_codex_audit.md) · [Coverage](../reports/dv/g10_coverage_report.md) · [Hashes](../reports/dv/g10_v21_uvm_compact_sha256.txt) |
| **G11** (`v2.1`) | Formal 1-byte `anyconst` `w2r_fwd` (`BMC` PASS, 3 covers, `MUT_W2R_OLDEST` FAIL)<br>[Audit](../reports/codex_audits/G11_codex_audit.md) · [SBY](../reports/dv/g11_w2r_fwd_sby.log) · [Mutant](../reports/dv/g11_w2r_fwd_mut_sby.log) |
| **G12** (`v2.1`) | Controlled A/B benchmarks (`p4_c4`) + reproducible UVM runner + docs sync<br>[A/B report](../reports/dv/g12_v21_ab_benchmark.md) · [A/B log](../reports/dv/g12_v21_ab_bench.log) |

## Reading the physical reports

The original v1.0 macro used `r9_ant0`. The first v2.0 implementation used `g5_v2_p4c4_20mhz_drv1`. The post-fix v2.0 implementation used **`g6_v2_p4c4_20mhz_drv0`**. Its first DRV repair pass met the measured Liberty pin limits. The earlier run needed the second pass described in the [G5 audit](../reports/codex_audits/G5_codex_audit.md).

| Count or estimate | v1.0 | Post-fix v2.0 |
|---|---:|---:|
| OpenLane standard cells, including taps and diodes | 58,937 | 87,425 |
| Post-route instances | 146,158 | 214,795 |
| Logic and CTS | 38,392 | 57,043 |
| Antenna diodes | 3,703 | 5,940 |
| Decap, fill and tap | 104,063 | 151,812 |
| Estimated frequency from worst setup slack | 24.81 MHz | 22.64 MHz |
| RTL vs. netlist FF cut points matched | 4,524 | 5,062 |
| Functional checks per positive GLS mode | 33 | 47 |

Both implementations targeted 20 MHz. The frequency estimates come from slack at that target. The separate [Yosys module breakdown](../reports/pnr/rtl_p4_c4.json) counts RTLIL cells before mapping. The older [G6 Yosys check](../reports/pnr/g6_g4_yosys_check.log) uses the default queue depth of two and serves as a structural check only.

[Back to the README](../README.md)
