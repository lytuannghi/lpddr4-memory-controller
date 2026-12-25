// G1 simulation wrapper connecting lpddr4_mc_g1_top to behavioral lpddr4_dram_model
// Note: DRAM model resets ONLY on por_rst_n so warm_rst_n preserves DRAM contents.
`timescale 1ns/1ps

module g1_sim_top #(
    parameter AXI_ADDR_W = 32,
    parameter AXI_DATA_W = 64,
    parameter AXI_ID_W   = 4
) (
    input  wire                    clk,
    input  wire                    por_rst_n,
    input  wire                    warm_rst_n,

    // APB3 CSR
    input  wire                    psel,
    input  wire                    penable,
    input  wire                    pwrite,
    input  wire [11:0]             paddr,
    input  wire [31:0]             pwdata,
    output wire [31:0]             prdata,
    output wire                    pready,
    output wire                    pslverr,

    // AXI4 Slave Subset
    input  wire [AXI_ID_W-1:0]     s_axi_awid,
    input  wire [AXI_ADDR_W-1:0]   s_axi_awaddr,
    input  wire [7:0]              s_axi_awlen,
    input  wire [2:0]              s_axi_awsize,
    input  wire [1:0]              s_axi_awburst,
    input  wire                    s_axi_awvalid,
    output wire                    s_axi_awready,
    input  wire [AXI_DATA_W-1:0]   s_axi_wdata,
    input  wire [AXI_DATA_W/8-1:0] s_axi_wstrb,
    input  wire                    s_axi_wlast,
    input  wire                    s_axi_wvalid,
    output wire                    s_axi_wready,
    output wire [AXI_ID_W-1:0]     s_axi_bid,
    output wire [1:0]              s_axi_bresp,
    output wire                    s_axi_bvalid,
    input  wire                    s_axi_bready,

    input  wire [AXI_ID_W-1:0]     s_axi_arid,
    input  wire [AXI_ADDR_W-1:0]   s_axi_araddr,
    input  wire [7:0]              s_axi_arlen,
    input  wire [2:0]              s_axi_arsize,
    input  wire [1:0]              s_axi_arburst,
    input  wire                    s_axi_arvalid,
    output wire                    s_axi_arready,
    output wire [AXI_ID_W-1:0]     s_axi_rid,
    output wire [AXI_DATA_W-1:0]   s_axi_rdata,
    output wire [1:0]              s_axi_rresp,
    output wire                    s_axi_rlast,
    output wire                    s_axi_rvalid,
    input  wire                    s_axi_rready,

    // Observable DFI pins & DRAM protocol error counter
    output wire                    obs_dfi_cmd_valid,
    output wire [2:0]              obs_dfi_cmd,
    output wire [2:0]              obs_dfi_bank,
    output wire [14:0]             obs_dfi_row,
    output wire [5:0]              obs_dfi_col,
    output wire                    obs_dfi_wrdata_en,
    output wire [63:0]             obs_dfi_wrdata,
    output wire [7:0]              obs_dfi_wrdata_strb,
    output wire                    obs_dfi_rddata_valid,
    output wire [31:0]             obs_dram_proto_err
);
    wire [63:0] dfi_rddata;

    lpddr4_mc_g1_top #(
        .AXI_ADDR_W(AXI_ADDR_W),
        .AXI_DATA_W(AXI_DATA_W),
        .AXI_ID_W  (AXI_ID_W)
    ) u_dut (
        .clk             (clk),
        .por_rst_n       (por_rst_n),
        .warm_rst_n      (warm_rst_n),
        .psel            (psel),
        .penable         (penable),
        .pwrite          (pwrite),
        .paddr           (paddr),
        .pwdata          (pwdata),
        .prdata          (prdata),
        .pready          (pready),
        .pslverr         (pslverr),
        .s_axi_awid      (s_axi_awid),
        .s_axi_awaddr    (s_axi_awaddr),
        .s_axi_awlen     (s_axi_awlen),
        .s_axi_awsize    (s_axi_awsize),
        .s_axi_awburst   (s_axi_awburst),
        .s_axi_awvalid   (s_axi_awvalid),
        .s_axi_awready   (s_axi_awready),
        .s_axi_wdata     (s_axi_wdata),
        .s_axi_wstrb     (s_axi_wstrb),
        .s_axi_wlast     (s_axi_wlast),
        .s_axi_wvalid    (s_axi_wvalid),
        .s_axi_wready    (s_axi_wready),
        .s_axi_bid       (s_axi_bid),
        .s_axi_bresp     (s_axi_bresp),
        .s_axi_bvalid    (s_axi_bvalid),
        .s_axi_bready    (s_axi_bready),
        .s_axi_arid      (s_axi_arid),
        .s_axi_araddr    (s_axi_araddr),
        .s_axi_arlen     (s_axi_arlen),
        .s_axi_arsize    (s_axi_arsize),
        .s_axi_arburst   (s_axi_arburst),
        .s_axi_arvalid   (s_axi_arvalid),
        .s_axi_arready   (s_axi_arready),
        .s_axi_rid       (s_axi_rid),
        .s_axi_rdata     (s_axi_rdata),
        .s_axi_rresp     (s_axi_rresp),
        .s_axi_rlast     (s_axi_rlast),
        .s_axi_rvalid    (s_axi_rvalid),
        .s_axi_rready    (s_axi_rready),
        .dfi_cmd_valid   (obs_dfi_cmd_valid),
        .dfi_cmd         (obs_dfi_cmd),
        .dfi_bank        (obs_dfi_bank),
        .dfi_row         (obs_dfi_row),
        .dfi_col         (obs_dfi_col),
        .dfi_wrdata_en   (obs_dfi_wrdata_en),
        .dfi_wrdata      (obs_dfi_wrdata),
        .dfi_wrdata_strb (obs_dfi_wrdata_strb),
        .dfi_rddata_valid(obs_dfi_rddata_valid),
        .dfi_rddata      (dfi_rddata)
    );

    lpddr4_dram_model #(
        .MAX_LINES(4096),
        .RL_CFG   (20)
    ) u_dram (
        .clk             (clk),
        .rst_n           (por_rst_n),
        .warm_rst_n      (warm_rst_n),
        .dfi_cmd_valid   (obs_dfi_cmd_valid),
        .dfi_cmd         (obs_dfi_cmd),
        .dfi_bank        (obs_dfi_bank),
        .dfi_row         (obs_dfi_row),
        .dfi_col         (obs_dfi_col),
        .dfi_wrdata_en   (obs_dfi_wrdata_en),
        .dfi_wrdata      (obs_dfi_wrdata),
        .dfi_wrdata_strb (obs_dfi_wrdata_strb),
        .dfi_rddata_valid(obs_dfi_rddata_valid),
        .dfi_rddata      (dfi_rddata),
        .proto_err_cnt   (obs_dram_proto_err)
    );
endmodule
