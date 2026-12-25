# Codex Independent Audit Archive — Gate G1

> Archived verbatim from `codex:01a27a27-9574-7d92-b906-bc4d0f29671e` ("Review LPDDR4 memory controller") via `ui_nexus_agent`.

---

## Attempt 1 — `FAIL_GATE`
- **Timestamp (UTC):** `2026-12-25T21:47:55.276Z`
- **Verdict (verbatim):**

```text
FAIL_GATE | G1 attempt 1 | 2f2e73815a4208d7a6f76d67252286f355691ca3 | 64 B, 32/64/4 AXI, logical x32, default CK. Chưa mở G2a. Đã khớp SHA-256 top/test/log VM với Git, chạy độc lập Icarus -Wall -g2005 -tnull và Verilator -Wall đều sạch. 6/6, formal mapper/CSR, 256 beat hai hướng, WL10 RL20 và counters 4 mode khớp độc lập. Còn các điểm sau.

G1-F1 HIGH — spec/LPDDR4_MC_ARCH_SPEC.md:138–143, models/lpddr4_dram_model.v:104–120,162–197, dv/unit/test_g1_e2e.py:581–606. Spec mô tả commit sau đủ 8 beat, abort transaction dở. Model lại sửa line_data trực tiếp từng beat và giữ qua warm reset. Nếu reset ngay sau beat 2 của poison write thì bytes 0..23 còn poison, 24..63 cũ. Test hiện reset trước WDATA. Chốt semantics rõ. Khuyến nghị staging theo line+mask rồi commit tại beat 7 theo spec. Nếu chọn per-beat thì ghi rõ partial visibility/reset và sửa reference nhất quán. Thêm test reset giữa WDATA sau 3 beat kiểm toàn bộ 64 byte rồi giao dịch mới. Ghi rõ G1 abstract warm reset cũng flush pipeline/bank responder, không tuyên bố PREA an toàn DRAM vật lý xuyên reset chỉ từ monitor đã clear lịch sử.

G1-F2 MEDIUM — spec §6:145 cho phép RL/WL>=1, nhưng rtl/lpddr4_dfi_if.v:79–85 cho WL=1 dẫn tới 2 CK, models/lpddr4_dram_model.v:154 và dv/unit/g1_sim_top.v:129 hardcode RL=20 độc lập CSR. Một số timing chưa enforced ngoài defaults. G1 có thể chỉ qualify default profile như packet, ghi chính xác phạm vi từng register và cấu hình ngoài profile chưa hỗ trợ, hoặc thực thi/kiểm các biên. Không cần mở rộng G2a bây giờ.

G1-F3 MEDIUM — spec/RTM.md:14 trỏ tới test_warm_reset_after_act_and_perf_snapshot không tồn tại. dv/unit/test_g1_e2e.py:370–391 single-bit chỉ đi 8 ô chéo (beat i,lane i), rồi bị 0x55/AA ghi đè tất cả trước một lần read. Không chứng minh 64 enable độc lập như REQ-AXI-03. Kiểm 64 vị trí one-hot hoặc 8 vòng permute lane theo beat và đọc ngay sau từng vòng, có pattern khác giá trị cũ và kiểm byte không chọn. Dòng 428–432 chỉ kiểm tổng, đổi thành so tuple theo mô hình độc lập. Mình tính 4 tuple (hit,miss,empty) = (1,5,2),(2,5,1),(2,3,3),(0,6,2). Sửa WaveDrom G1, W7 ở cột 17 vẫn sau ACT cột 11/WR 14, open-page không PRE tự động trước B. Có thể dùng x..========x cho W0..7, bỏ PRE nếu không có miss.

Khuyến nghị thêm ca tie W7+AR cùng cạnh, kiểm ổn định payload stalled và byte ngoài strobes. Giữ log trước khi sửa. Gửi lại SHA/delta, không push.
```

---

## Attempt 2 — `PASS_GATE`
- **Timestamp (UTC):** `2026-12-25T21:49:42.267Z`
- **Verdict (verbatim):**

```text
PASS_GATE | G1 attempt 2 | ca25fb2f867cbbc4badcad86ac60c6104894a053 | 1-line 64 B AXI 32/64/4 + APB3 + DFI-style logical x32, default CK RL=20 WL=10 only. G1-F1/F2/F3 CLOSED. Mình đã đối chiếu hash 20/20 tệp RTL, model, DV, script, log giữa Git và VM, diff trước/sau, 6/6 cocotb seed 202601, SBY BMC + cover mapper và CSR PASS, lint và Yosys check. Xác nhận model commit tại beat 7 và warm reset sau 3 beat bảo toàn line cũ, W7 + AR đọc dữ liệu mới, 8 vòng × 8 byte chọn cùng 56 byte giữ mỗi vòng, 4 tuple hit/miss/empty đúng tính độc lập. Không suy rộng sang profile tùy ý, PHY hay nhiều outstanding. Lưu nguyên văn hai verdict và sổ tay, tiếp tục G2a, không push.

G2a lưu ý các bẫy mới khi pipeline nhiều request. G1 model wr_count hai NBA push/pop và cuối burst RD trùng đầu tiếp theo có thể làm mất dữ liệu khi tCCD=8, monitor đếm theo cạnh lên cũng không nhận biết hai burst liên tiếp 16 cycle VALID. Tách mỗi cửa sổ theo hàng đợi cmd_fire, test back-to-back 8+8, slot simultaneous accept/retire, AW thiếu W và R/B stall vượt refresh. Mỗi mutation phải có clean baseline, đúng checker bắt lỗi trên cùng build/seed; bounded formal ghi rõ k đủ reach deadline hoặc profile rút gọn riêng có cover. Gửi sớm đường dẫn RTL + lịch sweep khi có, mình review trước khi khóa cấu hình.
```
