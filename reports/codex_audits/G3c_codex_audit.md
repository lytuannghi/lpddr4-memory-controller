# Codex Gate Audit — Gate G3c

## Attempt 1 — `FAIL_GATE` (Documentation-Only Fix Required)

- **Verdict:** `FAIL_GATE`
- **Audited Commit SHA:** `e2c75ea71a8c9c60a2bc5d6645267cb574866f4b`
- **Config / Seed:** `p4_c4`, seed `202603`
- **Archived:** `2026-12-30T08:18:20Z` (verbatim Nexus message from `Review LPDDR4 memory controller`, `codex:01a27a27-9574-7d92-b906-bc4d0f29671e`)

```text
FAIL_GATE | G3c attempt 1 | e2c75ea71a8c9c60a2bc5d6645267cb574866f4b | p4_c4, seed 202603 | chỉ còn sửa đặc tả, không yêu cầu đổi RTL. Giữ HOLD G3d.

G3c-F1 MEDIUM — spec/LPDDR4_MC_ARCH_SPEC.md:292–294 “one REFpb per bank ... every tREFIpb” sai nếu hiểu chu kỳ cố định hoặc tần suất mỗi bank. rtl/lpddr4_refresh_ctrl.v: timer được reload khi phát lệnh thực, bắt đầu quiesce sớm, phát ngay khi hợp lệ. Đo độc lập ở tREFI=1600 khi idle khoảng cách thực 119 CK chứ không phải 200 (min đối chiếu test IDLE_WRAP 35 lệnh trong ~4160 CK). Bảng A/B ở 1600 có 29 REFpb trong 4139 CK. Ghi rõ tREFIpb=floor(tREFI/8) là giới hạn trên cho khoảng cách giữa hai lệnh REFpb liên tiếp, mỗi lệnh nhắm MỘT bank, cùng bank sau 8 lần, khoảng cách cùng bank ≤8*tREFIpb≤tREFI trong epoch chạy liên tục. Khoảng thực có thể ngắn hơn, đánh đổi tăng số lần refresh. Ghi vai trò tRRD vẫn ràng buộc ACT của bank khác ở :306. Đồng bộ chú thích, sổ tay nếu cần.

G3c-N1 LOW — :310 BMC depth 40 với period 28, qmargin 20, cover chỉ chứng kiến >=2. BMC kiểm đúng chỉ số bank trên các lệnh trong horizon, không đủ 8→9 lần phát để chứng kiến trọn vòng. Gán bằng chứng wrap 7→0 cho Cocotb idle, không claim BMC đã thấy wrap. Giữ nguyên profile. Vòng 2 chỉ cần diff tài liệu, SHA mới và xác nhận RTL, model, test, config, log giữ nguyên. Không cần rerun khi chỉ đổi text.

Đã kiểm 50/50 hash file chọn lọc Git/VM, 12/12 hàng A/B khớp raw, 1/6 cặp có cả hai loại refresh, 8/8 + 6/13/8/9 hồi quy đều đạt, 4 cặp BMC/cover PASS. Icarus snapshot e2c75ea, DFI độc lập 33 WR 162 RD mỗi ca, W thiếu 5300 và B/R bị giữ tiếp 5500 CK. tREFI=1440/2082/4164, gap lớn nhất mỗi bank (max toàn bộ) 856/1532/3666, 191/97/40 CAS bank khác trong tRFCpb, zero error. 45/45 APB so đúng tuyệt đối ở 15 lần freeze quanh REFpb−1/0/+1. Đã tái kiểm khóa 1439/1440,736/744,2160/2168. Checker riêng giết 4/4 lỗi N−1 trên bản tạm (19<20,95<96,10<11 cả 2 hướng). Không gộp các mutation này với bộ 5 mục G4. Không push.
```
