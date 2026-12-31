# Gate G5 (`v2.0`) — Hard Macro Sign-Off Summary (`p4_c4`, Sky130A `20.0 MHz / 50.0 ns`)

- **Run Tag:** `g6_v2_p4c4_20mhz_drv0` (`openlane_rc=0`)
- **PDK / Tool:** `sky130A` (`sky130_fd_sc_hd`), `ghcr.io/efabless/openlane2:2.3.10`
- **Verified Sign-Off Clock:** **`20.0 MHz` (`50.0 ns`)** — *Logic CK (`LPDDR4-2133`) & synthetic `100 MHz` workload ref kept strictly separate.*
- **Estimated Fmax (from worst-corner setup slack):** **`22.64 MHz`** (`44.173 ns` critical path @ `max_ss_100C_1v60`)
- **RTL Config:** `POOL_LINES=4, CQ_DEPTH=4` (`v2.0` `IP_VERSION=0x0002_0004`, `4b56a4c / c5ad748`; `g6_rtl_sha256.txt`)

## 1. Physical & Verification Sign-Off Gates

| Metric | Value | Gate Target |
| :--- | :---: | :---: |
| Stdcell Count (OpenLane) | 87425 | — |
| Post-Route NL Cells (Total / Logic+CTS / Diode / Decap+Fill+Tap) | 214795 / 57043 / 5940 / 151812 | — |
| Stdcell Area (`µm²`) | 608491 | — |
| Die Area (`µm²`) | 1768300 | — |
| Core Area (`µm²`) | 1721790 | — |
| Core Utilization | 35.34% | — |
| Total Power (`W`) | 0.01440912764519453 | — |
| Route DRC Errors | 0 | `0` |
| Magic DRC Errors | 0 | `0` |
| KLayout DRC Errors | 0 | `0` |
| KLayout XOR Diffs | 0 | `0` |
| Netgen LVS Errors | 0 | `0` |
| Antenna Violating Nets | 0 | `0` |
| Antenna Violating Pins | 0 | `0` |
| Overall Setup WNS / TNS (`ns`) | 5.826610470136165 / 0 | `>=0 / 0` |
| Overall Hold WNS / TNS (`ns`) | 0.18204360756323915 / 0 | `>=0 / 0` |

## 2. 9-Corner Post-P&R STA & Electrical DRC Table

| Corner | Setup WS (`ns`) | Setup TNS (`ns`) | Setup Vio | Hold WS (`ns`) | Hold TNS (`ns`) | Hold Vio | Max Cap Vio (SDC) | Max Slew Vio (SDC) | Max Fanout Vio | Lib Slew/Cap Vio |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `nom_tt_025C_1v80` | 25.745678317976544 | 0 | 0 | 0.4828708680689746 | 0 | 0 | 415 | 74 | 907 | 0 / 0 |
| `nom_ss_100C_1v60` | 7.120171320740221 | 0 | 0 | 1.2158554507344626 | 0 | 0 | 418 | 1854 | 907 | 0 / 0 |
| `nom_ff_n40C_1v95` | 27.215237056492256 | 0 | 0 | 0.19453950112571067 | 0 | 0 | 414 | 0 | 907 | 0 / 0 |
| `min_tt_025C_1v80` | 25.87728149450234 | 0 | 0 | 0.4946387883736109 | 0 | 0 | 282 | 19 | 907 | 0 / 0 |
| `min_ss_100C_1v60` | 8.370580909781165 | 0 | 0 | 1.2396386490406175 | 0 | 0 | 282 | 1002 | 907 | 0 / 0 |
| `min_ff_n40C_1v95` | 27.297393562638064 | 0 | 0 | 0.20740310056433747 | 0 | 0 | 281 | 0 | 907 | 0 / 0 |
| `max_tt_025C_1v80` | 25.627745984073407 | 0 | 0 | 0.4691305254830053 | 0 | 0 | 547 | 215 | 907 | 0 / 0 |
| `max_ss_100C_1v60` | 5.826610470136165 | 0 | 0 | 1.184619547097827 | 0 | 0 | 547 | 2928 | 907 | 0 / 0 |
| `max_ff_n40C_1v95` | 27.143342564097896 | 0 | 0 | 0.18204360756323915 | 0 | 0 | 547 | 30 | 907 | 0 / 0 |

## 3. Worst-Corner (`max_ss_100C_1v60`) Electrical Violation Breakdown (SDC vs Liberty)

| Check (SDC Limit) | Total | CTS (`clk`) | Data | Antenna Diode | Worst Pin | Measured / Limit (Slack) |
| :--- | :---: | :---: | :---: | :---: | :--- | :---: |
| Max Slew (`0.75 ns`) | 2928 | 3 | 2282 | 643 | `_45308_/A2` | `1.487006 / 0.750000` (`-0.737006`) |
| Max Cap (`0.20 pF`) | 547 | 4 | 543 | 0 | `fanout1609/X` | `0.495072 / 0.200000` (`-0.295072`) |
| Max Fanout (`10`) | 907 | 30 | 877 | 0 | `_75708_/Q` | `28 / 10` (`-18.0`) |

- **Liberty-exceeding Slew Pins (`sky130_fd_sc_hd__ss_100C_1v60.lib`):** **`0`** (Diode: `0`, Non-Diode: `0`) — worst: none
- **Liberty-exceeding Cap Pins (`sky130_fd_sc_hd__ss_100C_1v60.lib`):** **`0`** (Diode: `0`, Non-Diode: `0`) — worst: none

## 4. Unconstrained Endpoint Audit (All 9 Corners)

| Endpoint | Corners Unconstrained | Driver Cell / Pin | Constant Value | Status |
| :--- | :---: | :--- | :---: | :---: |
| `pready` | 9/9 | `lpddr4_mc_top_7140.HI` (`conb_1`) | `1` | CONSTANT_TIE_OK |
| `pslverr` | 9/9 | `lpddr4_mc_top_7137.LO` (`conb_1`) | `0` | CONSTANT_TIE_OK |
| `s_axi_bresp[0]` | 9/9 | `lpddr4_mc_top_7138.LO` (`conb_1`) | `0` | CONSTANT_TIE_OK |
| `s_axi_rresp[0]` | 9/9 | `lpddr4_mc_top_7139.LO` (`conb_1`) | `0` | CONSTANT_TIE_OK |
