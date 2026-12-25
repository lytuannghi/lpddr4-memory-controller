# G0 Tiny-Macro Pilot — Physical Design & LEC Summary (`tiny_pipe`)

- **PDK:** `sky130A` (`open_pdks 0fe599b2afb6708d281543108caf8310912f54af`), stdcell `sky130_fd_sc_hd`
- **Flow:** OpenLane `v2.3.10` (`ghcr.io/efabless/openlane2@sha256:37c3bd4ea0534a276cb2deb88d601044857bad2807b9bc5b36efe9d02c62624e`)
- **Design:** `tiny_pipe` (`FF -> combinational logic -> FF`), target `100 MHz` (`10.0 ns` period), die `90 µm × 90 µm`
- **Label:** Educational RTL-to-GDSII pilot macro on experimental Sky130 PDK (not a production tapeout)

## Sign-off Metrics (`reports/pnr/g0_pilot_metrics.json`)

| Metric | Value | Status |
| :--- | :--- | :--- |
| Standard cells | `204` (`1325.02 µm²`) | OK |
| Die / Core area | `8100 µm²` / `5348.88 µm²` (`24.77%` util) | OK |
| Total power (typ) | `0.268 mW` (`0.000268 W`) | OK |
| Setup WS / TNS / Vio (9 corners) | `+5.263 ns` / `0` / `0` | **PASS** |
| Hold WS / TNS / Vio (9 corners) | `+0.114 ns` / `0` / `0` | **PASS** |
| Magic DRC errors | `0` | **PASS** |
| KLayout DRC errors | `0` | **PASS** |
| Route DRC errors | `0` | **PASS** |
| Netgen LVS errors | `0` | **PASS** |
| Antenna violating nets / pins | `0` / `0` | **PASS** |
| Yosys LEC (`RTL <-> 06-yosys-synthesis`) | `10/10 $equiv proven, 0 unproven` | **PASS** |
| Yosys LEC (`RTL <-> final post-route`) | `10/10 $equiv proven, 0 unproven` | **PASS** |

## Corners Covered (9 OpenSTA Corners)
`{max, min, nom}` × `{ff_n40C_1v95, ss_100C_1v60, tt_025C_1v80}` — all 9 corners have `WNS = 0`, `TNS = 0`, `0` setup violations, `0` hold violations.
- Note: `setup_r2r__ws` is `inf` on `ff`/`tt` corners because `tiny_pipe` is a tiny 2-stage macro whose worst setup paths are I/O-bounded on faster corners; worst R2R corner `max_ss_100C_1v60` is `+5.263 ns`.

## Generated Artifacts (on `eda-vm` under `flow/pilot_tiny_macro/runs/g0_pilot/final/`)
`gds/tiny_pipe.gds`, `lef/tiny_pipe.lef`, `lib/*/*.lib` (9 corners), `spef/*/*.spef` (min/nom/max), `sdf/*/*.sdf` (9 corners), `nl/tiny_pipe.nl.v`, `pnl/tiny_pipe.pnl.v`, `sdc/tiny_pipe.sdc`, `spice/tiny_pipe.spice`.

## Evidence Files
- `reports/g0_env_versions.txt`
- `reports/pnr/g0_pilot_metrics.json`
- `reports/pnr/g0_pilot_openlane.log`
- `reports/pnr/g0_lec_rtl_vs_synth.log`
- `reports/pnr/g0_lec_rtl_vs_postroute.log`
