# Requirement Traceability Matrix (RTM)

| REQ-ID | Gate | Requirement | Verification Method | Evidence Path |
| :--- | :---: | :--- | :--- | :--- |
| `REQ-MAP-01` | G1 | All 4 mapper modes (`RoBaCo`, `RoCoBa`, `RoBaCo-XOR`, `RoBaCo-XOR1`) are bijective (no alias) on `[29:6]` with invariant byte offset `[5:0]` | SymbiYosys BMC (2-address no-alias + closed-form inverse) | `reports/dv/g1_formal_addr_mapper.log` |
| `REQ-MAP-02` | G1 | `RoBaCo-XOR` and `RoBaCo-XOR1` are distinct non-duplicate modes | SymbiYosys `cover` + Cocotb E2E coordinate check | `reports/dv/g1_formal_addr_mapper.log`, `reports/dv/g1_cocotb_e2e.log` |
| `REQ-CSR-01` | G1 | APB3 write commits strictly on `PSEL && PENABLE && PWRITE && PREADY`; atomic `CTRL.lock` rejects subsequent locked writes & sets `locked_wr_err` | SymbiYosys BMC + Cocotb `test_apb_csr_and_warm_reset` | `reports/dv/g1_formal_apb_csr.log`, `reports/dv/g1_cocotb_e2e.log` |
| `REQ-CSR-02` | G1 | `warm_rst_n` preserves `CTRL.lock`, `ADDR_MAP_CFG`, `TIMING_CFG_*`, `REF_CFG` when locked; `por_rst_n` clears all | SymbiYosys BMC + Cocotb `test_apb_csr_and_warm_reset` | `reports/dv/g1_formal_apb_csr.log`, `reports/dv/g1_cocotb_e2e.log` |
| `REQ-CSR-03` | G1 | On `ERR_STATUS`, same-cycle SW `W1C` takes priority over HW set | SymbiYosys BMC + Cocotb `test_apb_csr_and_warm_reset` | `reports/dv/g1_formal_apb_csr.log`, `reports/dv/g1_cocotb_e2e.log` |
| `REQ-AXI-01` | G1 | Upper address bits `AxADDR[31:30]` decoded before truncating to 30-bit; valid 64 B aligned `INCR` 8-beat read/write completes with exact data | Cocotb `test_all_4_mapper_modes_e2e`, `test_slverr_256_beat_both_directions` | `reports/dv/g1_cocotb_e2e.log` |
| `REQ-AXI-02` | G1 | Unsupported requests (incl. **256-beat** `AxLEN=255`, bad size/burst/alignment/high-addr/unlocked) return `SLVERR` for full `AxLEN+1` beats on **both Write & Read** without touching DRAM | Cocotb `test_slverr_256_beat_both_directions` | `reports/dv/g1_cocotb_e2e.log` |
| `REQ-AXI-03` | G1 | Per-lane `WSTRB[7:0]` byte-enables preserved independently across all 64 bytes | Cocotb `test_per_lane_byte_enable` | `reports/dv/g1_cocotb_e2e.log` |
| `REQ-AXI-04` | G1 | Valid 64 B traffic interleaved with `SLVERR` (1..256 beat) and heavy `WVALID`/`BREADY`/`RREADY` stalls produces 0 mismatch and 0 deadlock | Cocotb `test_interleaved_valid_errors_and_stalls` | `reports/dv/g1_cocotb_e2e.log` |
| `REQ-DFI-01` | G1 | Single `cmd_fire` event drives `dfi_cmd_valid`, observed DFI command-pair gaps (`tRCD`, `tRP`, `tRAS`, `WR->PRE`, `RD->PRE`, `WL=10`, `RL=20`, `W2R`, `R2W`, 8-cycle burst len), and exact pre-ACT `(hit,miss,empty)` tuples | Cocotb DFI cycle-gap monitor assertions + `test_all_4_mapper_modes_e2e` + `test_warm_reset_mid_flight_and_perf_retire_stall` | `reports/dv/g1_cocotb_e2e.log`, `reports/dv/g1_verilator_lint.log`, `reports/pnr/g1_yosys_synth_check.log` |
| `REQ-V1-POOL` | G2a | Shared Data Pool (`POOL_LINES=2/4/8`) + Global descriptor reserve-on-ACCEPT, no double-alloc/free, no deadlock | Cocotb + UVM + Formal | Pending G2a |
| `REQ-V1-SCH` | G2a | 8 per-bank metadata queues (`CQ_DEPTH=2/4`), `FCFS`/`FR-FCFS`, bank RR + intra-bank fairness test | Cocotb + UVM + SVA | Pending G2a |
| `REQ-V1-HAZ` | G2a | Global `RAW/WAR/WAW` hazard serialization from `ACCEPT` (incl. incomplete `AW`) to commit | UVM + Formal | Pending G2a |
| `REQ-V1-REF` | G2a | `REFab` hard deadline with early quiesce even under long AXI stalls | UVM + SVA + Formal | Pending G2a |
| `REQ-V1-GDS` | G2b | `v1.0` Sky130A Hard Macro GDSII: LEC, 9-corner STA `WNS>=0/TNS=0`, DRC=0, LVS=0, Antenna=0, GLS | OpenLane 2 + Yosys LEC + Icarus GLS | Pending G2b |
| `REQ-V2-EXT` | G3a–d | A/B extensions: Idle-Row Timeout, Write-Drain Threshold, `REFpb`, Byte-accurate W2R Forwarding | Cocotb A/B + UVM + SVA + Formal | Pending G3a–d |
| `REQ-V2-INT` | G4 | Integrated `v2.0` regression, coverage, 5/5 mutation killed | Cocotb + Questa + SBY | Pending G4 |
| `REQ-V2-GDS` | G5 | Re-harden `v2.0` (or explicitly report `v1.0 GDS + v2.0 RTL/DV` if budget exceeded) | OpenLane 2 + LEC + GLS | Pending G5 |
| `REQ-PORT` | G6 | Clean checkout reproduce, public-safety audit, portfolio README, 3 bug case studies | Git clean check + Codex G6 | Pending G6 |
