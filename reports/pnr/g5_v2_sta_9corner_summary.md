# Gate G5 (`v2.0`) — Hard Macro Sign-Off Summary (`p4_c4`, Sky130A `20.0 MHz / 50.0 ns`)

- **Run Tag:** `g5_v2_p4c4_20mhz_drv1` (`openlane_rc=0`)
- **PDK / Tool:** `sky130A` (`sky130_fd_sc_hd`), `ghcr.io/efabless/openlane2:2.3.10`
- **Verified Sign-Off Clock:** **`20.0 MHz` (`50.0 ns`)** — *Logic CK (`LPDDR4-2133`) & synthetic `100 MHz` workload ref kept strictly separate.*
- **Estimated Fmax (from worst-corner setup slack):** **`22.96 MHz`** (`43.555 ns` critical path @ `max_ss_100C_1v60`)
- **RTL Config:** `POOL_LINES=4, CQ_DEPTH=4` (`v2.0` `IP_VERSION=0x0002_0004`, `7419ea6` / `061da1d`; `g5_rtl_sha256.txt`)

## 1. Physical & Verification Sign-Off Gates

| Metric | Value | Gate Target |
| :--- | :---: | :---: |
| Stdcell Count (OpenLane) | 90407 | — |
| Post-Route NL Cells (Total / Logic+CTS / Diode / Decap+Fill+Tap) | 221173 / 58677 / 6495 / 156001 | — |
| Stdcell Area (`µm²`) | 625815 | — |
| Die Area (`µm²`) | 1811590 | — |
| Core Area (`µm²`) | 1764590 | — |
| Core Utilization | 35.47% | — |
| Total Power (`W`) | 0.014288695529103279 | — |
| Route DRC Errors | 0 | `0` |
| Magic DRC Errors | 0 | `0` |
| KLayout DRC Errors | 0 | `0` |
| KLayout XOR Diffs | 0 | `0` |
| Netgen LVS Errors | 0 | `0` |
| Antenna Violating Nets | 0 | `0` |
| Antenna Violating Pins | 0 | `0` |
| Overall Setup WNS / TNS (`ns`) | 6.445049121264002 / 0 | `>=0 / 0` |
| Overall Hold WNS / TNS (`ns`) | 0.21494262533779923 / 0 | `>=0 / 0` |

## 2. 9-Corner Post-P&R STA & Electrical DRC Table

| Corner | Setup WS (`ns`) | Setup TNS (`ns`) | Setup Vio | Hold WS (`ns`) | Hold TNS (`ns`) | Hold Vio | Max Cap Vio (SDC) | Max Slew Vio (SDC) | Max Fanout Vio | Lib Slew/Cap Vio |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `nom_tt_025C_1v80` | 25.594936672321772 | 0 | 0 | 0.5004947709049172 | 0 | 0 | 419 | 199 | 1092 | 0 / 0 |
| `nom_ss_100C_1v60` | 7.692939836235438 | 0 | 0 | 1.2320891322596514 | 0 | 0 | 419 | 2032 | 1092 | 0 / 0 |
| `nom_ff_n40C_1v95` | 27.133062786777554 | 0 | 0 | 0.21787749998639977 | 0 | 0 | 419 | 0 | 1092 | 0 / 0 |
| `min_tt_025C_1v80` | 25.719846536087413 | 0 | 0 | 0.5101841316040647 | 0 | 0 | 279 | 26 | 1092 | 0 / 0 |
| `min_ss_100C_1v60` | 8.977991937338123 | 0 | 0 | 1.2147838634407877 | 0 | 0 | 282 | 1111 | 1092 | 0 / 0 |
| `min_ff_n40C_1v95` | 27.21182645126415 | 0 | 0 | 0.22820990187959653 | 0 | 0 | 279 | 0 | 1092 | 0 / 0 |
| `max_tt_025C_1v80` | 25.471945273996944 | 0 | 0 | 0.499873490082766 | 0 | 0 | 566 | 343 | 1092 | 0 / 0 |
| `max_ss_100C_1v60` | 6.445049121264002 | 0 | 0 | 1.2501804390021805 | 0 | 0 | 567 | 3231 | 1092 | 0 / 0 |
| `max_ff_n40C_1v95` | 27.053679173736473 | 0 | 0 | 0.21494262533779923 | 0 | 0 | 564 | 56 | 1092 | 0 / 0 |

## 3. Worst-Corner (`max_ss_100C_1v60`) Electrical Violation Breakdown (SDC vs Liberty)

| Check (SDC Limit) | Total | CTS (`clk`) | Data | Antenna Diode | Worst Pin | Measured / Limit (Slack) |
| :--- | :---: | :---: | :---: | :---: | :--- | :---: |
| Max Slew (`0.75 ns`) | 3231 | 2 | 2432 | 797 | `ANT_ECO_D_2_40/DIODE` | `1.479019 / 0.750000` (`-0.729019`) |
| Max Cap (`0.20 pF`) | 567 | 1 | 566 | 0 | `fanout1980/X` | `0.535362 / 0.200000` (`-0.335362`) |
| Max Fanout (`10`) | 1092 | 31 | 1061 | 0 | `fanout1210/X` | `31 / 10` (`-21.0`) |

- **Liberty-exceeding Slew Pins (`sky130_fd_sc_hd__ss_100C_1v60.lib`):** **`0`** (Diode: `0`, Non-Diode: `0`) — worst: none
- **Liberty-exceeding Cap Pins (`sky130_fd_sc_hd__ss_100C_1v60.lib`):** **`0`** (Diode: `0`, Non-Diode: `0`) — worst: none

## 4. Unconstrained Endpoint Audit (All 9 Corners)

| Endpoint | Corners Unconstrained | Driver Cell / Pin | Constant Value | Status |
| :--- | :---: | :--- | :---: | :---: |
| `pready` | 9/9 | `lpddr4_mc_top_7374.HI` (`conb_1`) | `1` | CONSTANT_TIE_OK |
| `pslverr` | 9/9 | `lpddr4_mc_top_7371.LO` (`conb_1`) | `0` | CONSTANT_TIE_OK |
| `s_axi_bresp[0]` | 9/9 | `lpddr4_mc_top_7372.LO` (`conb_1`) | `0` | CONSTANT_TIE_OK |
| `s_axi_rresp[0]` | 9/9 | `lpddr4_mc_top_7373.LO` (`conb_1`) | `0` | CONSTANT_TIE_OK |
