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

---

# Codex Gatekeeper Audit — Gate G2b Attempt 2 (`PASS_GATE`)

- **Date:** 2026-12-27
- **Gate:** `G2b` (`v1.0` Sky130A Hard Macro Sign-Off, `p4_c4`, `20.0 MHz / 50.0 ns`)
- **Audited Commit / Local Tag:** `d81d00a967629edd19415f871b523843566b5453` (`v1.0-gds` — LOCAL ONLY, no `git push`)
- **Audited Run:** `g2b_v1_p4c4_20mhz_r9_ant0`
- **Verdict:** **`PASS_GATE`** (`G2b-F1..F4 CLOSED`)

## Verbatim Verdict

```text
PASS_GATE | G2b attempt 2 | d81d00a967629edd19415f871b523843566b5453 | v1.0 p4_c4 | Sky130A sky130_fd_sc_hd | 20 MHz / 50 ns | g2b_v1_p4c4_20mhz_r9_ant0

Phạm vi phê duyệt theo MASTER_EXECUTION_PLAN §6 G2b.1–G2b.4 cho hard macro giáo dục trên PDK thử nghiệm. Được lưu biên bản riêng, gắn tag LOCAL v1.0-gds trỏ đúng d81d00a967629edd19415f871b523843566b5453 theo G2b.5, cập nhật sổ tay và mở G3a. Không push, không release công khai. Không chuyển G3b trước PASS_GATE G3a.

Đã đối chiếu parent 4b8365a, tree sạch, RTL và reports/dv không đổi so với df7c399, 11/11 RTL SHA khớp. 23 file đổi, tối đa 261622 B, không phát hiện file EDA nặng/rò nguồn riêng trong diff. 40/40 file trong tập kiểm tra commit so với VM khớp byte, 27/27 artifact khớp manifest, có GDS/LEF/LIB/SPEF/SDF/NL. Tôi kiểm tra trực tiếp các bước chạy, scripts, DEF, netlist, raw reports/logs và hash trên VM, không tự chạy lại toàn bộ flow từ checkout trống.

F1 CLOSED. r9/38/1 264e3fb7... → iter1 2804297a... → iter4 c26b91fe... khớp ODB đầu vào sign-off. 170/239 → 116/139 → 11/13 → 1/2 → 0/0 net/pin. Tự đo DEF iter4 và final sau fill cùng 37926 dây ROUTED, cùng kết nối và hình học tín hiệu, 0 di chuyển cell cũ, tổng 2422003.52 µm, 327402 vias. DRT-0199 cuối 0, stage 01 chính thức antenna 0/0, Magic/KLayout DRC 0, XOR 0, Netgen LVS match uniquely, 30-misc-reportmanufacturability cả 3 Passed. Không miễn antenna.

F2 CLOSED theo tiêu chí của G2b. 9/9 sau RCX, setup WS nhỏ nhất +9.685870 ns, hold +0.168570 ns, TNS 0, 0 setup/hold vio. Trên bản d81d00a chấp nhận tồn dư SDC đã khai báo cho phạm vi educational G2b, không áp dụng tự động cho G5. max_ss có 1123 slew / 307 cap / 662 fanout, clk input 1.243564 > 0.75 ns. Kiểm chéo 9 corner bằng thư viện tương ứng, không thấy pin cell vượt max_transition/max_capacitance trong các hàng SDC vi phạm được đánh giá, cổng clk xét riêng. Không coi là 0 vi phạm điện tổng thể, không tuyên bố production/tapeout, 24.81 MHz chỉ là ước tính.

F3 CLOSED. Cấp ngoại lệ đúng 4 tie trên 9/9 corner: pready=1 (4353.HI), pslverr=0 (4350.LO), s_axi_bresp[0]=0 (4351.LO), s_axi_rresp[0]=0 (4352.LO). Không endpoint động bỏ sót. s_axi_wlast là pin đầu vào đơn không tải duy nhất như rtl/lpddr4_axi_v1_if.v:111, spec §4.1. 0 critical disconnected.

LEC đạt G2b.1. Đã đối chiếu cả hai raw ABC CEC positive equivalent và mutant __ffd_0000 NOT EQUIVALENT, 4524/4524 FF đúng cực clock, 9098 port sau cut. Hash synth 1ee2d8de..., postroute 5582018d..., logic e99e1275.... Kiểm tra cấu trúc bổ sung sau quy đổi 36 buffer mới, loại cell vật lý thêm vào, không thấy thay đổi kết nối gốc hoặc 4 assign.

F4 CLOSED ở mức G0.4. Zero-delay và TT cell-delay PASS 33/33, 0 mismatch, 4 refresh gap tối đa 93/125. Đã so toàn bộ 111025 arc IOPATH/SETUP/HOLD theo instance giữa SDF gốc và dẫn xuất. Q falling _44052_ đo 311 ps khớp 311 ps, 0 setup violation bình thường, 16 khi tiêm lỗi đúng đối tượng. Bỏ 97162 INTERCONNECT, 9040 cặp lỗi cập nhật mỗi log khớp chính xác tập dòng HOLD âm. GLS không chứng minh full timing, STA SPEF là bằng chứng riêng.

Ghi chú tài liệu không chặn G2b. reports/pnr/g2b_attempt2_before_after.md:114–117 thiếu bước tạo r9 trên checkout sạch, scripts/run_g2b_ant0_eco.sh:22–28 đòi ODB và report r9. Bổ sung trước lệnh ECO: RUN_TAG=g2b_v1_p4c4_20mhz_r9 bash scripts/run_g2b_openlane.sh trong thư mục run mới, không xóa bằng chứng. git diff --check báo 8 dòng trailing whitespace chỉ trong reports/pnr/g2b_v1_signoff_extract.txt. Sửa tài liệu ở commit tiếp theo, giữ nguyên SHA/tag đã duyệt. G6 cần thực chạy lại quy trình public theo kế hoạch.

G3a chỉ thêm timeout T, so A/B cùng input trace, config và seed, có đối chứng T tắt so v1.0. Định nghĩa mốc tính idle theo cmd_fire, ưu tiên khi row-hit tới đúng hạn, không đếm PRE nếu chưa fire. Kiểm T−1/T/T+1, tRAS/tWR/tRTP, xung đột refresh deadline, reset và R/B stall. Gửi packet G3a sau khi có bằng chứng.
```
