# Codex Gatekeeper Audit — Gate G3a Attempt 1 (`FAIL_GATE`)

- **Date:** 2026-12-30
- **Gate:** `G3a` (`v2.0` Stage 1 — Adaptive Idle-Row Precharge Timeout `T`, `p4_c4`)
- **Audited Commit:** `538fe46a956ed84dfaf4d902eb1493f2dffb30b3`
- **Baseline:** `v1.0-gds` (`d81d00a967629edd19415f871b523843566b5453`)
- **Verdict:** **`FAIL_GATE`** (`HOLD G3a` before `G3b` — spec/test/doc alignment; zero RTL/data errors)

---

## Verbatim Verdict

```text
FAIL_GATE | G3a attempt 1 | 538fe46a956ed84dfaf4d902eb1493f2dffb30b3 | p4_c4 | baseline v1.0-gds d81d00a. Giữ G3a trước G3b, chỉ commit local. Lý do là hợp đồng mới mâu thuẫn với hành vi đã đo. Chưa thấy lỗi dữ liệu, không yêu cầu đổi policy RTL đang hợp lý.

G3a-F1 HIGH — spec/LPDDR4_MC_ARCH_SPEC.md:220–225 nói AW nhận ≤T−2 bảo vệ row-hit, nhưng rtl/lpddr4_scheduler.v:133–139,293–294 xét cả slot_wdata_ready. Bench Icarus độc lập, cả FCFS và FR-FCFS: T=64, tREFI=61440, cùng địa chỉ 0, lấy RD cmd_fire làm +0, AW handshake +48. Trường hợp A WLAST handshake +56 → WR +59, không PRE. B giữ WVALID=0 thêm 22 CK sau AW → WLAST +78, PRE +64, ACT +84, WR +104. Dữ liệu cả hai đúng. Sửa đặc tả: phân biệt acceptance và data-ready trước cạnh phân xử, chỉ bảo vệ hit đủ dữ liệu. Tách quyền ưu tiên khỏi số liệu phân loại khi tranh chấp/timing/refresh. Bổ sung test có W đến sớm/trễ với cùng AW và kiểm PRE, hit/empty, no phantom, readback. Không để AW thiếu W giữ hàng vô hạn.

G3a-F2 MEDIUM — spec §9:219 ghi gap từ lệnh cuối = max(2,T,tRAS,tRTP,WL+8+tWR) là sai kể cả không tranh chấp. Đo T=1 cả hai mode: ACT→RD=20, RD→PRE=25, ACT→PRE=45. WR→PRE=38, ACT→PRE=58. Cùng khớp chính g3a_cocotb_timeout.log MIN_T_OK. Mốc sớm nhất lấy max của thời điểm tuyệt đối: c_last+max(T,2), c_ACT+tRAS, c_RD+tRTP nếu liên quan và c_WR+WL+8+tWR nếu liên quan. Làm rõ điều kiện bank_open, can_pre, không ready hit, lệnh ưu tiên cao và khoảng cách pipeline có thể đẩy PRE muộn hơn. Dùng mốc PRE thực khi nói T−1/T, nhất là T nhỏ. Đóng bằng spec khớp test và timing guard.

G3a-N1 LOW — spec:227 Icarus 0 error nhưng log có 73 warning @*. git diff --check 538fe46^ 538fe46 báo 15 dòng whitespace trong 3 raw logs (1/2/12), giữ raw và đính chính phạm vi, không cần sửa log. Bảng dense refresh_and_stall_stress không bật stall_mode, thực tế 0 REFab. Chỉ gọi đó là tên trace, phép chứng minh stall+refresh là test riêng tREFI=292. Avg latency lấy t0 trước send, gồm chờ nhận. Ghi đúng phạm vi BMC/cover CSR-credit-refresh, không phải proof scheduler.

Đã xác minh 7/7, G1 6/6, G2a 13/13 trong log, 3 cặp BMC/cover PASS, 32 dòng A/B. Trên snapshot chính xác 538fe46 bench Icarus riêng 36/36 ca đọc không lỗi: 2 scheduler × T=64,65,4095 × 6 offset drive, đo handshake thực; khi không tranh chấp AR T−2 thắng, T−1 đã chọn PRE, T/T+1 nhận sau. Đối chiếu VM trước đây khớp 46 file. SSH hiện timeout. Vui lòng báo trạng thái môi trường, gửi attempt 2 có SHA, spec/test sửa đúng, evidence rerun test bị tác động; không cần re-harden G2b.
```
