# Gate G2a — Sky130A Full 6-Config Sweep (`POOL_LINES x CQ_DEPTH`)

Target clock: `50 MHz` (`20.0 ns`, honest Sky130A 130 nm physical clock target; Logic CK LPDDR4-2133 profile kept separate!), PDK: `sky130A` (`sky130_fd_sc_hd__tt_025C_1v80.lib`).
All 6 configs synthesized (lean summaries in `g2a_synth_*_summary.txt`, full logs kept in VM outside git) AND trial global-routed + post-GRT STA (`--to OpenROAD.STAMidPNR-3`, **`nom_tt_025C_1v80` TT estimate only — full 9-corner sign-off in G2b**) with source SHA-256 recorded in `g2a_sweep_rtl_sha256.txt`.

## 1. Yosys Sky130 Synthesis Sweep (6/6)

| `POOL_LINES` | `CQ_DEPTH` | Eff. Bank Depth | Cells | FFs (Total) | Cell Area (`µm²`) | Seq Area (%) | Note |
| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| `2` | `2` | `2` | 16791 | 3174 | 174444.8064 | 48.02 | ok |
| `2` | `4` | `2` | 18692 | 3206 | 186819.1744 | 45.18 | CQ_DEPTH > POOL_LINES (capped effectively by POOL_LINES) |
| `4` | `2` | `2` | 24479 | 4478 | 250111.1264 | 48.91 | ok |
| `4` | `4` | `4` | 26678 | 4526 | 264095.7888 | 46.68 | ok |
| `8` | `2` | `2` | 37883 | 7070 | 409935.6608 | 48.58 | ok |
| `8` | `4` | `4` | 41368 | 7134 | 429839.7504 | 46.63 | ok |

## 2. OpenLane 2.3.10 Trial Global Route + Post-GRT STA (`nom_tt_025C_1v80` TT estimate, 6/6)

| Run Tag | Status | Stdcells | Die Area (`µm²`) | Util (%) | Setup WS TT (`ns`) | Hold WS TT (`ns`) | GRT Wirelen (`µm`) | GRT Overflow |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `g2a_grt_p2_c2` | `PASS` | 30830 | 663153 | 37.01 | 6.69032 | 0.30169 | 1367021 | 0 (0/0/0) |
| `g2a_grt_p2_c4` | `PASS` | 32949 | 706664 | 36.58 | 6.40193 | 0.30264 | 1484390 | 0 (0/0/0) |
| `g2a_grt_p4_c2` | `PASS` | 46133 | 976402 | 37.92 | 7.33061 | 0.304926 | 2460657 | 0 (0/0/0) |
| `g2a_grt_p4_c4` | `PASS` | 49541 | 1045830 | 37.7 | 6.33824 | 0.306707 | 2794500 | 0 (0/0/0) |
| `g2a_grt_p8_c2` | `PASS` | 76505 | 1600540 | 38.42 | 5.86361 | 0.296595 | 4876085 | 0 (0/0/0) |
| `g2a_grt_p8_c4` | `PASS` | 81810 | 1697360 | 38.53 | 5.15134 | 0.308399 | 6234950 | 3112 (7/9/3112) |
