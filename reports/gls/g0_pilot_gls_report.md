# G0 Tiny-Macro Pilot — Post-Layout SDF GLS Capability Report (`tiny_pipe`)

## Honest GLS Capability Classification (Locked for G2b & G5)
> **`Delay-annotated GLS + positive SETUP checks` (Icarus Verilog 14.0)**
> *Negative `HOLD` timing checks are **NOT** supported by Icarus Verilog 14.0 when annotating Sky130 `$setuphold` limits. Full multi-corner setup & hold sign-off relies on OpenSTA 9-corner STA (`WNS >= 0`, `TNS = 0`).*

## Measured Results (`nom_tt_025C_1v80.sdf`, `timescale 1ps/1ps`)

| Test Mode | Raw Log | `dut._148_` `CK→Q` Rise / Fall | Top `out_y` Offset | SDF Errors | Functional Result |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Zero-delay (`-DFUNCTIONAL -gno-specify`)** | `reports/gls/g0_pilot_zero_delay.log` | `0 ps` / `0 ps` | `0 ps` | `0` | **PASS (5/5 checks, 0 mismatches)** |
| **Raw untouched SDF (`-gspecify -ginterconnect`)** | `reports/gls/g0_pilot_sdf_raw.log` | **`356 ps` / `326 ps`** (exact SDF match!) | `777–814 ps` | `54` *(2 missing header `typ` + 52 neg-HOLD before SETUP)* | **PASS (5/5 checks, 0 mismatches)** |
| **Derived SDF** *(fill header `typ` where `min==max`; reorder `SETUP` before `HOLD`)* | `reports/gls/g0_pilot_sdf_derived.log` | **`356 ps` / `326 ps`** (exact SDF match!) | `777–814 ps` | `52` *(only negative `HOLD` rejected by Icarus 14.0)* | **PASS (5/5 checks, 0 mismatches)** |
| **Intentional timing violation** *(derived SDF, sweeping `in_b[0]` around `posedge clk`)* | `reports/gls/g0_pilot_timing_viol.log` | N/A | N/A | `52` | **Positive `SETUP` VIOLATION CAUGHT on `dut._148_`** (`limit=101 ps` → `Q=x`) |

## SDF Reference Verification (`dut._148_`, `sky130_fd_sc_hd__dfxtp_1`)
- Raw SDF (`nom_tt_025C_1v80`) arc counts: `IOPATH = 255`, `INTERCONNECT = 272`, `SETUP = 52`, `HOLD = 52`.
- Derived SDF arc counts: **identical** (`IOPATH = 255`, `INTERCONNECT = 272`, `SETUP = 52`, `HOLD = 52`), `hold_lines_reordered = 52`.
  - Original SHA256: `29bdb0b9e5379b41b33b7ba80f6edd23c1873de3bb5eda8104c20fc63c1dd894`
  - Derived SHA256: `10032da651b32a171e11e34d7ee1de8a9c9a3b58cb2a12c95f98c6b98db0a819`
  - Exact diff archived in `reports/gls/g0_pilot_sdf_derived.diff`.
- `_148_` SDF `IOPATH CLK Q`: rise **`0.356 ns` (`356 ps`)**, fall **`0.326 ns` (`326 ps`)** → **exact match** to simulated `FF148_CK2Q delta=356ps` / `delta=326ps`.
- `_148_` SDF `SETUP (negedge D) (posedge CLK)`: `0.101 ns` (`101 ps`) → **triggered** in violation test:
  - `Timing violation: $setuphold setup at 85.317 (module units), interval=0.1 limit=0.101, ... scope=tb_tiny_pipe_gls.dut._148_` → `Q=x`
  - `Timing violation: $setuphold setup at 95.317 (module units), interval=0.05 limit=0.101, ... scope=tb_tiny_pipe_gls.dut._148_` → `Q=x`

## Untouched Timing Cell Subset Provenance
- Full `sky130_fd_sc_hd.v` fails elaboration in Icarus 14.0 due to unused analog cell `sky130_fd_sc_hd__lpflow_bleeder_1` referencing `VPWR` without power pins.
- We extracted only the 33 untouched non-`FUNCTIONAL` cell modules used in `tiny_pipe.nl.v` plus one empty physical-only stub `sky130_ef_sc_hd__decap_12` (zero ports, zero timing).
  - Details & SHA256 archived in `reports/gls/g0_pilot_timing_subset_meta.txt`:
    - `source_sha256 = fbf3b406a2ee7b47e4d28ab3f2ebf80e2a755a316fe8fb1f4b1873f71b563f3b`
    - `subset_sha256 = 5d50419f48af856cd46c1f9a79384bde8342ad0eb459b412a2f6c0011006fb30`

## Implication for G2b & G5
- In G2b and G5, run **both** zero-delay GLS and SDF delay-annotated GLS (`-gspecify -ginterconnect`, transparently documenting any remaining Icarus negative-HOLD `SDF ERROR` lines) — **never** claim "full negative-hold timing-checked SDF GLS" unless verified on a commercial simulator (Questa/Xcelium batch) that supports negative `$setuphold` limits.
