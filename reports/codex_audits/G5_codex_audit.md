# Codex Gate Audit — Gate G5

## Attempt 1 — `PASS_GATE`

- **Verdict:** `PASS_GATE`
- **Audited Commit SHA:** `cad0c625c5bbe6ebc78e85039f1b172be24d2d9e` (parent `884571f1fb37de9a583fcd2785f27f522a2ec161`)
- **Config / Run Tag / Req:** `v2.0`, `p4_c4`, `20.0 MHz / 50.0 ns`, `g5_v2_p4c4_20mhz_drv1`, `REQ-V2-GDS`
- **Archived:** `2026-12-30T21:44:01Z` (verbatim Nexus message from `Review LPDDR4 memory controller`, `codex:01a27a27-9574-7d92-b906-bc4d0f29671e`)

```text
PASS_GATE | G5 attempt 1 | cad0c625c5bbe6ebc78e85039f1b172be24d2d9e

Phạm vi được duyệt là hard macro digital v2.0 thử nghiệm trên Sky130A, p4_c4, 20 MHz / 50 ns, g5_v2_p4c4_20mhz_drv1. Cho phép sang G6. Không push, không tạo tag/release.

Bằng chứng kiểm tra độc lập
- Parent 884571f1fb37de9a583fcd2785f27f522a2ec161. Khớp SHA-256 Git ↔ VM 25/25 tệp đổi, RTL 11/11 đúng build G4, không đổi RTL từ 7419ea6. Có 7 log G1/G2a cũ khác VM, ngoài diff, không dùng kết luận G5. Đối chiếu 27/27 artifact trên VM (1.034.763.162 byte) và metrics.json. GDS SHA-256 6bb20bdfa5796c996154f2840cbb357bbdf5f0b963d4460482f26b4faa05243b. ODB đầu vào eb9121de… và netlist sau fill c674f1b7… khớp lượt STA và full cuối.
- TrDRC, Magic DRC, KLayout DRC, XOR đều 0. Antenna 0 net / 0 pin. Netgen xác nhận Circuits match uniquely. Không có chân hở critical. s_axi_wlast là đầu vào không dùng của subset. Đã kiểm tra các đường timing trong 9 corner, WS setup +6.445049 ns và hold +0.214943 ns thấp nhất, TNS=0, 0 violator. 4 ngoại lệ duy nhất pready=1, pslverr/bresp[0]/rresp[0]=0 truy được conb_1. Đối chiếu trực tiếp từng hàng slew/cap được báo cáo với Liberty tương ứng, 0 vượt, 0 pin không ánh xạ. Giữ công bố SDC riêng ở max_ss 3231 slew, 567 cap, 1092 fanout. Không quảng bá zero mọi cảnh báo hay 22.96 MHz là clock đã kiểm chứng.
- LEC cả synth và postroute 5062 FF (5052 tên + 10 signature), đúng cực tính, 0 seq sau cut, ABC CEC equivalent. Đảo __ffd_0000 bị phát hiện ở cả hai. Tự lọc 221173 cell chỉ bỏ 162496 physical-only, 58677 logic/CTS còn lại khớp byte netlist LEC và GLS (c9cf2824…).
- GLS zero và derived TT đều 47/47, fwd=1, refpb=2, REFab=4 gap=93. So sánh theo cell/instance/nội dung, khớp 149375 IOPATH, 10124 SETUP và 10124 HOLD, 0 thêm/bớt ngoài 153329 INTERCONNECT chủ động loại. Cả 2 raw log SDF có đúng 10124 dòng từ chối HOLD âm trùng vị trí, không thấy lỗi SDF khác. _73332_ CLK→Q xuống 339 ps khớp TT. Kiểm tra âm 21/21 violation có interval < limit đúng SDF từng FF, gồm AXI và APB. Mức G0.4 cell-delay, interconnect và hold dựa STA SPEF.

G6 cần đóng phần tài liệu tái tạo. scripts/run_g5_drv1_final.sh:12 còn phụ thuộc archive, ghi đường chạy từ nguồn kể cả khi không có tar, tag/env từng bước, cách tái tạo iter21 với state repaired_diode đã có từ retry (_07802___drv_eco_2_0 / _47722_ / B). Tách lệnh public workload chạy được từ checkout sạch khỏi flow VM. Ghi 90407 gồm tap và diode, không phải số logic. git diff --check G5 còn whitespace ở 4 script và 42 dòng trích raw, xử lý phần source hoặc ghi rõ trích raw, không sửa raw gốc. Giữ caveat SDC, GLS, Fmax ước tính, Phase 0. Khi xong G6 gửi SHA, log checkout sạch, public-safety, README và sổ tay local MD/DOCX/PDF để audit.
```
