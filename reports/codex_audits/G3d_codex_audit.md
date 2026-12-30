# Codex Gate Audit — Gate G3d

## Attempt 1 — `PASS_GATE`

- **Verdict:** `PASS_GATE`
- **Audited Commit SHA:** `7419ea6916718a904b694bd28453bfbb9a8e3dd7` (parent `cbdd1ebacfffb404f84aec5765a05865f7ce45c7`)
- **Config / Seed / Req:** `p4_c4`, seed `202603`, `REQ-V2-G3D`
- **Archived:** `2026-12-30T12:18:08Z` (verbatim Nexus message from `Review LPDDR4 memory controller`, `codex:01a27a27-9574-7d92-b906-bc4d0f29671e`)

```text
PASS_GATE | G3d attempt 1 | 7419ea6916718a904b694bd28453bfbb9a8e3dd7 | parent cbdd1ebacfffb404f84aec5765a05865f7ce45c7 | p4_c4 seed 202603 | REQ-V2-G3D. Lưu verdict local, không push.

Đã kiểm đúng 22 file thay đổi, 53/53 file đã chọn khớp SHA-256 Git/VM (RTL/models/DV/script/log G3d), không thấy file cấm trong diff. Kiểm spec §12, RTM, eligibility, order theo age, cổng ngăn enqueue, same-ID và đường retire. Log 7/7 Cocotb G3d, hồi quy 6+13+8+9+8=44/44, 4 cặp BMC/cover PASS. v1_credit buộc cfg_w2r_fwd_en=0, không chứng minh forwarding. 10/10 hàng A/B khớp log và các tổng RD+FWD, H/M/E+FWD. Giữ cả random_mix +3.0%.

Icarus độc lập từ git archive 7419ea6: 128/128 ca PASS. Hai cách cấp slot (gồm reuse chỉ số thấp cho W mới), 8 mẫu mask có/không chồng, đủ/thiếu byte, mask rỗng, FCFS/FR-FCFS, W1→R→W2→R hoặc W1→W2→R→R cùng ID mỗi chiều, W2 sẵn ngay/trễ 90 CK, R/B bị giữ 665 CK, T=64, WD, REFpb tREFI=1440. Đúng data, ID, LAST và số phản hồi. Trong nhóm W1→W2→R→R đầy union không phát DFI_RD, thiếu byte fallback đủ 2 RD. Bản tạm -DMUT_W2R_OLDEST bị bắt 132 mismatch trên 32 ca. VM Mutation #5 đúng AssertionError byte 16 got=20 exp=b0, MUT5_RC=2. Rerun parser đạt, từ chối cả log PASS thật khi ép RC khác 0 và lỗi timeout không liên quan.

G3d đã đạt kỹ thuật, không tự pass G4. Công cụ goals.get_goal ở Codex lúc 19:17 vẫn trả usageLimited, dù tin Nexus có thể kích hoạt lượt review này. Theo §9 giữ checkpoint sau khi lưu biên bản nếu còn điều kiện dừng quota, không bypass. Khi được tiếp tục, G4 cần tích hợp đúng build v2.0 (Questa UVM/SVA/X, 5/5 mutations, coverage critical và RTM raw, formal bound/cover, public workloads), trước G5/G6. Cho biết trạng thái thực tế sau lưu.
```
