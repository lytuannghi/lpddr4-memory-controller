# Gate G2b Attempt 2 — Before/After Report (`r7` → `r9` → `r9_ant0`)

- **Date:** 2026-12-27
- **Gate:** `G2b` (`v1.0` Sky130A Hard Macro Sign-Off, `p4_c4`, `20.0 MHz / 50.0 ns`)
- **Frozen RTL Base:** `df7c3995e125ef8f0f2dd41701204c7c83509420` (**0 RTL edits**, `11/11` SHA-256 verified in `reports/pnr/g2b_rtl_sha256.txt`)
- **Attempt 1 (Codex `FAIL_GATE`):** `4b8365aba7f095d77d926763286be448e911dbba` — run `g2b_v1_p4c4_20mhz_r7`
- **Electrical Clean Baseline (intermediate):** run `g2b_v1_p4c4_20mhz_r9` (`RUN_HEURISTIC_DIODE_INSERTION=false`, `0` Liberty slew/cap pins)
- **Attempt 2 Final Sign-Off Run:** **`g2b_v1_p4c4_20mhz_r9_ant0`** (`OPENLANE_RC=0`, hybrid `global` `iter1` + incremental `FIXED`-wire `iter2–iter4` ECO, followed by official OpenLane `2.3.10` `Classic` from `OpenROAD.CheckAntennas-1` to `Misc.ReportManufacturability`)

> **Honest Scope & Clock Separation:**
> - **Verified Sign-Off Clock (Sky130A Hard Macro):** **`20.0 MHz` (`50.0 ns`)**.
> - **Estimated `Fmax` (from worst-corner slack):** **`24.81 MHz`** (`40.314 ns` critical path @ `max_ss_100C_1v60`) — *estimate only, NOT the sign-off clock*.
> - **Logic `CK` (`LPDDR4-2133`)** and **synthetic `100 MHz` workload reference** (`reports/dv/g2a_v1_workloads.md`) remain strictly separate from physical Sky130A timing.
> - **Electrical status:** **NOT claimed "electrically clean"** against strict SDC limits — `max_ss_100C_1v60` still has SDC-only violations (`1,123` max slew, `307` max cap, `662` max fanout), **while Liberty pin limits (`sky130_fd_sc_hd__ss_100C_1v60.lib`, excl. `clk` port) are `0` slew and `0` cap violations** (down from `104` / `14` in `r7`).

---

## 1. Side-by-Side Comparison (`r7` vs `r9` vs `r9_ant0`)

| Metric | `r7` (Attempt 1, `4b8365a`) | `r9` (Clean Elec. Base) | **`r9_ant0` (Attempt 2 Final)** | Target / Status |
| :--- | :---: | :---: | :---: | :---: |
| Verified Sign-Off Clock | `20.0 MHz` (`50.0 ns`) | `20.0 MHz` (`50.0 ns`) | **`20.0 MHz` (`50.0 ns`)** | Locked |
| Estimated `Fmax` (`max_ss_100C_1v60`) | `24.75 MHz` (`40.402 ns`) | `24.81 MHz` (`40.299 ns`) | **`24.81 MHz` (`40.314 ns`)** | Estimate only |
| OpenLane `stdcell` Count | `104,427` | `58,478` | **`58,937`** | `-43.6%` vs `r7` |
| Post-Route NL Cells (Total / Logic+CTS / Diode / PhysFill) | `182,589 / 38,109 / 49,476 / 95,004` | `— / — / 3,280 / —` | **`146,158 / 38,392 / 3,703 / 104,063`** | **`-92.5%` diodes vs `r7`** |
| Stdcell Area (`µm²`) | `536,986` | `422,956` | **`424,284`** | `-21.0%` vs `r7` |
| Die / Core Area (`µm²`) | `1,215,030 / 1,178,180` | `1,215,030 / 1,178,180` | **`1,215,030 / 1,178,180`** | Same floorplan |
| Core Utilization | `45.58%` | `35.90%` | **`36.01%`** | `-9.57 pp` vs `r7` |
| Total Power (`W`) | `0.011961` | `0.011930` | **`0.011969`** | `~11.97 mW` |
| Final ECO Wirelength (`µm`) / Vias | — | `2,411,244 / 320,181` | **`2,422,003 / 327,402`** *(from DEF/DRT log)* | See §4 note |
| Route / Magic / KLayout DRC | `0 / 0 / 0` | `0 / 0 / 0` | **`0 / 0 / 0`** | PASS |
| KLayout XOR / Netgen LVS | `0 / 0` | *(not finalized)* | **`0 / 0`** | PASS |
| Disconnected Pins (Critical / Non-Critical) | `0 / 1` (`s_axi_wlast`) | `0 / 1` | **`0 / 1` (`s_axi_wlast`)** | RTL `lpddr4_axi_v1_if.v:111`, spec §4.1 |
| **Post-DRT Antenna (Nets / Pins / Rows)** | `3 / 3 / 3` (**FAIL**) | `170 / 239 / 244` (**FAIL**) | **`0 / 0 / 0` (PASS ✅)** | **G2b-F1 CLOSED** |
| **Manufacturability Report** | Antenna **Failed** | Antenna **Failed** | **Antenna ✅ / LVS ✅ / DRC ✅** | **PASS** |
| Setup WNS / TNS (`9/9` corners) | `+9.598 ns / 0` | `+9.701 ns / 0` | **`+9.686 ns / 0`** (`0` vio) | PASS |
| Hold WNS / TNS (`9/9` corners) | `+0.218 ns / 0` | `+0.187 ns / 0` | **`+0.169 ns / 0`** (`0` vio) | PASS |
| Max Slew Vio (SDC `0.75 ns`, `max_ss`) | `4,141` | `1,061` | **`1,123`** (`3` CTS / `847` data / `273` diode) | `-72.9%` vs `r7` |
| Max Cap Vio (SDC `0.20 pF`, `max_ss`) | `411` | `312` | **`307`** (`5` CTS / `302` data / `0` diode) | `-25.3%` vs `r7` |
| Max Fanout Vio (SDC `10`, `max_ss`) | `4,559` | `588` | **`662`** (`50` CTS / `612` data / `0` diode) | `-85.5%` vs `r7` |
| **Liberty Slew Violations (`ss_100C_1v60.lib`, excl. `clk` port)** | `104` (`53` diode / `51` other) | `0` | **`0`** (`0` diode / `0` other) | **G2b-F2 CLOSED** |
| **Liberty Cap Violations (`ss_100C_1v60.lib`, excl. `clk` port)** | `14` | `0` | **`0`** (`0` diode / `0` other) | **G2b-F2 CLOSED** |
| Unconstrained Endpoints (`9/9` corners) | `4/4` `conb_1` | `4/4` `conb_1` | **`4/4` `conb_1` CONSTANT_TIE_OK** | **G2b-F3 CLOSED** |
| LEC (`rtl_vs_synth` / `rtl_vs_postroute`) | `PASS (13.88s / 13.81s)` | — | **`PASS (12.92s / 12.74s)`** + raw ABC logs | PASS |
| GLS Test 1 (Zero-Delay, Full NL) | `PASS 33/33` (`182,589` cells) | — | **`PASS 33/33`** (`146,158` cells) | PASS |
| GLS Test 2 (TT Cell-Delay SDF, strict checks) | `PASS 33/33` (`315 ps`, weak assert) | — | **`PASS 33/33` (`311 ps` vs SDF `311 ps`, `diff=0 ps`)** | **G2b-F4 CLOSED** |
| GLS Test 3 (Intentional Setup Violation) | `13` violations (weak assert) | — | **`16` violations, `target_hit=PASS`** (`u_axi_if`/`u_apb_csr`) | **G2b-F4 CLOSED** |

---

## 2. Finding-by-Finding Closure (`G2b-F1..F4`)

### `G2b-F1` (BLOCKER) — Post-DRT Antenna `0 net / 0 pin` & Diode Reduction
- **Attempt 1 (`r7`) residual antennas & Codex's independent DEF trace:**
  1. `cfg_trtp[5]` → `_22505_/A` (`met1`, `628.47 / 400.00`): DEF line `491115` — diode `LI (182.850, 344.590)` → `M2` vertical to `(182.850, 347.310)` → `M1` to `_22505_/A (184.230, 347.310)`. Branch climbed above the violating layer (`met1`).
  2. `net3771` → `fanout3754/A` (`met1`, `480.30 / 400.00`): DEF line `845782` — diode `(306.590, 513.570)` → `M1` to `(307.050, 513.570)` → `M2` to `fanout3754/A (307.050, 515.610)`. Branch climbed above `met1`.
  3. `_06967_` → `fanout666/A` (`met3`, `467.26 / 400.00`): DEF line `273786` — diode `(657.110, 445.570)` → `M1/M2/M3` → `M4` vertical `x=658.260, y=446.420..452.540` → `M3/M2` to `fanout666/A (657.570, 450.330)`. Branch climbed above `met3`.
- **Root cause in OpenLane `2.3.10`:**
  - `antenna_repair.tcl` runs `repair_antennas` and then unconditionally re-runs non-antenna-aware `common/grt.tcl`, re-introducing `170 net / 239 pin` violations in `r9/42-openroad-checkantennas-1` even after removing `46,196` heuristic diodes (`RUN_HEURISTIC_DIODE_INSERTION=false`, `PL_OPTIMIZE_MIRRORING=false`).
- **Fix & Monotonic Convergence (`reports/pnr/g2b_r9_ant0_eco.log`):**
  - `iter1` (`ECO_MODE=global`, from clean pre-DRT `r9/38-openroad-repairantennas/1-diodeinsertion/lpddr4_mc_top.odb`, `GRT_ROUTED_NETS=37,909`, 1-thread DRT seed `43`): `170/239` → **`116 nets / 139 pins / 141 rows`**, `TrDRC=0`, `+258 diodes, +19 bufs`. *(Independent Codex diff vs `r9/38/1`: `719` instances changed XY, `74` changed orient — `moved_existing_insts=0` is NOT claimed for `iter1` global mode.)*
  - `iter2` (`ECO_MODE=incremental`, `FIRM` existing cells, `FIXED` clean wires, 4-thread DRT seed `44`): `116/139` → **`11 nets / 13 pins / 13 rows`**, `TrDRC=0`, `unrouted=0`, `bad_wiretype=0`, `moved_existing_insts=0`, `dirty_nets=132`, `frozen_nets=37,794`, `+150 diodes, +16 bufs`. *(Independent Codex DEF audit confirmed all `11/11` remaining nets were inside the `132` dirty nets — `0` new churn onto clean nets; DRT did adjust `448` same-pin clean nets [`368` changed length/via, incl. `11 clk*`] near rip-up zones, so full RCX + 9-corner STA + DRC + XOR + LVS were re-run on the final layout.)*
  - `iter3` (`ECO_MODE=incremental`, seed `45`): `11/13` → **`1 net / 2 pins / 2 rows`**, `TrDRC=0`, `unrouted=0`, `bad_wiretype=0`, `moved_existing_insts=0`, `dirty_nets=12`, `frozen_nets=37,915`, `+13 diodes, +1 buf`.
  - `iter4` (`ECO_MODE=incremental`, seed `46`): `1/2` → **`0 nets / 0 pins / 0 rows`**, `TrDRC=0`, `unrouted=0`, `bad_wiretype=0`, `moved_existing_insts=0`, `dirty_nets=1`, `frozen_nets=37,926`, `+2 diodes, +0 bufs`. *(Independent Codex diff `iter4 → final/def` after fill insertion: all `37,926` `ROUTED` nets preserved identical pins and routes, `0` instances moved.)*
- **Official OpenLane `2.3.10` Sign-Off Verification:**
  - `wireType` restored to `ROUTED` on every non-special net (`bad_wiretype=0`) **before** `check_antennas`.
  - Official `01-openroad-checkantennas-1/reports/antenna_summary.rpt`: **empty (`0 net / 0 pin`)** under the exact same Sky130A deck (no rule loosening, no checker override).
  - Official `30-misc-reportmanufacturability/manufacturability.rpt`: **`Antenna Passed ✅`**, **`LVS Passed ✅`**, **`DRC Passed ✅`**.
  - Total diodes: **`3,703`** (`-92.5%` vs `r7`'s `49,476`), total ECO added over `r9`: **`+423 diodes, +36 bufs`**.

### `G2b-F2` (HIGH) — Full 3-Column 9-Corner Electrical Report & Liberty vs SDC Distinction
- `flow/openlane2/lpddr4_mc_v1_config.json` disabled excessive heuristic diodes (`RUN_HEURISTIC_DIODE_INSERTION=false`), enabled `RUN_POST_GRT_DESIGN_REPAIR=true` (`35%` slew / `30%` cap), tightened `DESIGN_REPAIR_MAX_SLEW_PCT=30` / `CAP_PCT=25`, `CTS_SINK_CLUSTERING_SIZE=10`, `CTS_MAX_CAP=0.15`, `CTS_MAX_SLEW=0.50`, and multi-corner `RSZ_CORNERS=[nom_tt_025C_1v80, max_ss_100C_1v60, max_ff_n40C_1v95]`.
- `scripts/extract_g2b_reports.py` now hard-fails on missing `checks.rpt`/markers/`check_setup`/metrics mismatch and evaluates every SDC-violating row against per-`(cell, pin)` limits in `sky130_fd_sc_hd__ss_100C_1v60.lib` (dry-test on `r7` matched Codex's independent count to the exact pin: `104` slew [`53` diode, `51` other], `14` cap).
- **Result on `r9_ant0` (`reports/pnr/g2b_v1_sta_9corner_summary.md`):**
  - Full 3 columns (`Max Cap / Max Slew / Max Fanout`) reported across all `9/9` corners.
  - **`max_ss_100C_1v60` Liberty pin violations (excl. `clk` port): `0` slew (`0` diode / `0` non-diode), `0` cap (`0` diode / `0` non-diode).**
  - **Primary input `clk` port slew (reported separately):** `1.243564 ns > 0.75 ns` SDC limit (external input-driver transition assumption).
  - **Remaining SDC-only violations (`max_ss_100C_1v60`):** `1,123` max slew (worst `_32445_/B`: `1.350292 / 0.750000 ns`, well within Sky130HD Liberty limit), `307` max cap (worst `fanout2261/X`: `0.392808 / 0.200000 pF`), `662` max fanout (worst `fanout3125/X`: `30 / 10`). These are conservative SDC target violations with **0 Liberty failures** and **`+9.686 ns` setup / `+0.169 ns` hold margin** across all `9/9` corners; documented explicitly as SDC-only residual exemptions requested for gate sign-off (not called "clean").

### `G2b-F3` (MEDIUM) — Unconstrained Endpoint Audit (`9/9` Corners)
- `scripts/extract_g2b_reports.py` audits every `unconstrained endpoint` across all `9/9` corners and hard-fails on any non-`conb_1` or wrong-value tie.
- **Result on `r9_ant0` (`9/9` corners identical):**
  - `pready` → `lpddr4_mc_top_4353.HI` (`conb_1`) = `1` (`CONSTANT_TIE_OK`)
  - `pslverr` → `lpddr4_mc_top_4350.LO` (`conb_1`) = `0` (`CONSTANT_TIE_OK`)
  - `s_axi_bresp[0]` → `lpddr4_mc_top_4351.LO` (`conb_1`) = `0` (`CONSTANT_TIE_OK`)
  - `s_axi_rresp[0]` → `lpddr4_mc_top_4352.LO` (`conb_1`) = `0` (`CONSTANT_TIE_OK`)
- Zero dynamic or unknown unconstrained endpoints; no blanket `false_path` added.

### `G2b-F4` (MEDIUM) — Strict 3-Mode Cell-Delay GLS Assertions
- `flow/gls/run_g2b_gls.sh` parses SDF `(TIMESCALE ...)` dynamically, matches both `(IOPATH CLK Q ...)` and `(IOPATH (posedge CLK) Q ...)` `typ` slot, resolves violated FF instances to netlist `Q` nets, and **hard-fails** on any Test 2 `sdf_syntax_errors != 0`, `chosen_val_undef != 0`, `setup_violations != 0`, `MON_FF_CK2Q` mismatch (`> ±5 ps`), or Test 3 missing `u_axi_if`/`u_apb_csr` FF hit.
- **Results on `r9_ant0` (Icarus Verilog `14.0`, post-route NL SHA `5582018d...`):**
  - **Test 1 (Zero-Delay, FULL unmodified `146,158`-cell netlist):** `GLS_SUMMARY: status=PASS checks=33 mismatches=0 dram_err=0 ref_cnt=4 ref_max_gap=93` (`reports/gls/g2b_gls_zero_delay.log`).
  - **Test 2 (Derived TT Cell-Delay SDF, `38,392` logic+CTS cells, `107,766` physical-only cells stripped):** `sdf_syntax_errors=0`, `chosen_val_undef=0`, `setup_violations=0`, **`mon_ff_ck2q_match=PASS (Q=0 obs=311ps vs sdf=311ps diff=0ps)`**, `GLS_TOP_EDGE rel_clk=2207ps dfi_cmd_valid=1`, `status=PASS checks=33 mismatches=0 dram_err=0 ref_cnt=4 ref_max_gap=93` (`reports/gls/g2b_gls_sdf_derived_summary.txt`, `reports/gls/g2b_sdf_derived_meta.txt`).
    - *G0.4 Scope Note:* `97,162` top-level `INTERCONNECT` arcs omitted (Icarus `14.0` `O(N²)` `$sdf_annotate` hang); independent Codex multiset check confirmed all `111,025` `IOPATH+SETUP+HOLD` arcs match original → derived TT SDF identically. Both raw logs emit `9,040` paired `SDF ERROR` + `VPI ERROR` strictly on the `9,040` negative `HOLD` lines (`0` other errors). Interconnect RC delay & negative `HOLD` are verified by 9-corner OpenSTA SPEF sign-off (this is cell-delay GLS, not full timing-checked GLS).
  - **Test 3 (Intentional Setup Violation Self-Test):** `sdf_syntax_errors=0`, **`setup_violations=16`**, **`target_hit=PASS`** (hits `\u_axi_if.aw_w_head[0]`, `\u_axi_if.aw_w_head[1]`, `\u_axi_if.aw_w_tail[0]`, `\u_axi_if.aw_w_cnt[0]`, `\u_axi_if.berr_tail[0]`, `\u_axi_if.berr_cnt[0]`, `\u_apb_csr.cnt_stall[0]`, etc.; `reports/gls/g2b_gls_timing_viol_summary.txt`).

---

## 3. Formal Logical Equivalence Checking (LEC + Raw ABC Logs)

- `flow/syn_lec/keypoint_cec.py` + `flow/syn_lec/run_g2b_lec.sh` (with `ulimit -v 3500000`, `SYNTH_RUN_TAG=g2b_v1_p4c4_20mhz_r9`, verbatim raw ABC positive & negative mutation logs appended):
  - **`g2b_lec_rtl_vs_synth` (`reports/pnr/g2b_lec_rtl_vs_synth_summary.txt`):** `4,524/4,524` FFs (`4,514` name + `10` 64-vec sim), `4,524/4,524` positive CTS `clk` polarity, `remaining_seq_after_cut=0`, `9,098` ports, `POS: Networks are equivalent. Time = 12.92 sec`, `NEG (__ffd_0000 inverted): Networks are NOT EQUIVALENT. Time = 0.02 sec` → **`PASS`**.
  - **`g2b_lec_rtl_vs_postroute` (`reports/pnr/g2b_lec_rtl_vs_postroute_summary.txt`):** `146,158` full → `38,392` logic+CTS (`107,766` physical-only stripped), `4,524/4,524` FFs, `4,524/4,524` positive CTS `clk` polarity, `POS: Networks are equivalent. Time = 12.74 sec`, `NEG (__ffd_0000 inverted): Networks are NOT EQUIVALENT. Time = 0.02 sec` → **`PASS`**.

---

## 4. Inherited Raw-Stage Metrics Note & Clean-Checkout Reproduction

- **Inherited `r9` stage metrics inside raw `final/metrics.json` (excluded from final ECO table above):** Raw OpenLane `state_out` / `metrics.json` from the resumed run preserves a few stage-17/pre-ECO inherited fields from `r9` — specifically `route__net=37891`, `route__vias__singlecut=320181`, `__iter:*`, and `antenna_diodes_count=2990`. Raw VM files were intentionally kept untouched for audit integrity; the table in §1 uses verified post-ECO counts (`route__wirelength=2,422,003 µm`, `route__vias=327,402`, `59,735` pre-fill NL instances, `58,937` OpenLane stdcells, `3,703` antenna cells).
- **ODB Provenance SHA-256 Chain (`reports/pnr/g2b_r9_ant0_eco.log`):**
  - `in_odb` (`r9/38-openroad-repairantennas/1-diodeinsertion/lpddr4_mc_top.odb`): `264e3fb7fa9952b1b4a19be879ebad4b1b1df8c8c74ce043c2803f948f07fb8e`
  - `iter1_odb` (`eco_r9_ant0/iter1.odb`, `ECO_MODE=global`): `2804297af33c57863436c1ad4aa276f2219ba2e69fb62d6771d00bd6be91d871`
  - `out_odb` (`eco_r9_ant0/lpddr4_mc_top.odb`, `ECO_MODE=incremental` `iter4`): `c26b91fe9c7e6a6f02f89e4647393a550f9fb4204f1db241f3bd61dd577b836f`
- **Exact Clean-Checkout Reproduction Commands:**
  ```bash
  # 0. Build clean electrical baseline r9 first (required for r9/38/1 ODB and r9/42 antenna report)
  RUN_TAG=g2b_v1_p4c4_20mhz_r9 bash scripts/run_g2b_openlane.sh

  # 1. Full hybrid ECO (iter1 global GRT+DRT from r9/38/1 -> iter2..4 incremental FIXED-wire DRT) + official OpenLane sign-off
  RESET_ECO=1 bash scripts/run_g2b_ant0_eco.sh
  # (or resume from verified iter1 checkpoint matching eco_state.json['iter']==1: START_ITER=2 bash scripts/run_g2b_ant0_eco.sh)

  # 2. Formal LEC (defaults updated in script)
  RUN_TAG=g2b_v1_p4c4_20mhz_r9_ant0 SYNTH_RUN_TAG=g2b_v1_p4c4_20mhz_r9 bash flow/syn_lec/run_g2b_lec.sh

  # 3. Strict 3-mode cell-delay GLS (defaults updated in script)
  RUN_TAG=g2b_v1_p4c4_20mhz_r9_ant0 bash flow/gls/run_g2b_gls.sh
  ```
- **27-Artifact Final Manifest:** `reports/pnr/g2b_v1_artifacts_sha256.txt` (`final/gds/lpddr4_mc_top.gds` SHA `5d6bd992...`, `final/nl/lpddr4_mc_top.nl.v` SHA `5582018d...`, `final/sdf/nom_tt_025C_1v80/...sdf` SHA `c43b4fa1...`).
