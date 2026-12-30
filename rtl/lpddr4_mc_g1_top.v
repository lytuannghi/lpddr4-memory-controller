// G1 Top-Level: 1-line 64B End-to-End LPDDR4 Digital Memory Controller Baseline
// Connects: lpddr4_apb_csr + lpddr4_axi_if + lpddr4_addr_mapper + 1-line FSM + lpddr4_dfi_if
`include "lpddr4_mc_defs.vh"

module lpddr4_mc_g1_top #(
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

    // DFI-style 1:1 backend
    output wire                    dfi_cmd_valid,
    output wire [2:0]              dfi_cmd,
    output wire [2:0]              dfi_bank,
    output wire [14:0]             dfi_row,
    output wire [5:0]              dfi_col,
    output wire                    dfi_wrdata_en,
    output wire [63:0]             dfi_wrdata,
    output wire [7:0]              dfi_wrdata_strb,
    input  wire                    dfi_rddata_valid,
    input  wire [63:0]             dfi_rddata
);
    wire dp_rst_n = por_rst_n & warm_rst_n;

    // CSR wires
    wire        cfg_locked, cfg_sched_frfcfs, cfg_idle_drain_en, cfg_w2r_fwd_en, cfg_ref_mode_pb;
    wire [3:0]  cfg_hit_cap, cfg_wr_hi_wm, cfg_wr_lo_wm, cfg_wr_drain_cap;
    wire [7:0]  cfg_wr_starve_cap;
    wire [1:0]  cfg_row_policy, cfg_addr_map_sel;
    wire [7:0]  cfg_trp, cfg_trcd, cfg_tras, cfg_trc, cfg_rl, cfg_wl, cfg_twr, cfg_trtp;
    wire [7:0]  cfg_r2w, cfg_w2r, cfg_trrd, cfg_tfaw, cfg_tccd;
    wire [15:0] cfg_trefi;
    wire [11:0] cfg_trfcab, cfg_trfcpb, cfg_idle_timeout;
    wire [3:0]  err_status;

    // AXI<->Core wires
    wire                req_valid, req_is_write, req_ready, rsp_valid, rsp_ready;
    wire [29:0]         req_addr;
    wire [AXI_ID_W-1:0] req_id;
    wire [511:0]        req_wdata, rd_line_data;
    wire [63:0]         req_wstrb;
    wire                err_unsup_wr_pulse, err_unsup_rd_pulse, axi_stall_event;
    wire                perf_wr_retire, perf_rd_retire;

    // Mapper wires
    wire [14:0] map_row;
    wire [2:0]  map_bank;
    wire [5:0]  map_col, map_byte_off;

    // Single-line G1 FSM (issues PREA automatically after warm/cold reset release)
    localparam [2:0] ST_WARM_PREA = 3'd0;
    localparam [2:0] ST_WAIT_INIT = 3'd1;
    localparam [2:0] ST_IDLE      = 3'd2;
    localparam [2:0] ST_WAIT_PRE  = 3'd3;
    localparam [2:0] ST_WAIT_ACT  = 3'd4;
    localparam [2:0] ST_WAIT_CAS  = 3'd5;
    localparam [2:0] ST_WAIT_DFI  = 3'd6;
    localparam [2:0] ST_DONE      = 3'd7;

    reg [2:0]  fsm_q;
    reg        cur_is_wr_q;
    reg [2:0]  cur_bank_q;
    reg [14:0] cur_row_q;
    reg [5:0]  cur_col_q;
    reg [511:0] cur_wdata_q;
    reg [63:0]  cur_wstrb_q;
    reg [9:0]  wait_cnt_q;
    reg [7:0]  bank_open;
    reg [14:0] bank_row [0:7];
    reg [9:0]  tras_cd  [0:7];
    reg        cmd_fire;
    reg [2:0]  cmd_type;
    reg        ev_hit, ev_miss, ev_empty;
    wire       rd_done_pulse, wr_done_pulse;

    assign req_ready = (fsm_q == ST_IDLE);
    assign rsp_valid = (fsm_q == ST_DONE) && (wait_cnt_q == 10'd0);

    integer b;
    always @(posedge clk) begin
        if (!dp_rst_n) begin
            fsm_q       <= ST_WARM_PREA;
            cur_is_wr_q <= 1'b0;
            cur_bank_q  <= 3'd0;
            cur_row_q   <= 15'd0;
            cur_col_q   <= 6'd0;
            cur_wdata_q <= 512'd0;
            cur_wstrb_q <= 64'd0;
            wait_cnt_q  <= 10'd0;
            bank_open   <= 8'd0;
            for (b = 0; b < 8; b = b + 1) begin
                bank_row[b] <= 15'd0;
                tras_cd[b]  <= 10'd0;
            end
            cmd_fire    <= 1'b0;
            cmd_type    <= `DFI_CMD_NOP;
            ev_hit      <= 1'b0;
            ev_miss     <= 1'b0;
            ev_empty    <= 1'b0;
        end else begin
            cmd_fire <= 1'b0;
            cmd_type <= `DFI_CMD_NOP;
            ev_hit   <= 1'b0;
            ev_miss  <= 1'b0;
            ev_empty <= 1'b0;
            for (b = 0; b < 8; b = b + 1)
                if (tras_cd[b] > 10'd0) tras_cd[b] <= tras_cd[b] - 10'd1;

            case (fsm_q)
                ST_WARM_PREA: begin
                    cmd_fire   <= 1'b1;
                    cmd_type   <= `DFI_CMD_PREA;
                    bank_open  <= 8'd0;
                    wait_cnt_q <= (cfg_trp > 8'd0) ? {2'd0, cfg_trp - 8'd1} : 10'd0;
                    fsm_q      <= ST_WAIT_INIT;
                end
                ST_WAIT_INIT: begin
                    if (wait_cnt_q == 10'd0)
                        fsm_q <= ST_IDLE;
                    else
                        wait_cnt_q <= wait_cnt_q - 10'd1;
                end
                ST_IDLE: begin
                    if (req_valid && req_ready) begin
                        cur_is_wr_q <= req_is_write;
                        cur_bank_q  <= map_bank;
                        cur_row_q   <= map_row;
                        cur_col_q   <= map_col;
                        cur_wdata_q <= req_wdata;
                        cur_wstrb_q <= req_wstrb;
                        // Pre-ACT hit/miss/empty classification (single honest point)
                        if (!bank_open[map_bank]) begin
                            ev_empty   <= 1'b1;
                            cmd_fire   <= 1'b1;
                            cmd_type   <= `DFI_CMD_ACT;
                            bank_open[map_bank] <= 1'b1;
                            bank_row[map_bank]  <= map_row;
                            tras_cd[map_bank]   <= {2'd0, cfg_tras};
                            wait_cnt_q <= (cfg_trcd > 8'd0) ? {2'd0, cfg_trcd - 8'd1} : 10'd0;
                            fsm_q      <= ST_WAIT_ACT;
                        end else if (bank_row[map_bank] == map_row) begin
                            ev_hit     <= 1'b1;
                            wait_cnt_q <= 10'd0;
                            fsm_q      <= ST_WAIT_CAS;
                        end else begin
                            ev_miss    <= 1'b1;
                            if (tras_cd[map_bank] == 10'd0) begin
                                cmd_fire   <= 1'b1;
                                cmd_type   <= `DFI_CMD_PRE;
                                bank_open[map_bank] <= 1'b0;
                                wait_cnt_q <= (cfg_trp > 8'd0) ? {2'd0, cfg_trp - 8'd1} : 10'd0;
                            end else begin
                                wait_cnt_q <= tras_cd[map_bank];
                            end
                            fsm_q <= ST_WAIT_PRE;
                        end
                    end
                end
                ST_WAIT_PRE: begin
                    if (wait_cnt_q == 10'd0) begin
                        if (bank_open[cur_bank_q]) begin
                            cmd_fire   <= 1'b1;
                            cmd_type   <= `DFI_CMD_PRE;
                            bank_open[cur_bank_q] <= 1'b0;
                            wait_cnt_q <= (cfg_trp > 8'd0) ? {2'd0, cfg_trp - 8'd1} : 10'd0;
                        end else begin
                            cmd_fire   <= 1'b1;
                            cmd_type   <= `DFI_CMD_ACT;
                            bank_open[cur_bank_q] <= 1'b1;
                            bank_row[cur_bank_q]  <= cur_row_q;
                            tras_cd[cur_bank_q]   <= {2'd0, cfg_tras};
                            wait_cnt_q <= (cfg_trcd > 8'd0) ? {2'd0, cfg_trcd - 8'd1} : 10'd0;
                            fsm_q      <= ST_WAIT_ACT;
                        end
                    end else begin
                        wait_cnt_q <= wait_cnt_q - 10'd1;
                    end
                end
                ST_WAIT_ACT: begin
                    if (wait_cnt_q == 10'd0) begin
                        fsm_q <= ST_WAIT_CAS;
                    end else begin
                        wait_cnt_q <= wait_cnt_q - 10'd1;
                    end
                end
                ST_WAIT_CAS: begin
                    cmd_fire <= 1'b1;
                    cmd_type <= cur_is_wr_q ? `DFI_CMD_WR : `DFI_CMD_RD;
                    fsm_q    <= ST_WAIT_DFI;
                end
                ST_WAIT_DFI: begin
                    if ((cur_is_wr_q && wr_done_pulse) || (!cur_is_wr_q && rd_done_pulse)) begin
                        // Enforce safe post-burst cooldown using 10-bit arithmetic
                        wait_cnt_q <= cur_is_wr_q ? {2'd0, ((cfg_w2r > cfg_twr) ? cfg_w2r : cfg_twr)}
                                                  : {2'd0, ((cfg_r2w > cfg_trtp) ? cfg_r2w : cfg_trtp)};
                        fsm_q <= ST_DONE;
                    end
                end
                ST_DONE: begin
                    if (wait_cnt_q == 10'd0) begin
                        if (rsp_ready) begin
                            fsm_q <= ST_IDLE;
                        end
                    end else begin
                        wait_cnt_q <= wait_cnt_q - 10'd1;
                    end
                end
                default: fsm_q <= ST_WARM_PREA;
            endcase
        end
    end

    // Suppress unused-signal lint warnings cleanly
    wire _unused_ok = &{1'b0, cfg_sched_frfcfs, cfg_hit_cap, cfg_row_policy, cfg_idle_timeout,
                        cfg_wr_hi_wm, cfg_wr_lo_wm, cfg_idle_drain_en, cfg_w2r_fwd_en, cfg_wr_drain_cap, cfg_wr_starve_cap,
                        cfg_tras, cfg_trc,
                        cfg_rl, cfg_trrd, cfg_tfaw, cfg_tccd, cfg_trefi, cfg_trfcab,
                        cfg_ref_mode_pb, cfg_trfcpb, err_status,
                        req_id, map_byte_off, 1'b0};

    lpddr4_apb_csr u_apb_csr (
        .clk               (clk),
        .por_rst_n         (por_rst_n),
        .warm_rst_n        (warm_rst_n),
        .psel              (psel),
        .penable           (penable),
        .pwrite            (pwrite),
        .paddr             (paddr),
        .pwdata            (pwdata),
        .prdata            (prdata),
        .pready            (pready),
        .pslverr           (pslverr),
        .hw_idle           (fsm_q == ST_IDLE),
        .hw_busy           (fsm_q != ST_IDLE),
        .hw_refresh_busy   (1'b0),
        .hw_err_axi_unsup_wr(err_unsup_wr_pulse),
        .hw_err_axi_unsup_rd(err_unsup_rd_pulse),
        .hw_err_ref_deadline(1'b0),
        .perf_ev_rd        (perf_rd_retire),
        .perf_ev_wr        (perf_wr_retire),
        .perf_ev_row_hit   (ev_hit),
        .perf_ev_row_miss  (ev_miss),
        .perf_ev_row_empty (ev_empty),
        .perf_ev_refab     (1'b0),
        .perf_ev_refpb     (1'b0),
        .perf_ev_axi_stall (axi_stall_event),
        .perf_ev_idle_pre  (1'b0),
        .perf_ev_wr_drain  (1'b0),
        .perf_ev_w2r_fwd   (1'b0),
        .cfg_locked        (cfg_locked),
        .cfg_sched_frfcfs  (cfg_sched_frfcfs),
        .cfg_hit_cap       (cfg_hit_cap),
        .cfg_row_policy    (cfg_row_policy),
        .cfg_idle_timeout  (cfg_idle_timeout),
        .cfg_wr_hi_wm      (cfg_wr_hi_wm),
        .cfg_wr_lo_wm      (cfg_wr_lo_wm),
        .cfg_idle_drain_en (cfg_idle_drain_en),
        .cfg_w2r_fwd_en    (cfg_w2r_fwd_en),
        .cfg_wr_drain_cap  (cfg_wr_drain_cap),
        .cfg_wr_starve_cap (cfg_wr_starve_cap),
        .cfg_addr_map_sel  (cfg_addr_map_sel),
        .cfg_trp           (cfg_trp),
        .cfg_trcd          (cfg_trcd),
        .cfg_tras          (cfg_tras),
        .cfg_trc           (cfg_trc),
        .cfg_rl            (cfg_rl),
        .cfg_wl            (cfg_wl),
        .cfg_twr           (cfg_twr),
        .cfg_trtp          (cfg_trtp),
        .cfg_r2w           (cfg_r2w),
        .cfg_w2r           (cfg_w2r),
        .cfg_trrd          (cfg_trrd),
        .cfg_tfaw          (cfg_tfaw),
        .cfg_tccd          (cfg_tccd),
        .cfg_trefi         (cfg_trefi),
        .cfg_trfcab        (cfg_trfcab),
        .cfg_ref_mode_pb   (cfg_ref_mode_pb),
        .cfg_trfcpb        (cfg_trfcpb),
        .err_status        (err_status)
    );

    lpddr4_axi_if #(
        .AXI_ADDR_W(AXI_ADDR_W),
        .AXI_DATA_W(AXI_DATA_W),
        .AXI_ID_W  (AXI_ID_W)
    ) u_axi_if (
        .clk               (clk),
        .rst_n             (dp_rst_n),
        .cfg_locked        (cfg_locked),
        .s_axi_awid        (s_axi_awid),
        .s_axi_awaddr      (s_axi_awaddr),
        .s_axi_awlen       (s_axi_awlen),
        .s_axi_awsize      (s_axi_awsize),
        .s_axi_awburst     (s_axi_awburst),
        .s_axi_awvalid     (s_axi_awvalid),
        .s_axi_awready     (s_axi_awready),
        .s_axi_wdata       (s_axi_wdata),
        .s_axi_wstrb       (s_axi_wstrb),
        .s_axi_wlast       (s_axi_wlast),
        .s_axi_wvalid      (s_axi_wvalid),
        .s_axi_wready      (s_axi_wready),
        .s_axi_bid         (s_axi_bid),
        .s_axi_bresp       (s_axi_bresp),
        .s_axi_bvalid      (s_axi_bvalid),
        .s_axi_bready      (s_axi_bready),
        .s_axi_arid        (s_axi_arid),
        .s_axi_araddr      (s_axi_araddr),
        .s_axi_arlen       (s_axi_arlen),
        .s_axi_arsize      (s_axi_arsize),
        .s_axi_arburst     (s_axi_arburst),
        .s_axi_arvalid     (s_axi_arvalid),
        .s_axi_arready     (s_axi_arready),
        .s_axi_rid         (s_axi_rid),
        .s_axi_rdata       (s_axi_rdata),
        .s_axi_rresp       (s_axi_rresp),
        .s_axi_rlast       (s_axi_rlast),
        .s_axi_rvalid      (s_axi_rvalid),
        .s_axi_rready      (s_axi_rready),
        .req_valid         (req_valid),
        .req_is_write      (req_is_write),
        .req_addr          (req_addr),
        .req_id            (req_id),
        .req_wdata         (req_wdata),
        .req_wstrb         (req_wstrb),
        .req_ready         (req_ready),
        .rsp_valid         (rsp_valid),
        .rsp_rdata         (rd_line_data),
        .rsp_ready         (rsp_ready),
        .err_unsup_wr_pulse(err_unsup_wr_pulse),
        .err_unsup_rd_pulse(err_unsup_rd_pulse),
        .axi_stall_event   (axi_stall_event),
        .perf_wr_retire    (perf_wr_retire),
        .perf_rd_retire    (perf_rd_retire)
    );

    lpddr4_addr_mapper u_addr_mapper (
        .byte_addr(req_addr),
        .map_sel  (cfg_addr_map_sel),
        .row      (map_row),
        .bank     (map_bank),
        .col      (map_col),
        .byte_off (map_byte_off)
    );

    lpddr4_dfi_if u_dfi_if (
        .clk             (clk),
        .rst_n           (dp_rst_n),
        .cmd_fire        (cmd_fire),
        .cmd_type        (cmd_type),
        .cmd_bank        (cur_bank_q),
        .cmd_row         (cur_row_q),
        .cmd_col         (cur_col_q),
        .cfg_wl          (cfg_wl),
        .cfg_rl          (cfg_rl),
        .wr_line_data    (cur_wdata_q),
        .wr_line_strb    (cur_wstrb_q),
        .rd_done_pulse   (rd_done_pulse),
        .rd_line_data    (rd_line_data),
        .wr_done_pulse   (wr_done_pulse),
        .dfi_cmd_valid   (dfi_cmd_valid),
        .dfi_cmd         (dfi_cmd),
        .dfi_bank        (dfi_bank),
        .dfi_row         (dfi_row),
        .dfi_col         (dfi_col),
        .dfi_wrdata_en   (dfi_wrdata_en),
        .dfi_wrdata      (dfi_wrdata),
        .dfi_wrdata_strb (dfi_wrdata_strb),
        .dfi_rddata_valid(dfi_rddata_valid),
        .dfi_rddata      (dfi_rddata)
    );
endmodule
