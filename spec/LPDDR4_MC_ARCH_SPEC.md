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

## 8. Gate G2b (`v1.0`) Physical Sign-Off (`g2b_v1_p4c4_20mhz_r9_ant0`, Attempt 2)

- **Frozen RTL Integrity:** Hardened strictly from frozen Gate `G2a` commit `df7c399` (`POOL_LINES=4, CQ_DEPTH=4`) with **zero RTL edits**; all 11 source hashes match `reports/pnr/g2b_rtl_sha256.txt`.
- **Tool / PDK / Flow Config:** OpenLane `2.3.10` (`ghcr.io/efabless/openlane2:2.3.10`), `sky130A` (`sky130_fd_sc_hd`), `flow/openlane2/lpddr4_mc_v1_config.json` (`OPENLANE_RC=0`).
  - Key knobs: `CLOCK_PERIOD=50.0` (`20.0 MHz`), `FP_CORE_UTIL=26`, `PL_TARGET_DENSITY_PCT=38`, `PL_OPTIMIZE_MIRRORING=false`, `GPL_CELL_PADDING=2`, `DPL_CELL_PADDING=0`, `DIODE_PADDING=2`, `PL/GRT_RESIZER_HOLD_SLACK_MARGIN=0.25`, `DESIGN_REPAIR_MAX_SLEW_PCT=30`, `DESIGN_REPAIR_MAX_CAP_PCT=25`, `CTS_SINK_CLUSTERING_SIZE=10`, `CTS_MAX_CAP=0.15`, `CTS_MAX_SLEW=0.50`, `RUN_POST_GRT_DESIGN_REPAIR=true` (`35%/30%`), `RUN_POST_GRT_RESIZER_TIMING=false`, `RSZ_CORNERS=[nom_tt_025C_1v80, max_ss_100C_1v60, max_ff_n40C_1v95]`, `RUN_HEURISTIC_DIODE_INSERTION=false`, `GRT_ANTENNA_ITERS=20`, `GRT_ANTENNA_MARGIN=35`, `DIODE_ON_PORTS="in"`.
  - Hybrid Antenna-0 ECO (`flow/openlane2/postdrt_ant0_eco.py`, `scripts/run_g2b_ant0_eco.sh`): `iter1` (`ECO_MODE=global` from `r9/38/1`) → `iter2–4` (`ECO_MODE=incremental`, `FIRM` existing cells, `FIXED` clean wires, 4-thread DRT), reducing post-DRT antennas **`170/239 → 116/139 → 11/13 → 1/2 → 0/0`** (`+423 diodes, +36 bufs`, `TrDRC=0`, `moved_existing_insts=0` on `iter2–4`), then official OpenLane `2.3.10` sign-off (`OpenROAD.CheckAntennas-1 → Misc.ReportManufacturability`).
- **Clock Separation (Strict Honesty Policy):**
  - **Verified Sign-Off Clock (Sky130A Hard Macro):** **`20.0 MHz` (`50.0 ns`)**
  - **Estimated `Fmax` (from worst-corner slack):** **`24.81 MHz`** (`40.314 ns` critical path @ `max_ss_100C_1v60`)
  - **Logic `CK` Profile (`LPDDR4-2133`)** and **synthetic `100 MHz` workload reference** in `reports/dv/g2a_v1_workloads.md` remain strictly separate from physical Sky130A timing.
- **PPA & Physical Sign-Off Summary (`reports/pnr/g2b_v1_sta_9corner_summary.md`, `reports/pnr/g2b_attempt2_before_after.md`):**
  - `58,937` OpenLane stdcells (`424,284 µm²`), `146,158` total post-route NL cells (`38,392` logic+CTS / **`3,703` diodes [`-92.5%` vs `r7`]** / `104,063` decap+fill+tap), `Die Area = 1,215,030 µm²`, `Core Area = 1,178,180 µm²`, `Core Utilization = 36.01%`, `Total Power = 11.97 mW` (`0.011969 W`), post-ECO DEF/DRT wirelength `2,422,003 µm`, `327,402` vias.
  - **Manufacturability & Verification Gates:** `Route DRC = 0`, `Magic DRC = 0`, `KLayout DRC = 0`, `KLayout XOR = 0`, `Netgen LVS = 0` (`Final result: Circuits match uniquely.`), **`Antenna = 0 net / 0 pin` (`Antenna Passed ✅`)**, `Critical Disconnected Pins = 0` (`1` noncritical: `s_axi_wlast` per §4.1).
  - **9/9 Corners Setup & Hold CLEAN (`0` violations, `TNS = 0`):**
    - Worst Setup (`max_ss_100C_1v60`): **`WNS = +9.686 ns`**, `TNS = 0`, `0` violations.
    - Worst Hold (`max_ff_n40C_1v95`): **`WNS = +0.169 ns`**, `TNS = 0`, `0` violations.
  - **Electrical DRC Honesty (`max_ss_100C_1v60`):** **`0` Liberty-exceeding slew pins** and **`0` Liberty-exceeding cap pins** (`sky130_fd_sc_hd__ss_100C_1v60.lib`, excl. external `clk` port `1.243564 > 0.75 ns`). Conservative SDC-only counts remain (`1,123` max slew, `307` max cap, `662` max fanout) — explicitly NOT labeled "electrically clean".
  - **Unconstrained Endpoints (`9/9` corners):** `4/4` verified constant `conb_1` ties (`pready=1`, `pslverr=0`, `s_axi_bresp[0]=0`, `s_axi_rresp[0]=0`).
- **Formal Logical Equivalence Checking (`flow/syn_lec/keypoint_cec.py`, `flow/syn_lec/run_g2b_lec.sh`):**
  - `1:1` FF-keypoint bijection (`4,514` name + `10` 64-vector sim = **`4,524 / 4,524`**, `0` unmatched), CTS positive `clk` polarity **`4,524 / 4,524`**, `remaining_seq_after_cut=0`, `9,098` ports checked, verbatim raw ABC positive & negative logs archived.
  - `rtl_vs_synth` (`reports/pnr/g2b_lec_rtl_vs_synth_summary.txt`): **`Networks are equivalent.` (`12.92 s`)**; negative mutation: **`Networks are NOT EQUIVALENT.` (`0.02 s`)**.
  - `rtl_vs_postroute` (`reports/pnr/g2b_lec_rtl_vs_postroute_summary.txt`, `107,766` physical-only cells stripped; `38,392` logic/CTS/`conb_1` kept): **`Networks are equivalent.` (`12.74 s`)**; negative mutation: **`Networks are NOT EQUIVALENT.` (`0.02 s`)**.
- **Strict 3-Mode Post-Layout GLS (`flow/gls/run_g2b_gls.sh`, `flow/gls/tb_g2b_mc_gls.v`, Icarus Verilog `14.0`):**
  - **Test 1 — Zero-Delay on FULL unmodified `146,158`-cell netlist (`reports/gls/g2b_gls_zero_delay.log`):** `GLS_SUMMARY: status=PASS checks=33 mismatches=0 dram_err=0 ref_cnt=4 ref_max_gap=93`.
  - **Test 2 — Derived Cell-Delay TT SDF GLS (`reports/gls/g2b_gls_sdf_derived_summary.txt`, `reports/gls/g2b_sdf_derived_meta.txt`):** `sdf_syntax_errors=0`, `chosen_val_undef=0`, `setup_violations=0`, **`MON_FF_CK2Q = 311 ps` vs SDF `311 ps` (`diff = 0 ps`)**, `GLS_TOP_EDGE rel_clk=2207ps` (`dfi_cmd_valid=1`), `GLS_SUMMARY: status=PASS checks=33 mismatches=0 dram_err=0 ref_cnt=4 ref_max_gap=93`.
    - *Honest G0.4 Scope Note:* Test 2 omits `97,162` top-level `INTERCONNECT` arcs (Icarus `14.0` `O(N²)` `$sdf_annotate` hang) and `9,040` negative `HOLD` lines are ignored by Icarus; interconnect RC delay & negative `HOLD` are covered by 9-corner OpenSTA SPEF sign-off.
  - **Test 3 — Intentional Setup Violation Self-Test (`reports/gls/g2b_gls_timing_viol_summary.txt`):** `sdf_syntax_errors=0`, **`setup_violations=16`**, **`target_hit=PASS`** (hits `u_axi_if`/`u_apb_csr` FFs).
- **Superseded Attempt 1 (`r7`, `4b8365a`):** Preserved in `reports/codex_audits/G2b_codex_audit.md` and compared side-by-side in `reports/pnr/g2b_attempt2_before_after.md` (`3/3` antenna, `49,476` diodes, `104`/`14` Liberty slew/cap).

---

## 9. Gate G3a (`v2.0` Stage 1) — Adaptive Idle-Row Precharge Timeout (`T`)

- **IP Version:** `32'h0002_0001` (`lpddr4_mc_top`).
- **New CSR Registers (`lpddr4_apb_csr.v`, locked with `CTRL.lock`, preserved across `warm_rst_n` when locked, cleared on `por_rst_n`):**
  - `0x01C` `CSR_POLICY_CFG_0` (RW/Lock): `[11:0] cfg_idle_timeout` (`T` cycles, reset `0`; locked writes ignored and set `ERR_STATUS[0]=1`).
  - `0x004` `CSR_CTRL[9:8]` `cfg_row_policy`: `2'd0 = ROW_POLICY_OPEN` (default, timeout disabled), `2'd1 = ROW_POLICY_TIMEOUT`.
  - `0x060` `CSR_PERF_IDLE_PRE_CNT` (RO, warm-resettable, snapshot-freezable/clearable): counts `PRE` commands fired specifically by idle-row timeout (`perf_ev_idle_pre`, aligned 1:1 with registered `cmd_fire`).
- **Idle Timer & Arbitration Semantics (`lpddr4_scheduler.v`):**
  - **Per-bank 12-bit saturating counter (`idle_cnt_q[0:7]`):** Anchored strictly on `cmd_fire`. Resets to `0` on `!rst_n`, `!bank_open[b]`, `PREA`, or any `cmd_fire` (`ACT`/`RD`/`WR`/`PRE`) targeting bank `b`; increments each cycle while bank `b` remains open and idle.
  - **Disable condition:** Disabled when `cfg_row_policy != ROW_POLICY_TIMEOUT` OR `cfg_idle_timeout == 0` (verified byte/cycle-identical parity with `v1.0` default: `1,070 == 1,070` cycles in Cocotb, `11,384 == 11,384` cycles in Codex's independent `v1.0-gds` parity bench).
  - **Pipeline compensation & earliest `PRE` timing (`G3a-F2`):** `eff_idle_thresh = (T >= 2) ? (T - 2) : 0`. Because `tRAS`, `tRTP`, and `WL + 8 + tWR` are measured from their respective command fires (not always `c_last`), the **earliest possible** observed DFI idle-timeout `PRE` cycle is:
    \[c_{\text{PRE,earliest}} = \max\!\big(c_{\text{last}} + \max(T, 2),\; c_{\text{ACT}} + t_{\text{RAS}},\; c_{\text{RD}} + t_{\text{RTP}}\;[\text{if RD}],\; c_{\text{WR}} + WL + 8 + t_{\text{WR}}\;[\text{if WR}]\big)\]
    (Example measured at `T=1`: `ACT→RD=20, RD→PRE=25 ⇒ ACT→PRE=45`; `WR→PRE=38, ACT→PRE=58`.) Furthermore, `bank_open`, `can_pre` (including `!ref_busy` / `tRFCab`), `!bk_has_ready_hit`, higher-priority commands, and 1-stage `!cmd_fire` pipeline spacing can push actual `c_PRE` later. When analyzing boundary races (especially at small `T`), always reference actual `c_PRE`.
  - **Ready-hit protection & incomplete-`AW` rule (`G3a-F1`):** `bk_has_ready_hit[b]` checks ALL valid, unissued, undone, **data-ready** (`!slot_is_wr || slot_wdata_ready`) pool slots targeting `(bank b, open row)` — suppressing timeout `PRE` even at `T = 1` while `tRCD`/`R2W`/`W2R`/`tCCD` blocks `CAS`. **An incomplete `AW` missing `WDATA` (`slot_wdata_ready == 0`) does NOT protect or pin the open row indefinitely.**
  - **Strict priority order (separate from classification):** `Init PREA > REFab > Ref PREA > !ref_quiesce:(CAS > ACT > Demand Miss-PRE > Idle-Row Timeout PRE)`. Timeout `PRE` never dequeues a slot, never asserts `classify_fire`, and never increments `PERF_ROW_MISS`. Note: arbitration priority determines which command wins the cycle; pre-ACT transaction classification (`ROW_HIT`/`ROW_MISS`/`ROW_EMPTY`) is recorded strictly when the transaction itself first fires `CAS`/`ACT`/`PRE` (after any contention, timing-guard delay, or refresh `PREA`).
  - **Exact arbitration edge boundary (assumes isolated same-row access, no contention/refresh, all timing guards permit, and timeout is limiting so uncontested `PRE` would otherwise fire at `c_PRE = c_last + T`; `c_arb = c_PRE - 1` due to 1-stage registered `cmd_fire`):**
    - **`AR`** accepted (`s_axi_arvalid && s_axi_arready`) at `<= c_last + T - 2` (`slot_valid == 1` and inherently data-ready before `c_arb = c_last + T - 1`), **OR `AW` whose final `W` beat (`w_line_done` → `slot_wdata_ready == 1`) completes at `<= c_last + T - 2`:** **data-ready hit BEATS timeout `PRE`** (`idle_pre == 0`, `row_hit` increments).
    - **`AW` accepted at `<= c_last + T - 2` whose `WLAST` has NOT completed before `c_arb = c_last + T - 1` (`slot_wdata_ready == 0`):** does **NOT** block timeout `PRE`; `PRE` fires at `c_last + T` (`idle_pre == 1`), and once `WDATA` arrives the write triggers a fresh `ACT` (`ROW_EMPTY`).
    - **`AR` accepted (or `WLAST` completing) on exact arbitration edge `c_last + T - 1`:** **already-arbitrated `PRE` fires at `c_last + T`** (`idle_pre == 1`), and the request observes `ROW_EMPTY`.
    - **`AR` accepted (or `WLAST` completing) at `>= c_last + T`:** observes `PRE` at `c_last + T` and `ROW_EMPTY`.
- **Verification & A/B Summary (`reports/dv/g3a_cocotb_timeout.log`, `reports/dv/g3a_ab_comparison.md`):**
  - Verilator `-Wall` (6/6 configs): `0` warnings; Icarus `-Wall -g2005 -tnull`: `0` errors, **`73` benign `@*` array-word sensitivity warnings** (`reports/dv/g3a_icarus_lint.log`); Yosys: `0 $dlatch`.
  - SymbiYosys formal (`reports/dv/g3a_formal.log`): **bounded `BMC + cover` (`3/3 PASS`) strictly on `apb_csr`, `v1_credit`, and `v1_refresh`** (incl. `$stable(cfg_idle_timeout)`, locked write `CSR_POLICY_CFG_0`, warm-reset cover) — **NOT** a formal proof of `lpddr4_scheduler`.
  - `test_g3a_timeout`: **`8/8 PASS`** (`T`-off parity, exact `T=64/65` `AR` boundary sweep `T-2`/`T-1`/`>=T`, **directed early-`W` vs late-`W` `AW` test across `FCFS` & `FR-FCFS`**, `T=1` zero-thrash + `WR->PRE=38`/`tRAS=45`, contention no-phantom count `b1 RD` at `+128` delaying `b0 PRE` to `+130`, dedicated short-`tREFI` refresh+stall stress `tREFI=292`/`refab=12`/`idle_pre + miss == obs_dfi_pre`, warm-reset lock, 32-run A/B matrix).
  - Full regression parity: `G1 E2E` **`6/6 PASS`**, `G2a p4_c4` **`13/13 PASS`**.
  - Raw tool logs are preserved verbatim (note `G3a-N1`: `git diff --check 538fe46^ 538fe46` reported `15` trailing whitespace lines across `3` raw logs [`1/2/12`], `0` in authored source/spec files).
  - Key A/B trade-offs (`100 MHz` synthetic sim ref — separate from `20.0 MHz` Sky130A hard macro; `Avg Req Lat (CK)` records `t0` before `send_aw`/`send_ar` so it includes AXI accept wait; in the dense A/B table `refresh_and_stall_stress` is the **trace name only** with `stall_mode=False` and `0 REFab`):
    - *Win (`sparse_bank_conflict`, `gap=96`):* `G3a_Open (T=off)` `2,946 cyc / 79.78 CK` (`17 miss / 1 empty`) → `T=32/64`: **`2,626 cyc / 62.00 CK`** (`1 miss / 17 empty / 16 idle PRE`, `-22.3%` latency).
    - *Win (`refresh_and_stall_stress` dense trace, `stall_mode=False`):* `910 cyc / 102.62 CK` → `T=64`: **`778 cyc / 88.12 CK`** (`32 → 0 miss`, `-14.5%` cycles).
    - *Honest trade-off (`sparse_row_hit`, `gap=96`):* `2,252 cyc / 41.00 CK` (`19 hit`) → `T=32/64`: `2,572 cyc / 57.00 CK` (`3 hit / 17 empty`, `+39.0%` latency when locality exceeds `T`).

---

## 10. Gate G3b (`v2.0` Stage 2) — Write-Drain Threshold & `idle_drain`

- **IP Version:** `32'h0002_0002` (`lpddr4_mc_top`).
- **New CSR Registers (`lpddr4_apb_csr.v`, locked with `CTRL.lock`, preserved across `warm_rst_n` when locked, cleared on `por_rst_n`):**
  - `0x020` `CSR_POLICY_CFG_1` (RW/Lock, reset `0`):
    - `[3:0] cfg_wr_hi_wm`: write-drain high watermark (`0` = threshold mode disabled; active `1..POOL_LINES`).
    - `[7:4] cfg_wr_lo_wm`: hysteresis low watermark; effective `eff_lo_wm = (cfg_wr_lo_wm < cfg_wr_hi_wm) ? cfg_wr_lo_wm : (cfg_wr_hi_wm - 1)` when `cfg_wr_hi_wm > 0`, else `0`.
    - `[8] cfg_idle_drain_en`: `1` = allow draining writes immediately whenever no eligible read exists in `bank_queue`.
    - `[15:12] cfg_wr_drain_cap`: max consecutive write CAS issued per drain episode while an eligible read waits (and max read CAS per granted `rd_turn_q` window; `0` defaults to `4`).
    - `[23:16] cfg_wr_starve_cap`: anti-starvation rescue threshold — read CAS count while an unblocked ready write waits before triggering `wr_drain_rescue_q` (`0` defaults to `16`).
  - `0x064` `CSR_PERF_WR_DRAIN_CNT` (RO, warm-resettable, snapshot-freezable/clearable): increments strictly when a `WR` CAS `cmd_fire` commits while `wd_active && (wr_drain_q || (cfg_idle_drain_en && !has_elig_rd))` (aligned 1:1 with registered `cmd_fire`, zero phantom counts).
- **Mode Scope & Exact Disabled Parity (`lpddr4_scheduler.v`):**
  - Active strictly when `wd_active = cfg_sched_frfcfs && ((cfg_wr_hi_wm != 4'd0) || cfg_idle_drain_en)`.
  - In **disabled mode** (`CSR_POLICY_CFG_1 == 0`) or **`FCFS`** (`cfg_sched_frfcfs == 0`), all write-drain state registers hold `0`, `perf_ev_wr_drain == 0`, and scheduling uses the exact unmodified G3a `bk_cand_*` path.
- **Strict Ready-Write Accounting (Anti-Double-Count / Anti-Phantom):**
  - `ready_wr_cnt` counts strictly `slot_valid && slot_is_wr && slot_wdata_ready && !slot_issued && !slot_done`.
  - **Excludes** incomplete `AW` requests missing `WDATA` (`!slot_wdata_ready`) AND already-issued `WR` commands awaiting `B` (`slot_issued == 1`).
  - `post_ready_wr_cnt = (wr_cas_fired && ready_wr_cnt > 0) ? (ready_wr_cnt - 1) : ready_wr_cnt` compensates for the 1-cycle registered `cmd_fire` pipeline before `slot_issued` updates.
- **Direction Holdoff, Anti-Starvation & Deadlock Freedom:**
  - **Why holdoff matters:** Issuing back-to-back commands of one direction continually reloads `t_w2r`/`t_r2w` (`30`/`25` CK), starving the opposite direction (measured on `G3a`: `988 CK` read starvation on 96 writes, `1,263 CK` write starvation on 96 reads).
  - **Protected turnaround (`prefer_wr` / `prefer_rd`):** When `prefer_wr` (`wr_drain_q && has_elig_wr && dfi_wr_fifo_room`), `RD CAS` is strictly held off so `t_r2w` expires cleanly (background `RD ACT/PRE` allowed only on banks with `!bk_wr_has[bi]`). When `prefer_rd` (`!prefer_wr && has_elig_rd && dfi_rd_fifo_room`), `WR CAS` is strictly held off so `t_w2r` expires cleanly (background `WR ACT` allowed on closed banks with `!bk_rd_has[bi]` only when `cfg_idle_drain_en || wr_drain_q`).
  - **`rd_turn_q` on ALL 4 exit branches (Codex precheck fix):** Whenever `wr_drain_q` exits (due to `!any_unblk_ready_wr`, `wr_drain_rescue_q` completing, `post_ready_wr_cnt <= eff_lo_wm`, OR `nxt_drain_cnt >= eff_drain_cap`) and `has_elig_rd == 1`, the FSM grants `rd_turn_q <= 1; rd_turn_cnt_q <= 0;`. While `rd_turn_q == 1`, `wr_drain_q` **cannot re-enter** until `RD` actually fires (`eff_drain_cap` reads) or `!has_elig_rd` — preventing newly arriving writes from resetting `drain_wr_cnt_q` and endlessly reloading `t_w2r`.
  - **Lone-write flush & `wr_blocks_rd` scope:** When `cfg_idle_drain_en == 0` and no eligible read exists, a lone ready write waits up to `wr_idle_hold_q == 32` CK so an arriving read can preempt it; it bypasses this hold immediately if `wr_blocks_rd || pool_all_valid`. *Exact RTL scope:* `wr_blocks_rd` asserts for **any** pending unissued, undone `RD` with `slot_hazard_blk == 1` (including same-ID `RD` ordering behind an older `RD`, not strictly `RAW` behind a `WR`).
  - **Priority & `REFab` dominance:** `Init PREA > REFab > Ref PREA > !ref_quiesce:(CAS > ACT > Demand Miss-PRE > Idle-Row Timeout PRE)`. Refresh hard deadline always overrides drain mode.
- **Verification & Honest Evidence Summary (`reports/dv/g3b_*`):**
  - Verilator `-Wall` (6/6 configs): `0` warnings; Icarus `-Wall -g2005 -tnull`: `0` errors, **`126` benign `@*` array-word sensitivity warnings** (`reports/dv/g3b_icarus_lint.log`); Yosys: `0 $dlatch` (`reports/pnr/g3b_yosys_check.log`).
  - SymbiYosys formal (`reports/dv/g3b_formal.log`): **bounded `BMC + cover` (`3/3 PASS`) strictly on `apb_csr` (extended with `$stable` + locked-write `ERR_STATUS[0]` + warm-reset cover on `CSR_POLICY_CFG_1`), `v1_credit`, and `v1_refresh`** — **NOT** a formal proof of `lpddr4_scheduler`.
  - Cocotb `test_g3b_wr_drain` (`reports/dv/g3b_cocotb_wr_drain.log`): **`9/9 PASS, 0 FAIL, 0 SKIP`** — incl. `N-1/N/N+1` exact order & `wr_drain` (`RRRW/0`, `WWRR/2`, `WRRW/1`, `WWRW/2`, `WWWR/3`), incomplete `AW` (`mid_wr_drain=0`) & issued `WR @ BVALID` (`wr_drain=0`) separation, `idle_drain` on/off (`4 CK` vs `35 CK` + `RW` preempt), hazards (`RAW=101 CK`, `WAR`, `WAR+indep WR`, 48 mixed w/ `W`-delay & `B/R` backpressure), short-`tREFI` (`calc_min_trefi(DEF_TIMING) = 282`, `30 REFab`, `0` watchdog errors, `ERR_STATUS[3]==0`), `IP_VERSION=0x0002_0002` + lock/warm-reset/snapshot/POR, and full 5-way A/B + Codex continuous-stream stress (`48`/`96` WRs w/ `gap=0/5 CK`).
  - Regression parity (`reports/dv/g3b_regression_parity.log`): `G1 E2E` **`6/6 PASS`**, `G2a p4_c4` **`13/13 PASS`**, `G3a p4_c4` **`8/8 PASS`**.
  - **Codex Continuous-Stream Starvation Stress (`p4_c4`, `FR-FCFS`, `T=off`, `tREFI=61440`, `drain_cap=4`, `starve_cap=16`; exact CK may vary slightly vs Icarus due to injection phase):**
    - `G3a_base (hi=0, lo=0, idle=0)`: Case A `AR→RD` = **`988 CK`** (`96/96 WR`) | Case B `WLAST→WR` = **`1,263 CK`** (`96/96 RD`, `89` after `WLAST`).
    - `G3b (hi=1, lo=0, idle=0/1)`: Case A = **`36 CK`** (`7/96 WR`, **27.4×**) | Case B = **`23 CK`** (`7/96 RD`, `0` after `WLAST`, **54.9×**).
    - `G3b (hi=2, lo=0, idle=0/1)`: Case A = **`66 CK`** (`9/96 WR`) | Case B = **`245 CK`** (`23/96 RD`, `16` after `WLAST` = exact `starve_cap=16`).
    - `G3b (hi=2, lo=1, idle=0)`: Case A = **`50 CK`** (`7/96 WR`) | Case B = **`245 CK`** (`23/96 RD`, `16` after `WLAST`).
    - `G3b (hi=0, lo=0, idle=1)`: Case A = **`26 CK`** (`6/96 WR`) | Case B = **`245 CK`** (`23/96 RD`, `16` after `WLAST`).
  - **5-Way A/B Highlights (`reports/dv/g3b_ab_comparison.md`, same `G3b` RTL toggling CSRs, `T=64` held constant across G3a/G3b):**
    - `random_mix` (64 reqs): `G3a_T64` `1,361 cyc / 94.5 CK / 25 turns` → `G3b_Thresh` / `G3b_ThreshIdle`: **`14 turns` (`-44.0%` R2W/W2R turnarounds)**, `1,655 / 1,517 cyc` (`118.0 / 109.1 CK`, write-batching trade-off).
    - `stride_l2_conflict` (32 reqs): `G3a_T64` `2,293 cyc / 330.5 CK` → `G3b_IdleOnly`: **`2,059 cyc / 303.5 CK`** (`-10.2%` cycles, `4 hit / 23 miss`).
    - `sparse_bank_conflict` (`gap=96`): `G3b_IdleOnly` / `G3b_ThreshIdle` preserve full `G3a_T64` gain (**`2,626 cyc / 62.0 CK`**), whereas `G3b_Thresh` alone adds `+138 cyc` (`2,764 cyc / 70.2 CK`) from `wr_idle_hold=32` on lone writes.

---

## 11. Gate G3c (`v2.0` Stage 3) — Per-Bank Refresh (`REFpb`)

- **IP Version:** `32'h0002_0003` (`lpddr4_mc_top`).
- **New CSR Registers (`lpddr4_apb_csr.v`, locked with `CTRL.lock`, preserved across `warm_rst_n` when locked, cleared on `por_rst_n`):**
  - `0x024` `CSR_REF_CFG_1` (RW/Lock, reset `32'h0060_0000`):
    - `[0] cfg_ref_mode_pb`: `0` = `REFab` (default, 100% G2a/G3a/G3b parity), `1` = `REFpb` round-robin (`0→1→...→7→0`).
    - `[27:16] cfg_trfcpb`: per-bank refresh recovery `tRFCpb` (`12` bits, default `96` CK).
  - `0x068` `CSR_PERF_REFPB_CNT` (RO, warm-resettable, snapshot-freezable/clearable): counts `REFpb` commands fired (`perf_ev_refpb`, aligned 1:1 with registered `cmd_fire` where `cmd_type == REFPB && cmd_bank == ref_pb_bank_q`).
- **Exact Per-Bank vs Inter-`REFpb` Interval Distinction (`G3c-F1`):**
  - `cfg_trefi` stays the **per-bank** refresh deadline window `tREFI` (`4,164` CK nominal).
  - **`tREFIpb = floor(cfg_trefi / 8)`** (`{3'd0, cfg_trefi[15:3]}`) is the **upper bound** on the interval between two consecutive `REFpb` commands (NOT a fixed firing cadence). Each `REFpb` targets **one** bank in strict round-robin order `0→1→...→7→0`, so the same bank is revisited every **8** commands and its consecutive refresh gap is `<= 8 × tREFIpb <= cfg_trefi` within a continuous running epoch.
  - Because `lpddr4_refresh_ctrl.v` reloads `ref_timer_q` upon actual `REFpb` fire, enters quiesce early (`pb_quiesce_margin`), and issues `REFpb` as soon as legal, the **actual** inter-`REFpb` spacing can be substantially **shorter** than `tREFIpb` (trade-off: higher refresh count/overhead). Measured examples at `tREFI=1,600` (`tREFIpb=200`): idle `~119 CK` (`35` `REFpb` in `~4,160 CK`); active `multi_bank_stream_long` had `29` `REFpb` in `4,139 CK`.
- **Pre-Lock Minimum Period Check (`min_pb_period_17`, Codex precheck fix):**
  - `pb_qmargin_16 = max(tRAS, WL+8+tWR, RL+8+tRTP) + tRP + tRRD + 6`
  - `pb_act_wait_16 = max(max(tRFCpb, 2) + 2, tRRD)`
  - `min_pb_period_17 = pb_qmargin_16 + pb_act_wait_16`
  - Lock (`CTRL[0]=1`) is rejected with `ERR_STATUS[0]=1` if `floor(cfg_trefi / 8) < min_pb_period_17`, preventing shared-`t_rr_act` livelock where back-to-back `REFpb` starves `ACT`. Default profile keeps `min_pb_period_17 = 82 + max(98, 11) = 180` (`tREFI >= 1,440`). Verified `N-1/N` forward-progress boundaries after `>=1 REFpb`: `tRFCpb=8` (`736` rejected / `744` allowed + `ACT/RD`), `tRRD=100` (`2,160` rejected / `2,168` allowed + `ACT/RD`).
- **Timing Guard & Concurrent 7-Bank Overlap (`lpddr4_timing_guard.v`, `lpddr4_scheduler.v`):**
  - Tracks per-bank `t_refpb_bank[0:7]` and global `t_refpb_glob` (`sub2_12(cfg_trfcpb)`), plus bidirectional `tRRD` via shared `t_rr_act`:
    - `PRE(b) → REFpb(b) >= tRP`
    - `REFpb(b) → ACT(b) / REFpb(b) >= tRFCpb`
    - `REFpb(b) → REFpb(other) >= tRFCpb` (`tPBR2PBR`)
    - `ACT(other) → REFpb(b) >= tRRD` **and** `REFpb(b) → ACT(other) >= tRRD`
  - `bank_ref_blk = ref_quiesce_mask | bank_refpb_busy` blocks **only** the refreshing/quiesced bank while leaving the other **7 banks** eligible (`ACT`/`PRE`/`RD`/`WR`); **note that global `tRRD` (`t_rr_act`) still constrains `ACT` timing on other banks** relative to `REFpb`.
  - Strict priority mux: `Init PREA > REFab > Ref PREA > ref_req_refpb > ref_req_pre_pb > !ref_quiesce:(CAS > ACT > Demand Miss-PRE > Idle-Timeout PRE)`.
- **Verification & Honest Evidence Summary (`reports/dv/g3c_*`):**
  - Verilator `-Wall` (6/6 configs): `0` warnings; Icarus `-Wall -g2005 -tnull`: `0` errors, **`126` benign `@*` array-word sensitivity warnings** (`reports/dv/g3c_icarus_lint.log`); Yosys: `0 $dlatch` (`reports/pnr/g3c_yosys_check.log`).
  - SymbiYosys formal (`reports/dv/g3c_formal.log`, `G3c-N1`): **bounded `BMC + cover` (`4/4 PASS`: `apb_csr`, `v1_credit`, `v1_refresh`, AND new `v2_refpb` [`BMC=40 / 262s`, `cover=64 / 20s`, reduced abstract profile `tREFIpb=28, qmargin=20`])**. Within that horizon, `BMC` proves `cycles_since_refpb <= 28` (zero `+1` loophole), `!bank_open[cmd_bank]`, `can_refpb[cmd_bank]`, and matching round-robin `exp_bank` index on fired commands; `cover` witnesses `>= 2` consecutive `REFpb`s (**NOT** a full `8→9`-command `7→0` wrap — full `7→0` wrap evidence comes from Cocotb `test_g3c_idle_window_full_rotation_and_wrap`, and this is **NOT** a formal proof of `lpddr4_scheduler` or arbitrary JEDEC timings).
  - Cocotb `test_g3c_refpb` (`reports/dv/g3c_cocotb_refpb.log`): **`8/8 PASS, 0 FAIL, 0 SKIP`** — incl. idle `2.6*tREFI` (`0..7` wrap `>=2×`, **exact `==` APB snapshot check at 3 freeze edges `35,36,37` with zero `±1` tolerance**), exact observed guard mins (`tRP→REFpb=20`, `tRFCpb=96`, `ACT→REFpb=11`, `REFpb→ACT=11`), concurrent overlap (`152` ops in dedicated test, `245` under prolonged `128`-op `W`-delay + `B/R` stall + `T=16` + `WD` stress, `338` in A/B), `N-1/N` pre-lock bounds (`736/744`, `2160/2168`), negative watchdog self-test (`+1 CK` & bank-order error), and `REFab` vs `REFpb` A/B.
  - Regression parity (`reports/dv/g3c_regression_parity.log`): `G1 E2E` **`6/6`**, `G2a p4_c4` **`13/13`**, `G3a p4_c4` **`8/8`**, `G3b p4_c4` **`9/9`**.
  - **A/B Highlight (`reports/dv/g3c_ab_comparison.md`, same `G3c` RTL toggling ONLY `CSR_REF_CFG_1[0]`):**
    - `multi_bank_stream_long @ tREFI=1600` (the **only** trace long enough for active `REFab=2` vs `REFpb=29`): `4,342 cyc / 108.4 avg / 429 max` → **`4,139 cyc (-4.7%) / 101.8 avg (-6.1%) / 263 max (-38.7%)`**, with **`338` real concurrent ops** during `tRFCpb`.
    - Shorter traces (`multi_bank_stream_long @ 4164`, `random_mix`, `cpu_mix`, `ai_burst`, `refresh_and_stall_stress @ 1600`) complete with `REFab=0` inside the finite window, so only `multi_bank_stream_long @ 1600` directly compares steady-state refresh overhead.

---

## 12. Gate G3d (`v2.0` Stage 4) — Byte-Accurate W2R Forwarding

- **IP Version:** `32'h0002_0004` (`lpddr4_mc_top`).
- **New CSR Fields (`lpddr4_apb_csr.v`, locked with `CTRL.lock`, preserved across `warm_rst_n` when locked, cleared on `por_rst_n`):**
  - `0x020` `CSR_POLICY_CFG_1[9]` `cfg_w2r_fwd_en`: `0` = disabled (default, exact G3c parity), `1` = enable byte-accurate W2R forwarding from live pool write slots.
  - `0x06C` `CSR_PERF_W2R_FWD_CNT` (RO, warm-resettable, snapshot-freezable/clearable): counts forwarded Reads committed strictly in `lpddr4_data_pool.v` (`perf_ev_w2r_fwd`).
- **3-Stage Forwarding Microarchitecture (`lpddr4_data_pool.v`):**
  - **Stage A (Eligibility + `fwd_src_mask` Matrix):** A Read slot `r` is forward-eligible (`slot_fwd_elig[r]`) iff `cfg_w2r_fwd_en == 1`, `r` is valid, un-enqueued, unissued, and undone, **zero** older same-line Writes are missing `WDATA` (`!fwd_inc_older` — strictly blocks forwarding behind an incomplete `W2` even if an even-older `W1` has full mask!), and the bitwise OR union of all ready older same-line Write masks equals `64'hFFFF_FFFF_FFFF_FFFF`. Stores `fwd_src_mask[r][j]` using constant-index loops to avoid false `$mem` combinational loops in Yosys/SMT2.
  - **Stage B (Selection & Anti-Double-Enqueue):** Picks the oldest forward-eligible Read (`w2r_fwd_fire`, `w2r_fwd_slot`), defense-in-depth excluding same-cycle `enq_fire`. In `lpddr4_mc_top.v`, auto-enqueue gates both outer/inner loops with `!slot_issued && !slot_done && !slot_fwd_elig`, so a forwarded Read **never** enters `bank_queue` or issues a `DFI_RD`.
  - **Stage C (64-Byte Newest-Older-Write Merge):** Uses a constant-index mux over `fwd_src_mask` (zero dynamic reads of `slot_bank/row/col`) and selects, for each byte `0..63`, the **newest** older ready same-line Write with `slot_strb[j][byte] == 1` (`if (age_q[j][k]) fwd_beaten = 1'b1`). Commits `slot_data`, `slot_issued <= 1`, `slot_done <= 1`, `perf_ev_w2r_fwd <= 1`. Pool credit (`used_cnt`) frees normally on AXI `RLAST && RREADY`.
- **Same-ID Read Response Ordering Guard:**
  - In `r_rsp_avail`, a done Read `ri` is blocked behind **any** older valid Read `rj` satisfying `slot_done[rj] || (slot_id[rj] == slot_id[ri])`, guaranteeing a forwarded younger Read can never overtake an older same-ID DRAM Read even under `RREADY=0` stalls.
- **Exact Accounting Invariants:**
  - `DFI_RD + PERF_W2R_FWD_CNT == total_RD`
  - `PERF_RD_CNT == total_RD` (retires on AXI `RLAST && RREADY`)
  - `PERF_WR_CNT == total_WR` (retires on AXI `BVALID && BREADY`)
  - `PERF_ROW_HIT + PERF_ROW_MISS + PERF_ROW_EMPTY == total_WR + DFI_RD`
- **Verification, Mutation #5 & Honest Scope (`reports/dv/g3d_*`):**
  - Verilator `-Wall` (6/6 configs): `0` warnings; Icarus `-Wall -g2005 -tnull`: `0` errors, **`142` benign `@*` array-word sensitivity warnings** (`reports/dv/g3d_icarus_lint.log`); Yosys: `0 $dlatch` (`reports/pnr/g3d_yosys_check.log`).
  - SymbiYosys formal (`reports/dv/g3d_formal.log`): **bounded `BMC + cover` (`4/4 PASS`: `apb_csr` [extended w/ `cfg_w2r_fwd_en`], `v1_credit` [ZERO logic loops after `fwd_src_mask` fix; **note `cfg_w2r_fwd_en` is tied to `0` in `v1_credit.sv`, so forwarding itself is NOT formally proved in `v1_credit.sv`**], `v1_refresh`, `v2_refpb`)**.
  - Cocotb `test_g3d_w2r_fwd` (`reports/dv/g3d_cocotb_w2r_fwd.log`): **`7/7 PASS, 0 FAIL, 0 SKIP`** — incl. 2-way (`[16..47]`) & 3-way (`[24..39]`) overlapping masks, `mask==0` (alone fallback + `full->mask0` fwd), partial union missing byte `32` (safe DRAM fallback), `W1->R1->W2->R2` WAR (full & partial), incomplete `W2` blocking fwd even behind full `W1`, slot reuse + same-ID `R` under `B/R` stalls + active `REFpb` (`tREFI=1440`, `5` fwd, `13 REFpb`), CSR lock/warm-reset/snapshot/POR (`IP_VERSION=0x0002_0004`).
  - **Mutation #5 (`MUT_W2R_OLDEST`, `reports/dv/g3d_mut5_w2r_oldest.log`):** **KILLED** with strict regex parser (`MUT5_RC=2`, negative self-tests rejecting positive & unrelated-fail logs): `AssertionError: OVERLAP_BYTE_MISMATCH (2way_overlap): bytes=[16, 17, 18, 19, 20, 21, 22, 23] got=20 exp=b0`, `TESTS=1 PASS=0 FAIL=1 SKIP=0`.
  - Regression parity (`reports/dv/g3d_regression_parity.log`): `G1 6/6`, `G2a p4_c4 13/13`, `G3a p4_c4 8/8`, `G3b p4_c4 9/9`, `G3c p4_c4 8/8` ALL PASS.
  - **A/B Highlight (`reports/dv/g3d_ab_comparison.md`, same `G3d` RTL toggling ONLY `CSR_POLICY_CFG_1[9]`, `T=64 + WD + REFpb`):**
    - `raw_producer_consumer` (64 reqs): `1,449 → 1,105 cyc` (**`-23.7%`**), avg **`103.8 → 75.5 CK` (`-27.3%`)**, `DFI RD`: **`32 → 21` (`-34.4%`)**, `11` forwards.
    - `cpu_mix` (48 reqs): `1,195 → 1,116 cyc` (**`-6.6%`**), avg **`115.2 → 103.5 CK` (`-10.2%`)**, `2` forwards.
    - `random_mix` (64 reqs): `1,587 → 1,635 cyc` (`+3.0%` honest scheduling-order ripple, `1` forward).
