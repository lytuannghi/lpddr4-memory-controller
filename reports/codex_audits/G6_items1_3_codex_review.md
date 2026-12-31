# Codex Independent Review — Pre-Public Fixes (Items 1–3, `381c4e69d267917124f53dcd123d562376e1d228`)

```text
PASS_REVIEW | Items 1-3 | 381c4e69d267917124f53dcd123d562376e1d228 (chưa cấp sign-off cho G4/G5/G6 mới). Kiểm tra độc lập bản sạch: cùng test fairness mới với RTL a81223d fail đúng 2/4 (1189,2364), RTL 4b56a4c đạt 4/4, hai chiều cả hai pha max_gap=1 và số liệu khớp. Icarus + Verilator độc lập và formal như đã gửi. 4/4 script stale guard, 16 invalid tag, mock OL_RC=37, TO_STEP, thiếu metrics và direct extractor đều từ chối đúng; không trả thành công giả. CI hygiene 282 file, Python/shell syntax, lint/compile chạy local trên VM đạt (không phải GitHub-hosted). LICENSE khớp byte, scope OK. Hai bundle tái lập khớp manifest. Lưu review, tiếp tục G4/G5. Tách đúng kết quả lịch sử với RTL mới, cập nhật cả g4_critical_bins & các số liệu phụ thuộc lịch phát lệnh.
```
