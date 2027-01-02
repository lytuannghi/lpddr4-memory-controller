# LPDDR4 Memory Controller ASIC

[![Lint and smoke compile](https://github.com/lytuannghi/lpddr4-memory-controller/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/lytuannghi/lpddr4-memory-controller/actions/workflows/ci.yml)
[![License for original code](https://img.shields.io/badge/license-Apache--2.0-2563eb)](LICENSE)

This single-clock controller schedules **64-byte AXI4 transfers across eight LPDDR4 banks**. SystemVerilog/UVM, SVA and cocotb check the Verilog RTL. The routed Sky130A hard macro exposes a DFI-style interface to an external PHY.

[Verification](#design-verification) · [Debug cases](#engineering-case-studies) · [RTL](#rtl-design) · [Layout](#asic-implementation) · [Benchmarks](#performance) · [Quick start](#quick-start) · [Evidence](docs/EVIDENCE.md)

| Evidence | Key result |
|---|---|
| [Verification (v2.0 + v2.1)](reports/dv/g10_coverage_report.md) | **55/55** cocotb tests, **79/79** Questa (`v2.0`), **143/143 × 3 seeds** Verilator UVM (`v2.1`) |
| [Checkers & Formal](reports/dv/g11_w2r_fwd_sby.log) | **5/5** v2.0 mutants, **2/2** UVM fault injections, **G11** `w2r_fwd` BMC + `MUT_W2R_OLDEST` |
| [RTL](rtl/lpddr4_mc_top.v) | 10 modules, 4 shared data slots and 8 bank queues (frozen `v2.0` RTL) |
| [Sky130A](reports/pnr/g6_v2_sta_9corner_summary.md) | **20 MHz** timing met at 9 corners, zero DRC and LVS errors (`v2.0` GDSII) |

**Debug highlight** · An AXI test exposed write starvation under periodic read backpressure. Before the fix, the controller accepted 1,189 reads and zero writes. [See the waveform and the fix](#axi-admission-starvation).

<p align="center">
  <a href="docs/images/layout_01_full_macro_gds.png"><img src="docs/images/layout_01_full_macro_gds.png" width="420" alt="Final Sky130A hard macro rendered from the v2.0 GDSII"></a><br>
  <sub>Layout 1 · Final v2.0 GDSII · 1.768 mm² · Select any figure for full resolution.</sub>
</p>

## Project overview

The controller must keep independent banks busy while preserving data dependencies, AXI response ordering and refresh deadlines. A shared data pool holds the payload once. Each bank queue stores only slot indices.

| Workstream | Tools and methods |
|---|---|
| Digital design | Verilog-2005, AXI4 subset, APB3, DFI-style command and data interface |
| Verification | Questa 2025.2, UVM 1.2, SVA, cocotb, Verilator, SymbiYosys |
| Implementation | Yosys, ABC, OpenLane 2.3.10, OpenROAD, OpenSTA, Magic, KLayout, Netgen, Icarus Verilog |

**Project ownership** · [lytuannghi](https://github.com/lytuannghi) defined the project scope and review criteria, chose to harden v1.0 before adding the v2.0 policies, and reviewed the final results. See [attribution](#attribution-and-license) for the mentor and AI-assisted work.

## Design verification

The `v2.1` upgrade adds a reusable active/passive AXI4 UVM 1.2 agent and per-ID scoreboard ([`v21_uvm_tb.sv`](dv/uvm/v21_uvm_tb.sv)), bounded formal verification of `w2r_fwd` ([`w2r_fwd_formal.sv`](dv/formal/w2r_fwd_formal.sv)), and fixed-denominator observation coverage on top of the frozen `v2.0` RTL.

| `v2.1` Check | Observed result |
|---|---|
| [`v21_uvm_tb.sv`](dv/uvm/v21_uvm_tb.sv) (Verilator 5.055 2-state `UVM_NO_DPI`) | **143/143 × 3 seeds** ([`seed 202604`](reports/dv/g10_verilator_seed202604.log)), replay + diff-seed, plus 2 failing negative checks ([SVA fail](reports/dv/g10_verilator_sva_fail.log), [early BVALID](reports/dv/g10_verilator_early_bvalid_fail.log)) |
| [Observation coverage](reports/dv/g10_coverage_report.md) | **28/28 (100%)** fixed bins across 3 seeds (`429` transactions; `rf_ab`/`rf_pb` count refresh commands; RTL code coverage not measured) |
| [Bounded formal (`depth = 26`)](dv/formal/w2r_fwd_formal.sv) | 2 older writes + 1 read, 1-byte `anyconst` index + full 64-bit masks on `lpddr4_data_pool`: [BMC PASS + 3 covers](reports/dv/g11_w2r_fwd_sby.log), [`MUT_W2R_OLDEST` FAIL](reports/dv/g11_w2r_fwd_mut_sby.log) |

Hosted CI passed on commit `8e96c5c` in [GitHub Actions run 53332485745](https://github.com/lytuannghi/lpddr4-memory-controller/actions/runs/53332485745) (`p4_c4`, 6/6 functional smoke tests: 4 AXI fairness + 2 forwarding; full UVM runs separately).

### Archived `v2.0` verification baseline

The archived [`v2.0` UVM testbench](dv/uvm/g4_uvm_tb.sv) drives directed and constrained-random traffic through a virtual interface. A passive monitor reconstructs AXI handshakes and checks response ordering and read data independently of the [DRAM model](models/lpddr4_dram_model.v).

| `v2.0` Check | Observed result |
|---|---|
| [cocotb and Verilator](reports/dv/g6_g4_full_regression.log) | 51 regression cases and [4 AXI fairness cases](reports/dv/g6_axi_fairness_after.log) passed |
| [Questa UVM and SVA](reports/dv/g6_questa_pass1.log) | 45 writes and 34 reads matched, zero pending, zero assertion failures |
| [Coverage model](dv/uvm/g4_uvm_tb.sv#L361-L366) | 100% of the defined covergroup, including the direction × bank-group cross |
| [Verification plan](reports/dv/g4_critical_bins.md) | 21/21 critical checks met across simulation, formal, workloads and mutations |
| [Checker qualification](reports/dv/g6_g4_mutation_summary.md) | 5/5 targeted mutations detected plus 2/2 separate negative tests |
| [Bounded formal](reports/dv/g6_g4_formal.log) | 4 bounded checks and 4 cover tasks passed, 20 cover hits |

**Coverage scope.** The `v2.0` covergroup samples read/write direction, two bank groups and one row-address bit; the 21 `v2.0` checks have a separate denominator. RTL line and toggle coverage were not measured in `v2.0` or `v2.1`.

> **Note on DV figures below:** Figures DV 1–11 illustrate the archived `v2.0` verification baseline across multiple tools (cocotb/VCD, formal, Questa 2025.2).

<details>
<summary><b>DV 1–3 · UVM architecture, eight-beat bursts and stalled responses</b></summary>

**1. UVM environment** · `g2a_test` drives the interface directly. The monitor sends observations over an analysis port to the scoreboard. The testbench uses no separate driver or sequencer. [Reproduce the UVM checks](docs/REPRODUCE.md#reproduce-the-uvm-checks).

[![DV 1. UVM test, monitor, scoreboard, DRAM responder and SVA checks](docs/images/dv_01_uvm_architecture.png)](docs/images/dv_01_uvm_architecture.png)

**2. Burst traffic** · Four writes precede the first B response. The readback window shows four AR handshakes and two RLAST events.

[![DV 2. AXI4 eight-beat writes and readback](docs/images/dv_02_wave_axi_burst8.png)](docs/images/dv_02_wave_axi_burst8.png)

**3. Backpressure** · The controller holds the payload stable across RREADY and BREADY stalls.

[![DV 3. AXI response payload held across stalls](docs/images/dv_03_wave_backpressure.png)](docs/images/dv_03_wave_backpressure.png)

</details>

<details>
<summary><b>DV 4–6 · Multi-bank commands, per-bank refresh and forwarding waveforms</b></summary>

**4. Scheduling** · In cycles 15616–15664 the controller interleaves precharges, a read, activations and a write across banks 6, 3 and 1.

[![DV 4. Interleaved PRE, RD, ACT and WR commands](docs/images/dv_04_wave_multibank_sched.png)](docs/images/dv_04_wave_multibank_sched.png)

**5. Refresh** · After REFpb on bank 0 at cycle 171, the trace shows a write to bank 7 at 176 and reads from banks 1, 2 and 3 at 206, 214 and 222.

[![DV 5. Other banks continue serving requests during per-bank refresh](docs/images/dv_05_wave_refpb_overlap.png)](docs/images/dv_05_wave_refpb_overlap.png)

**6. Forwarding** · Two masked writes supply the read data. The forwarding pulse occurs at cycle 80.

[![DV 6. WSTRB overlap and forwarded RDATA](docs/images/dv_06_wave_w2r_fwd.png)](docs/images/dv_06_wave_w2r_fwd.png)

</details>

<details>
<summary><b>DV 8–11 · Checker qualification, coverage matrix, mutations and formal witnesses</b></summary>

**8. Fault injection** · A [deliberate assertion failure](reports/dv/g6_questa_sva_fail.log) triggered 232 SVA diagnostics. An [early BVALID](reports/dv/g6_questa_early_bvalid_fail.log) triggered seven UVM errors. Both runs failed as expected and were excluded from positive coverage.

[![DV 8. Passing scoreboard run and two intentionally failing runs](docs/images/dv_08_uvm_sva_negative.png)](docs/images/dv_08_uvm_sva_negative.png)

**9. Verification plan** · Each [matrix row](reports/dv/g4_critical_bins.md) names the evidence behind its result.

[![DV 9. Twenty-one project checks and two negative tests](docs/images/dv_09_coverage_matrix.png)](docs/images/dv_09_coverage_matrix.png)

**10. Mutations** · Tests detected a lost credit, a one-cycle tRCD violation, missing all-bank refresh, inverted write strobes and incorrect byte priority.

[![DV 10. Five injected RTL mutations and their detecting checkers](docs/images/dv_10_mutation_kill_chart.png)](docs/images/dv_10_mutation_kill_chart.png)

**11. Formal witnesses** · Cover traces show a simultaneous allocation and two releases, and a second trace reaches two per-bank refreshes. The [credit harness](dv/formal/v1_credit.sv) disables forwarding. These are bounded results.

[![DV 11. SymbiYosys cover witnesses for credit and per-bank refresh](docs/images/dv_11_formal_cover_vcd.png)](docs/images/dv_11_formal_cover_vcd.png)

</details>

## Engineering case studies

### AXI admission starvation

**Symptom.** When the pool filled and RREADY alternated, the controller continued to accept reads. A continuously asserted write address waited for the entire trace.

**Root cause.** The arbiter toggled its preference every cycle. Each new credit appeared on a read turn. The [fix](rtl/lpddr4_axi_v1_if.v#L338-L342) holds the preference while neither channel can accept a request.

| [Fairness test](dv/unit/test_axi_adm_fairness.py#L96) | [Before](reports/dv/g6_axi_fairness_before.log) | [After](reports/dv/g6_axi_fairness_after.log) |
|---|---:|---:|
| AW / AR accepted, phase 0 | 0 / 1,189 | 138 / 138 |
| Longest AW gap in eligible opportunities | 1,189 | 1 |
| Fairness cases passed | 2/4 | 4/4 |

[![DV 7. Before and after the AXI admission fix under periodic backpressure](docs/images/dv_07_wave_axi_starvation_ab.png)](docs/images/dv_07_wave_axi_starvation_ab.png)

*DV 7 · The test applies the same backpressure pattern to both revisions. The traces cover different numbers of eligible opportunities. The longest gap measures fairness.*

<details>
<summary><b>Three more cases · Write draining, refresh livelock and physical repair</b></summary>

**Write-drain starvation.** New writes could restart draining before an eligible read got its turn. The [scheduler](rtl/lpddr4_scheduler.v) now grants a read turn on all four drain exits when a read is eligible. In the [96-request stress tests](reports/dv/g3b_ab_comparison.md), the high-watermark-one policy with holdoff reduced AR-to-RD wait from 988 to 36 cycles and WLAST-to-WR wait from 1,263 to 23 cycles versus the disabled policy. These figures include the policy change.

**REFpb livelock.** ACT and REFpb share a tRRD timer. Frequent refresh could keep reloading it before ACT became legal. The [CSR check](rtl/lpddr4_apb_csr.v#L130-L140) rejects unsafe periods before configuration lock. [Boundary tests](reports/dv/g3c_cocotb_refpb.log#L61-L62) rejected tREFI values of 736 and 2,160 cycles and confirmed progress at 744 and 2,168 for the respective profiles.

**Post-route electrical repair.** In the [historical G5 implementation](reports/codex_audits/G5_codex_audit.md), splitting distant sinks without their nearby antenna diodes left long wires. A clock-input buffer followed by spatial clustering with diode pairing reduced Liberty slew/cap violations from 150/19 to 44/3 and then 0/0. The [post-AXI-fix build](reports/codex_audits/G6_g5_rerun_codex_audit.md) reached 0/0 after the first repair pass.

</details>

## RTL design

The [architecture specification](spec/LPDDR4_MC_ARCH_SPEC.md) defines one channel and one rank with a logical x32 interface. Eight banks × 32,768 rows × 64 line columns × 64 bytes give a **1 GiB** address space.

[![RTL 1. AXI and APB front ends, shared payload pool, scheduler, timing guard, refresh controller and DFI backend](docs/images/rtl_01_architecture.png)](docs/images/rtl_01_architecture.png)

- **Admission.** Each supported AXI4 INCR burst uses eight 64-bit beats aligned to 64 bytes. The controller reserves a slot at address acceptance, including writes still waiting for data.
- **Scheduling.** The scheduler can pick the oldest eligible request or favor open rows with FR-FCFS. A hit cap limits how long hits can bypass an older miss in the same bank.
- **Forwarding.** A read can bypass DRAM when older writes cover every byte and their data is ready. The newest eligible write supplies each byte. [Compare the measured latency](#performance).

<details>
<summary><b>RTL 2–4 · Explore the hierarchy, read return path and address mapping</b></summary>

**2. Module hierarchy** · The tree shows instance locations in the [top-level RTL](rtl/lpddr4_mc_top.v).

[![RTL 2. Nine child instances, port counts and source locations](docs/images/rtl_02_hierarchy.png)](docs/images/rtl_02_hierarchy.png)

**3. Read return path** · The [DFI backend](rtl/lpddr4_dfi_v1_if.v) writes each valid beat of a pending read into the pool. Only the eighth beat releases its FIFO entry.

[![RTL 3. Yosys read write-enable and FIFO pop logic](docs/images/rtl_03_read_path.png)](docs/images/rtl_03_read_path.png)

**4. Address mapping** · The [mapper](rtl/lpddr4_addr_mapper.v) preserves the byte offset across RoBaCo, RoCoBa and two XOR variants. APB3 configuration locks before traffic and persists across warm reset.

[![RTL 4. Bank and column selection across four mapping modes](docs/images/rtl_04_address_mapper.png)](docs/images/rtl_04_address_mapper.png)

</details>

<details>
<summary><b>RTL 5–8 · Follow admission, hazards, scheduling and refresh</b></summary>

**5. Admission** · The [AXI arbiter](rtl/lpddr4_axi_v1_if.v) holds its turn when no slot is free. For unsupported requests the SLVERR path respects the requested beat count (1–256), including bursts with `AxLEN != 7`.

[![RTL 5. Read and write admission under backpressure](docs/images/rtl_05_axi_arbitration.png)](docs/images/rtl_05_axi_arbitration.png)

**6. Storage** · The [pool](rtl/lpddr4_data_pool.v) tracks transaction age for RAW, WAR, WAW and same-ID ordering. Each [bank queue](rtl/lpddr4_bank_queue.v) holds four 2-bit indices in the `p4_c4` build.

[![RTL 6. Shared data slots, age tracking and per-bank metadata](docs/images/rtl_06_data_pool.png)](docs/images/rtl_06_data_pool.png)

**7. Scheduling** · The [scheduler](rtl/lpddr4_scheduler.v) adds programmable idle-row precharge and write draining in v2.0. Write batches yield to waiting reads.

[![RTL 7. Command selection, bank fairness and write draining](docs/images/rtl_07_scheduler.png)](docs/images/rtl_07_scheduler.png)

**8. Refresh** · Both the [refresh controller](rtl/lpddr4_refresh_ctrl.v) and [timing guard](rtl/lpddr4_timing_guard.v) observe the registered `cmd_fire`. Per-bank refresh can leave other banks available for timing-legal commands.

[![RTL 8. Refresh requests, timing counters and legal commands](docs/images/rtl_08_refresh_timing.png)](docs/images/rtl_08_refresh_timing.png)

</details>

<details>
<summary><b>RTL 9–10 · Inspect byte forwarding and pre-mapping resource counts</b></summary>

**9. Masked writes** · W1 covers bytes 0–47, W2 covers 16–63. The read takes bytes 0–15 from W1 and 16–63 from W2. Compare the [readback waveform](docs/images/dv_06_wave_w2r_fwd.png).

[![RTL 9. Byte selection across overlapping write masks](docs/images/rtl_09_w2r_forwarding.png)](docs/images/rtl_09_w2r_forwarding.png)

**10. Module breakdown** · [Yosys 0.72](reports/pnr/rtl_p4_c4.json) counted **56,166 RTLIL cells** after `proc` and `opt_clean`. These intermediate operators can span multiple bits. Use the [physical results](#asic-implementation) for area and standard-cell counts.

[![RTL 10. RTLIL cells by module before technology mapping](docs/images/rtl_10_resources.png)](docs/images/rtl_10_resources.png)

The [architecture diagrams](scripts/render_rtl_arch.py) illustrate the source logic. Figures 2–4 and 10 use [Yosys data](scripts/render_rtl_yosys.py) with curated layouts. The [elaboration script](scripts/rtl_p4_c4.ys) sets both `POOL_LINES` and `CQ_DEPTH` to 4, overriding the top module's default queue depth of 2.

</details>

## ASIC implementation

OpenLane 2.3.10 mapped the design to `sky130_fd_sc_hd`. The [latest v2.0 run](reports/pnr/g6_v2_sta_9corner_summary.md) uses the [post-fix RTL](reports/pnr/g6_rtl_sha256.txt) at **20 MHz** with a 50 ns clock period.

| Physical result | [v1.0](reports/pnr/g2b_v1_sta_9corner_summary.md) | [v2.0](reports/pnr/g6_v2_sta_9corner_summary.md) |
|---|---:|---:|
| Die area | 1.215 mm² | 1.768 mm² |
| Standard cells | 58,937 | 87,425 |
| Core utilization | 36.01% | 35.34% |
| Estimated power | 11.97 mW | 14.41 mW |
| Worst setup slack | +9.686 ns | +5.827 ns |
| Worst hold slack | +0.169 ns | +0.182 ns |
| Setup and hold TNS across nine corners | 0 | 0 |
| Route, Magic and KLayout DRC errors | 0 | 0 |
| LVS errors, XOR differences and antenna violations | 0 | 0 |

**Electrical limits.** Measured v2.0 cell pins met Liberty slew and capacitance limits at all nine corners. The stricter SDC limits still flag **2,928 slew, 547 capacitance and 907 fanout violations** at `max_ss_100C_1v60`. [Inspect the limits and worst pins](reports/pnr/g6_v2_sta_9corner_summary.md).

<details>
<summary><b>Equivalence, gate-level simulation and electrical checks</b></summary>

Yosys and ABC compared logic at 5,062 matched flip-flop cut points for [RTL vs. synthesis](reports/pnr/g6_lec_rtl_vs_synth_summary.txt) and [RTL vs. post-route](reports/pnr/g6_lec_rtl_vs_postroute_summary.txt). Each comparison included a negative mutation.

Icarus 14.0 passed 47 checks in each of the [zero-delay](reports/gls/g6_gls_zero_delay.log) and [TT cell-delay](reports/gls/g6_gls_sdf_derived_summary.txt) runs. An [intentional timing violation](reports/gls/g6_gls_timing_viol_summary.txt) produced 25 setup diagnostics. Derived SDF covered cell IOPATH delays and SETUP checks with CTS. Interconnect and negative hold timing relied on SPEF-based static timing analysis.

| SDC check at maximum RC, slow process, 100 °C, 1.60 V | Limit | v1.0 | v2.0 |
|---|---:|---:|---:|
| Slew | 0.75 ns | 1,123 | 2,928 |
| Capacitance | 0.20 pF | 307 | 547 |
| Fanout | 10 | 662 | 907 |

The [run index](docs/EVIDENCE.md) separates mapped logic, CTS and physical-only instances.

</details>

<details>
<summary><b>Layout 2–7 · Floorplan, placement, clock tree, power grid and routing</b></summary>

The [layout renderer](scripts/render_g6_layout_views.py) reads GDSII for the opening image and views 6–7. It reads the OpenROAD database for views 2–5 and cross-checks the DEF. [Artifact hashes](reports/pnr/g6_v2_artifacts_sha256.txt) identify the run.

**2. Floorplan** · The 1,324.425 × 1,335.145 µm die contains 482 placement rows and 508 signal pins.

[![Layout 2. Derived floorplan and signal pin locations](docs/images/layout_02_floorplan_derived.png)](docs/images/layout_02_floorplan_derived.png)

**3. Placement** · The post-route database contains 214,795 instances including filler, tap and decap cells.

[![Layout 3. Placement by cell category](docs/images/layout_03_stdcell_placement.png)](docs/images/layout_03_stdcell_placement.png)

**4. Clock tree** · The routed clock network reaches 5,062 flip-flop clock sinks.

[![Layout 4. Clock routing and sink connectivity](docs/images/layout_04_clock_tree.png)](docs/images/layout_04_clock_tree.png)

**5. Power delivery** · VPWR and VGND use 9,213 special-net segments across met1–met5.

[![Layout 5. Power rails and straps](docs/images/layout_05_pdn_specialnets.png)](docs/images/layout_05_pdn_specialnets.png)

**6. Metal routing** · KLayout isolates met2–met4 and via2–via4.

[![Layout 6. Routed metal layers and vias](docs/images/layout_06_detailed_routing.png)](docs/images/layout_06_detailed_routing.png)

**7. Core detail** · A 48 × 36 µm window shows local interconnect, rails, metal traces and vias.

[![Layout 7. Close-up of standard cells and local routing](docs/images/layout_07_zoom_metal_via.png)](docs/images/layout_07_zoom_metal_via.png)

</details>

## Performance

### Isolated forwarding experiment

On a 64-request producer–consumer trace with overlapping reads and writes, forwarding avoided **11 of 32 DRAM reads**. The [A/B test](reports/dv/g6_g3d_ab_comparison.md) changed only `CSR_POLICY_CFG_1[9]` on the same RTL with seed `202603`.

| Metric | Off | On | Reduction |
|---|---:|---:|---:|
| Total cycles | 1,448 | 1,105 | 23.7% |
| Mean request latency in cycles | 103.9 | 75.5 | 27.3% |
| DFI reads | 32 | 21 | 34.4% |

### Controlled `v2.1` A/B benchmarks (`p4_c4`, same `v2.0` RTL)

On identical `p4_c4` traces (`cocotb RANDOM_SEED=202604`, generator default seeds `ai_burst=303`, `cpu_mix=404`, `random_mix=505`, `refresh_and_stall_stress=606` in `models/public_workloads.py`, [`g12_v21_ab_benchmark.md`](reports/dv/g12_v21_ab_benchmark.md)):
- **Isolated Timeout (`T=64` vs `T=0`, `WD=0`, `FWD=0`):** reduces `random_mix` cycles by **−3.7%** (`2,115 -> 2,037`), but increases `ai_burst` (**+20.4%**, `887 -> 1,068`) and `cpu_mix` (**+6.7%**, `1,639 -> 1,749`) with `hit` dropping `36 -> 15` and `22 -> 8`.
- **Equal-Configured `tREFI` (`1440` per bank, synthetic `tRFCab=24`, `tRFCpb=12`):** `REFpb` measured **−3.7%** lower mean latency (`95.3 -> 91.8` cycles), `+2.0%` total cycles (`1,683 -> 1,717`), and `p95` `125 -> 160` (`lat_sorted[int(0.95*(N-1))]`), with `13` `REFpb` vs `1` `REFab` commands issued.

### End-to-end workloads (`v2.0` archived)

The integrated configuration used **2.6% fewer cycles** on `random_mix` but **23.0% more** on `ai_burst`. The latter recorded 23 idle precharges. These results compare multiple policy changes together. The driver waits for same-line write responses before issuing reads, so forwarding never triggers.

<details>
<summary><b>Seven synthetic workloads · Baselines, regressions and refresh budget</b></summary>

| Workload | Baseline cycles | v2.0 cycles | Change |
|---|---:|---:|---:|
| Streaming | 473 | 472 | −0.2% |
| Stride conflict | 2,295 | 2,294 | −1 cycle |
| AI burst | 888 | 1,092 | +23.0% |
| CPU mix | 1,640 | 1,735 | +5.8% |
| Random mix | 2,116 | 2,061 | −2.6% |
| Producer–consumer, writes drained | 2,641 | 3,201 | +21.2% |
| Refresh and stall stress | 2,295 | 1,377 | Different budgets |

The first five workloads and refresh stress use the archived v1.0 FR-FCFS baseline. The drained producer–consumer baseline uses v2.0 with the new policies disabled. The refresh test compares REFab every 180 cycles with REFpb every 180 cycles, so each bank refreshes eight times less often in the second run.

The [full workload report](reports/dv/g4_phase0_v1_v2_comparison.md) includes FCFS, bandwidth and latency. It uses up to three outstanding requests and a **synthetic 100 MHz reference** for bandwidth. The physical macro targets 20 MHz.

</details>

## Quick start

From a full checkout, run this elaboration check with Icarus Verilog in Bash. Success returns exit code 0 without running a simulation.

```bash
iverilog -g2005 -Irtl -s lpddr4_mc_top -tnull \
  -Plpddr4_mc_top.POOL_LINES=4 -Plpddr4_mc_top.CQ_DEPTH=4 rtl/*.v
```

To run the four AXI fairness tests with GNU Make, Verilator, a C++ toolchain and cocotb on Linux, use the following target.

```bash
make -j1 -C dv/unit -f Makefile.axi_fairness POOL_LINES=4 CQ_DEPTH=4
```

[Windows commands and full reproduction guide](docs/REPRODUCE.md) · [Expected test output](reports/dv/g6_axi_fairness_after.log)

[GitHub Actions](.github/workflows/ci.yml) checks repository hygiene, script syntax, RTL lint, smoke compilation, and **6 cocotb functional smoke cases** (4 AXI fairness + 2 forwarding). The full regression, licensed Questa simulations and physical implementation run separately.

## Repository map

| Path | Contents |
|---|---|
| [spec](spec/) | [Architecture and CSR map](spec/LPDDR4_MC_ARCH_SPEC.md) · [Requirement traceability](spec/RTM.md) |
| [rtl](rtl/) | Synthesizable controller, [top module](rtl/lpddr4_mc_top.v) and earlier baseline |
| [dv](dv/) | [UVM](dv/uvm/), [cocotb](dv/unit/), [formal](dv/formal/) and [mutations](dv/mutation/) |
| [models](models/) | DRAM responder and [synthetic workload generator](models/public_workloads.py) |
| [flow](flow/) | [Implementation](flow/openlane2/), [equivalence](flow/syn_lec/) and [GLS](flow/gls/) |
| [scripts](scripts/) | Regression, packaging, analysis and figure generation |
| [reports](reports/) | [Evidence index and gate history](docs/EVIDENCE.md) · [Reproduction guide](docs/REPRODUCE.md) |

## Scope and limitations

This experimental hard macro models a logical x32 LPDDR4 channel. The physical implementation excludes the DDR PHY, PLL, pad ring, SRAM macros and chip wrapper. The 20 MHz result describes the controller core. Device data rates and full protocol compliance remain outside the verification scope. The repository provides scripts, reports and rendered views. Large physical artifacts remain outside Git.

## Attribution and license

Project owner [lytuannghi](https://github.com/lytuannghi) directed the work. Antigravity assisted with RTL, verification and physical implementation. Codex reviewed gate evidence and helped prepare the documentation. [Archived reviews](docs/EVIDENCE.md) describe the AI-assisted workflow.

Phan Xuân Trường supported the earlier DRAMSim3 and gem5 exploration. The RTL benchmarks use public synthetic workloads and exclude private mentor code, traces and system-level measurements.

[Apache License 2.0](LICENSE) applies to the owner's original RTL, verification code, scripts and specifications. Third-party notices remain in effect. PDK files, EDA tools, external work and verification logs fall outside this grant.
