// Multi-Outstanding AXI4 64-bit Slave Subset for v1.0 (G2a)
// Fixes from Codex P0 pre-review:
//   1. Strict 1-accept/cycle registered round-robin turn (arb_prefer_ar_q): zero combo
//      AXI input->output path, zero dropped AR when AW+AR handshake simultaneously!
//   2. Dual-free ports (free_wr_fire/slot + free_rd_fire/slot): B and RLAST on exact
//      same cycle both retire cleanly with zero replay!
//   3. Wrap-free live-entry dependency bitmaps between valid pool slots and BERR/RERR
//      entries on the same ID (zero modular wrap-around even after 16/17/32+ errors!).
`include "lpddr4_mc_defs.vh"

module lpddr4_axi_v1_if #(
    parameter AXI_ADDR_W = 32,
    parameter AXI_DATA_W = 64,
    parameter AXI_ID_W   = 4,
    parameter POOL_LINES = 4,
    parameter SLOT_W     = 2
) (
    input  wire                    clk,
    input  wire                    rst_n,
    input  wire                    cfg_locked,

    // AXI4 Write Address channel
    input  wire [AXI_ID_W-1:0]     s_axi_awid,
    input  wire [AXI_ADDR_W-1:0]   s_axi_awaddr,
    input  wire [7:0]              s_axi_awlen,
    input  wire [2:0]              s_axi_awsize,
    input  wire [1:0]              s_axi_awburst,
    input  wire                    s_axi_awvalid,
    output wire                    s_axi_awready,

    // AXI4 Write Data channel
    input  wire [AXI_DATA_W-1:0]   s_axi_wdata,
    input  wire [AXI_DATA_W/8-1:0] s_axi_wstrb,
    input  wire                    s_axi_wlast,
    input  wire                    s_axi_wvalid,
    output wire                    s_axi_wready,

    // AXI4 Write Response channel
    output reg  [AXI_ID_W-1:0]     s_axi_bid,
    output reg  [1:0]              s_axi_bresp,
    output reg                     s_axi_bvalid,
    input  wire                    s_axi_bready,

    // AXI4 Read Address channel
    input  wire [AXI_ID_W-1:0]     s_axi_arid,
    input  wire [AXI_ADDR_W-1:0]   s_axi_araddr,
    input  wire [7:0]              s_axi_arlen,
    input  wire [2:0]              s_axi_arsize,
    input  wire [1:0]              s_axi_arburst,
    input  wire                    s_axi_arvalid,
    output wire                    s_axi_arready,

    // AXI4 Read Data channel
    output reg  [AXI_ID_W-1:0]     s_axi_rid,
    output reg  [AXI_DATA_W-1:0]   s_axi_rdata,
    output reg  [1:0]              s_axi_rresp,
    output reg                     s_axi_rlast,
    output reg                     s_axi_rvalid,
    input  wire                    s_axi_rready,

    // Pool allocation interface (strictly 1 accept/cycle!)
    output wire                    alloc_fire,
    output wire                    alloc_is_wr,
    output wire [AXI_ID_W-1:0]     alloc_id,
    output wire [29:0]             alloc_addr,
    input  wire [SLOT_W-1:0]       alloc_slot,
    input  wire                    pool_has_free,

    // Pool active descriptor snapshot for wrap-free same-ID good/err dependency bitmaps
    input  wire [POOL_LINES-1:0]   pool_slot_valid,
    input  wire [POOL_LINES-1:0]   pool_slot_is_wr,
    input  wire [POOL_LINES*AXI_ID_W-1:0] pool_slot_id_flat,

    // Dual retire ports (B and RLAST can retire on exact same cycle!)
    output wire                    free_wr_fire,
    output wire [SLOT_W-1:0]       free_wr_slot,
    output wire                    free_rd_fire,
    output wire [SLOT_W-1:0]       free_rd_slot,

    // W beat writeback directly into pool
    output wire                    w_beat_we,
    output wire [SLOT_W-1:0]       w_beat_slot,
    output wire [2:0]              w_beat_idx,
    output wire [63:0]             w_beat_data,
    output wire [7:0]              w_beat_strb,
    output wire                    w_line_done,
    output wire [SLOT_W-1:0]       w_line_done_slot,

    // Response candidates from pool
    input  wire                    b_rsp_avail,
    input  wire [SLOT_W-1:0]       b_rsp_slot,
    input  wire [AXI_ID_W-1:0]     b_rsp_id,
    input  wire                    r_rsp_avail,
    input  wire [SLOT_W-1:0]       r_rsp_slot,
    input  wire [AXI_ID_W-1:0]     r_rsp_id,
    output wire [SLOT_W-1:0]       r_fetch_slot,
    output wire [2:0]              r_fetch_beat,
    input  wire [63:0]             r_fetch_data,

    // Error & performance pulses
    output reg                     err_unsup_wr_pulse,
    output reg                     err_unsup_rd_pulse,
    output wire                    axi_stall_event,
    output wire                    perf_wr_retire,
    output wire                    perf_rd_retire
);
    localparam AWW_DEPTH  = 4;
    localparam BERR_DEPTH = 4;
    localparam RERR_DEPTH = 4;

    wire _unused_axi_v1_ok = &{1'b0, s_axi_wlast, 1'b0};

    // High-bit decode BEFORE truncating to 30 bits
    wire aw_high_ok = (AXI_ADDR_W <= 30) ? 1'b1 : (s_axi_awaddr[AXI_ADDR_W-1:30] == {(AXI_ADDR_W-30){1'b0}});
    wire ar_high_ok = (AXI_ADDR_W <= 30) ? 1'b1 : (s_axi_araddr[AXI_ADDR_W-1:30] == {(AXI_ADDR_W-30){1'b0}});

    wire aw_valid_contract = cfg_locked && aw_high_ok &&
                             (s_axi_awsize  == `AXI_SIZE_8B) &&
                             (s_axi_awlen   == `AXI_LEN_64B) &&
                             (s_axi_awburst == `AXI_BURST_INCR) &&
                             (s_axi_awaddr[5:0] == 6'b0);

    wire ar_valid_contract = cfg_locked && ar_high_ok &&
                             (s_axi_arsize  == `AXI_SIZE_8B) &&
                             (s_axi_arlen   == `AXI_LEN_64B) &&
                             (s_axi_arburst == `AXI_BURST_INCR) &&
                             (s_axi_araddr[5:0] == 6'b0);

    // Registered round-robin turn between AW and AR (0 = AW slot, 1 = AR slot)
    // Guarantees strictly 1 accept/cycle with ZERO combo AXI input->output path!
    reg arb_prefer_ar_q;

    // Registered bounded 1:1 fair arbitration turns between OKAY pool and SLVERR error streams (G2a-F2)
    reg b_prefer_good_q;
    reg r_prefer_good_q;

    // AW -> W tracking FIFO (strictly preserves AXI4 W order)
    reg              aw_w_is_err  [0:AWW_DEPTH-1];
    reg [SLOT_W-1:0] aw_w_slot    [0:AWW_DEPTH-1];
    reg [1:0]        aw_w_err_idx [0:AWW_DEPTH-1];
    reg [8:0]        aw_w_left    [0:AWW_DEPTH-1];
    reg [1:0]        aw_w_head, aw_w_tail;
    reg [2:0]        aw_w_cnt;
    reg [2:0]        w_beat_idx_q;

    // Unsupported B response FIFO (allocated immediately on AW accept -> wrap-free deps!)
    reg [BERR_DEPTH-1:0] berr_valid;
    reg [BERR_DEPTH-1:0] berr_ready;
    reg [AXI_ID_W-1:0]   berr_id        [0:BERR_DEPTH-1];
    reg [POOL_LINES-1:0] berr_wait_pool [0:BERR_DEPTH-1];
    reg [1:0]            berr_head, berr_tail;
    reg [2:0]            berr_cnt;

    // Unsupported R request FIFO (wrap-free live-entry dependency bitmap)
    reg [RERR_DEPTH-1:0] rerr_valid;
    reg [AXI_ID_W-1:0]   rerr_id        [0:RERR_DEPTH-1];
    reg [8:0]            rerr_left      [0:RERR_DEPTH-1];
    reg [POOL_LINES-1:0] rerr_wait_pool [0:RERR_DEPTH-1];
    reg [1:0]            rerr_head, rerr_tail;
    reg [2:0]            rerr_cnt;

    // Per-pool-slot wait masks for older same-ID error entries
    reg [BERR_DEPTH-1:0] pool_wait_berr [0:POOL_LINES-1];
    reg [RERR_DEPTH-1:0] pool_wait_rerr [0:POOL_LINES-1];

    // Active response channel state
    reg              b_is_err_q;
    reg [SLOT_W-1:0] b_slot_q;
    reg              r_active_q;
    reg              r_is_err_q;
    reg [SLOT_W-1:0] r_slot_q;
    reg [2:0]        r_beat_q;
    reg [8:0]        r_err_left_q;

    wire aw_can_accept = (aw_w_cnt < 3'd4) && (berr_cnt < 3'd4) && pool_has_free;
    wire ar_can_accept = (rerr_cnt < 3'd4) && pool_has_free;

    // Mutually exclusive registered ready signals (no combo input->output path!)
    assign s_axi_awready = !arb_prefer_ar_q && aw_can_accept;
    assign s_axi_arready =  arb_prefer_ar_q && ar_can_accept;

    wire aw_fire       = s_axi_awvalid && s_axi_awready;
    wire ar_fire       = s_axi_arvalid && s_axi_arready;
    wire aw_alloc_fire = aw_fire && aw_valid_contract;
    wire ar_alloc_fire = ar_fire && ar_valid_contract;
    wire aw_err_accept = aw_fire && !aw_valid_contract;
    wire rerr_push     = ar_fire && !ar_valid_contract;

    // Pool single allocation port (strictly mutually exclusive!)
    assign alloc_fire  = aw_alloc_fire || ar_alloc_fire;
    assign alloc_is_wr = aw_alloc_fire;
    assign alloc_id    = aw_alloc_fire ? s_axi_awid         : s_axi_arid;
    assign alloc_addr  = aw_alloc_fire ? s_axi_awaddr[29:0] : s_axi_araddr[29:0];

    // W channel acceptance (berr slot already reserved on aw_err_accept)
    assign s_axi_wready = (aw_w_cnt > 3'd0);
    wire w_fire         = s_axi_wvalid && s_axi_wready;
    wire w_head_err     = aw_w_is_err[aw_w_head];
    wire w_head_last    = (aw_w_left[aw_w_head] == 9'd1);
    wire w_pop          = w_fire && w_head_last;

    assign w_beat_we        = w_fire && !w_head_err;
    assign w_beat_slot      = aw_w_slot[aw_w_head];
    assign w_beat_idx       = w_beat_idx_q;
    assign w_beat_data      = s_axi_wdata;
    assign w_beat_strb      = s_axi_wstrb;
    assign w_line_done      = w_pop && !w_head_err;
    assign w_line_done_slot = aw_w_slot[aw_w_head];

    // Dual retire handshakes (B and RLAST can fire simultaneously!)
    wire b_fire = s_axi_bvalid && s_axi_bready;
    wire r_fire = s_axi_rvalid && s_axi_rready;

    assign free_wr_fire = b_fire && !b_is_err_q;
    assign free_wr_slot = b_slot_q;
    assign free_rd_fire = r_fire && s_axi_rlast && !r_is_err_q;
    assign free_rd_slot = r_slot_q;

    assign perf_wr_retire = free_wr_fire;
    assign perf_rd_retire = free_rd_fire;

    assign axi_stall_event = (s_axi_wready && !s_axi_wvalid) ||
                             (s_axi_bvalid && !s_axi_bready) ||
                             (s_axi_rvalid && !s_axi_rready);

    // Wrap-free dependency checks
    wire berr_blk_by_pool  = (berr_wait_pool[berr_head] != {POOL_LINES{1'b0}});
    wire b_good_blk_by_err = (pool_wait_berr[b_rsp_slot] != {BERR_DEPTH{1'b0}});
    wire rerr_blk_by_pool  = (rerr_wait_pool[rerr_head] != {POOL_LINES{1'b0}});
    wire r_good_blk_by_err = (pool_wait_rerr[r_rsp_slot] != {RERR_DEPTH{1'b0}});

    // B/R launch permissions with bounded 1:1 fair arbitration (G2a-F2)
    wire berr_elig     = !s_axi_bvalid && (berr_cnt > 3'd0) && berr_ready[berr_head] && !berr_blk_by_pool;
    wire b_good_elig   = !s_axi_bvalid && b_rsp_avail && !b_good_blk_by_err;
    wire b_good_launch = b_good_elig && (!berr_elig || b_prefer_good_q);
    wire berr_launch   = berr_elig   && (!b_good_elig || !b_prefer_good_q);

    wire rerr_elig     = !r_active_q && (rerr_cnt > 3'd0) && !rerr_blk_by_pool;
    wire r_good_elig   = !r_active_q && r_rsp_avail && !r_good_blk_by_err;
    wire r_good_launch = r_good_elig && (!rerr_elig || r_prefer_good_q);
    wire rerr_launch   = rerr_elig   && (!r_good_elig || !r_prefer_good_q);

    // Build initial dependency bitmaps combinationally
    reg [POOL_LINES-1:0] new_berr_wait_pool;
    reg [POOL_LINES-1:0] new_rerr_wait_pool;
    reg [BERR_DEPTH-1:0] new_pool_wait_berr;
    reg [RERR_DEPTH-1:0] new_pool_wait_rerr;
    integer oi;
    always @(*) begin
        new_berr_wait_pool = {POOL_LINES{1'b0}};
        new_rerr_wait_pool = {POOL_LINES{1'b0}};
        for (oi = 0; oi < POOL_LINES; oi = oi + 1) begin
            if (pool_slot_valid[oi] && pool_slot_is_wr[oi] &&
                (pool_slot_id_flat[oi*AXI_ID_W +: AXI_ID_W] == s_axi_awid) &&
                !(free_wr_fire && (free_wr_slot == oi[SLOT_W-1:0])))
                new_berr_wait_pool[oi] = 1'b1;

            if (pool_slot_valid[oi] && !pool_slot_is_wr[oi] &&
                (pool_slot_id_flat[oi*AXI_ID_W +: AXI_ID_W] == s_axi_arid) &&
                !(free_rd_fire && (free_rd_slot == oi[SLOT_W-1:0])))
                new_rerr_wait_pool[oi] = 1'b1;
        end

        new_pool_wait_berr = {BERR_DEPTH{1'b0}};
        new_pool_wait_rerr = {RERR_DEPTH{1'b0}};
        for (oi = 0; oi < BERR_DEPTH; oi = oi + 1) begin
            if (berr_valid[oi] && (berr_id[oi] == s_axi_awid) &&
                !(berr_launch && (berr_head == oi[1:0])))
                new_pool_wait_berr[oi] = 1'b1;
        end
        for (oi = 0; oi < RERR_DEPTH; oi = oi + 1) begin
            if (rerr_valid[oi] && (rerr_id[oi] == s_axi_arid) &&
                !(rerr_launch && (rerr_head == oi[1:0])))
                new_pool_wait_rerr[oi] = 1'b1;
        end
    end

    // R data beat combinational fetch
    wire [2:0] r_next_beat = r_beat_q + 3'd1;
    assign r_fetch_slot = (!r_active_q && r_good_launch) ? r_rsp_slot : r_slot_q;
    assign r_fetch_beat = (!r_active_q && r_good_launch) ? 3'd0       : r_next_beat;

    integer k;
    always @(posedge clk) begin
        if (!rst_n) begin
            arb_prefer_ar_q    <= 1'b0;
            b_prefer_good_q    <= 1'b1;
            r_prefer_good_q    <= 1'b1;
            aw_w_head          <= 2'd0;
            aw_w_tail          <= 2'd0;
            aw_w_cnt           <= 3'd0;
            w_beat_idx_q       <= 3'd0;
            berr_valid         <= {BERR_DEPTH{1'b0}};
            berr_ready         <= {BERR_DEPTH{1'b0}};
            berr_head          <= 2'd0;
            berr_tail          <= 2'd0;
            berr_cnt           <= 3'd0;
            rerr_valid         <= {RERR_DEPTH{1'b0}};
            rerr_head          <= 2'd0;
            rerr_tail          <= 2'd0;
            rerr_cnt           <= 3'd0;
            s_axi_bid          <= {AXI_ID_W{1'b0}};
            s_axi_bresp        <= `AXI_RESP_OKAY;
            s_axi_bvalid       <= 1'b0;
            b_is_err_q         <= 1'b0;
            b_slot_q           <= {SLOT_W{1'b0}};
            s_axi_rid          <= {AXI_ID_W{1'b0}};
            s_axi_rdata        <= {AXI_DATA_W{1'b0}};
            s_axi_rresp        <= `AXI_RESP_OKAY;
            s_axi_rlast        <= 1'b0;
            s_axi_rvalid       <= 1'b0;
            r_active_q         <= 1'b0;
            r_is_err_q         <= 1'b0;
            r_slot_q           <= {SLOT_W{1'b0}};
            r_beat_q           <= 3'd0;
            r_err_left_q       <= 9'd0;
            err_unsup_wr_pulse <= 1'b0;
            err_unsup_rd_pulse <= 1'b0;
            for (k = 0; k < AWW_DEPTH; k = k + 1) begin
                aw_w_is_err[k]  <= 1'b0;
                aw_w_slot[k]    <= {SLOT_W{1'b0}};
                aw_w_err_idx[k] <= 2'd0;
                aw_w_left[k]    <= 9'd0;
            end
            for (k = 0; k < BERR_DEPTH; k = k + 1) begin
                berr_id[k]        <= {AXI_ID_W{1'b0}};
                berr_wait_pool[k] <= {POOL_LINES{1'b0}};
            end
            for (k = 0; k < RERR_DEPTH; k = k + 1) begin
                rerr_id[k]        <= {AXI_ID_W{1'b0}};
                rerr_left[k]      <= 9'd0;
                rerr_wait_pool[k] <= {POOL_LINES{1'b0}};
            end
            for (k = 0; k < POOL_LINES; k = k + 1) begin
                pool_wait_berr[k] <= {BERR_DEPTH{1'b0}};
                pool_wait_rerr[k] <= {RERR_DEPTH{1'b0}};
            end
        end else begin
            // Registered turn update on actual admission, or when an eligible slot goes unused
            // (holds preference across pool-full stalls so periodic RREADY/BREADY phases cannot starve)
            if (aw_fire)                             arb_prefer_ar_q <= 1'b1;
            else if (ar_fire)                        arb_prefer_ar_q <= 1'b0;
            else if (aw_can_accept || ar_can_accept) arb_prefer_ar_q <= ~arb_prefer_ar_q;
            if (b_good_launch)      b_prefer_good_q <= 1'b0;
            else if (berr_launch)   b_prefer_good_q <= 1'b1;
            if (r_good_launch)      r_prefer_good_q <= 1'b0;
            else if (rerr_launch)   r_prefer_good_q <= 1'b1;
            err_unsup_wr_pulse <= 1'b0;
            err_unsup_rd_pulse <= 1'b0;

            // Single-delta FIFO count updates
            aw_w_cnt <= aw_w_cnt + (aw_fire       ? 3'd1 : 3'd0) - (w_pop       ? 3'd1 : 3'd0);
            berr_cnt <= berr_cnt + (aw_err_accept ? 3'd1 : 3'd0) - (berr_launch ? 3'd1 : 3'd0);
            rerr_cnt <= rerr_cnt + (rerr_push     ? 3'd1 : 3'd0) - (rerr_launch ? 3'd1 : 3'd0);

            // Clear retiring pool slots from error wait bitmaps
            if (free_wr_fire) begin
                for (k = 0; k < BERR_DEPTH; k = k + 1)
                    berr_wait_pool[k][free_wr_slot] <= 1'b0;
                pool_wait_berr[free_wr_slot] <= {BERR_DEPTH{1'b0}};
            end
            if (free_rd_fire) begin
                for (k = 0; k < RERR_DEPTH; k = k + 1)
                    rerr_wait_pool[k][free_rd_slot] <= 1'b0;
                pool_wait_rerr[free_rd_slot] <= {RERR_DEPTH{1'b0}};
            end

            // Clear launched error entries from pool wait bitmaps
            if (berr_launch) begin
                for (k = 0; k < POOL_LINES; k = k + 1)
                    pool_wait_berr[k][berr_head] <= 1'b0;
            end
            if (rerr_launch) begin
                for (k = 0; k < POOL_LINES; k = k + 1)
                    pool_wait_rerr[k][rerr_head] <= 1'b0;
            end

            // Push accepted AW (and allocate berr slot immediately if unsupported!)
            if (aw_fire) begin
                aw_w_is_err[aw_w_tail]  <= !aw_valid_contract;
                aw_w_slot[aw_w_tail]    <= alloc_slot;
                aw_w_err_idx[aw_w_tail] <= berr_tail;
                aw_w_left[aw_w_tail]    <= {1'b0, s_axi_awlen} + 9'd1;
                aw_w_tail               <= aw_w_tail + 2'd1;
                if (!aw_valid_contract) begin
                    berr_valid[berr_tail]     <= 1'b1;
                    berr_ready[berr_tail]     <= 1'b0;
                    berr_id[berr_tail]        <= s_axi_awid;
                    berr_wait_pool[berr_tail] <= new_berr_wait_pool;
                    berr_tail                 <= berr_tail + 2'd1;
                    err_unsup_wr_pulse        <= 1'b1;
                end else begin
                    pool_wait_berr[alloc_slot] <= new_pool_wait_berr;
                end
            end

            // Drain W beats for head AW; mark reserved berr slot ready on last beat
            if (w_fire) begin
                if (w_head_last) begin
                    aw_w_head    <= aw_w_head + 2'd1;
                    w_beat_idx_q <= 3'd0;
                    if (w_head_err)
                        berr_ready[aw_w_err_idx[aw_w_head]] <= 1'b1;
                end else begin
                    aw_w_left[aw_w_head] <= aw_w_left[aw_w_head] - 9'd1;
                    if (!w_head_err)
                        w_beat_idx_q <= w_beat_idx_q + 3'd1;
                end
            end

            // Push accepted AR (error waits on older valid same-ID; valid waits on older error same-ID)
            if (rerr_push) begin
                rerr_valid[rerr_tail]     <= 1'b1;
                rerr_id[rerr_tail]        <= s_axi_arid;
                rerr_left[rerr_tail]      <= {1'b0, s_axi_arlen} + 9'd1;
                rerr_wait_pool[rerr_tail] <= new_rerr_wait_pool;
                rerr_tail                 <= rerr_tail + 2'd1;
                err_unsup_rd_pulse        <= 1'b1;
            end else if (ar_alloc_fire) begin
                pool_wait_rerr[alloc_slot] <= new_pool_wait_rerr;
            end

            // B channel FSM (wrap-free same-ID order preserved across good & error!)
            if (s_axi_bvalid) begin
                if (s_axi_bready)
                    s_axi_bvalid <= 1'b0;
            end else if (berr_launch) begin
                berr_valid[berr_head]     <= 1'b0;
                berr_ready[berr_head]     <= 1'b0;
                berr_wait_pool[berr_head] <= {POOL_LINES{1'b0}};
                s_axi_bid                 <= berr_id[berr_head];
                s_axi_bresp               <= `AXI_RESP_SLVERR;
                s_axi_bvalid              <= 1'b1;
                b_is_err_q                <= 1'b1;
                berr_head                 <= berr_head + 2'd1;
            end else if (b_good_launch) begin
                s_axi_bid    <= b_rsp_id;
                s_axi_bresp  <= `AXI_RESP_OKAY;
                s_axi_bvalid <= 1'b1;
                b_is_err_q   <= 1'b0;
                b_slot_q     <= b_rsp_slot;
            end

            // R channel FSM (non-interleaved; wrap-free same-ID order preserved!)
            if (!r_active_q) begin
                if (rerr_launch) begin
                    rerr_valid[rerr_head]     <= 1'b0;
                    rerr_wait_pool[rerr_head] <= {POOL_LINES{1'b0}};
                    r_active_q                <= 1'b1;
                    r_is_err_q                <= 1'b1;
                    r_err_left_q              <= rerr_left[rerr_head];
                    s_axi_rid                 <= rerr_id[rerr_head];
                    s_axi_rdata               <= {AXI_DATA_W{1'b0}};
                    s_axi_rresp               <= `AXI_RESP_SLVERR;
                    s_axi_rlast               <= (rerr_left[rerr_head] == 9'd1);
                    s_axi_rvalid              <= 1'b1;
                    rerr_head                 <= rerr_head + 2'd1;
                end else if (r_good_launch) begin
                    r_active_q   <= 1'b1;
                    r_is_err_q   <= 1'b0;
                    r_slot_q     <= r_rsp_slot;
                    r_beat_q     <= 3'd0;
                    s_axi_rid    <= r_rsp_id;
                    s_axi_rdata  <= r_fetch_data;
                    s_axi_rresp  <= `AXI_RESP_OKAY;
                    s_axi_rlast  <= 1'b0;
                    s_axi_rvalid <= 1'b1;
                end
            end else if (r_fire) begin
                if (r_is_err_q) begin
                    if (r_err_left_q == 9'd1) begin
                        s_axi_rvalid <= 1'b0;
                        s_axi_rlast  <= 1'b0;
                        r_active_q   <= 1'b0;
                    end else begin
                        r_err_left_q <= r_err_left_q - 9'd1;
                        s_axi_rdata  <= {AXI_DATA_W{1'b0}};
                        s_axi_rresp  <= `AXI_RESP_SLVERR;
                        s_axi_rlast  <= (r_err_left_q == 9'd2);
                    end
                end else begin
                    if (r_beat_q == 3'd7) begin
                        s_axi_rvalid <= 1'b0;
                        s_axi_rlast  <= 1'b0;
                        r_active_q   <= 1'b0;
                    end else begin
                        r_beat_q    <= r_next_beat;
                        s_axi_rdata <= r_fetch_data;
                        s_axi_rlast <= (r_next_beat == 3'd7);
                    end
                end
            end
        end
    end
endmodule
