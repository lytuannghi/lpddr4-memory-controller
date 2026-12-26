# Gate G2a — Sky130A 6-Config Sweep & Attempt 2 Locked `p4_c4` Re-Run

Target clock: `50 MHz` (`20.0 ns`, honest Sky130A physical clock target; Logic CK LPDDR4-2133 & `100 MHz` synthetic workload ref kept separate).
- **Yosys 6/6:** Freshly re-synthesized on Attempt 2 RTL (`g2a_sweep_rtl_sha256.txt`).
- **OpenLane 2.3.10 GRT+STA (`--to OpenROAD.STAMidPNR-3`, `nom_tt_025C_1v80` TT estimate):** Locked **`g2a_grt_p4_c4`** freshly re-run on Attempt 2 RTL (`g2a_trial_v5`); the other 5 exploratory rows are explicitly retained from Attempt 1 (`520a212 / g2a_trial_v4`).

## 1. Yosys Sky130 Synthesis Sweep (6/6 — Attempt 2 RTL)

| `POOL_LINES` | `CQ_DEPTH` | Eff. Bank Depth | Cells | FFs (Total) | Cell Area (`µm²`) | Seq Area (%) | Note |
| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| `2` | `2` | `2` | 18015 | 3176 | 181745.5584 | 46.11 | ok |
| `2` | `4` | `2` | 19561 | 3208 | 192149.2864 | 43.95 | CQ_DEPTH > POOL_LINES (capped effectively by POOL_LINES) |
| `4` | `2` | `2` | 25269 | 4480 | 254962.0288 | 47.99 | ok |
| `4` | `4` | `4` | 27549 | 4528 | 269830.0384 | 45.71 | ok |
| `8` | `2` | `2` | 38625 | 7072 | 414692.7232 | 48.04 | ok |
| `8` | `4` | `4` | 42203 | 7136 | 435199.8912 | 46.07 | ok |

## 2. OpenLane 2.3.10 Trial Global Route + Post-GRT STA (`nom_tt_025C_1v80` TT estimate)

| Run Tag | Build | Status | Stdcells | Die Area (`µm²`) | Util (%) | Setup WS TT (`ns`) | Hold WS TT (`ns`) | GRT Wirelen (`µm`) | GRT Overflow |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `g2a_grt_p2_c2` | Attempt 1 baseline (520a212 / g2a_trial_v4) | `PASS` | 30830 | 663153 | 37.01 | 6.69032 | 0.30169 | 1367021 | 0 (0/0/0) |
| `g2a_grt_p2_c4` | Attempt 1 baseline (520a212 / g2a_trial_v4) | `PASS` | 32949 | 706664 | 36.58 | 6.40193 | 0.30264 | 1484390 | 0 (0/0/0) |
| `g2a_grt_p4_c2` | Attempt 1 baseline (520a212 / g2a_trial_v4) | `PASS` | 46133 | 976402 | 37.92 | 7.33061 | 0.304926 | 2460657 | 0 (0/0/0) |
| `g2a_grt_p4_c4` | Attempt 2 (g2a_trial_v5) | `PASS` | 50100 | 1055350 | 37.47 | 4.85582 | 0.300683 | 2753865 | 0 (0/0/0) |
| `g2a_grt_p8_c2` | Attempt 1 baseline (520a212 / g2a_trial_v4) | `PASS` | 76505 | 1600540 | 38.42 | 5.86361 | 0.296595 | 4876085 | 0 (0/0/0) |
| `g2a_grt_p8_c4` | Attempt 1 baseline (520a212 / g2a_trial_v4) | `PASS` | 81810 | 1697360 | 38.53 | 5.15134 | 0.308399 | 6234950 | 3112 (7/9/3112) |
