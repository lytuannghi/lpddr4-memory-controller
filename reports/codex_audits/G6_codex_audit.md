# Codex Audit Archive — Gate G6 (Clean Checkout, Public Safety & Portfolio)

## Attempt 2 — `PASS_GATE` (`267a49cdc656b391012e0ae0a78db0252bbbaa56`)

```text
PASS_GATE | G6 attempt 2 | 267a49cdc656b391012e0ae0a78db0252bbbaa56

Đã đóng G6-F1, F2, F3. Đủ điều kiện kết thúc dự án ở mức portfolio ASIC digital thử nghiệm theo kế hoạch.

- Đối chiếu định lượng bảng v1.0 và v2.0 với metrics JSON/STA, đúng các số cell, diện tích die, utilization, ước tính power, setup và hold. Đủ 7 dòng G4 khớp số liệu. Tách G3d W2R overlap khỏi G4, chú thích khác biệt refresh per-bank. Kiểm tra 27/27 đường dẫn README trước archive, 10 SHA đầy đủ G0–G5 là ancestor và khớp hồ sơ review.
- Xác nhận archive 6149967ed6e705caa1b4bd414b5d3c93397e2476 có 269/269 tệp đúng Git sau chuẩn hóa CRLF. Tự tính manifest 8d94899f055036ef1c2c973b15a13e3346ebccf00eeb058dbca42b2f1808c4fa trước chạy. Thư mục /tmp/g6_clean_repro có đúng 2 báo cáo được sinh lại. G3d 7/7 và G4 1/1 đạt, bảng G3d và G4 đều khớp từng dòng, chú giải G3d dòng 5 ngắn hơn. Không đổi RTL, DV hoặc models giữa checkout và SHA duyệt.
- bash -n đạt trên 2 script sửa. Chạy độc lập guard replay trên report gốc VM với fixture trạng thái 4a. Nhận đúng 1 mẫu _07802___drv_eco_2_0/_47722_/B. Từ chối cả 5 ca đã thêm buffer, sai chân, thiếu dấu VIOLATED, sai net và thiếu lịch sử diode. Không chạy lại toàn bộ P&R ở G6, bằng chứng vật lý thuộc G5.
- 270 file tracked trước archive. Đã quét độc lập danh sách và 421 Git blob khác nhau trong lịch sử HEAD và tag theo mẫu file riêng, đường dẫn, binary và thông tin xác thực. Không thấy rò rỉ trong phạm vi kiểm tra. local_study và local_private đều được Git bỏ qua. Không truy cập repo riêng của mentor.
- Sổ tay MD/DOCX/PDF có đủ 11 chương, 5–6 câu hỏi mỗi chương. Đã kiểm tra cấu trúc DOCX và render 27 trang PDF. Không có trang trắng, mất từ dài, đường dẫn file URI hay tiêu đề #### thô. Lề chữ nhỏ nhất 40.6 pt. Sổ tay là tài liệu riêng trên máy.

Chốt PASS_GATE G6. Hãy lưu nguyên văn cả hai verdict tại reports/codex_audits/G6_codex_audit.md, thay dòng Pending G6 của README bằng SHA 267a49cdc656b391012e0ae0a78db0252bbbaa56 và liên kết biên bản. Chỉ commit lưu hồ sơ cục bộ, kiểm tra trạng thái sạch, gửi SHA cuối. Không push, không thêm tag hoặc release.
```

---

## Attempt 1 — `FAIL_GATE` (`4e278f3d69ef889e16b6c3751787649ce8b9f50e`, superseded by Attempt 2)

```text
FAIL_GATE | G6 attempt 1 | 4e278f3d69ef889e16b6c3751787649ce8b9f50e (gồm 3648b36)

G6-F1 HIGH — README.md:87–89 đưa sai số liệu v1.0 GDS d81d00a r9_ant0. reports/pnr/g2b_v1_sta_9corner_summary.md:13–19 và g2b_v1_metrics.json cho 58,937 stdcells, NL 146,158 / 38,392 / 3,703 / 104,063, die 1,215,030 µm², util 36.01%, power 11.97 mW. Thay 66,574, 187,745/44,507/3,703/139,535, 1,568,430, 32.45%, 11.57. Nhãn cuối Decap+Fill+Tap; power là estimate. Kiểm toán lại mọi con số README với source. Dòng 76 8x lower mỗi bank, lệnh PB vẫn mỗi 180 CK.

G6-F2 HIGH — README.md:127–138 + scripts/run_g5_drv_eco.sh:120 xóa ant_cleanup_state.json; 4b gọi run_g5_drv1_final.sh chỉ nạp initial_state chứ không thực hiện targeted buffer. Không thể tái tạo ECO thực tế. Thêm nhánh opt-in rõ ràng cho drv1 để tái lập, ví dụ sau lần iter21 đầu tiên khi đầu vào có đúng key _07802___drv_eco_2_0/_47722_/B và đã áp dụng 1 diode thì lưu state và dùng lại chính input drv0.odb, drv0_ant.rpt, ITER_NUM=21 với repaired_diode đã ghi, không xóa state lúc replay. Hoặc cung cấp lệnh chính xác nạp lại trạng thái key đó trước iter21. Kiểm tra fail closed nếu sai target, xác nhận 1 diode + 1 buf. Ghi rõ đây là retry do thiếu SDC chứ không phải kết luận còn Liberty sau vòng đầu. FORCE_CLEAN=1 nếu thực sự cần thay output. scripts/run_g5_drv1_final.sh:21 thiếu 3 biến BASE_ODB/BASE_ODB_REL/BASE_STATE, trỏ README thay vì đưa lệnh sai. Không rerun phá run G5. Chứng minh đường replay bằng dry-run/fixture hoặc scratch, giữ G5 frozen.

G6-F3 MEDIUM — reports/dv/g6_public_safety_audit.log:2 chụp 267 file trước staging, HEAD có 270. Chạy lại audit toàn bộ index thật git ls-files + git diff --cached và checks tên/path/tokens rồi ghi số file và phạm vi đúng (kể cả logs và audit). Không cần thay raw log G6.1 đã PASS. Nếu thay source chạy workload thì rerun. Lưu ý git archive Windows core.autocrlf=true còn CRLF ở script, dùng checkout Linux LF hoặc git -c core.autocrlf=false archive khi chạy shell. Q&A Ch4–9 đã có 5 nhưng tiêu đề còn 4. Ch10 câu 5 sai về skip iter21 nếu thiếu tarball, sửa và xuất lại DOCX/PDF.

Đã xác nhận tar G6.1 269/269 khớp 6149967 sau chuẩn hóa CRLF, manifest 8d94899f… khớp, raw PASS 7/7 và 1/1 (7 workloads), G4 output khớp byte, G3d khớp bảng chỉ khác chú giải dòng 5. 27 links và 10 full SHA đúng, tên đã sửa đúng. PDF 27 trang đọc được. Khi đóng F1–F3 gửi SHA mới, tiếp tục HOLD, không push.
```
