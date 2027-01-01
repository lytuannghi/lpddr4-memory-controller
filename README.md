# LPDDR4 Digital Memory Controller ASIC (`v1.0` & `v2.0`, RTL → GDSII on Sky130A)

> **Experimental Open-Source Digital Hard Macro (`sky130A`, `20.0 MHz / 50.0 ns`)** — Synthesizable Verilog-2005 RTL (`IP_VERSION = 32'h0002_0004`, `POOL_LINES=4, CQ_DEPTH=4`), formal verification (SymbiYosys + Yosys/ABC CEC), Cocotb/Verilator + Siemens Questa 2025.2 UVM 1.2/SVA, 5/5 mutation testing, OpenLane `2.3.10` RTL-to-GDSII, 9-corner post-RCX STA, and 3-mode gate-level simulation.

<p align="center">
  <a href="docs/images/layout_01_full_macro_gds.png">
    <img src="docs/images/layout_01_full_macro_gds.png" alt="Full Hard Macro GDSII Layout on Sky130A" width="720">
  </a>
  <br>
  <em><b>1. Full Hard Macro GDSII</b> — Sky130A (<code>1324.425 × 1335.145 µm</code>, <code>1,768,300 µm²</code>, <code>0</code> DRC/LVS/XOR/Antenna). Click image for full resolution.</em>
</p>

---

## 1. RTL Design & Microarchitecture (10 Figures)

A legal AXI4 request transfers one 64-byte line in eight 64-bit beats. The controller reserves one of four shared data slots and queues its index at the target bank. The scheduler selects a timing-legal command, while the DFI-style interface streams data directly to or from the pool.

[![1. Controller architecture with AXI4, APB3, four shared data slots, eight bank queues and a DFI-style interface](docs/images/rtl_01_architecture.png)](docs/images/rtl_01_architecture.png)

**1. Top-level architecture** · [Ten synthesizable modules](rtl/lpddr4_mc_top.v) in the `p4_c4` configuration. Select any figure for the full-resolution image.

<details>
<summary><b>2–4 · Explore the Yosys hierarchy, read return path and address mapper</b></summary>

**2. Module hierarchy** · Each child shows its instance name, port count and source line in [the top module](rtl/lpddr4_mc_top.v).

[![2. Yosys module hierarchy with nine children under lpddr4_mc_top](docs/images/rtl_02_hierarchy.png)](docs/images/rtl_02_hierarchy.png)

**3. Elaborated read return path** · These two cones from the [DFI-style interface](rtl/lpddr4_dfi_v1_if.v) show how each valid beat updates the pool. Only the eighth valid beat pops a pending read.

[![3. Netlist logic for the pool write enable and read FIFO pop](docs/images/rtl_03_read_path.png)](docs/images/rtl_03_read_path.png)

**4. Address mapper** · The [four mapping modes](rtl/lpddr4_addr_mapper.v) preserve the byte offset. The two XOR modes fold different row bits into the bank index.

[![4. Decoded bank and column selection for RoBaCo, RoCoBa and two XOR modes](docs/images/rtl_04_address_mapper.png)](docs/images/rtl_04_address_mapper.png)

</details>

<details>
<summary><b>5–8 · Follow a transaction through arbitration, storage, scheduling and refresh</b></summary>

**5. AXI4 admission** · The [arbiter](rtl/lpddr4_axi_v1_if.v) holds its turn while the pool is full. The [before/after waveform](docs/images/dv_07_wave_axi_starvation_ab.png) shows how this restores write progress under periodic backpressure.

[![5. AXI4 read and write arbitration with credit checks and registered preference](docs/images/rtl_05_axi_arbitration.png)](docs/images/rtl_05_axi_arbitration.png)

**6. Shared pool and hazard checks** · The [pool](rtl/lpddr4_data_pool.v) tracks transaction age. Each [bank queue](rtl/lpddr4_bank_queue.v) stores up to four 2-bit slot indices, with payloads held centrally.

[![6. Four shared slots, RAW, WAR and WAW hazard checks and eight bank queues](docs/images/rtl_06_data_pool.png)](docs/images/rtl_06_data_pool.png)

**7. Command scheduling** · Compare FCFS and FR-FCFS in the [scheduler](rtl/lpddr4_scheduler.v) and follow the resulting commands in a [multi-bank trace](docs/images/dv_04_wave_multibank_sched.png).

[![7. Command priority, intra-bank hit cap, idle precharge and write draining](docs/images/rtl_07_scheduler.png)](docs/images/rtl_07_scheduler.png)

**8. Refresh and timing** · The [refresh controller](rtl/lpddr4_refresh_ctrl.v) and [timing guard](rtl/lpddr4_timing_guard.v) both observe registered command issue. The [REFpb waveform](docs/images/dv_05_wave_refpb_overlap.png) shows traffic continuing on other banks.

[![8. Refresh deadlines, per-bank and global timing counters and legality signals](docs/images/rtl_08_refresh_timing.png)](docs/images/rtl_08_refresh_timing.png)

</details>

**9. Byte-accurate write-to-read forwarding** · Two masked writes cover one line. The read takes bytes 0–15 from W1 and bytes 16–63 from W2, the newer write. Compare the [merge logic](rtl/lpddr4_data_pool.v) with the [simulated readback](docs/images/dv_06_wave_w2r_fwd.png).

[![9. Overlapping write masks and newest older write selection for each byte](docs/images/rtl_09_w2r_forwarding.png)](docs/images/rtl_09_w2r_forwarding.png)

<details>
<summary><b>10 · Inspect the RTLIL cell breakdown and reproduce all ten figures</b></summary>

**10. RTLIL cells by module** · [Yosys 0.72](reports/pnr/rtl_p4_c4.json) counted **56,166** cells after `proc` and `opt_clean` with `POOL_LINES=4` and `CQ_DEPTH=4`. These counts describe the intermediate representation before technology mapping. A single cell can operate on many bits. See §5.2 for physical area and standard-cell results.

[![10. Pre-mapping Yosys RTLIL cell counts for all ten modules](docs/images/rtl_10_resources.png)](docs/images/rtl_10_resources.png)

Figures 1 and 5–9 are [annotated diagrams based on the RTL](scripts/render_rtl_arch.py). Figures 2–4 and 10 use [Yosys JSON and statistics](scripts/render_rtl_yosys.py) with curated layouts. The [Yosys script](scripts/rtl_p4_c4.ys) explicitly overrides the default queue depth of two.

Run from the repository root with Python 3.10+, Pillow, DejaVu fonts on Linux or Arial and Consolas on Windows, and `yosys` or `yowasp-yosys` on PATH. The published run used `yowasp-yosys==0.72.0.0.post1310`.

```sh
python scripts/render_rtl_yosys.py
python scripts/render_rtl_arch.py
```

The first script verifies the [G6 RTL hashes](reports/pnr/g6_rtl_sha256.txt), checks both elaborated parameters and runs the structural and latch checks. Intermediate files stay in `build/rtl_gallery/`.

</details>

- **Logical `x32` Lockstep Memory Geometry:** `1` channel, `1` rank, `8` banks × `32,768` rows × `64` line-cols × `64 B/line` = `1 GiB` (`addr[29:0]`).
- **`v1.0` Features (`d81d00a`):** 4 bijective address mappers (`RoBaCo`, `RoCoBa`, `RoBaCo-XOR`, `RoBaCo-XOR1`), APB3 lockable CSRs with warm-reset retention, Shared Data Pool (`p4_c4`: `POOL_LINES=4, CQ_DEPTH=4`; note `lpddr4_mc_top.v` parameter default is `CQ_DEPTH=2`, overridden to `4` in all `p4_c4` DV and OpenLane sign-off builds) + global `RAW/WAR/WAW` serialization from `ACCEPT` (including incomplete `AW`), `1–256` beat `SLVERR` handling when `AWLEN`/`ARLEN != 7` (legal transfers are fixed `8×64`-bit), `FCFS` / `FR-FCFS` with `hit_cap` fairness, `REFab` hard deadline + closed-form `min_tREFI` pre-lock check.
- **`v2.0` Features (`0x0002_0004`):**
  1. **G3a — Programmable Idle-Row Precharge Timeout `T`** (`CSR_POLICY_CFG_0=0x01C`, `CSR_PERF_IDLE_PRE_CNT=0x060`).
  2. **G3b — Write-Drain Threshold + `idle_drain`** (`CSR_POLICY_CFG_1=0x020`, `CSR_PERF_WR_DRAIN_CNT=0x064`) with `rd_turn_q` anti-starvation.
  3. **G3c — Per-Bank Refresh `REFpb`** (`CSR_REF_CFG_1=0x024`, `CSR_PERF_REFPB_CNT=0x068`) with `min_pb_period_17` anti-livelock.
  4. **G3d — Byte-Accurate W2R Forwarding** (`CSR_POLICY_CFG_1[9]`, `CSR_PERF_W2R_FWD_CNT=0x06C`) selecting newest-older-write per byte, with safe fallback on incomplete older `WR` or partial union.

---

## 2. Design Verification (DV) Gallery (11 Figures)

Generated from real simulation VCD traces (Verilator `VERILATOR_TRACE=1`, pre-posedge sampled), Siemens QuestaSim `2025.2` UVM 1.2 + SVA logs, SymbiYosys formal cover VCD witnesses, and signed-off `v2.0` (`IP_VERSION=0x0002_0004`) matrices via the [DV rendering script](scripts/render_g6_dv_views.py). Separate metrics are reported for Questa functional covergroup `cg_cov` (`100.00%` across `cp_dir`/`cp_bank`/`cp_row`), functional critical reachable scenario bins (`21/21` HIT in [`g4_critical_bins.md`](reports/dv/g4_critical_bins.md)), and negative fault-injection checks (`2/2` caught, `cov_merge=EXCLUDE_NEGATIVE`); coverage is scenario/bin-based rather than full RTL line/toggle closure.

<p align="center">
  <a href="docs/images/dv_01_uvm_architecture.png">
    <img src="docs/images/dv_01_uvm_architecture.png" alt="UVM 1.2 and SVA Verification Architecture" width="760">
  </a>
  <br>
  <em><b>1. UVM 1.2 + SVA Architecture</b> — Class-accurate diagram of <a href="dv/uvm/g4_uvm_tb.sv"><code>dv/uvm/g4_uvm_tb.sv</code></a> (<code>g2a_test</code> direct <code>virtual g2a_if</code> stimulus, <code>g2a_monitor</code> <code>mon.ap</code> &rarr; <code>g2a_scoreboard</code> <code>sb.imp</code> with embedded <code>mem_bytes</code> + <code>cg_axi</code>, plus <code>lpddr4_dram_model</code> and <code>lpddr4_dfi_sva</code>).</em>
</p>

<table>
  <tr>
    <td width="50%" align="center">
      <a href="docs/images/dv_02_wave_axi_burst8.png"><img src="docs/images/dv_02_wave_axi_burst8.png" alt="AXI4 Burst-8 Write and Readback Waveform" width="100%"></a><br>
      <b>2. AXI4 Burst-8 WR + RD (Real VCD Excerpt)</b><br>
      <sub>4&times;8-beat <code>AW/W</code> + 1st <code>B</code> (<code>CK 48..104</code>) and 4&times;<code>AR</code> + 2 <code>RLAST</code> readback bursts (<code>CK 123..183</code>).</sub>
    </td>
    <td width="50%" align="center">
      <a href="docs/images/dv_03_wave_backpressure.png"><img src="docs/images/dv_03_wave_backpressure.png" alt="AXI4 R and B Backpressure Stall and Release Waveform" width="100%"></a><br>
      <b>3. AXI4 <code>R</code> &amp; <code>B</code> Backpressure (Real VCD)</b><br>
      <sub><code>rvalid=1</code>/<code>bvalid=1</code> hold payload stable while <code>rready=0</code> (<code>CK 510..532</code>) and <code>bready=0</code> (<code>CK 945..966</code>) until release.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <a href="docs/images/dv_04_wave_multibank_sched.png"><img src="docs/images/dv_04_wave_multibank_sched.png" alt="Multi-Bank DFI Scheduling Waveform" width="100%"></a><br>
      <b>4. Multi-Bank DFI Scheduling (Real VCD)</b><br>
      <sub><code>CK 15616..15664</code>: interleaved <code>PRE B6</code>, <code>RD B1</code>, <code>PRE B3</code>, <code>ACT B6</code>, <code>ACT B3</code>, and <code>WR B6</code> across banks.</sub>
    </td>
    <td width="50%" align="center">
      <a href="docs/images/dv_05_wave_refpb_overlap.png"><img src="docs/images/dv_05_wave_refpb_overlap.png" alt="Per-Bank Refresh Overlap Waveform" width="100%"></a><br>
      <b>5. <code>REFpb</code> Active-Bank Overlap (Real VCD)</b><br>
      <sub><code>CK 166..226</code>: <code>REFPB B0</code> (<code>CK 171</code>) overlaps <code>WR B7</code> (<code>CK 176</code>) and <code>RD B1/2/3</code> (<code>CK 206/214/222</code>), <code>dram_proto_err=0</code>.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <a href="docs/images/dv_06_wave_w2r_fwd.png"><img src="docs/images/dv_06_wave_w2r_fwd.png" alt="Byte-Accurate W2R Forwarding Waveform" width="100%"></a><br>
      <b>6. W2R Forwarding Partial Masks (Real VCD)</b><br>
      <sub><code>CK 48..92</code>: overlapping partial <code>WSTRB</code> writes merge into forwarded <code>RDATA</code> (fwd pulse at <code>CK 80</code>).</sub>
    </td>
    <td width="50%" align="center">
      <a href="docs/images/dv_07_wave_axi_starvation_ab.png"><img src="docs/images/dv_07_wave_axi_starvation_ab.png" alt="AXI Admission Starvation Before vs After Waveform" width="100%"></a><br>
      <b>7. AXI Starvation A/B (Real VCD, Same Stimulus)</b><br>
      <sub><code>a81223d</code> (<code>0 AW / 1189 AR</code>) vs <code>4b56a4c</code> (<code>138 AW / 138 AR</code>, <code>max_gap=1</code> eligible opp) under alt <code>RREADY</code> (<a href="reports/dv/g6_axi_fairness_after.log">log</a>).</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <a href="docs/images/dv_08_uvm_sva_negative.png"><img src="docs/images/dv_08_uvm_sva_negative.png" alt="Questa UVM 1.2 and SVA Negative Fault-Injection" width="100%"></a><br>
      <b>8. UVM Scoreboard &amp; Negative Qualification</b><br>
      <sub>Questa <code>2025.2</code>: pass <code>79/79</code> (<code>cg_cov=100%</code>, <a href="reports/dv/g6_questa_pass1.log">pass</a>) vs isolated injections: <code>232</code> SVA (<a href="reports/dv/g6_questa_sva_fail.log">sva</a>) &amp; <code>7</code> UVM (<a href="reports/dv/g6_questa_early_bvalid_fail.log">early-B</a>).</sub>
    </td>
    <td width="50%" align="center">
      <a href="docs/images/dv_09_coverage_matrix.png"><img src="docs/images/dv_09_coverage_matrix.png" alt="21/21 Critical Reachable Scenario Bins Matrix" width="100%"></a><br>
      <b>9. Critical Scenario Bins (<code>21/21</code> + <code>2/2</code> Neg)</b><br>
      <sub>Full <a href="reports/dv/g4_critical_bins.md">matrix</a>: <code>21/21</code> functional reachable scenario bins HIT; <code>2/2</code> negative checks excluded.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <a href="docs/images/dv_10_mutation_kill_chart.png"><img src="docs/images/dv_10_mutation_kill_chart.png" alt="5/5 Mutation Testing Kill Matrix" width="100%"></a><br>
      <b>10. Mutation Testing (<code>5/5</code> Killed on <code>v2.0</code>)</b><br>
      <sub>Baseline <code>13/13 PASS</code> vs 5 mutants (credit, tRCD, REFab, WSTRB, W2R) all killed (<code>rc=2</code>, <a href="reports/dv/g6_g4_mutation_summary.md">summary</a>).</sub>
    </td>
    <td width="50%" align="center">
      <a href="docs/images/dv_11_formal_cover_vcd.png"><img src="docs/images/dv_11_formal_cover_vcd.png" alt="SymbiYosys Formal Cover VCD Witnesses" width="100%"></a><br>
      <b>11. Formal Cover Witnesses (Real SBY VCD)</b><br>
      <sub>SymbiYosys (<a href="reports/dv/g6_g4_formal.log">formal log</a>): credit simultaneous alloc + dual-free (S3) and two <code>REFPB</code> events (S9, S18).</sub>
    </td>
  </tr>
</table>

---

## 3. Physical Layout Gallery (Sky130A `g6_v2_p4c4_20mhz_drv0`)

Views 1, 6 and 7 use the final GDSII (`09cbfcf17f5a...`). Views 2–5 use the OpenROAD database (`4a75e21a621c...`), cross-checked against DEF (`4f48e8b5ca98...`). Reproducible via the [rendering script](scripts/render_g6_layout_views.py). Digital-only hard macro (`no` PHY/PLL/IO pads/OpenRAM).

<table>
  <tr>
    <td width="50%" align="center">
      <a href="docs/images/layout_02_floorplan_derived.png"><img src="docs/images/layout_02_floorplan_derived.png" alt="Floorplan and Signal Pin Locations" width="100%"></a><br>
      <b>2. Floorplan &amp; Signal Pin Locations (Derived)</b><br>
      <sub>Die <code>1324.4 × 1335.1 µm</code>, Core <code>1313.30 × 1311.04 µm</code> (<code>1.722 mm²</code>, <code>482</code> rows, <code>35.34%</code> util), <code>508</code> signal pins + <code>2</code> power BTerms.</sub>
    </td>
    <td width="50%" align="center">
      <a href="docs/images/layout_03_stdcell_placement.png"><img src="docs/images/layout_03_stdcell_placement.png" alt="Standard Cell Placement" width="100%"></a><br>
      <b>3. Standard Cell Placement</b><br>
      <sub><code>214,795</code> post-route instances grouped by master category (logic, FFs, clock-cell masters, diodes, decap/fill/tap).</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <a href="docs/images/layout_04_clock_tree.png"><img src="docs/images/layout_04_clock_tree.png" alt="Clock Tree Connectivity" width="100%"></a><br>
      <b>4. Clock Tree Connectivity (<code>CLOCK</code> Nets)</b><br>
      <sub><code>1,220</code> <code>CLOCK</code> nets (<code>1,219</code> drivers, <code>20,711</code> routed segments) reaching <code>5,062</code> DFF clock sinks.</sub>
    </td>
    <td width="50%" align="center">
      <a href="docs/images/layout_05_pdn_specialnets.png"><img src="docs/images/layout_05_pdn_specialnets.png" alt="PDN VPWR VGND SPECIALNETS" width="100%"></a><br>
      <b>5. Power Delivery Network (<code>VPWR</code> / <code>VGND</code>)</b><br>
      <sub><code>9,213</code> <code>SPECIALNETS</code> segments across <code>met1</code> followpin rails and <code>met2–met5</code> straps/pins.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <a href="docs/images/layout_06_detailed_routing.png"><img src="docs/images/layout_06_detailed_routing.png" alt="Metal Routing met2 to met4" width="100%"></a><br>
      <b>6. Metal Routing (<code>met2–met4</code> &amp; Vias)</b><br>
      <sub>KLayout GDSII view isolating BEOL <code>met2</code> (V), <code>met3</code> (H), <code>met4</code> (V), and <code>via2–via4</code> across the core.</sub>
    </td>
    <td width="50%" align="center">
      <a href="docs/images/layout_07_zoom_metal_via.png"><img src="docs/images/layout_07_zoom_metal_via.png" alt="Zoomed Metal and Via Detail" width="100%"></a><br>
      <b>7. Zoomed Core Detail (<code>48 × 36 µm</code>)</b><br>
      <sub>KLayout GDSII crop at <code>x=[625, 673] µm, y=[645, 681] µm</code> showing <code>poly</code>, <code>li1</code>, <code>met1</code> rails, and <code>met2–met4</code> + vias.</sub>
    </td>
  </tr>
</table>

---

## 4. Attribution, Provenance & Scope Limitations

- **Project Governance & AI-Assisted Workflow:** Project owner **`lytuannghi`** defined the project scope, gate criteria, and final sign-off reviews; **Antigravity** assisted RTL, DV, and physical implementation; **Codex** served as independent review gatekeeper (`PASS_GATE` audits in `reports/codex_audits/`); and mentor **Phan Xuân Trường** supported **Phase 0** (`DRAMSim3`/`gem5` exploration).
- **Phase 0 Separation & Cleanliness:** Earlier `DRAMSim3`/`gem5` exploration (`Phase 0`) is a separate system-level simulation context and is **not** RTL-equivalent; no Phase 0 numbers are mixed into RTL workload tables. Zero files or traces from any external private repository exist in this repo.
- **Verification Scope & Limitations:**
  - **Coverage (`g4_critical_bins.md`):** `21/21` functional reachable scenario bins HIT (`51/51` Cocotb + `4/4` AXI fairness tests, `5/5` mutations KILLED, QuestaSim `2025.2` UVM 1.2 + SVA `79/79` txns with `cg_cov=100.00%` on `cp_dir`/`cp_bank`/`cp_row`) + `2/2` negative fault-injection checks (`cov_merge=EXCLUDE_NEGATIVE`). Coverage is scenario/bin-based rather than full RTL line/toggle closure.
  - **Bounded Formal (`g4_formal.log`):** SymbiYosys `4` harnesses × `(BMC + cover)` = `8/8` (`20` cover hits; bounded model checking depth, with `v1_credit` proved under `cfg_w2r_fwd_en=0`), plus Yosys/ABC `cec` equivalence (`5,062/5,062` FFs) and negative mutation check.
  - **Physical & GLS Limitations (`G0.4`):** Experimental **single-clock** digital-only hard macro on `sky130A` (`sky130_fd_sc_hd`) — **no** hardened PHY/PLL/IO pads/Caravel wrapper/OpenRAM. Icarus Verilog 14.0 runs **cell-delay TT SDF GLS (`IOPATH + SETUP`, full CTS clock tree)** with `INTERCONNECT` and negative `HOLD` covered by 9-corner OpenSTA SPEF sign-off.
- **License Scope (`LICENSE`):** Apache License 2.0 applies solely to the repository owner's (`lytuannghi`) authored RTL, DV, scripts, and specification files in this repository, preserving all third-party notices. It does **not** relicense Sky130A PDK collateral, third-party EDA tools/libraries, verification logs, or external mentor work.

---

## 5. Performance & Physical Sign-Off Comparison

### 5.1 Public Synthetic Workloads (`100 MHz` Synthetic Sim Ref, `p4_c4`, `outstanding <= 3`)

| Workload | `v1.0 FCFS` / `v2-off` Cyc (`GB/s`) | `v1.0 FR-FCFS` / `v2-off` Cyc (`GB/s`) | `v2.0` Cyc (`GB/s`) | `v2.0` vs `v1.0 FR` | Notes |
| :--- | :---: | :---: | :---: | :---: | :--- |
| `streaming` | 473 (0.4330) | 473 (0.4330) | **472 (0.4339)** | -0.2% | High row-hit stream (`g4_phase0_v1_v2_comparison.md`) |
| `stride_l2_conflict` | 2295 (0.0892) | 2295 (0.0892) | **2294 (0.0893)** | -0.0% | Every access row-miss (`g4_phase0_v1_v2_comparison.md`) |
| `ai_burst` | 912 (0.2807) | 888 (0.2883) | **1092 (0.2344)** | +23.0% | `T=64` precharges 23 idle rows |
| `cpu_mix` | 1886 (0.1629) | 1640 (0.1873) | **1735 (0.1771)** | +5.8% | `T=64` precharges 29 idle rows |
| `random_mix` | 2814 (0.1456) | 2116 (0.1936) | **2061 (0.1987)** | **-2.6%** | `p95` `112 → 108 CK` |
| `refresh_and_stall_stress` | 1958 (0.1307) | 2295 (0.1115) | **1377 (0.1859)** | -40.0%* | *Unequal budget: `v1.0` `tREFI=180 AB` vs `v2.0` `tREFI=1440 PB` (`8x` lower per-bank freq; PB cmd still every `180 CK`) |
| `raw_producer_consumer` (`G4`, `B`-drained) | 2641 (0.1551) | 2641 (0.1551) | **3201 (0.1280)** | +21.2% | `G2a`-parity driver drains `B` before `AR` (`FWD=0`; `T=64/WD` overhead only) |
| `raw_producer_consumer` (`G3d` overlap A/B) | — | 1448 (avg `103.9 CK`) | **1105 (avg `75.5 CK`)** | **-23.7% cyc (`-27.3%` lat)** | Overlapping `AR` (`11` W2R fwd, `DFI RD 32→21 (-34.4%)`, [`g6_g3d_ab_comparison.md`](reports/dv/g6_g3d_ab_comparison.md)) |

*(Note: All 7 `G4` workloads are in [`g4_phase0_v1_v2_comparison.md`](reports/dv/g4_phase0_v1_v2_comparison.md); overlapping `W2R_FWD` speedup is isolated in [`g6_g3d_ab_comparison.md`](reports/dv/g6_g3d_ab_comparison.md).)*

### 5.2 Hard Macro Sign-Off (`v1.0` vs Latest `v2.0` on Sky130A `20.0 MHz / 50.0 ns`)

| Metric | `v1.0` Hard Macro (`d81d00a`, `r9_ant0`) | Latest `v2.0` Hard Macro (`4b56a4c`, `g6_v2_p4c4_20mhz_drv0`) |
| :--- | :---: | :---: |
| Verified Sign-Off Clock (Est. Fmax) | `20.0 MHz` (`24.81 MHz` est.) | **`20.0 MHz`** (`22.64 MHz` est.) |
| Stdcell Count (OpenLane, incl. tap/diode) | `58,937` | **`87,425`** |
| Post-Route NL (Total / Logic+CTS / Diode / Decap+Fill+Tap) | `146,158 / 38,392 / 3,703 / 104,063` | **`214,795 / 57,043 / 5,940 / 151,812`** |
| Die Area / Core Util / Power (Est.) | `1,215,030 µm²` / `36.01%` / `11.97 mW` | **`1,768,300 µm²` / `35.34%` / `14.41 mW`** |
| Route / Magic / KLayout DRC / XOR / LVS / Ant | `0 / 0 / 0 / 0 / 0 / 0` | **`0 / 0 / 0 / 0 / 0 / 0`** |
| 9-Corner Setup WNS / Hold WNS (`TNS=0`) | `+9.686 ns` / `+0.169 ns` | **`+5.827 ns` / `+0.182 ns`** |
| **Liberty Slew / Cap Violations (9 Corners)** | `0` (`max_ss`; `1,123/307/662` SDC-only) | **`0 / 0` on measured cell pins across ALL 9 corners** (`clk` top pin `1.311 ns < 1.50 ns`; SDC `max_ss`: `2,928/547/907`) |
| Formal LEC (`rtl_vs_synth` & `rtl_vs_postroute`) | `4,524 / 4,524` FF-cut ABC `cec` | **`5,062 / 5,062`** FF-cut ABC `cec` |
| 3-Mode GLS (Zero-Delay + Cell-Delay SDF + Neg) | `33 / 33 PASS` | **`47 / 47 PASS`** (`v2_fwd=1, v2_refpb=2`, `347/321 ps` CK→Q) |

*(Historical `G5` hard macro `g5_v2_p4c4_20mhz_drv1` prior to the AXI arbiter fix is preserved in [`G5_codex_audit.md`](reports/codex_audits/G5_codex_audit.md).)*

---

## 6. Three Real Engineering Bug Case Studies

1. **`G3b` Write-Drain Oscillation Starvation (`988 → 36 CK` & `1,263 → 23 CK`):**
   When `wr_drain_q` exited via `drain_wr_cnt_q >= cfg_wr_drain_cap` or `<= cfg_wr_lo_wm` while `has_elig_rd == 1`, `rd_turn_q` was only set on one exit branch. Newly arriving writes every `10 CK` re-entered `wr_drain_q` and endlessly reloaded `tWTR = 30 CK`. Setting `rd_turn_q <= 1` on **all 4 exit branches** whenever `has_elig_rd == 1` — paired with the `hi=1` write-drain watermark and holdoff mechanism (spec §261–274) vs `hi=0, holdoff=0` baseline — cut worst-case read starvation `27.4×` (`988 → 36 CK`) and write starvation `54.9×` (`1,263 → 23 CK`).
2. **`G3c` `REFpb` Shared-`t_rr_act` Livelock (`min_pb_period_17`):**
   Because `lpddr4_timing_guard` shares `t_rr_act` (`tRRD`) between `ACT` and `REFPB`, setting `tREFI` too small under long `tRRD` or `tRFCpb` prevented `ACT` from ever issuing after `REFPB`. Adding the closed-form pre-lock check `min_pb_period_17 = pb_qmargin_16 + max(max(tRFCpb, 2) + 2, tRRD)` against `tREFIpb = floor(tREFI / 8)` rejects unsafe configs at `CTRL.lock=1` (`736` and `2160` rejected; `744` and `2168` accepted as valid profiles).
3. **`G5` Post-DRT Liberty DRV & Diode-Paired Spatial Clustering (Historical `G5` `cad0c62`: `150/19 → 44/3 → 0/0`):**
   On the historical `G5` run (`cad0c62`, prior to `4b56a4c`), after `ant0` (`0/0` antenna), `max_ss_100C_1v60` still had `150` Liberty slew and `19` Liberty cap violations across `25` nets (including `clkbuf_0_clk/A` at `1.60 ns > 1.50 ns`). Inserting `clkbuf_8` at the `clk` BTerm (`~12 µm`) in **`drv0`** resolved the `clk` input slew, but naive sink splitting left `4` nets (`44/3`) because arbitrary slice order separated sinks from local `diode_2` cells and placed buffers far from the driver. In **`drv1`** (without adding another `clkbuf_8`), keeping only sinks within `<= 60 µm` on the original net, placing `buf_12` near the driver (`1/4` toward each spatial sink cluster), and pairing each `diode_2` with its nearest logic sink achieved **`0 / 0` Liberty violations across all 9 PVT corners** with **`0` Antenna** and **`0` DRC/LVS/XOR**. (On the latest `G5-Rerun` `4b56a4c` / `g6_v2_p4c4_20mhz_drv0`, `drv0` pass 1 alone converged to `0 / 0` Liberty violations on measured cell pins across all 9 corners.)

---

## 7. Clean-Checkout Reproduce Commands

### 7.1 Local / VM Clean-Checkout DV & Public Workloads (No `.tar.gz` or VM-only Paths Required)
*(Note: On Windows with `core.autocrlf=true`, export shell scripts to Linux with `git -c core.autocrlf=false archive` so LF line endings are preserved.)*
```bash
# From a clean git checkout with full history (needs Verilator, Icarus Verilog, Yosys, SymbiYosys, Cocotb; DV render needs Python3 Pillow + DejaVu, e.g. /usr/bin/python3):
make -j1 -C dv/unit -f Makefile.g3d POOL_LINES=4 CQ_DEPTH=4          # G3d W2R Forwarding + A/B (7/7 PASS)
make -j1 -C dv/unit -f Makefile.g4  POOL_LINES=4 CQ_DEPTH=4          # G4 7 Public Workloads on v2.0 (PASS)
make -j1 -C dv/unit -f Makefile.axi_fairness POOL_LINES=4 CQ_DEPTH=4 # AXI AW/AR admission fairness (4/4 PASS)
bash scripts/run_g4_verify.sh                                   # Full G4: Lint, Yosys, 4/4 Formal, 51/51 Cocotb, 5/5 Mutation, Workloads
python3 scripts/gen_g4_critical_bins.py                         # Regenerate G4 21/21 + 2/2 critical bins matrix
python3 scripts/pack_g4_uvm_compact.py                          # Build compact 2-file Questa UVM bundle (<100 KB each)
bash scripts/gen_dv_traces.sh                                   # Regenerate 7 simulation VCDs (incl. a81223d) + 2 SBY formal cover VCDs
TRACES_DIR=/tmp/dv_gallery_scratch/traces FORMAL_DIR=/tmp/dv_gallery_scratch/formal /usr/bin/python3 scripts/render_g6_dv_views.py
```

### 7.2 Full `v2.0` OpenLane `2.3.10` RTL-to-GDSII + LEC + GLS Chain (EDA VM w/ Docker + Sky130A)
```bash
# Latest G5-Rerun flow (RTL 4b56a4c, RUNS_HOST=$HOME/lpddr4_runs/g6_v2_gds):
# 1) Baseline OpenLane 2.3.10 P&R (g6_v2_p4c4_20mhz)
RUNS_HOST=$HOME/lpddr4_runs/g6_v2_gds RUN_TAG=g6_v2_p4c4_20mhz bash scripts/run_g5_openlane.sh
# 2) Hybrid Antenna-0 ECO (g6_v2_p4c4_20mhz_ant0, converges at iter=4)
RUNS_HOST=$HOME/lpddr4_runs/g6_v2_gds BASE_TAG=g6_v2_p4c4_20mhz RUN_TAG=g6_v2_p4c4_20mhz_ant0 \
  RESET_ECO=1 bash scripts/run_g5_ant0_eco.sh
# 3) Liberty DRV ECO pass 1 (g6_v2_p4c4_20mhz_drv0, reaches 0/0 Liberty on measured cell pins across 9 corners)
RUNS_HOST=$HOME/lpddr4_runs/g6_v2_gds BASE_TAG=g6_v2_p4c4_20mhz_ant0 RUN_TAG=g6_v2_p4c4_20mhz_drv0 \
  DRV_ITER=1 bash scripts/run_g5_drv_eco.sh
# 4) Formal LEC (synth & postroute + mutation) & 3-Mode GLS on g6_v2_p4c4_20mhz_drv0
RUNS_HOST=$HOME/lpddr4_runs/g6_v2_gds RUN_TAG=g6_v2_p4c4_20mhz_drv0 SYNTH_RUN_TAG=g6_v2_p4c4_20mhz \
  bash flow/syn_lec/run_g5_lec.sh
RUNS_HOST=$HOME/lpddr4_runs/g6_v2_gds RUN_TAG=g6_v2_p4c4_20mhz_drv0 \
  bash flow/gls/run_g5_gls.sh
```
*(Historical `G5` `cad0c62` `drv1` / `iter21` replay instructions are preserved at commit `cad0c62` / `267a49c` under `RUNS_HOST=$HOME/lpddr4_runs/g5_v2_gds`, `RUN_TAG=g5_v2_p4c4_20mhz_drv1`.)*

---

## 8. Evidence & Gate Audit Index

| Gate | Scope | Local Commit SHA | Codex Audit Report | Key Evidence |
| :-: | :--- | :---: | :--- | :--- |
| **G0** | Environment & G0.4 SDF GLS Pilot | `5bcb1d3e0f626465a5521c777eef51423c4546da` | [`G0_codex_audit.md`](reports/codex_audits/G0_codex_audit.md) | [`g0_pilot_summary.md`](reports/pnr/g0_pilot_summary.md) |
| **G1** | Baseline `v0.1` RTL, Mapper Formal, AXI/DFI E2E | `ca25fb2f867cbbc4badcad86ac60c6104894a053` | [`G1_codex_audit.md`](reports/codex_audits/G1_codex_audit.md) | [`g1_cocotb_e2e.log`](reports/dv/g1_cocotb_e2e.log) |
| **G2a** | `v1.0` Pool/Scheduler/Hazards/REFab, Questa UVM/SVA, 4/4 Mut | `df7c3995e125ef8f0f2dd41701204c7c83509420` | [`G2a_codex_audit.md`](reports/codex_audits/G2a_codex_audit.md) | [`g2a_critical_bins.md`](reports/dv/g2a_critical_bins.md) |
| **G2b** | `v1.0` Sky130A GDSII (`v1.0-gds` tag) | `d81d00a967629edd19415f871b523843566b5453` | [`G2b_codex_audit.md`](reports/codex_audits/G2b_codex_audit.md) | [`g2b_v1_sta_9corner_summary.md`](reports/pnr/g2b_v1_sta_9corner_summary.md) |
| **G3a** | Programmable Idle-Row Precharge Timeout `T` | `20f2232d55d5531b33935942cfe8817a589f618f` | [`G3a_codex_audit.md`](reports/codex_audits/G3a_codex_audit.md) | [`g3a_ab_comparison.md`](reports/dv/g3a_ab_comparison.md) |
| **G3b** | Write-Drain Threshold + `idle_drain` | `0f95bd70f71e09b4adec71991d7aeb7caa44663e` | [`G3b_codex_audit.md`](reports/codex_audits/G3b_codex_audit.md) | [`g3b_ab_comparison.md`](reports/dv/g3b_ab_comparison.md) |
| **G3c** | Per-Bank Refresh `REFpb` | `442e3b45c814f9bed1d0e00005aa1824bec318f6` | [`G3c_codex_audit.md`](reports/codex_audits/G3c_codex_audit.md) | [`g3c_ab_comparison.md`](reports/dv/g3c_ab_comparison.md) |
| **G3d** | Byte-Accurate W2R Forwarding + Mutation #5 | `7419ea6916718a904b694bd28453bfbb9a8e3dd7` | [`G3d_codex_audit.md`](reports/codex_audits/G3d_codex_audit.md) | [`g3d_ab_comparison.md`](reports/dv/g3d_ab_comparison.md) |
| **G4** | Integrated `v2.0` Regression (`51/51`), `5/5` Mut, Questa UVM (`20/20` historical) | `061da1dd9cb602e5e64f020924233d5cda0c25a0` | [`G4_codex_audit.md`](reports/codex_audits/G4_codex_audit.md) | [`g4_mutation_summary.md`](reports/dv/g4_mutation_summary.md), [`g4_phase0_v1_v2_comparison.md`](reports/dv/g4_phase0_v1_v2_comparison.md) |
| **G5** | Historical `v2.0` GDSII (`g5_v2_p4c4_20mhz_drv1`) | `cad0c625c5bbe6ebc78e85039f1b172be24d2d9e` | [`G5_codex_audit.md`](reports/codex_audits/G5_codex_audit.md) | [`g5_v2_sta_9corner_summary.md`](reports/pnr/g5_v2_sta_9corner_summary.md), [`g5_lec_rtl_vs_postroute_summary.txt`](reports/pnr/g5_lec_rtl_vs_postroute_summary.txt) |
| **G6** | Clean Checkout, Public Safety Audit & Portfolio (Initial) | `267a49cdc656b391012e0ae0a78db0252bbbaa56` | [`G6_codex_audit.md`](reports/codex_audits/G6_codex_audit.md) | [`spec/RTM.md`](spec/RTM.md), [`spec/LPDDR4_MC_ARCH_SPEC.md`](spec/LPDDR4_MC_ARCH_SPEC.md) |
| **G6-Fix** | Pre-Public AXI Arbiter Fix, Script Guards, CI & Apache-2.0 | `381c4e69d267917124f53dcd123d562376e1d228` | [`G6_items1_3_codex_review.md`](reports/codex_audits/G6_items1_3_codex_review.md) | [`g6_axi_fairness_before.log`](reports/dv/g6_axi_fairness_before.log), [`g6_axi_fairness_after.log`](reports/dv/g6_axi_fairness_after.log), [`g6_script_neg_test.log`](reports/dv/g6_script_neg_test.log) |
| **G4-Rerun** | Full `v2.0` Regression (`51/51` + `4/4` AXI), `5/5` Mut, Private Questa | `c5ad7485e38b29bbf23744b0da602e7861810049` | [`G6_g4_rerun_codex_audit.md`](reports/codex_audits/G6_g4_rerun_codex_audit.md) | [`g6_g4_rerun_summary.md`](reports/dv/g6_g4_rerun_summary.md), [`g4_critical_bins.md`](reports/dv/g4_critical_bins.md), [`g6_questa_pass1.log`](reports/dv/g6_questa_pass1.log) |
| **G5-Rerun** | Latest `v2.0` GDSII (`g6_v2_p4c4_20mhz_drv0`, `4b56a4c`) | `6439ffdfb7f054d7749bc36793e2ca981f019337` | [`G6_g5_rerun_codex_audit.md`](reports/codex_audits/G6_g5_rerun_codex_audit.md) | [`g6_v2_sta_9corner_summary.md`](reports/pnr/g6_v2_sta_9corner_summary.md), [`g6_lec_rtl_vs_postroute_summary.txt`](reports/pnr/g6_lec_rtl_vs_postroute_summary.txt), [`g6_gls_sdf_derived_summary.txt`](reports/gls/g6_gls_sdf_derived_summary.txt) |
| **G6-Final** | Post-Fix Clean Checkout (`9417163`), Public Safety & Docs | `ad319856000205eae2e57dc83de17348f6de9a71` | [`G6_final_codex_audit.md`](reports/codex_audits/G6_final_codex_audit.md) | [`g6_clean_checkout_repro.log`](reports/dv/g6_clean_checkout_repro.log), [`g6_public_safety_audit.log`](reports/dv/g6_public_safety_audit.log) |
