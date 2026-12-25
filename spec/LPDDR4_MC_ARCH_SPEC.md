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
