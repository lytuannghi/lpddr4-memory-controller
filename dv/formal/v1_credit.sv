// Bounded formal proof for lpddr4_data_pool credit invariants (POOL_LINES=4, depth=14)
// Proves:
//   - pool_used_cnt == popcount(slot_valid) at every cycle
//   - pool_used_cnt <= POOL_LINES (no overflow / no underflow)
//   - No double-alloc on valid slot, no double-free on invalid slot
//   - Anti-vacuity covers: pool full reached, simultaneous alloc+free reached
module v1_credit_formal (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        alloc_req,
    input  wire        alloc_is_wr,
    input  wire [3:0]  alloc_id,
    input  wire [14:0] alloc_row,
    input  wire [2:0]  alloc_bank,
    input  wire [5:0]  alloc_col,
    input  wire        free_wr_req,
    input  wire [1:0]  free_wr_slot_in,
    input  wire        free_rd_req,
    input  wire [1:0]  free_rd_slot_in
);
    localparam POOL_LINES = 4;
    localparam SLOT_W     = 2;

    wire [SLOT_W-1:0] alloc_slot;
    wire              pool_has_free;
    wire [SLOT_W:0]   pool_used_cnt;
    wire [SLOT_W:0]   pool_free_cnt;
    wire [POOL_LINES-1:0] slot_valid;
    wire [POOL_LINES-1:0] slot_is_wr, slot_wdata_ready, slot_enqueued, slot_issued, slot_done, slot_classified, slot_hazard_blk, slot_fwd_elig;
    wire perf_ev_w2r_fwd;
    wire [POOL_LINES*4-1:0]  slot_id_flat;
    wire [POOL_LINES*15-1:0] slot_row_flat;
    wire [POOL_LINES*3-1:0]  slot_bank_flat;
    wire [POOL_LINES*6-1:0]  slot_col_flat;
    wire [POOL_LINES*POOL_LINES-1:0] age_flat;
    wire [63:0] wr_fetch_data, r_fetch_data;
    wire [7:0]  wr_fetch_strb;
    wire b_rsp_avail, r_rsp_avail;
    wire [1:0] b_rsp_slot, r_rsp_slot;
    wire [3:0] b_rsp_id, r_rsp_id;

    // Gate legal protocol requests just like axi_v1_if (WR retires B, RD retires RLAST)
    wire alloc_fire   = rst_n && alloc_req && pool_has_free;
    wire free_wr_fire = rst_n && free_wr_req && slot_valid[free_wr_slot_in] && slot_is_wr[free_wr_slot_in];
    wire free_rd_fire = rst_n && free_rd_req && slot_valid[free_rd_slot_in] && !slot_is_wr[free_rd_slot_in];

    lpddr4_data_pool #(
        .POOL_LINES(POOL_LINES),
        .SLOT_W    (SLOT_W),
        .AXI_ID_W  (4)
    ) dut (
        .clk             (clk),
        .rst_n           (rst_n),
        .cfg_w2r_fwd_en  (1'b0),
        .alloc_fire      (alloc_fire),
        .alloc_is_wr     (alloc_is_wr),
        .alloc_id        (alloc_id),
        .alloc_row       (alloc_row),
        .alloc_bank      (alloc_bank),
        .alloc_col       (alloc_col),
        .alloc_slot      (alloc_slot),
        .pool_has_free   (pool_has_free),
        .pool_used_cnt   (pool_used_cnt),
        .pool_free_cnt   (pool_free_cnt),
        .free_wr_fire    (free_wr_fire),
        .free_wr_slot    (free_wr_slot_in),
        .free_rd_fire    (free_rd_fire),
        .free_rd_slot    (free_rd_slot_in),
        .w_beat_we       (1'b0),
        .w_beat_slot     (2'd0),
        .w_beat_idx      (3'd0),
        .w_beat_data     (64'd0),
        .w_beat_strb     (8'd0),
        .w_line_done     (1'b0),
        .w_line_done_slot(2'd0),
        .wr_fetch_slot   (2'd0),
        .wr_fetch_beat   (3'd0),
        .wr_fetch_data   (wr_fetch_data),
        .wr_fetch_strb   (wr_fetch_strb),
        .rd_beat_we      (1'b0),
        .rd_beat_slot    (2'd0),
        .rd_beat_idx     (3'd0),
        .rd_beat_data    (64'd0),
        .wr_done_pulse   (1'b0),
        .wr_done_slot    (2'd0),
        .rd_done_pulse   (1'b0),
        .rd_done_slot    (2'd0),
        .enq_fire        (1'b0),
        .enq_slot        (2'd0),
        .issue_fire      (1'b0),
        .issue_slot      (2'd0),
        .classify_fire   (1'b0),
        .classify_slot   (2'd0),
        .r_fetch_slot    (2'd0),
        .r_fetch_beat    (3'd0),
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

    reg past_valid = 1'b0;
    always @(posedge clk) past_valid <= 1'b1;

    wire [2:0] popcnt = {2'd0, slot_valid[0]} + {2'd0, slot_valid[1]} +
                        {2'd0, slot_valid[2]} + {2'd0, slot_valid[3]};

    // Independent ghost allocation timestamp model (proves DUT age_q is exact!)
    // Explicit per-index update avoids Yosys multi-write memory-port quirks.
    reg [7:0] tb_next_ts = 8'd1;
    reg [7:0] tb_ts [0:POOL_LINES-1];
    integer ti;
    always @(posedge clk) begin
        if (!rst_n) begin
            tb_next_ts <= 8'd1;
            for (ti = 0; ti < POOL_LINES; ti = ti + 1)
                tb_ts[ti] <= 8'd0;
        end else begin
            for (ti = 0; ti < POOL_LINES; ti = ti + 1) begin
                if ((free_wr_fire && (free_wr_slot_in == ti[1:0])) ||
                    (free_rd_fire && (free_rd_slot_in == ti[1:0]))) begin
                    tb_ts[ti] <= 8'd0;
                end else if (alloc_fire && (alloc_slot == ti[1:0])) begin
                    tb_ts[ti] <= tb_next_ts;
                end
            end
            if (alloc_fire)
                tb_next_ts <= tb_next_ts + 8'd1;
        end
    end

    // Reference hazard check over exported descriptors using INDEPENDENT ghost timestamps
    integer hi, hj;
    reg exp_hz, same_l, same_id_dir, ghost_older;
    reg seen_raw_blk, seen_id_blk, seen_bypass;
    always @(*) begin
        seen_raw_blk = 1'b0;
        seen_id_blk  = 1'b0;
        seen_bypass  = 1'b0;
        for (hi = 0; hi < POOL_LINES; hi = hi + 1) begin
            exp_hz = 1'b0;
            for (hj = 0; hj < POOL_LINES; hj = hj + 1) begin
                ghost_older = slot_valid[hj] && slot_valid[hi] && (hi != hj) && (tb_ts[hj] < tb_ts[hi]);
                if (rst_n && past_valid)
                    assert(age_flat[hj*POOL_LINES + hi] == ghost_older);
                if (ghost_older) begin
                    same_l = (slot_bank_flat[hi*3 +: 3] == slot_bank_flat[hj*3 +: 3]) &&
                             (slot_row_flat[hi*15 +: 15] == slot_row_flat[hj*15 +: 15]) &&
                             (slot_col_flat[hi*6 +: 6] == slot_col_flat[hj*6 +: 6]);
                    same_id_dir = (slot_id_flat[hi*4 +: 4] == slot_id_flat[hj*4 +: 4]) &&
                                  (slot_is_wr[hi] == slot_is_wr[hj]);
                    if (same_l && (slot_is_wr[hi] || slot_is_wr[hj]) && !slot_done[hj]) begin
                        exp_hz = 1'b1;
                        if (slot_valid[hi] && !slot_wdata_ready[hj] && slot_is_wr[hj])
                            seen_raw_blk = 1'b1;
                    end
                    if (same_id_dir && !slot_done[hj]) begin
                        exp_hz = 1'b1;
                        if (slot_valid[hi]) seen_id_blk = 1'b1;
                    end
                end
            end
            if (rst_n && past_valid)
                assert(slot_hazard_blk[hi] == exp_hz);
            if (slot_valid[hi] && !exp_hz && popcnt >= 3'd2)
                seen_bypass = 1'b1;
        end
    end

    always @(posedge clk) begin
        if (!past_valid) begin
            assume(!rst_n);
        end else begin
            assume(rst_n);
            assert(pool_used_cnt == popcnt);
            assert(pool_used_cnt <= 3'd4);
            assert(pool_used_cnt + pool_free_cnt == 3'd4);
            if (alloc_fire) assert(!slot_valid[alloc_slot]);
            if (alloc_fire && free_wr_fire) assert(alloc_slot != free_wr_slot_in);
            if (alloc_fire && free_rd_fire) assert(alloc_slot != free_rd_slot_in);
            if (free_wr_fire && free_rd_fire) assert(free_wr_slot_in != free_rd_slot_in);
            cover(pool_used_cnt == 3'd4);
            cover(free_wr_fire && free_rd_fire);
            cover(alloc_fire && free_wr_fire && free_rd_fire);
            cover(seen_raw_blk);
            cover(seen_id_blk);
            cover(seen_bypass);
        end
    end
endmodule
