// v1.0 Top-Level: Multi-Bank LPDDR4 Digital Memory Controller (Gate G2a / G2b)
// Connects: apb_csr + addr_mapper + axi_v1_if + data_pool + bank_queue
//           + timing_guard + refresh_ctrl + scheduler + dfi_v1_if
// Parameterized POOL_LINES (2/4/8) x CQ_DEPTH (2/4) for Sky130 area/timing sweep.
`include "lpddr4_mc_defs.vh"

module lpddr4_mc_top #(
    parameter AXI_ADDR_W = 32,
    parameter AXI_DATA_W = 64,
    parameter AXI_ID_W   = 4,
    parameter POOL_LINES = 4,
    parameter CQ_DEPTH   = 2,
    parameter SLOT_W     = (POOL_LINES <= 2) ? 1 : ((POOL_LINES <= 4) ? 2 : 3)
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

    // Post-reset automatic PREA + tRP init FSM (forward-declare cmd_fire/cmd_type cleanly)
    wire         cmd_fire, cas_deq_fire, classify_fire;
    wire [2:0]   cmd_type, cmd_bank;
    localparam [1:0] INIT_PREA = 2'd0;
    localparam [1:0] INIT_WAIT = 2'd1;
    localparam [1:0] INIT_DONE = 2'd2;
    reg [1:0] init_st_q;
    reg [7:0] init_cnt_q;
    wire      init_req_prea = dp_rst_n && (init_st_q == INIT_PREA);
    wire      init_done     = (init_st_q == INIT_DONE);

    always @(posedge clk) begin
        if (!dp_rst_n) begin
            init_st_q  <= INIT_PREA;
            init_cnt_q <= 8'd0;
        end else begin
            case (init_st_q)
                INIT_PREA: begin
                    if (cmd_fire && (cmd_type == `DFI_CMD_PREA)) begin
                        init_cnt_q <= (cfg_trp > 8'd1) ? (cfg_trp - 8'd1) : 8'd0;
                        init_st_q  <= INIT_WAIT;
                    end
                end
                INIT_WAIT: begin
                    if (init_cnt_q == 8'd0)
                        init_st_q <= INIT_DONE;
                    else
                        init_cnt_q <= init_cnt_q - 8'd1;
                end
                default: ;
            endcase
        end
    end

    // AXI <-> Pool wires
    wire                alloc_fire, alloc_is_wr, pool_has_free;
    wire [AXI_ID_W-1:0] alloc_id;
    wire [29:0]         alloc_addr;
    wire [SLOT_W-1:0]   alloc_slot;
    wire [SLOT_W:0]     pool_used_cnt, pool_free_cnt;
    wire                free_wr_fire, free_rd_fire;
    wire [SLOT_W-1:0]   free_wr_slot, free_rd_slot;
    wire                w_beat_we, w_line_done;
    wire [SLOT_W-1:0]   w_beat_slot, w_line_done_slot;
    wire [2:0]          w_beat_idx;
    wire [63:0]         w_beat_data;
    wire [7:0]          w_beat_strb;
    wire                b_rsp_avail, r_rsp_avail;
    wire [SLOT_W-1:0]   b_rsp_slot, r_rsp_slot, r_fetch_slot;
    wire [AXI_ID_W-1:0] b_rsp_id, r_rsp_id;
    wire [2:0]          r_fetch_beat;
    wire [63:0]         r_fetch_data;
    wire                err_unsup_wr_pulse, err_unsup_rd_pulse, axi_stall_event;
    wire                perf_wr_retire, perf_rd_retire;

    // Mapper wires
    wire [14:0] map_row;
    wire [2:0]  map_bank;
    wire [5:0]  map_col, map_byte_off;

    // Pool exported descriptors
    wire [POOL_LINES-1:0] slot_valid, slot_is_wr, slot_wdata_ready, slot_enqueued;
    wire [POOL_LINES-1:0] slot_issued, slot_done, slot_classified, slot_hazard_blk, slot_fwd_elig;
    wire [POOL_LINES*AXI_ID_W-1:0] slot_id_flat;
    wire [POOL_LINES*15-1:0] slot_row_flat;
    wire [POOL_LINES*3-1:0]  slot_bank_flat;
    wire [POOL_LINES*6-1:0]  slot_col_flat;
    wire [POOL_LINES*POOL_LINES-1:0] age_flat;

    // Bank queue wires
    wire [7:0]            bq_has_room;
    wire [8*CQ_DEPTH-1:0] bq_valid_flat;
    wire [8*CQ_DEPTH*SLOT_W-1:0] bq_slot_flat;

    // Auto-enqueue oldest ready AND hazard-free slot not yet in bank_queue.
    // Gating on !slot_hazard_blk prevents younger same-line/same-ID requests from
    // filling CQ_DEPTH behind a missing-W AW (eliminates CQ_DEPTH=2 deadlock!).
    reg              enq_fire;
    reg [2:0]        enq_bank;
    reg [SLOT_W-1:0] enq_slot;
    integer ep, eq;
    reg ep_older;
    always @(*) begin
        enq_fire = 1'b0;
        enq_bank = 3'd0;
        enq_slot = {SLOT_W{1'b0}};
        ep_older = 1'b0;
        eq       = 0;
        for (ep = 0; ep < POOL_LINES; ep = ep + 1) begin
            if (!enq_fire && slot_valid[ep] && !slot_enqueued[ep] &&
                !slot_issued[ep] && !slot_done[ep] && !slot_fwd_elig[ep] &&
                !slot_hazard_blk[ep] &&
                (!slot_is_wr[ep] || slot_wdata_ready[ep]) &&
                bq_has_room[slot_bank_flat[ep*3 +: 3]]) begin
                ep_older = 1'b1;
                for (eq = 0; eq < POOL_LINES; eq = eq + 1) begin
                    if ((ep != eq) && slot_valid[eq] && !slot_enqueued[eq] &&
                        !slot_issued[eq] && !slot_done[eq] && !slot_fwd_elig[eq] &&
                        !slot_hazard_blk[eq] &&
                        (!slot_is_wr[eq] || slot_wdata_ready[eq]) &&
                        bq_has_room[slot_bank_flat[eq*3 +: 3]]) begin
                        if (age_flat[eq*POOL_LINES + ep])
                            ep_older = 1'b0;
                    end
                end
                if (ep_older) begin
                    enq_fire = 1'b1;
                    enq_slot = ep[SLOT_W-1:0];
                    enq_bank = slot_bank_flat[ep*3 +: 3];
                end
            end
        end
    end

    // DFI <-> Pool wires
    wire              wr_fetch_active, rd_beat_we;
    wire [SLOT_W-1:0] wr_fetch_slot, rd_beat_slot, wr_done_slot, rd_done_slot;
    wire [2:0]        wr_fetch_beat, rd_beat_idx;
    wire [63:0]       wr_fetch_data, rd_beat_data;
    wire [7:0]        wr_fetch_strb;
    wire              wr_done_pulse, rd_done_pulse, dfi_wr_busy, dfi_rd_busy;
    wire              dfi_wr_fifo_room, dfi_rd_fifo_room;

    // Timing guard / refresh / scheduler wires
    wire [7:0]   bank_open, can_act, can_pre, can_rd, can_wr, can_refpb, bank_refpb_busy, ref_quiesce_mask;
    wire [8*15-1:0] bank_row_flat;
    wire         can_prea, can_refab;
    wire         ref_quiesce, ref_req_prea, ref_req_refab, ref_req_pre_pb, ref_req_refpb, ref_busy;
    wire [2:0]   ref_pb_bank;
    wire         err_ref_deadline_pulse, perf_ev_refab, perf_ev_refpb;
    wire [14:0]  cmd_row;
    wire [5:0]   cmd_col;
    wire [SLOT_W-1:0] cmd_slot, classify_slot;
    wire         perf_ev_row_hit, perf_ev_row_miss, perf_ev_row_empty, perf_ev_idle_pre, perf_ev_wr_drain, perf_ev_w2r_fwd;

    wire _unused_top_ok = &{1'b0, err_status, map_byte_off,
                            pool_used_cnt, pool_free_cnt, wr_fetch_active, 1'b0};

    lpddr4_apb_csr #(
        .IP_VERSION(32'h0002_0004),
        .CHECK_REF_MIN(1)
    ) u_apb_csr (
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
        .hw_idle           (pool_used_cnt == {(SLOT_W+1){1'b0}}),
        .hw_busy           (pool_used_cnt != {(SLOT_W+1){1'b0}}),
        .hw_refresh_busy   (ref_busy),
        .hw_err_axi_unsup_wr(err_unsup_wr_pulse),
        .hw_err_axi_unsup_rd(err_unsup_rd_pulse),
        .hw_err_ref_deadline(err_ref_deadline_pulse),
        .perf_ev_rd        (perf_rd_retire),
        .perf_ev_wr        (perf_wr_retire),
        .perf_ev_row_hit   (perf_ev_row_hit),
        .perf_ev_row_miss  (perf_ev_row_miss),
        .perf_ev_row_empty (perf_ev_row_empty),
        .perf_ev_refab     (perf_ev_refab),
        .perf_ev_refpb     (perf_ev_refpb),
        .perf_ev_axi_stall (axi_stall_event),
        .perf_ev_idle_pre  (perf_ev_idle_pre),
        .perf_ev_wr_drain  (perf_ev_wr_drain),
        .perf_ev_w2r_fwd   (perf_ev_w2r_fwd),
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

    lpddr4_addr_mapper u_addr_mapper (
        .byte_addr(alloc_addr),
        .map_sel  (cfg_addr_map_sel),
        .row      (map_row),
        .bank     (map_bank),
        .col      (map_col),
        .byte_off (map_byte_off)
    );

    lpddr4_axi_v1_if #(
        .AXI_ADDR_W(AXI_ADDR_W),
        .AXI_DATA_W(AXI_DATA_W),
        .AXI_ID_W  (AXI_ID_W),
        .POOL_LINES(POOL_LINES),
        .SLOT_W    (SLOT_W)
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
        .alloc_fire        (alloc_fire),
        .alloc_is_wr       (alloc_is_wr),
        .alloc_id          (alloc_id),
        .alloc_addr        (alloc_addr),
        .alloc_slot        (alloc_slot),
        .pool_has_free     (pool_has_free),
        .pool_slot_valid   (slot_valid),
        .pool_slot_is_wr   (slot_is_wr),
        .pool_slot_id_flat (slot_id_flat),
        .free_wr_fire      (free_wr_fire),
        .free_wr_slot      (free_wr_slot),
        .free_rd_fire      (free_rd_fire),
        .free_rd_slot      (free_rd_slot),
        .w_beat_we         (w_beat_we),
        .w_beat_slot       (w_beat_slot),
        .w_beat_idx        (w_beat_idx),
        .w_beat_data       (w_beat_data),
        .w_beat_strb       (w_beat_strb),
        .w_line_done       (w_line_done),
        .w_line_done_slot  (w_line_done_slot),
        .b_rsp_avail       (b_rsp_avail),
        .b_rsp_slot        (b_rsp_slot),
        .b_rsp_id          (b_rsp_id),
        .r_rsp_avail       (r_rsp_avail),
        .r_rsp_slot        (r_rsp_slot),
        .r_rsp_id          (r_rsp_id),
        .r_fetch_slot      (r_fetch_slot),
        .r_fetch_beat      (r_fetch_beat),
        .r_fetch_data      (r_fetch_data),
        .err_unsup_wr_pulse(err_unsup_wr_pulse),
        .err_unsup_rd_pulse(err_unsup_rd_pulse),
        .axi_stall_event   (axi_stall_event),
        .perf_wr_retire    (perf_wr_retire),
        .perf_rd_retire    (perf_rd_retire)
    );

    lpddr4_data_pool #(
        .POOL_LINES(POOL_LINES),
        .SLOT_W    (SLOT_W),
        .AXI_ID_W  (AXI_ID_W)
    ) u_data_pool (
        .clk             (clk),
        .rst_n           (dp_rst_n),
        .cfg_w2r_fwd_en  (cfg_w2r_fwd_en),
        .alloc_fire      (alloc_fire),
        .alloc_is_wr     (alloc_is_wr),
        .alloc_id        (alloc_id),
        .alloc_row       (map_row),
        .alloc_bank      (map_bank),
        .alloc_col       (map_col),
        .alloc_slot      (alloc_slot),
        .pool_has_free   (pool_has_free),
        .pool_used_cnt   (pool_used_cnt),
        .pool_free_cnt   (pool_free_cnt),
        .free_wr_fire    (free_wr_fire),
        .free_wr_slot    (free_wr_slot),
        .free_rd_fire    (free_rd_fire),
        .free_rd_slot    (free_rd_slot),
        .w_beat_we       (w_beat_we),
        .w_beat_slot     (w_beat_slot),
        .w_beat_idx      (w_beat_idx),
        .w_beat_data     (w_beat_data),
        .w_beat_strb     (w_beat_strb),
        .w_line_done     (w_line_done),
        .w_line_done_slot(w_line_done_slot),
        .wr_fetch_slot   (wr_fetch_slot),
        .wr_fetch_beat   (wr_fetch_beat),
        .wr_fetch_data   (wr_fetch_data),
        .wr_fetch_strb   (wr_fetch_strb),
        .rd_beat_we      (rd_beat_we),
        .rd_beat_slot    (rd_beat_slot),
        .rd_beat_idx     (rd_beat_idx),
        .rd_beat_data    (rd_beat_data),
        .wr_done_pulse   (wr_done_pulse),
        .wr_done_slot    (wr_done_slot),
        .rd_done_pulse   (rd_done_pulse),
        .rd_done_slot    (rd_done_slot),
        .enq_fire        (enq_fire),
        .enq_slot        (enq_slot),
        .issue_fire      (cas_deq_fire),
        .issue_slot      (cmd_slot),
        .classify_fire   (classify_fire),
        .classify_slot   (classify_slot),
        .r_fetch_slot    (r_fetch_slot),
        .r_fetch_beat    (r_fetch_beat),
        .r_fetch_data    (r_fetch_data),
        .slot_valid      (slot_valid),
        .slot_is_wr      (slot_is_wr),
        .slot_wdata_ready(slot_wdata_ready),
        .slot_enqueued   (slot_enqueued),
        .slot_issued     (slot_issued),
        .slot_done       (slot_done),
        .slot_classified (slot_classified),
        .slot_hazard_blk (slot_hazard_blk),
        .slot_fwd_elig   (slot_fwd_elig),
        .perf_ev_w2r_fwd (perf_ev_w2r_fwd),
        .slot_id_flat    (slot_id_flat),
        .slot_row_flat   (slot_row_flat),
        .slot_bank_flat  (slot_bank_flat),
        .slot_col_flat   (slot_col_flat),
        .age_flat        (age_flat),
        .b_rsp_avail     (b_rsp_avail),
        .b_rsp_slot      (b_rsp_slot),
        .b_rsp_id        (b_rsp_id),
        .r_rsp_avail     (r_rsp_avail),
        .r_rsp_slot      (r_rsp_slot),
        .r_rsp_id        (r_rsp_id)
    );

    lpddr4_bank_queue #(
        .POOL_LINES(POOL_LINES),
        .CQ_DEPTH  (CQ_DEPTH),
        .SLOT_W    (SLOT_W)
    ) u_bank_queue (
        .clk          (clk),
        .rst_n        (dp_rst_n),
        .enq_fire     (enq_fire),
        .enq_bank     (enq_bank),
        .enq_slot     (enq_slot),
        .deq_fire     (cas_deq_fire),
        .deq_bank     (cmd_bank),
        .deq_slot     (cmd_slot),
        .bq_has_room  (bq_has_room),
        .bq_valid_flat(bq_valid_flat),
        .bq_slot_flat (bq_slot_flat)
    );

    lpddr4_timing_guard u_timing_guard (
        .clk          (clk),
        .rst_n        (dp_rst_n),
        .cmd_fire     (cmd_fire),
        .cmd_type     (cmd_type),
        .cmd_bank     (cmd_bank),
        .cmd_row      (cmd_row),
        .cfg_trp      (cfg_trp),
        .cfg_trcd     (cfg_trcd),
        .cfg_tras     (cfg_tras),
        .cfg_trc      (cfg_trc),
        .cfg_rl       (cfg_rl),
        .cfg_wl       (cfg_wl),
        .cfg_twr      (cfg_twr),
        .cfg_trtp     (cfg_trtp),
        .cfg_r2w      (cfg_r2w),
        .cfg_w2r      (cfg_w2r),
        .cfg_trrd     (cfg_trrd),
        .cfg_tfaw     (cfg_tfaw),
        .cfg_tccd     (cfg_tccd),
        .cfg_trfcab   (cfg_trfcab),
        .cfg_trfcpb   (cfg_trfcpb),
        .bank_open    (bank_open),
        .bank_row_flat(bank_row_flat),
        .can_act      (can_act),
        .can_pre      (can_pre),
        .can_rd       (can_rd),
        .can_wr       (can_wr),
        .can_prea     (can_prea),
        .can_refab    (can_refab),
        .can_refpb    (can_refpb),
        .bank_refpb_busy(bank_refpb_busy)
    );

    lpddr4_refresh_ctrl u_refresh_ctrl (
        .clk                  (clk),
        .rst_n                (dp_rst_n),
        .cfg_locked           (cfg_locked),
        .init_done            (init_done),
        .cfg_ref_mode_pb      (cfg_ref_mode_pb),
        .cfg_trefi            (cfg_trefi),
        .cfg_trp              (cfg_trp),
        .cfg_tras             (cfg_tras),
        .cfg_wl               (cfg_wl),
        .cfg_twr              (cfg_twr),
        .cfg_rl               (cfg_rl),
        .cfg_trtp             (cfg_trtp),
        .cfg_trrd             (cfg_trrd),
        .bank_open            (bank_open),
        .can_pre              (can_pre),
        .can_prea             (can_prea),
        .can_refab            (can_refab),
        .can_refpb            (can_refpb),
        .dfi_wr_busy          (dfi_wr_busy),
        .dfi_rd_busy          (dfi_rd_busy),
        .cmd_fire             (cmd_fire),
        .cmd_type             (cmd_type),
        .cmd_bank             (cmd_bank),
        .ref_quiesce          (ref_quiesce),
        .ref_quiesce_mask     (ref_quiesce_mask),
        .ref_req_prea         (ref_req_prea),
        .ref_req_refab        (ref_req_refab),
        .ref_req_pre_pb       (ref_req_pre_pb),
        .ref_req_refpb        (ref_req_refpb),
        .ref_pb_bank          (ref_pb_bank),
        .ref_busy             (ref_busy),
        .err_ref_deadline_pulse(err_ref_deadline_pulse),
        .perf_ev_refab        (perf_ev_refab),
        .perf_ev_refpb        (perf_ev_refpb)
    );

    lpddr4_scheduler #(
        .POOL_LINES(POOL_LINES),
        .CQ_DEPTH  (CQ_DEPTH),
        .SLOT_W    (SLOT_W)
    ) u_scheduler (
        .clk              (clk),
        .rst_n            (dp_rst_n),
        .init_req_prea    (init_req_prea),
        .cfg_sched_frfcfs (cfg_sched_frfcfs),
        .cfg_hit_cap      (cfg_hit_cap),
        .cfg_row_policy   (cfg_row_policy),
        .cfg_idle_timeout (cfg_idle_timeout),
        .cfg_wr_hi_wm     (cfg_wr_hi_wm),
        .cfg_wr_lo_wm     (cfg_wr_lo_wm),
        .cfg_idle_drain_en(cfg_idle_drain_en),
        .cfg_wr_drain_cap (cfg_wr_drain_cap),
        .cfg_wr_starve_cap(cfg_wr_starve_cap),
        .ref_quiesce      (ref_quiesce),
        .ref_quiesce_mask (ref_quiesce_mask),
        .ref_req_prea     (ref_req_prea),
        .ref_req_refab    (ref_req_refab),
        .ref_req_pre_pb   (ref_req_pre_pb),
        .ref_req_refpb    (ref_req_refpb),
        .ref_pb_bank      (ref_pb_bank),
        .bank_open        (bank_open),
        .bank_refpb_busy  (bank_refpb_busy),
        .bank_row_flat    (bank_row_flat),
        .can_act          (can_act),
        .can_pre          (can_pre),
        .can_rd           (can_rd),
        .can_wr           (can_wr),
        .dfi_wr_fifo_room (dfi_wr_fifo_room),
        .dfi_rd_fifo_room (dfi_rd_fifo_room),
        .slot_valid       (slot_valid),
        .slot_is_wr       (slot_is_wr),
        .slot_wdata_ready (slot_wdata_ready),
        .slot_issued      (slot_issued),
        .slot_done        (slot_done),
        .slot_classified  (slot_classified),
        .slot_hazard_blk  (slot_hazard_blk),
        .slot_row_flat    (slot_row_flat),
        .slot_bank_flat   (slot_bank_flat),
        .slot_col_flat    (slot_col_flat),
        .age_flat         (age_flat),
        .bq_valid_flat    (bq_valid_flat),
        .bq_slot_flat     (bq_slot_flat),
        .cmd_fire         (cmd_fire),
        .cmd_type         (cmd_type),
        .cmd_bank         (cmd_bank),
        .cmd_row          (cmd_row),
        .cmd_col          (cmd_col),
        .cmd_slot         (cmd_slot),
        .cas_deq_fire     (cas_deq_fire),
        .classify_fire    (classify_fire),
        .classify_slot    (classify_slot),
        .perf_ev_row_hit  (perf_ev_row_hit),
        .perf_ev_row_miss (perf_ev_row_miss),
        .perf_ev_row_empty(perf_ev_row_empty),
        .perf_ev_idle_pre (perf_ev_idle_pre),
        .perf_ev_wr_drain (perf_ev_wr_drain)
    );

    lpddr4_dfi_v1_if #(
        .SLOT_W(SLOT_W)
    ) u_dfi_if (
        .clk             (clk),
        .rst_n           (dp_rst_n),
        .cmd_fire        (cmd_fire),
        .cmd_type        (cmd_type),
        .cmd_bank        (cmd_bank),
        .cmd_row         (cmd_row),
        .cmd_col         (cmd_col),
        .cmd_slot        (cmd_slot),
        .cfg_wl          (cfg_wl),
        .wr_fetch_active (wr_fetch_active),
        .wr_fetch_slot   (wr_fetch_slot),
        .wr_fetch_beat   (wr_fetch_beat),
        .wr_fetch_data   (wr_fetch_data),
        .wr_fetch_strb   (wr_fetch_strb),
        .rd_beat_we      (rd_beat_we),
        .rd_beat_slot    (rd_beat_slot),
        .rd_beat_idx     (rd_beat_idx),
        .rd_beat_data    (rd_beat_data),
        .wr_done_pulse   (wr_done_pulse),
        .wr_done_slot    (wr_done_slot),
        .rd_done_pulse   (rd_done_pulse),
        .rd_done_slot    (rd_done_slot),
        .dfi_wr_busy     (dfi_wr_busy),
        .dfi_rd_busy     (dfi_rd_busy),
        .dfi_wr_fifo_room(dfi_wr_fifo_room),
        .dfi_rd_fifo_room(dfi_rd_fifo_room),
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
