# Gate G2b — `v1.0` Hard Macro Sign-Off Summary (`p4_c4`, Sky130A `20.0 MHz / 50.0 ns`)

- **Run Tag:** `g2b_v1_p4c4_20mhz_r7` (`openlane_rc=0`)
- **PDK / Tool:** `sky130A` (`sky130_fd_sc_hd`), `ghcr.io/efabless/openlane2:2.3.10`
- **Physical Clock:** **`20.0 MHz` (`50.0 ns`)** — *Logic CK (`LPDDR4-2133`) & synthetic `100 MHz` workload ref kept strictly separate.*
- **Post-Layout Worst-Corner `Fmax`:** **`24.75 MHz`** (`40.402 ns` critical path @ `max_ss_100C_1v60`)
- **RTL Config:** `POOL_LINES=4, CQ_DEPTH=4` (frozen `df7c399` RTL; `g2b_rtl_sha256.txt`)

## 1. Physical & Verification Sign-Off Gates

| Metric | Value | Gate Target |
| :--- | :---: | :---: |
| Stdcell Count | 104427 | — |
| Stdcell Area (`µm²`) | 536986 | — |
| Die Area (`µm²`) | 1215030 | — |
| Core Area (`µm²`) | 1178180 | — |
| Core Utilization | 45.58% | — |
| Total Power (`W`) | 0.011961095966398716 | — |
| Route DRC Errors | 0 | `0` |
| Magic DRC Errors | 0 | `0` |
| KLayout DRC Errors | 0 | `0` |
| KLayout XOR Diffs | 0 | `0` |
| Netgen LVS Errors | 0 | `0` |
| Antenna Violating Nets | 3 | `0` |
| Antenna Violating Pins | 3 | `0` |
| Overall Setup WNS / TNS (`ns`) | 9.597936939108374 / 0 | `>=0 / 0` |
| Overall Hold WNS / TNS (`ns`) | 0.21829960679230026 / 0 | `>=0 / 0` |

## 2. 9-Corner Post-P&R STA Table

| Corner | Setup WS (`ns`) | Setup TNS (`ns`) | Setup Vio | Hold WS (`ns`) | Hold TNS (`ns`) | Hold Vio | Max Cap Vio | Max Slew Vio |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `nom_tt_025C_1v80` | 25.843740323712176 | 0 | 0 | 0.5312896939437 | 0 | 0 | 284 | 286 |
| `nom_ss_100C_1v60` | 10.672512065071505 | 0 | 0 | 1.3137065140894522 | 0 | 0 | 291 | 3382 |
| `nom_ff_n40C_1v95` | 27.30656311690238 | 0 | 0 | 0.22669966545648654 | 0 | 0 | 280 | 0 |
| `min_tt_025C_1v80` | 25.964036988635424 | 0 | 0 | 0.5329363767803953 | 0 | 0 | 191 | 128 |
| `min_ss_100C_1v60` | 11.711787426923731 | 0 | 0 | 1.3141033078096753 | 0 | 0 | 197 | 2640 |
| `min_ff_n40C_1v95` | 27.382566322782477 | 0 | 0 | 0.23074243169269382 | 0 | 0 | 189 | 0 |
| `max_tt_025C_1v80` | 25.713405466005582 | 0 | 0 | 0.5244149707361856 | 0 | 0 | 394 | 424 |
| `max_ss_100C_1v60` | 9.597936939108374 | 0 | 0 | 1.2955095141119897 | 0 | 0 | 411 | 4141 |
| `max_ff_n40C_1v95` | 27.22298907795864 | 0 | 0 | 0.21829960679230026 | 0 | 0 | 390 | 60 |
