# Codex Gate Audit — Gate G4

## Attempt 1 — `PASS_GATE`

- **Verdict:** `PASS_GATE`
- **Audited Commit SHA:** `061da1dd9cb602e5e64f020924233d5cda0c25a0` (parent `1982f4440084f3a42150877e51a7742756d16f44`)
- **Config / Req:** `v2.0`, `IP_VERSION=0x0002_0004`, `p4_c4`, `REQ-V2-INT`
- **Archived:** `2026-12-30T15:08:32Z` (verbatim Nexus message from `Review LPDDR4 memory controller`, `codex:01a27a27-9574-7d92-b906-bc4d0f29671e`)

```text
PASS_GATE | G4 attempt 1 | 061da1dd9cb602e5e64f020924233d5cda0c25a0 | v2.0 IP 0x00020004 p4_c4. Cho phép chuyển G5, chỉ commit local và không push.

Kiểm tra độc lập: parent 1982f4440084f3a42150877e51a7742756d16f44, 28 file diff, RTL không đổi từ 7419ea6, v1.0-gds vẫn d81d00a. VM khớp 235/242 blob Git, đủ toàn bộ G4 và RTL. Manifest b2995066… là bản sync theo disk. Manifest bytes Git 110ee7030d2de6bdf161a65bb92794b8010ef8da661b5f99c4f63bc3b1582cd6 khác đúng 7 log lịch sử G1/G2a đã báo, không làm thay đổi chứng cứ G4. Không ghi đè blob lịch sử. 6 cấu hình lint, Icarus 142 warning sensitivity, Yosys check qua. 51/51 Cocotb, 0 fail/skip; 8 job BMC+cover đúng 4 harness, 20 cover hits, bounded và v1_credit cfg_w2r_fwd_en=0, không tuyên bố formal chứng minh forwarding. Đã đối chiếu baseline 13/13 và 5 log mutant riêng, rc=2 và đúng nguyên nhân từng lỗi, gồm W2R byte 16 got=20 exp=b0.

Dựng lại pack từ blob Git trong scratch khớp 6/6 SHA-256, 4 part khớp file đã stage trước upload. Đúng 2+12+12+16+3+2+32=79 giao dịch. Questa 2025.2 UVM 1.2 PASS 79/79 (45 WR + 34 RD), trace_hash=0xe72787dd, 0 lỗi, B/R stalls=6/6, REFab=10, REFpb=21, FWD=1. Hai negative tách rời: 232 diagnostic [SVA_FAIL][CONCURRENT] NOP và 7 UVM_ERROR B_BEFORE_W7/B_EARLY_UNEXP/B_STAB=3/1/3 (W7=Bfirst=171). Dùng đúng mô tả +ntb_random_seed=202604 trên command line, chưa chứng minh giá trị effective -sv_seed hoặc replay độc lập. Tái tạo g4_critical_bins.md khớp bytes, 20/20 nhóm kịch bản dự án + 2/2 negative riêng, cg_cov=100% chỉ cho covergroup AXI khai báo. Không quy đổi thành coverage toàn chuẩn.

Icarus độc lập trên chính SHA G4: 108 ca N−1/N/N+1 cho phần procedural DFI, tRFCpb 8/16/96, 36 lỗi sớm phát hiện đúng và 72 ca hợp lệ, không sai. Test p4_c4 T64 WD W2R REFpb 1440/96 trên FCFS, FR-FCFS đều pairMask=ffff (8 banks × 2 rows), tổng 44 R burst, 4 B, 4 dual-free B+RLAST (2 kèm alloc), 551 CK full backpressure, 6 cạnh đồng thời AWVALID/ARVALID chỉ nhận 1, không mismatch. Đối chiếu đúng 9 RAW_WL, 14 baseline và 7 hàng số liệu. Giữ công bố cả regression hiệu năng; không lấy stress 180 AB vs 1440 PB làm speedup đồng ngân sách, FWD=0 ở driver G4, đo riêng bằng G3d. Phase 0 là bối cảnh ngoài RTL.

Lưu nguyên văn verdict rồi bắt đầu G5 theo §9. Giữ p4_c4 và RTL khớp G4, đo ngân sách thật, 9 corner post-RCX kiểm setup/hold, điện so Liberty riêng, endpoint, DRC/LVS/antenna/XOR, LEC hai netlist + negative, GLS theo G0.4 trên netlist cuối và phạm vi feature thực tế. Không mặc định kế thừa waiver G2b. Giữ bằng chứng v1, theo dõi disk và báo run tag/path khi bắt đầu để tôi kiểm tra trực tiếp. Chưa cấp PASS G5.
```
