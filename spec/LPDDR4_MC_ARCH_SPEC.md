# LPDDR4 Digital Memory Controller — Architecture & Microarchitecture Specification (`v1.0` / Gate G1 Baseline)

> **Status:** Gate G1 Baseline Contract (frozen before G2a multi-bank expansion).
> **Design Boundary:** Digital Memory Controller only — does **not** include an analog DDR PHY, IO pads, power-on JEDEC training, or Vref calibration. Those are handled externally by the PHY / behavioral DRAM model.
> **Target Technology:** Educational RTL-to-GDSII Hard Macro on experimental **Sky130A (`sky130_fd_sc_hd`)** PDK via OpenLane 2.

---

## 1. Logical Memory Organization vs. Physical Clock (Anti-Overclaim Contract)

- **Logical `x32` Lockstep Abstraction:** Physical Micron LPDDR4 `x32` devices consist of two independent `x16` channels (`BL16 × x16 = 32 B`). To match the Phase 0 architecture study (`64 B/command`, `8` logical banks), this controller targets a **logical `x32` (`2 × x16` lockstep)** abstraction:
  - `1` channel, `1` rank, **`8` banks** (`bank[2:0]`)
  - **`8` banks × `32,768` rows** (`row[14:0]`) × **`64` line-cols** (`col[5:0]`) × **`64 B/line`** (`byte_off[5:0]`) = **`1 GiB`** (`addr[29:0]`)
  - Row size = `64 × 64 B = 4 KiB`
- **Logic Timing Profile (`CK`) vs. Physical Sky130 Clock (`MHz`):**
  - **Logic Timing Profile (`LPDDR4-2133` cycle counts, `1` controller cycle = `1` logical `CK`):** `RL=20, WL=10, tRCD=20, tRP=20, tRAS=45, tRC=65, tRRD=11, tFAW=43, tCCD=8, tRTP=8, tWR=20, R→W=25, W→R=30, tREFI=4164, tRFCab=192` (`tRFCpb=96` reserved for G3c).
  - **Physical Clock Target (Sky130A `130 nm`):** **`100 MHz`** (`10.0 ns` period). Ideal data rate of the `64-bit` bus at `100 MHz` is `0.8 GB/s` (vs. `8.532 GB/s` theoretical peak for `2133 MT/s × x32`). `4164 CK` equals `~3.90 µs` at `1066.5 MHz` vs. `41.64 µs` at `100 MHz`. **We never conflate the two.**

---

## 2. Address Mapper (`line_addr = addr[29:6]`, 24 bits → `15 + 3 + 6`)

`addr[5:0]` is the **invariant 64 B byte offset** and is **never** modified or XORed.

| `addr_map_sel` | Name | `row[14:0]` | `bank[2:0]` | `col[5:0]` |
| :---: | :--- | :--- | :--- | :--- |
| `2'b00` | `RoBaCo` | `line[23:9]` | `line[8:6]` | `line[5:0]` |
| `2'b01` | `RoCoBa` | `line[23:9]` | `line[2:0]` | `line[8:3]` |
| `2'b10` | `RoBaCo-XOR` | `line[23:9]` | `line[8:6] ^ line[11:9]` | `line[5:0]` |
| `2'b11` | `RoBaCo-XOR1` | `line[23:9]` | `line[8:6] ^ line[12:10]` | `line[5:0]` |

**Required Properties (formally proved in G1):**
1. **Bijection / No-Alias:** For every mode, `a1 != a2 ⇒ map(a1) != map(a2)`.
2. **Closed-form Inverse:** `inv_map(map(a)) == a` (`RoBaCo-XOR` and `RoBaCo-XOR1` self-invert because `row` bits are preserved intact).
3. **Distinct Modes:** All 4 modes produce distinct mappings on non-degenerate inputs (specifically `RoBaCo-XOR != RoBaCo-XOR1` whenever `line[11:9] != line[12:10]`).

---

## 3. Reset Domains & Warm-Reset Mapper Protection

| Reset Signal | Active Level | Scope |
| :--- | :---: | :--- |
| **`por_rst_n`** (Cold / Power-On Reset) | Low | Resets **all** registers including `CTRL.lock`, `ADDR_MAP_CFG`, `TIMING_CFG_*`, `REF_CFG`, `ERR_STATUS`, `PERF_*`, datapath, and FSMs. |
| **`warm_rst_n`** (Warm Reset) | Low | Resets AXI/DFI datapaths, queues, and controller FSMs. **If `CTRL.lock == 1`**, **`CTRL.lock`, `ADDR_MAP_CFG`, `TIMING_CFG_*`, `REF_CFG` are PRESERVED** so retained DRAM contents cannot be aliased by accidental remapping. *(Refresh behavior across warm reset is specified for G2a `refresh_ctrl`.)* |

---

## 4. Frontend Contracts

### 4.1 AXI4 Slave Subset (`AXI_ADDR_W=32, AXI_DATA_W=64, AXI_ID_W=4`)
- **Supported (valid) transaction:**
  - `AxSIZE == 3'b011` (`8 B/beat`)
  - `AxLEN  == 8'd7` (`8 beats = 64 B`)
  - `AxBURST == 2'b01` (`INCR`)
  - `AxADDR[5:0] == 6'b0` (`64 B` aligned)
  - **`AxADDR[31:30] == 2'b00`** (upper address bits decoded **before** truncating to 30-bit `[29:0]`)
  - `CTRL.lock == 1'b1` (controller must be initialized & locked before accepting DRAM traffic; unlocked requests return `SLVERR` and set `ERR_STATUS.axi_unsup_*`)
- **Unsupported contract requests (`SLVERR`, `2'b10`) — DRAM MUST NOT be modified/read:**
  - **Write (`AW` unsupported):** Controller accepts **all `AWLEN + 1` beats (1..256 beats)** on `W` channel (supporting `WVALID` stalls), drops payload without touching DRAM, sets sticky `ERR_STATUS.axi_unsup_wr`, and returns `BRESP = 2'b10`, `BID = AWID`.
  - **Read (`AR` unsupported):** Controller sets sticky `ERR_STATUS.axi_unsup_rd`, returns **all `ARLEN + 1` beats (1..256 beats)** of `RDATA = 64'h0`, `RRESP = 2'b10`, `RID = ARID`, with `RLAST = 1` strictly on the final beat (supporting `RREADY` stalls).
- **Stimulus violations (out-of-protocol master):** Wrong `WLAST` timing or `INCR` crossing a `4 KiB` boundary are classified as master stimulus violations (not supported AXI requests).
- **Byte-enables (`WSTRB[7:0]`):** Active-high per byte lane (`WSTRB[k]=1` writes byte lane `k` in that beat). All 64 byte lanes across 8 beats are independently preserved.

### 4.2 APB3 CSR Slave (`PADDR[11:0], PWDATA[31:0], PRDATA[31:0]`)
- Write commits strictly on **`PSEL && PENABLE && PWRITE && PREADY`**.
- **Atomic Lock:** Writing `CTRL[0] = 1'b1` locks `CTRL`, `ADDR_MAP_CFG`, `TIMING_CFG_*`, and `REF_CFG` in the same cycle. Once `CTRL.lock == 1`, any subsequent write to those registers is **ignored** and sets sticky `ERR_STATUS.locked_wr_err`.
- **W1C Priority:** On `ERR_STATUS`, if SW writes `1` to clear bit `b` in the exact same cycle HW asserts bit `b`, **SW W1C takes priority** (`bit[b] <= 1'b0`).
- **Perf Counters:** Free-running 32-bit counters (mod-$2^{32}$ wrap). Setting `PERF_CTRL[0] = 1` freezes snapshot registers for coherent multi-register reads; writing `PERF_CTRL[1] = 1` clears counters.

| Offset | Name | Access | Reset (`por_rst_n`) | Warm Reset (if locked) | Description |
| :---: | :--- | :---: | :---: | :---: | :--- |
| `0x000` | `VERSION` | RO | `32'h0001_0001` | Preserved | Major=1, Minor=0, Stage=G1 |
| `0x004` | `CTRL` | RW/Lock | `32'h0000_0040` | Preserved | `[0]` lock (WO-once), `[1]` sched_mode (`0`=FCFS, `1`=FR-FCFS), `[7:4]` hit_cap (def 4), `[9:8]` row_policy (`0`=Open) |
| `0x008` | `ADDR_MAP_CFG` | RW/Lock | `32'h0000_0000` | Preserved | `[1:0]` `addr_map_sel` (`00`=RoBaCo, `01`=RoCoBa, `10`=RoBaCo-XOR, `11`=RoBaCo-XOR1) |
| `0x00C` | `TIMING_CFG_0` | RW/Lock | `tRP=20, tRCD=20, tRAS=45, tRC=65` | Preserved | Packed 8-bit fields `[7:0]=tRP, [15:8]=tRCD, [23:16]=tRAS, [31:24]=tRC` |
| `0x010` | `TIMING_CFG_1` | RW/Lock | `RL=20, WL=10, tWR=20, tRTP=8` | Preserved | Packed 8-bit fields `[7:0]=RL, [15:8]=WL, [23:16]=tWR, [31:24]=tRTP` |
| `0x014` | `TIMING_CFG_2` | RW/Lock | `R2W=25, W2R=30, tRRD=11, tFAW=43` | Preserved | Packed 8-bit fields `[7:0]=R2W, [15:8]=W2R, [23:16]=tRRD, [31:24]=tFAW` |
| `0x018` | `TIMING_CFG_3` | RW/Lock | `tCCD=8` | Preserved | `[7:0]=tCCD` |
| `0x028` | `REF_CFG` | RW/Lock | `tREFI=4164, tRFCab=192` | Preserved | `[15:0]=tREFI, [27:16]=tRFCab` |
| `0x02C` | `STATUS` | RO | `0` | Cleared (except `[0]=lock`) | `[0]` locked, `[1]` idle, `[2]` busy, `[3]` refresh_busy |
| `0x030` | `ERR_STATUS` | W1C | `0` | Preserved | `[0]` locked_wr_err, `[1]` axi_unsup_wr, `[2]` axi_unsup_rd, `[3]` ref_deadline_warn |
| `0x034` | `PERF_CTRL` | RW | `0` | `0` | `[0]` snapshot_freeze, `[1]` clear_pulse |
| `0x040` | `PERF_CYCLES` | RO | `0` | `0` | Total active cycles |
| `0x044` | `PERF_RD_CNT` | RO | `0` | `0` | Valid 64 B reads retired |
| `0x048` | `PERF_WR_CNT` | RO | `0` | `0` | Valid 64 B writes retired |
| `0x04C` | `PERF_ROW_HIT` | RO | `0` | `0` | Row hits **sampled before ACT** |
| `0x050` | `PERF_ROW_MISS` | RO | `0` | `0` | Row misses (conflict) **sampled before ACT** |
| `0x054` | `PERF_ROW_EMPTY` | RO | `0` | `0` | Row empty (closed bank) **sampled before ACT** |
| `0x058` | `PERF_REFAB_CNT` | RO | `0` | `0` | `REFab` commands fired |
| `0x05C` | `PERF_AXI_STALL` | RO | `0` | `0` | Cycles with active AXI backpressure |

---

## 5. Backend Contract (`DFI-Style 1:1`, Single `cmd_fire` Truth)

| Signal | Width | Direction | Meaning |
| :--- | :---: | :---: | :--- |
| `dfi_cmd_valid` | `1` | MC → DRAM | Equal to `cmd_fire` (single source of truth for bank tracker, timers, DFI, perf counters) |
| `dfi_cmd` | `3` | MC → DRAM | `0=NOP, 1=ACT, 2=PRE, 3=PREA, 4=RD, 5=WR, 6=REFAB, 7=REFPB` |
| `dfi_bank` | `3` | MC → DRAM | Target bank `[2:0]` |
| `dfi_row` | `15` | MC → DRAM | Target row `[14:0]` (used by `ACT`) |
| `dfi_col` | `6` | MC → DRAM | Target 64 B line column `[5:0]` (used by `RD`/`WR`) |
| `dfi_wrdata_en` | `1` | MC → DRAM | High for 8 consecutive beats starting `WL` cycles after `WR` `cmd_fire` |
| `dfi_wrdata` | `64` | MC → DRAM | Write beat data |
| `dfi_wrdata_strb` | `8` | MC → DRAM | Active-high per-byte mask (`1` = write byte lane) |
| `dfi_rddata_valid` | `1` | DRAM → MC | High for 8 consecutive beats starting `RL` cycles after `RD` `cmd_fire` |
| `dfi_rddata` | `64` | DRAM → MC | Read beat data |

### Command-Pair Timing Matrix (Logic `CK` Profile)

| From → To | Scope | Constraint | Reference Default |
| :--- | :---: | :---: | :---: |
| `ACT` → `RD`/`WR` | Same bank | `tRCD` | `20` |
| `ACT` → `PRE` | Same bank | `tRAS` | `45` |
| `ACT` → `ACT` | Same bank | `tRC` | `65` |
| `ACT` → `ACT` | Diff bank | `tRRD` | `11` |
| 4 × `ACT` window | Global | `tFAW` | `43` |
| `RD` → `RD`, `WR` → `WR` | Global | `tCCD` | `8` |
| `RD` → `WR` | Global | `R→W` | `25` |
| `WR` → `RD` | Global | `W→R` | `30` |
| `RD` → `PRE` | Same bank | `tRTP` | `8` |
| `WR` → `PRE` | Same bank | `WL + BL_CYC + tWR` | `10 + 8 + 20 = 38` |
| `PRE`/`PREA` → `ACT`/`REFAB` | Bank / Global | `tRP` | `20` |
| `REFAB` → any cmd | Global | `tRFCab` | `192` |
| `WR` data window | Global | 8 cycles `[t+WL .. t+WL+7]` | `WL=10` |
| `RD` data window | Global | 8 cycles `[t+RL .. t+RL+7]` | `RL=20` |

*Note on Hit/Miss/Empty:* Bank state comparison (`CLOSED` / `OPEN_HIT` / `OPEN_MISS`) is **always evaluated before issuing `ACT`**, never after `ACT` opens the row, so `PERF_ROW_HIT` cannot falsely count miss-induced reads as hits.

---

## 6. Descriptor Lifetime, Ordering, Reset-Mid-Flight & Timing Bounds

- **G1 Scope (`1`-line outstanding core):**
  - `ACCEPT`: `AW` accepted in `W_IDLE && !bvalid`, `W` beats collected in `W_RECV_DATA` (1..256 beats); `AR` accepted in `R_IDLE && !rvalid`. Unsupported contract requests never allocate the DRAM core slot and return `SLVERR` independently.
  - `TIE-BREAK`: When both valid `W` and valid `R` request the single core slot on the same cycle, **`W` has priority over `R`**.
  - `INIT LOCK EDGE`: `CTRL.lock` takes effect on the rising clock edge of the APB write; AXI `AW`/`AR` validation samples registered `cfg_locked` on the handshake edge.
  - `COMMIT`: For writes, DRAM commit occurs at `WR cmd_fire` + `WL` + 8 data beats; for reads, data capture completes at `RD cmd_fire` + `RL` + 8 data beats.
  - `RETIRE`: Write retires on `BVALID && BREADY`; Read retires on final `RVALID && RREADY && RLAST`. Core slot is released after cooldown (`max(W2R, tWR)` for WR; `max(R2W, tRTP)` for RD) and `rsp_ready`.
- **Warm Reset Mid-Flight (`warm_rst_n`):**
  - In-flight AXI/DFI transactions are aborted and controller FSMs reset cleanly. In the G1 behavioral model, writes are **staged atomically across all 8 beats and committed strictly on beat 7**, so a warm reset occurring mid-WDATA (e.g., after 3 beats) discards the entire uncommitted write with zero partial line corruption.
  - **If `CTRL.lock == 1`**, `CTRL.lock`, `ADDR_MAP_CFG`, `TIMING_CFG_*`, `REF_CFG` are preserved.
  - Upon release from `warm_rst_n`, the controller **automatically issues `PREA` (`ST_WARM_PREA`) and waits `tRP`** before accepting its next DRAM request. *(Honest abstraction note: the G1 behavioral DRAM responder also flushes its transient pipeline/bank state on `warm_rst_n` while keeping committed memory; physical-DRAM cross-reset `PREA` safety is NOT claimed solely from a monitor whose history resets on `warm_rst_n`.)*
- **Valid Timing Configuration Domain (G1 Qualification Scope):**
  - **G1 qualifies strictly the default Phase-0 `CK` profile** (`tRP=20, tRCD=20, tRAS=45, tRC=65, RL=20, WL=10, tWR=20, tRTP=8, R2W=25, W2R=30, tRRD=11, tFAW=43, tCCD=8, tREFI=4164, tRFCab=192`).
  - Arbitrary non-default CSR timing values (including `WL < 3` and dynamic `RL != 20`, since `lpddr4_dram_model` fixes `RL_CFG=20`) are **outside G1 qualification** and tracked for G2a `timing_guard` (which uses 10-bit arithmetic for `WL + 8 + tWR` and enforces `tREFI >= tRFCab + max_quiesce_cycles`).


---

## 7. Gate G2a (`v1.0`) Multi-Bank Microarchitecture & Timing Closure Contract

- **Module Hierarchy (`rtl/lpddr4_mc_top.v`, pure Verilog-2005; Verilator `-Wall`: 0 warnings across 6/6 configs; Icarus `-Wall -g2005 -tnull`: 0 errors, 68 benign `@*` array-word sensitivity warnings; Yosys: `0 $dlatch`):**
  - `lpddr4_apb_csr` (`IP_VERSION = 32'h0001_0100`, `CHECK_REF_MIN = 1` on `v1.0`, `0` default for `G1`): locked config preservation across `warm_rst_n`, plus **closed-form 17-bit pre-lock `tREFI` validation** (`G2a-F1`): computes `min_trefi_17 = quiesce_margin + max(max(tRFCab,2,res_rc,res_faw,res_rrd)+max(tRCD,2), res_r2w, res_w2r) + 1` (`+1` accounts for worst-case 1-cycle `!cmd_fire` pipeline collision before `CAS`). Rejects `CTRL.lock=1` when `cfg_trefi < min_trefi_17` (`cfg_locked` remains `0`, sticky `ERR_STATUS[0]=1`).
  - `lpddr4_addr_mapper`: 4 bijective modes (`RoBaCo`, `RoCoBa`, `RoBaCo-XOR`, `RoBaCo-XOR1`), `[5:0]` invariant.
  - `lpddr4_axi_v1_if`: multi-outstanding AXI4 slave subset with:
    - Registered alternating round-robin turn (`arb_prefer_ar_q`): strictly 1 accept/cycle, **zero** combinational AXI input→output path, zero dropped `AR` on simultaneous `AW+AR`.
    - **Bounded 1:1 registered fair arbitration** (`b_prefer_good_q`, `r_prefer_good_q`) between eligible `OKAY` pool responses and `SLVERR` error streams on both `B` and `R` (`G2a-F2`), eliminating continuous-`SLVERR` starvation while preserving non-interleaved `R` bursts and stable handshakes.
    - Dual retire ports (`free_wr_*` on `B`, `free_rd_*` on `RLAST`) so simultaneous `B` and `RLAST` both retire cleanly with zero replay.
    - **Wrap-free live-entry dependency bitmaps** (`berr_wait_pool`, `rerr_wait_pool`, `pool_wait_berr`, `pool_wait_rerr`) preserving exact same-ID `good ↔ error` order even across 18/32+ intervening errors on other IDs.
  - `lpddr4_data_pool`: shared `POOL_LINES × 64 B` storage with beat-level WR/RD muxes (avoids duplicating 512 b registers), single-delta popcount `used_cnt`, `POOL_LINES × POOL_LINES` age matrix (no wrap-around), global `RAW`/`WAR`/`WAW` hazard blocking (including `AW` missing `WDATA`), and same-ID ordering.
  - `lpddr4_bank_queue`: 8 per-bank metadata queues (`CQ_DEPTH`), holding only `slot_idx`; enqueues strictly hazard-free ready entries (`!slot_hazard_blk[ep]`). When `CQ_DEPTH >= POOL_LINES` (e.g. `(4,4)`), per-bank reservation is mathematically guaranteed on `ACCEPT`.
  - `lpddr4_timing_guard`: 10-bit countdown timers enforcing `tRCD, tRP, tRAS, tRC, tRRD, tFAW(4-entry), tCCD(>=8), R2W, W2R, WL+8+tWR, tRTP, tRFCab`. Loads `D - 2` (`sub2_10`/`sub2_12`) to compensate for the 1-stage registered `cmd_fire` pipeline and clamps programmable `R2W`/`W2R` so `eff_r2w + WL >= RL + 8` and `eff_w2r + RL >= WL + 8`.
  - `lpddr4_refresh_ctrl`: hard-deadline `REFab` with `quiesce_margin = max(tRAS, WL+8+tWR, RL+8+tRTP) + tRP + 4`, independent of AXI `R`/`B` stalls and missing `WDATA`; reloads locked `cfg_trefi - 1` on reset and while `!init_done` (preserving locked `tREFI` across warm reset).
  - `lpddr4_scheduler`: strict priority `Init PREA > REFab/PREA > CAS > ACT > PRE`; supports `FCFS` (oldest eligible per-bank head) and `FR-FCFS` (row-hit priority + intra-bank `hit_cap` fairness + 8-bank RR). **1-stage registered `cmd_fire` output pipeline** breaks the `slot_row → scheduler → dfi_row/timing_guard` critical path; Stage 1 gated by `!cmd_fire` prevents duplicate commands.
  - `lpddr4_dfi_v1_if`: 4-deep WR/RD command FIFOs exporting `dfi_wr_fifo_room`/`dfi_rd_fifo_room` backpressure to scheduler; keeps `dfi_wr_busy` asserted through registered `dfi_wrdata_en` beat 7; supports zero-gap back-to-back 8+8 (and 32-cycle) bursts at `tCCD=8`.
- **Qualification Notes:**
  - `tREFI` pre-lock check (`CHECK_REF_MIN=1` on `lpddr4_mc_top`): hardware rejects any `CTRL.lock=1` write where `cfg_trefi < min_trefi_17` (eliminates livelock without hardcoding `281`/`282`; `G1` retains `CHECK_REF_MIN=0`).
  - `v1_refresh.sv` formal proof uses a **compositional abstract worst-case envelope** modeling the **registered 1-stage `cmd_fire` pipeline** (`WL=RL=2, tRFCab=4, tREFI=28, bmc=42, cover=62`), which is **not** a runtime CSR profile. Tight ghost counter resets to `1` on `REFab` and asserts `!(cmd_fire && REFab) -> cycles_since_ref < P_TREFI` (zero `+1` loophole).
  - **Sky130A Physical Clock Target:** Updated from initial `100 MHz` (`10.0 ns`) exploration to honest **`50 MHz` (`20.0 ns`)** trial target after pre-pipeline `p2_c2` measured `-4.215 ns` TT reg-out / `-3.053 ns` TT reg-reg at `10.0 ns` (Logic `CK` `LPDDR4-2133` cycle profile and synthetic `100 MHz` workload reference clock in `reports/dv/g2a_v1_workloads.md` remain strictly separate; bandwidth scales linearly with clock; final 9-corner sign-off locked in Gate `G2b`).
- **Locked Verification Configuration (`v1.0`):** `POOL_LINES = 4`, `CQ_DEPTH = 4` (`p4_c4`, freshly re-run on Attempt 2 RTL in `reports/pnr/g2a_sky130_sweep.md`, `g2a_sweep_rtl_sha256.txt` matching 11/11 RTL files; pending Codex `PASS_GATE G2a`):
  - Yosys Sky130A synth (Attempt 2): `27,549` cells, `4,528` FFs (`45.71%` seq area), `269,830.04 µm²` cell area.
  - OpenLane 2.3.10 trial GRT + post-GRT STA (`--to OpenROAD.STAMidPNR-3`, `nom_tt_025C_1v80` TT estimate @ `20.0 ns / 50 MHz`, `g2a_trial_v5`): `50,100` stdcells, `1,055,350 µm²` die area, `37.47%` util, **`Setup WS TT = +4.85582 ns`**, **`Hold WS TT = +0.300683 ns`**, `wirelength = 2,753,865 µm`, **`GRT overflow = 0 (0/0/0)`**.
  - Attempt 1 exploratory 5 other rows (`p2_c2..p8_c4` @ `g2a_trial_v4`) confirmed `p8_c4` hits **`GRT overflow = 3,112 (7/9/3112)`** (Sky130A routing congestion wall). `p4_c4` guarantees `CQ_DEPTH >= POOL_LINES`.

---

## 8. Gate G2b (`v1.0`) Physical Sign-Off Baseline (`g2b_v1_p4c4_20mhz_r7`)

- **Frozen RTL Integrity:** Hardened strictly from frozen Gate `G2a` commit `df7c399` (`POOL_LINES=4, CQ_DEPTH=4`) with **zero RTL edits**; all 11 source hashes match `reports/pnr/g2b_rtl_sha256.txt`.
- **Tool / PDK / Flow Config:** OpenLane `2.3.10` (`ghcr.io/efabless/openlane2:2.3.10`), `sky130A` (`sky130_fd_sc_hd`), `flow/openlane2/lpddr4_mc_v1_config.json` (`OPENLANE_RC=0`).
  - Key knobs: `CLOCK_PERIOD=50.0` (`20.0 MHz`), `FP_CORE_UTIL=26`, `PL_TARGET_DENSITY_PCT=38`, `GPL_CELL_PADDING=2`, `DPL_CELL_PADDING=0`, `PL/GRT_RESIZER_HOLD_SLACK_MARGIN=0.25`, `RUN_HEURISTIC_DIODE_INSERTION=true`, `HEURISTIC_ANTENNA_THRESHOLD=60`, `GRT_ANTENNA_ITERS=15`, `GRT_ANTENNA_MARGIN=25`, `DIODE_ON_PORTS="in"`.
- **Clock Separation (Strict Honesty Policy):**
  - **Physical Sign-Off Clock (Sky130A Hard Macro):** **`20.0 MHz` (`50.0 ns`)**
  - **Post-Layout Worst-Corner `Fmax`:** **`24.75 MHz`** (`40.402 ns` critical path @ `max_ss_100C_1v60`)
  - **Logic `CK` Profile (`LPDDR4-2133`)** and **synthetic `100 MHz` workload reference** in `reports/dv/g2a_v1_workloads.md` remain strictly separate from physical Sky130A timing.
- **PPA & Physical Sign-Off Summary (`reports/pnr/g2b_v1_sta_9corner_summary.md`, `reports/pnr/g2b_v1_signoff_extract.txt`):**
  - `104,427` stdcells (`536,986 µm²`), `Die Area = 1,215,030 µm²`, `Core Area = 1,178,180 µm²`, `Core Utilization = 45.58%`, `Total Power = 11.96 mW` (`0.011961 W`).
  - **Verification Gates:** `Route DRC = 0`, `Magic DRC = 0`, `KLayout DRC = 0`, `KLayout XOR = 0`, `Netgen LVS = 0` (`Final result: Circuits match uniquely.`).
  - **9/9 Corners Setup & Hold CLEAN (`0` violations, `TNS = 0` across all 9 corners):**
    - Worst Setup (`max_ss_100C_1v60`): **`WNS = +9.598 ns`**, `TNS = 0`, `0` violations (`nom_ss=+10.673 ns`, `min_ss=+11.712 ns`, `nom_tt=+25.844 ns`, `nom_ff=+27.307 ns`).
    - Worst Hold (`max_ff_n40C_1v95`): **`WNS = +0.218 ns`**, `TNS = 0`, `0` violations (`nom_ff=+0.227 ns`, `min_ff=+0.231 ns`, `nom_tt=+0.531 ns`).
  - Note: OpenLane STA reports non-zero `max_cap`/`max_slew` informational violations at SS corners (`411` max cap / `4141` max slew at `max_ss_100C_1v60`; `0` max slew at `nom_ff`/`min_ff`), while all 9/9 corners close timing with large positive margin (`+9.598 ns` setup / `+0.218 ns` hold).
- **Honest Residual Post-DRT Antenna Disclosure (`3` nets / `3` pins):**
  - `cfg_trtp[5]` `_22505_/A` (`met1`, `P/R = 1.57`, `628.47 / 400.00`): dedicated `ANTENNA__22505__A` (`diode_2`) placed at `(182.62, 342.72) µm` vs `_22505_` at `(183.08, 345.44) µm` (`2.76 µm` apart).
  - `net3771` `fanout3754/A` (`met1`, `P/R = 1.20`, `480.30 / 400.00`): dedicated `ANTENNA_fanout3754_A` (`diode_2`) placed at `(305.90, 511.36) µm` vs `fanout3754` at `(306.82, 514.08) µm` (`2.87 µm` apart).
  - `_06967_` `fanout666/A` (`met3`, `P/R = 1.17`, `467.26 / 400.00`): dedicated `ANTENNA_fanout666_A` (`diode_2`) placed at `(656.42, 443.36) µm` vs `fanout666` at `(655.04, 448.80) µm` (`5.61 µm` apart).
  - *Root cause:* Verified directly in `final/def/lpddr4_mc_top.def` that all three dedicated antenna diodes are already placed adjacent to the victim pins and logically attached to those nets, but OpenLane `2.3.10` TritonRoute DRT is not antenna-aware and routed the diode branches via upper metal layers instead of discharging on `met1`/`met3`. Kept honestly disclosed as a known tool residual rather than masked.
- **Formal Logical Equivalence Checking (`flow/syn_lec/keypoint_cec.py`, `flow/syn_lec/run_g2b_lec.sh`):**
  - Method: Full `1:1` FF-keypoint bijection (`4,514` exact name match + `10` 64-vector deterministic simulation signature match on anonymous `$rdreg` FFs = **`4,524 / 4,524`**, `0` unmatched), sequential-type audit (only `$_DFF_P_`), CTS positive-edge clock polarity trace back to primary input `clk` (**`4,524 / 4,524` non-inverted on both gold & gate**), combinational cut (`0` remaining sequential cells, `9,098` ports checked), and Berkeley ABC `cec` proof + non-vacuous 1-bit output mutation check (`__ffd_0000` inverted via `__mut_inv_0`).
  - `rtl_vs_synth` (`reports/pnr/g2b_lec_rtl_vs_synth_summary.txt`): **`Networks are equivalent.` (`13.88 s`)**; negative mutation: **`Networks are NOT EQUIVALENT.` (`0.02 s`)**.
  - `rtl_vs_postroute` (`reports/pnr/g2b_lec_rtl_vs_postroute_summary.txt`, `144,480` zero-logic `decap|fill|tapvpwrvgnd|diode` cells stripped; all `38,109` logic/CTS/`conb_1` cells kept): **`Networks are equivalent.` (`13.81 s`)**; negative mutation: **`Networks are NOT EQUIVALENT.` (`0.03 s`)**.
- **3-Mode Post-Layout GLS (`flow/gls/run_g2b_gls.sh`, `flow/gls/tb_g2b_mc_gls.v`, Icarus Verilog `14.0`):**
  - **Test 1 — Zero-Delay on FULL unmodified `182,589`-cell netlist (`reports/gls/g2b_gls_zero_delay.log`):** `GLS_SUMMARY: status=PASS checks=33 mismatches=0 dram_err=0 ref_cnt=4 ref_max_gap=93`.
  - **Test 2 — Derived Cell-Delay TT SDF GLS (`reports/gls/g2b_gls_sdf_derived_summary.txt`, `reports/gls/g2b_sdf_derived_meta.txt`):** `sdf_syntax_errors=0`, `chosen_val_undef=0`, `setup_violations=0`, `MON_FF_CK2Q delta=315ps` (`_44052_`), `GLS_TOP_EDGE rel_clk=2191ps` (`dfi_cmd_valid=1`, real CTS clock-tree + SPEF-loaded `IOPATH` delay), `GLS_SUMMARY: status=PASS checks=33 mismatches=0 dram_err=0 ref_cnt=4 ref_max_gap=93`.
    - *Honest G0.4 Scope Note:* Full `182,589`-cell netlist with `142,652` `INTERCONNECT` SDF arcs hangs inside Icarus `14.0`'s `O(N²)` `$sdf_annotate` loader. Test 2 strips only `144,480` zero-logic physical-only cells (`decap|fill|tapvpwrvgnd|diode`) and omits the top-level `INTERCONNECT` block (`142,652` arcs), preserving all `92,646` `IOPATH` + `9,048` `SETUP` + `9,048` `HOLD` arcs (`vpi_neg_hold_lines=9031` ignored by Icarus). Interconnect RC delay and negative `HOLD` timing checks are rigorously covered by the 9-corner OpenSTA SPEF sign-off above.
  - **Test 3 — Intentional Setup Timing Violation Self-Test (`reports/gls/g2b_gls_timing_viol_summary.txt`):** `sdf_syntax_errors=0`, **`setup_violations=13`** (proving `$setuphold` checks are live and non-vacuous).
