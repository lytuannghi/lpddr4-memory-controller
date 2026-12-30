`ifndef LPDDR4_MC_DEFS_VH
`define LPDDR4_MC_DEFS_VH

// DFI-style 1:1 command encoding (single cmd_fire truth)
`define DFI_CMD_NOP    3'd0
`define DFI_CMD_ACT    3'd1
`define DFI_CMD_PRE    3'd2
`define DFI_CMD_PREA   3'd3
`define DFI_CMD_RD     3'd4
`define DFI_CMD_WR     3'd5
`define DFI_CMD_REFAB  3'd6
`define DFI_CMD_REFPB  3'd7

// Address mapper modes (applied to line_addr = addr[29:6])
`define MAP_ROBACO       2'b00
`define MAP_ROCOBA       2'b01
`define MAP_ROBACO_XOR   2'b10
`define MAP_ROBACO_XOR1  2'b11

// AXI4 response codes
`define AXI_RESP_OKAY    2'b00
`define AXI_RESP_SLVERR  2'b10

// Burst constants for 64B line on 64-bit AXI/DFI bus
`define BL_BEATS         8
`define AXI_LEN_64B      8'd7
`define AXI_SIZE_8B      3'b011
`define AXI_BURST_INCR   2'b01

// Row policy modes
`define ROW_POLICY_OPEN    2'd0
`define ROW_POLICY_TIMEOUT 2'd1

// APB3 CSR byte offsets (12-bit address)
`define CSR_VERSION           12'h000
`define CSR_CTRL              12'h004
`define CSR_ADDR_MAP_CFG      12'h008
`define CSR_TIMING_CFG_0      12'h00C
`define CSR_TIMING_CFG_1      12'h010
`define CSR_TIMING_CFG_2      12'h014
`define CSR_TIMING_CFG_3      12'h018
`define CSR_POLICY_CFG_0      12'h01C
`define CSR_POLICY_CFG_1      12'h020
`define CSR_REF_CFG_1         12'h024
`define CSR_REF_CFG           12'h028
`define CSR_STATUS            12'h02C
`define CSR_ERR_STATUS        12'h030
`define CSR_PERF_CTRL         12'h034
`define CSR_PERF_CYCLES       12'h040
`define CSR_PERF_RD_CNT       12'h044
`define CSR_PERF_WR_CNT       12'h048
`define CSR_PERF_ROW_HIT      12'h04C
`define CSR_PERF_ROW_MISS     12'h050
`define CSR_PERF_ROW_EMPTY    12'h054
`define CSR_PERF_REFAB_CNT    12'h058
`define CSR_PERF_AXI_STALL    12'h05C
`define CSR_PERF_IDLE_PRE_CNT 12'h060
`define CSR_PERF_WR_DRAIN_CNT 12'h064
`define CSR_PERF_REFPB_CNT    12'h068
`define CSR_PERF_W2R_FWD_CNT  12'h06C

// Default Phase-0 logic CK timing profile (LPDDR4-2133 cycles)
`define DEF_TRP    8'd20
`define DEF_TRCD   8'd20
`define DEF_TRAS   8'd45
`define DEF_TRC    8'd65
`define DEF_RL     8'd20
`define DEF_WL     8'd10
`define DEF_TWR    8'd20
`define DEF_TRTP   8'd8
`define DEF_R2W    8'd25
`define DEF_W2R    8'd30
`define DEF_TRRD   8'd11
`define DEF_TFAW   8'd43
`define DEF_TCCD   8'd8
`define DEF_TREFI  16'd4164
`define DEF_TRFCAB 12'd192
`define DEF_TRFCPB 12'd96

`endif
