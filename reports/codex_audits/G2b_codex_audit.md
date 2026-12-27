# Codex Gatekeeper Audit — Gate G2b Attempt 1 (`FAIL_GATE`)

- **Date:** 2026-12-27
- **Gate:** `G2b` (`v1.0` Sky130A Hard Macro Sign-Off, `p4_c4`, `20.0 MHz / 50.0 ns`)
- **Audited Commit:** `4b8365aba7f095d77d926763286be448e911dbba`
- **Audited Run:** `g2b_v1_p4c4_20mhz_r7`
- **Verdict:** **`FAIL_GATE`** (`BLOCK_GATE G2b`)

---

## Verbatim Verdict

```text
FAIL_GATE | G2b attempt 1 | 4b8365aba7f095d77d926763286be448e911dbba | p4_c4 Sky130A 20 MHz / 50 ns | g2b_v1_p4c4_20mhz_r7
Action BLOCK_GATE G2b — HOLD tại G2b, chưa tag v1.0-gds, chưa qua G3a, không push. Đây là lỗi kỹ thuật theo G2b.3, không phải BLOCKED hạ tầng.

G2b-F1 BLOCKER — Antenna chưa đạt 0. reports/pnr/g2b_v1_sta_9corner_summary.md:24–25, VM r7/71-misc-reportmanufacturability/manufacturability.rpt:1–5 báo Failed, 42-openroad-checkantennas-1/reports/antenna_summary.rpt:4–6 ghi 3 net / 3 pin. cfg_trtp[5] → _22505_/A met1 628.47/400, net3771 → fanout3754/A met1 480.30/400, _06967_ → fanout666/A met3 467.26/400. DEF xác nhận diode gần, cùng net. Khoảng cách và tên net chưa đủ chứng minh nối tới diffusion ngay ở lớp vi phạm hoặc kết luận nguyên nhân chung của router. DRC/LVS đạt và openlane_rc=0 không miễn G2b.3. Đề nghị trace riêng nhánh pin–via–diode từng lớp, ECO route cục bộ để nối diffusion đúng lớp hoặc jumper sớm trước đoạn dài, kiểm lại sau DRT. Xem lại mật độ 49.476 antenna cells so với 38.109 logic/CTS, tránh tăng diode hàng loạt. Đóng F1 khi final check_antennas toàn macro = 0 net / 0 pin, manufacturability Antenna Passed cùng deck, không nới ngưỡng. Lưu bằng chứng trước/sau trên build mới.

G2b-F2 HIGH — Báo cáo thiếu fanout và đánh giá thấp vi phạm điện. reports/pnr/g2b_v1_sta_9corner_summary.md:31–41, final/sdc/lpddr4_mc_top.sdc:1033–1035, 51-openroad-stapostpnr/max_ss_100C_1v60/checks.rpt:283–287,4429–4434,8993–8997,10162–10164. Cả 9 corner đều có 4.559 max fanout violations mỗi corner, cả CTS (clkbuf_6_54_0_clk/X 35 > 10). max_ss có 4.141 slew (fanout1863/A 1.856726 > 0.75) và 411 cap (fanout2147/X 0.469904 > 0.2). Setup/hold đạt riêng. Plan không đặt thêm ngưỡng 0 điện như antenna. Bổ sung đủ 3 cột từng corner, phân loại CTS/data/diode, xử lý tải và buffering, đối chiếu SDC/Liberty và phạm vi đặc tả, nêu lý do, ảnh hưởng, ngoại lệ xin duyệt nếu còn. Không gọi sạch toàn bộ sign-off. 24.75 MHz chỉ là ước tính từ slack, clock kiểm chứng 20 MHz.

G2b-F3 MEDIUM — Ngoại lệ endpoint G2b.3. 51-openroad-stapostpnr/max_ss_100C_1v60/checks.rpt:10170–10174 và 8 corner còn lại báo cùng 4 endpoint. Đã truy final/nl/lpddr4_mc_top.v:145244–145246,171347,312069–312072 tới conb_1, có output delay. Duyệt ngoại lệ hằng đúng r7 cho pready=1, pslverr=0, s_axi_bresp[0]=0, s_axi_rresp[0]=0. Ghi danh sách kèm chứng cứ, so lại mọi corner và tie khi đổi build. Không false_path rộng. Mọi endpoint động bỏ sót đều chặn.

G2b-F4 MEDIUM — flow/gls/run_g2b_gls.sh:195–204,218–225 chỉ in một số bộ đếm, có thể trả thành công khi timing/syntax lỗi hoặc thiếu delta. Chấp nhận bằng chứng G0.4 của r7 ở mức TT cell-delay IOPATH + observed positive SETUP. Zero/derived 33 checks, 0 mismatches, ref_max_gap=93/125. Q falling _44052_ 315 ps khớp SDF, 0/13 setup violations normal/injected, gồm _48017_ trỏ u_axi_if.aw_w_left[2][0]. 142.652 INTERCONNECT đã bỏ, 9.031 dòng limit update không có hiệu lực. Không suy ra full timing-checked GLS hay negative HOLD. Đề nghị script fail khi normal có syntax/undefined/violation, thiếu CK→Q khớp SDF hoặc negative không trúng FF mục tiêu. Đổi build thì bind lại FF, đối soát log thật. SPEF STA là bằng chứng riêng.

Đã đối chiếu 22/22 file commit với VM, 11/11 RTL hash, diff RTL trống từ df7c399, 27 artifact trong manifest r7 đúng hash. DRC Route/Magic/KLayout, XOR, LVS đạt. Setup/hold 9 corner TNS 0, worst slack +9.598/+0.218 ns. Chấp nhận phạm vi LEC binary FF-cut theo script, hash và summary hai cặp cùng mutation, 4.524 FF, mô phỏng 64 vector chỉ để ghép 10 FF, ABC CEC mới là bằng chứng. Tôi không chạy lại ABC/OpenLane. Lưu raw ABC cho lần sau. Khi sửa layout, gửi SHA mới + manifest đúng build, rerun kiểm tra bị ảnh hưởng gồm DRC/XOR/LVS/antenna, extraction + STA 9 corner, postroute CEC + mutation, GLS ba mode. Giữ nguyên RTL frozen, đối chiếu hash trước khi tái sử dụng chứng cứ synth. Chờ review lại tại G2b.
```

---

## Independent F1 DEF Trace Supplement (Verbatim)

```text
Bổ sung độc lập F1, không đổi verdict. Đã truy DEF r7 + pin shapes/orientation LEF sky130A, đơn vị µm. cfg_trtp[5] DEF:491115 diode LI (182.850,344.590) → M2 dọc tới (182.850,347.310) → M1 tới _22505_/A (184.230,347.310). net3771 DEF:845782 diode (306.590,513.570) → M1 tới (307.050,513.570) → M2 tới fanout3754/A (307.050,515.610). _06967_ DEF:273786 diode (657.110,445.570) → M1/M2/M3 → M4 dọc tại x=658.260 y=446.420..452.540 → M3/M2 tới fanout666/A (657.570,450.330). Đủ chứng cứ cụ thể nhánh đều đi cao hơn lớp lỗi, có thể dùng cho before/after. Cân nhắc target diode cùng row và ngắn tới chân trên lớp ≤M1/≤M3 hoặc chia phần kim loại dài ở phía gate, xác minh lại bằng checker sau DRT.
```
