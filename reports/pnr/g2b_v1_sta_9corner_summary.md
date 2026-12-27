# Gate G2b — `v1.0` Hard Macro Sign-Off Summary (`p4_c4`, Sky130A `20.0 MHz / 50.0 ns`)

- **Run Tag:** `g2b_v1_p4c4_20mhz_r9_ant0` (`openlane_rc=0`)
- **PDK / Tool:** `sky130A` (`sky130_fd_sc_hd`), `ghcr.io/efabless/openlane2:2.3.10`
- **Verified Sign-Off Clock:** **`20.0 MHz` (`50.0 ns`)** — *Logic CK (`LPDDR4-2133`) & synthetic `100 MHz` workload ref kept strictly separate.*
- **Estimated Fmax (from worst-corner setup slack):** **`24.81 MHz`** (`40.314 ns` critical path @ `max_ss_100C_1v60`)
- **RTL Config:** `POOL_LINES=4, CQ_DEPTH=4` (frozen `df7c399` RTL; `g2b_rtl_sha256.txt`)

## 1. Physical & Verification Sign-Off Gates

| Metric | Value | Gate Target |
| :--- | :---: | :---: |
| Stdcell Count (OpenLane) | 58937 | — |
| Post-Route NL Cells (Total / Logic+CTS / Diode / Decap+Fill+Tap) | 146158 / 38392 / 3703 / 104063 | — |
| Stdcell Area (`µm²`) | 424284 | — |
| Die Area (`µm²`) | 1215030 | — |
| Core Area (`µm²`) | 1178180 | — |
| Core Utilization | 36.01% | — |
| Total Power (`W`) | 0.011969240382313728 | — |
| Route DRC Errors | 0 | `0` |
| Magic DRC Errors | 0 | `0` |
| KLayout DRC Errors | 0 | `0` |
| KLayout XOR Diffs | 0 | `0` |
| Netgen LVS Errors | 0 | `0` |
| Antenna Violating Nets | 0 | `0` |
| Antenna Violating Pins | 0 | `0` |
| Overall Setup WNS / TNS (`ns`) | 9.685870157859286 / 0 | `>=0 / 0` |
| Overall Hold WNS / TNS (`ns`) | 0.16857049566685492 / 0 | `>=0 / 0` |

## 2. 9-Corner Post-P&R STA & Electrical DRC Table

| Corner | Setup WS (`ns`) | Setup TNS (`ns`) | Setup Vio | Hold WS (`ns`) | Hold TNS (`ns`) | Hold Vio | Max Cap Vio | Max Slew Vio | Max Fanout Vio |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `nom_tt_025C_1v80` | 25.9058346551464 | 0 | 0 | 0.45793437005222154 | 0 | 0 | 219 | 27 | 662 |
| `nom_ss_100C_1v60` | 10.835837422932478 | 0 | 0 | 1.2018035795589728 | 0 | 0 | 220 | 790 | 662 |
| `nom_ff_n40C_1v95` | 27.316709667456 | 0 | 0 | 0.18912494328147963 | 0 | 0 | 219 | 0 | 662 |
| `min_tt_025C_1v80` | 26.047937877246856 | 0 | 0 | 0.48290661725137857 | 0 | 0 | 141 | 0 | 662 |
| `min_ss_100C_1v60` | 11.991890486709575 | 0 | 0 | 1.2452057515327462 | 0 | 0 | 143 | 535 | 662 |
| `min_ff_n40C_1v95` | 27.40621851476802 | 0 | 0 | 0.20593183297049394 | 0 | 0 | 141 | 0 | 662 |
| `max_tt_025C_1v80` | 25.746205895972764 | 0 | 0 | 0.4322788915843871 | 0 | 0 | 306 | 63 | 662 |
| `max_ss_100C_1v60` | 9.685870157859286 | 0 | 0 | 1.1518990531906756 | 0 | 0 | 307 | 1123 | 662 |
| `max_ff_n40C_1v95` | 27.21851265859675 | 0 | 0 | 0.16857049566685492 | 0 | 0 | 306 | 0 | 662 |

## 3. Worst-Corner (`max_ss_100C_1v60`) Electrical Violation Breakdown (SDC vs Liberty)

| Check (SDC Limit) | Total | CTS (`clk`) | Data | Antenna Diode | Worst Pin | Measured / Limit (Slack) |
| :--- | :---: | :---: | :---: | :---: | :--- | :---: |
| Max Slew (`0.75 ns`) | 1123 | 3 | 847 | 273 | `_32445_/B` | `1.350292 / 0.750000` (`-0.600292`) |
| Max Cap (`0.20 pF`) | 307 | 5 | 302 | 0 | `fanout2261/X` | `0.392808 / 0.200000` (`-0.192808`) |
| Max Fanout (`10`) | 662 | 50 | 612 | 0 | `fanout3125/X` | `30 / 10` (`-20.0`) |

- **Liberty-exceeding Slew Pins (`sky130_fd_sc_hd__ss_100C_1v60.lib`):** **`0`** (Diode: `0`, Non-Diode: `0`) — worst: none
- **Liberty-exceeding Cap Pins (`sky130_fd_sc_hd__ss_100C_1v60.lib`):** **`0`** (Diode: `0`, Non-Diode: `0`) — worst: none

## 4. Unconstrained Endpoint Audit (All 9 Corners)

| Endpoint | Corners Unconstrained | Driver Cell / Pin | Constant Value | Status |
| :--- | :---: | :--- | :---: | :---: |
| `pready` | 9/9 | `lpddr4_mc_top_4353.HI` (`conb_1`) | `1` | CONSTANT_TIE_OK |
| `pslverr` | 9/9 | `lpddr4_mc_top_4350.LO` (`conb_1`) | `0` | CONSTANT_TIE_OK |
| `s_axi_bresp[0]` | 9/9 | `lpddr4_mc_top_4351.LO` (`conb_1`) | `0` | CONSTANT_TIE_OK |
| `s_axi_rresp[0]` | 9/9 | `lpddr4_mc_top_4352.LO` (`conb_1`) | `0` | CONSTANT_TIE_OK |
