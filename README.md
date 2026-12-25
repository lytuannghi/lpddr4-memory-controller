# LPDDR4 Memory Controller — Full-Flow ASIC (Educational Sky130 Macro)

> **Current Status:** `G0 — Infrastructure, Toolchain Pinning & Tiny-Macro SDF GLS Pilot` (in progress).
> No controller RTL or silicon metrics are claimed yet.

## Scope & Honest Engineering Boundaries
- **Target:** Digital LPDDR4 Memory Controller ASIC (`AXI4 subset 64-bit + APB3 CSR → DFI-style 1:1 logical x32 [2×x16 lockstep]`).
- **Technology:** Educational RTL-to-GDSII Hard Macro on experimental **Sky130 (`sky130_fd_sc_hd`)** PDK via **OpenLane 2**. Not a production tapeout and does not include an analog DDR PHY or IO padring.
- **Logic Profile vs. Physical Clock:** Architecture exploration (`LPDDR4-2133` logic `CK` timing profile) is kept strictly separated from the Sky130 physical clock target (`100 MHz`).
- **Public-Safety Note:** This repository contains only clean, self-authored RTL, verification harnesses, public workload generators, and curated reports. No private external source code or raw traces are included.

## Planned Gate Progression
`G0 (Pilot)` → `G1 (Spec/RTM + 1-Line E2E)` → `G2a (v1.0 RTL + Full DV)` → `G2b (v1.0 Hard Macro GDSII + GLS)` → `G3a–d (v2.0 A/B Extensions)` → `G4 (v2.0 Integration & Coverage)` → `G5 (v2.0 Re-Harden)` → `G6 (Clean Checkout & Portfolio Release)`

## Directory Layout
```text
spec/       Architecture spec, CSR map, timing table, DFI contract, RTM, WaveDrom
rtl/        Synthesizable Verilog-2005 RTL
dv/         unit/ (Cocotb+Verilator), uvm/ (Questa), sva/, formal/, mutation/
models/     Behavioral DRAM responder & self-authored public workload generators
flow/       pilot_tiny_macro/, syn_lec/, openlane2/, gls/
scripts/    VM sync, environment check, regression & audit helpers
reports/    codex_audits/, dv/, pnr/, gls/
```
