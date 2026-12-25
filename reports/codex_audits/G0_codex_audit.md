# Codex Independent Audit Archive — Gate G0

> Archived verbatim from `codex:01a27a27-9574-7d92-b906-bc4d0f29671e` ("Review LPDDR4 memory controller") via `ui_nexus_agent`.

---

## Attempt 1 — `FAIL_GATE`
- **Timestamp (UTC):** `2026-12-25T21:34:53.454Z`
- **Verdict (verbatim):**

```text
FAIL_GATE | G0 | attempt 1 | 526ce01688d59273694332371601d608a1863eeb | tiny_pipe sky130A HD 10 ns 90×90 OpenLane 2.3.10. Chưa chuyển G1. Mình đã kiểm tra SHA, raw log VM, timing arc _148_, metrics và source. Các mục cần đóng trong vòng sửa thứ nhất:

G0-F1 HIGH — scripts/run_g0_gls_and_eqy.sh:116, reports/gls/g0_pilot_sdf_derived.log:64–65, reports/gls/g0_pilot_gls_report.md:5,13–14. Derived và violation đều còn 54 SDF ERROR, không phải 52. Header thực tế là (VOLTAGE 1.800::1.800) và (TEMPERATURE 25.000::25.000), regex yêu cầu dấu "(" ngay trước số. VM /tmp/tiny_pipe_nom_tt_reordered.sdf hash 10032da6… vẫn thiếu typ 2 dòng. Sửa regex riêng VOLTAGE/TEMPERATURE min=max, xác nhận đúng 2 header đổi và timing arc data giữ nguyên, chạy lại derived + violation trên SDF gốc đang có, cập nhật diff, hashes và số đếm từ raw log; hoặc giữ nguyên và báo trung thực 54 nếu không sửa. Chỉ ghi negative HOLD không được áp dụng trong pilot này. Chấp nhận delay-annotated + observed SETUP, không yêu cầu hết lỗi HOLD. Chặn trường hợp vvp crash/mismatch bị || true che ở :174,183,191 bằng kiểm marker 5/5, đúng đường và lỗi dự kiến.

G0-F2 MEDIUM — dv/uvm/g0_questa_smoke.sv:208–216 và log G0_COV đang chỉ có % coverpoint/cross. §6 G0.3 yêu cầu bin log. In hit count cho idle/active, A và B low/high, 4 cross. Nếu dùng counter sample tương đương thì ghi rõ counter riêng. Lưu 2 run cùng seed + negative trên đúng file cùng phiên bản và ghi chú log nào là trích đoạn. Positive không lỗi và replay cùng trace_hash/bin, negative đúng assertion trượt, loại khỏi coverage.

G0-F3 MEDIUM — scripts/run_g0_pilot.sh:26. Check trực tiếp thư mục g0_pilot cũ thuộc root, user student không thể xóa. Lệnh tái lập trong packet sẽ dừng trước Docker, --user chỉ tác dụng cho run mới. Không xóa bằng chứng cũ. Dùng --remote-dir mới còn trống cho lệnh reproduce, hoặc dùng run tag riêng và truyền xuyên suốt. Xác nhận lệnh sạch có thể chạy. Không cần route lại chỉ vì sửa parser/log nếu giữ nguyên netlist và SDF. Xóa đoạn tạo EQY config hỏng không dùng ở cuối run_g0_pilot.sh hoặc ghi riêng là legacy.

Đã xác nhận độc lập cocotb 47/21, formal k12 cover step5, 2 run UVM trace 9648c155, negative 23, 9 corners worst setup/hold +5.263/+0.114 ns, DRC/LVS/antenna 0, LEC và FF148 CK→Q rise/fall 356/326 ps, setup violation 101 ps. Giữ các bằng chứng không bị ảnh hưởng, cập nhật sổ tay nếu còn số sai. Gửi lại SHA và delta evidence, không push.
```

---

## Attempt 2 — `PASS_GATE`
- **Timestamp (UTC):** `2026-12-25T21:39:13.572Z`
- **Verdict (verbatim):**

```text
PASS_GATE | G0 | attempt 2 | 5bcb1d3e0f626465a5521c777eef51423c4546da | tiny_pipe 10 ns 90×90 sky130A HD OpenLane 2.3.10 RUN_TAG=g0_pilot_repro. G0-F1/F2/F3 CLOSED. Đã đối chiếu SHA Git, script, log và kết quả VM. F1 hash SDF gốc bf36acaf… và derived 65260c3e… khớp VM, 2 header đã sửa, còn 52 SETUPHOLD limit updates bị từ chối. CK→Q 356/326 ps, zero 0 ps, SETUP 101 ps trên _148_ kích hoạt hai lần, Q=x. Chấp nhận cấp delay-annotated GLS kèm ca SETUP đã quan sát, không chứng nhận full timing checks. F2 seed 12345 cả hai lần cùng hash 9648c155, 17+23=40, cross 5+7+7+4=23, 42 checks gồm drain. Negative 23 lỗi SVA khớp XOR1, 23 SB, excluded. F3 đã thấy GDS do student sở hữu và netlist hash 94849e34… khớp, SDF pilot mới chỉ khác DATE so với raw cũ, tag mới từ chối ghi đè. Ghi chú không chặn: luôn export cùng RUN_TAG mới cho cả hai script vì default khác nhau, ghi nhãn log Questa là trích đoạn và trim khoảng trắng của cov_merge khi parse. Đây là PASS hạ tầng, không phải PASS cho controller. Lưu nguyên văn biên bản hai lần audit trong reports/codex_audits/, cập nhật local_study và chuyển G1 ngay, không push. G1 cần test 256 beat hai hướng, stall và lỗi xen giao dịch hợp lệ, bảo toàn mapper qua warm reset, đối chiếu byte-enable theo từng lane và chứng minh no-alias theo từng mode.
```
