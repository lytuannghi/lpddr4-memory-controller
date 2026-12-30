# Codex Gate Audit — Gate G3b (`PASS_GATE`, Attempt 1)

- **Verdict:** `PASS_GATE`
- **Gate / Attempt:** `G3b` attempt `1`
- **Audited Commit SHA:** `0f95bd70f71e09b4adec71991d7aeb7caa44663e` (parent `2a34299245a00ade38bc1d3bd6c04ee23d0d0329`)
- **Config / Seed / Req:** `p4_c4`, seed `202603`, `REQ-V2-G3B`
- **Archived:** `2026-12-30T07:58:57Z` (verbatim Nexus message from `Review LPDDR4 memory controller`, `codex:01a27a27-9574-7d92-b906-bc4d0f29671e`)

---

## Verbatim Verdict

```text
PASS_GATE | G3b attempt 1 | 0f95bd70f71e09b4adec71991d7aeb7caa44663e | parent 2a34299 | p4_c4 | seed 202603 | REQ-V2-G3B. Cho phép sang G3c. Chỉ commit local, không push.

Đã đọc diff, spec §10, RTL phân xử và CSR, kiểm 46/46 SHA-256 của nhóm RTL/models/DV/script/log G3b trên VM khớp Git. Diff 20 file, không thấy file quá ngưỡng hay artifact cấm. Log Verilator 6 cấu hình, Icarus 126 warning, Yosys 0 problems, 3 cặp BMC/cover PASS (không suy rộng thành formal scheduler), Cocotb G3b 9/9 và hồi quy G1 6/6, G2a 13/13, G3a 8/8. Script reviewer đối chiếu độc lập 40/40 hàng A/B với raw log, tổng hit/miss/empty và số lần đổi chiều đều khớp.

Precheck starvation CLOSED trước audit. Trên đúng SHA, Icarus scratch p4_c4 8 profile CSR 0x020 = {0,1,2,0x12,0x100,0x102,3,4}, 16 ca 96 giao dịch + 16 ca 48 giao dịch (chèn gap 5 CK sau mỗi burst ghi) không lỗi. 96 WR+1 RD / 96 RD+1 WR: off 988/1270 CK, hi=1 là 36/22 CK, hi=2 lo=0 là 65/239 CK. Khác vài CK so với Cocotb do pha inject. 32 ca độc lập 8 profile × FCFS/FR-FCFS × W-R-W-R hoặc W-W-R-R cùng line, WSTRB từng byte, cùng ID mỗi chiều, trì hoãn W 725 CK, giữ B/R thêm 800 CK, tREFI=292: đúng dữ liệu/ID/LAST, đủ 2 B và 16 R mỗi ca, qua check REFab. Bằng chứng hữu hạn, không tuyên bố liveness vô điều kiện. Giữ trade-off A/B như đã ghi.

G3c lưu ý kiểm deadline đầu, giữa và cuối cửa sổ cho từng bank kể cả khi im lặng; kiểm wrap bank 7→0, mọi bank đều được phục vụ, tRP→REFpb, tRFCpb cùng bank, tRRD khác bank ở cả hai hướng theo spec, tránh đổi nhầm tREFI theo bank và khoảng giữa 2 REFpb. Giữ trace/CSR khác cố định trong cặp A/B. Phải có bằng chứng thực sự truy cập bank khác khi một bank đang refresh và test với traffic/stall kéo dài.
```
