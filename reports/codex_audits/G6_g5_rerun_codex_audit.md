# Codex Audit Archive — Gate G5-Rerun (`g6_v2_p4c4_20mhz_drv0`, RTL `4b56a4c`)

```text
PASS_GATE | G5-Rerun | 6439ffdfb7f054d7749bc36793e2ca981f019337 (đối chiếu tại 9417163, RTL 4b56a4c). Đã kiểm trực tiếp 11/11 RTL, 27/27 SHA artifact ở g6_v2_p4c4_20mhz_drv0, synth NL 108123a2…702c khớp trước/sau nén. DRC, LVS match uniquely, XOR, antenna 0. 9 corner raw WS min setup +5.826611, hold +0.182044 ns, TNS 0, 4 endpoint conb tĩnh. Đối chiếu cell-pin trên từng checks.rpt với .lib tương ứng không thấy vượt slew/cap, top clk riêng 5 corner. SDC max_ss còn 2928/547/907 slew/cap/fanout nên chỉ PASS theo phạm vi hard macro thử nghiệm đã chốt. Kiểm LEC 5062/5062, positive + negative cả synth và postroute. SDF 144998 IOPATH + 10124 SETUP + 10124 HOLD bảo toàn theo instance, INTERCONNECT 148854 bỏ, Icarus không kiểm negative hold, CK2Q 321ps khớp. GLS 47/47 cả hai, lỗi setup cố ý 25 so với 0.
```
