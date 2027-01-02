// Gate G11 Formal Harness: 1-byte symbolic anyconst index + full 64-bit masks
// Scenario: Bounded 2 older writes (slot 0, slot 1) + 1 younger read (slot 2) on real lpddr4_data_pool (POOL_LINES=4)
// Assumptions:
//   - rst_n=0 on cyc==0, rst_n=1 for cyc>=1; cfg_w2r_fwd_en=1.
//   - Bounded schedule: W1 alloc(cyc 1) -> W1 8 beats(2..9) -> W1 done(10) ->
//     W2 alloc(11) -> W2 8 beats(12..19) -> W2 done(20) -> R alloc(21) -> check elig(22) -> check data(23).
//   - Unconstrained symbolic 64-bit masks (w1_strb_full, w2_strb_full), symbolic byte values at anyconst k_byte,
//     symbolic completion flags (w1_complete, w2_complete), and symbolic line addresses.
`include "lpddr4_mc_defs.vh"

module w2r_fwd_formal (
    input wire clk
);
    (* anyconst *) reg [5:0]  k_byte;
    (* anyconst *) reg [63:0] w1_strb_full;
    (* anyconst *) reg [63:0] w2_strb_full;
    (* anyconst *) reg [7:0]  w1_byte_k;
    (* anyconst *) reg [7:0]  w2_byte_k;
    (* anyconst *) reg        w1_complete;
    (* anyconst *) reg        w2_complete;
    (* anyconst *) reg [23:0] w1_addr;
    (* anyconst *) reg [23:0] w2_addr;
    (* anyconst *) reg [23:0] r_addr;

    wire [2:0] k_beat = k_byte[5:3];
    wire [2:0] k_lane = k_byte[2:0];

    reg [5:0] cyc = 6'd0;
    always @(posedge clk) begin
        if (cyc < 6'd30) cyc <= cyc + 6'd1;
    end

    wire rst_n = (cyc >= 6'd1);

    reg        alloc_fire;
    reg        alloc_is_wr;
    reg [3:0]  alloc_id;
    reg [23:0] alloc_addr;
    reg        w_beat_we;
    reg [1:0]  w_beat_slot;
    reg [2:0]  w_beat_idx;
    reg [63:0] w_beat_data;
    reg [7:0]  w_beat_strb;
    reg        w_line_done;
    reg [1:0]  w_line_done_slot;

    always @(*) begin
        alloc_fire       = 1'b0;
        alloc_is_wr      = 1'b0;
        alloc_id         = 4'd0;
        alloc_addr       = 24'd0;
        w_beat_we        = 1'b0;
        w_beat_slot      = 2'd0;
        w_beat_idx       = 3'd0;
        w_beat_data      = 64'd0;
        w_beat_strb      = 8'd0;
        w_line_done      = 1'b0;
        w_line_done_slot = 2'd0;

        if (cyc == 6'd1) begin
            alloc_fire  = 1'b1;
            alloc_is_wr = 1'b1;
            alloc_id    = 4'd1;
            alloc_addr  = w1_addr;
        end else if (cyc >= 6'd2 && cyc <= 6'd9) begin
            w_beat_we   = 1'b1;
            w_beat_slot = 2'd0;
            w_beat_idx  = cyc[2:0] - 3'd2;
            w_beat_strb = w1_strb_full[w_beat_idx*8 +: 8];
            if (w_beat_idx == k_beat)
                w_beat_data[k_lane*8 +: 8] = w1_byte_k;
        end else if (cyc == 6'd10) begin
            w_line_done      = w1_complete;
            w_line_done_slot = 2'd0;
        end else if (cyc == 6'd11) begin
            alloc_fire  = 1'b1;
            alloc_is_wr = 1'b1;
            alloc_id    = 4'd2;
            alloc_addr  = w2_addr;
        end else if (cyc >= 6'd12 && cyc <= 6'd19) begin
            w_beat_we   = 1'b1;
            w_beat_slot = 2'd1;
            w_beat_idx  = cyc[2:0] - 3'd4; // 12-12=0 .. 19-12=7 (cyc[2:0]: 4..7,0..3 -> -4 mod 8 = 0..7)
            w_beat_strb = w2_strb_full[w_beat_idx*8 +: 8];
            if (w_beat_idx == k_beat)
                w_beat_data[k_lane*8 +: 8] = w2_byte_k;
        end else if (cyc == 6'd20) begin
            w_line_done      = w2_complete;
            w_line_done_slot = 2'd1;
        end else if (cyc == 6'd21) begin
            alloc_fire  = 1'b1;
            alloc_is_wr = 1'b0;
            alloc_id    = 4'd3;
            alloc_addr  = r_addr;
        end
    end

    wire [1:0]  alloc_slot;
    wire        pool_has_free;
    wire [2:0]  pool_used_cnt, pool_free_cnt;
    wire [63:0] wr_fetch_data, r_fetch_data;
    wire [7:0]  wr_fetch_strb;
    wire [3:0]  slot_valid, slot_is_wr, slot_wdata_ready, slot_enqueued, slot_issued, slot_done, slot_classified, slot_hazard_blk, slot_fwd_elig;
    wire        perf_ev_w2r_fwd;
    wire [15:0] slot_id_flat;
    wire [59:0] slot_row_flat;
    wire [11:0] slot_bank_flat;
    wire [23:0] slot_col_flat;
    wire [15:0] age_flat;
    wire        b_rsp_avail, r_rsp_avail;
    wire [1:0]  b_rsp_slot, r_rsp_slot;
    wire [3:0]  b_rsp_id, r_rsp_id;

    lpddr4_data_pool #(
        .POOL_LINES(4),
        .SLOT_W    (2),
        .AXI_ID_W  (4)
    ) u_dut (
        .clk             (clk),
        .rst_n           (rst_n),
        .cfg_w2r_fwd_en  (1'b1),
        .alloc_fire      (alloc_fire),
        .alloc_is_wr     (alloc_is_wr),
        .alloc_id        (alloc_id),
        .alloc_row       (alloc_addr[23:9]),
        .alloc_bank      (alloc_addr[8:6]),
        .alloc_col       (alloc_addr[5:0]),
        .alloc_slot      (alloc_slot),
        .pool_has_free   (pool_has_free),
        .pool_used_cnt   (pool_used_cnt),
        .pool_free_cnt   (pool_free_cnt),
        .free_wr_fire    (1'b0),
        .free_wr_slot    (2'd0),
        .free_rd_fire    (1'b0),
        .free_rd_slot    (2'd0),
        .w_beat_we       (w_beat_we),
        .w_beat_slot     (w_beat_slot),
        .w_beat_idx      (w_beat_idx),
        .w_beat_data     (w_beat_data),
        .w_beat_strb     (w_beat_strb),
        .w_line_done      (w_line_done),
        .w_line_done_slot (w_line_done_slot),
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
        .r_fetch_slot    (2'd2),
        .r_fetch_beat    (k_beat),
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

    wire w1_hit = w1_complete && (w1_addr == r_addr);
    wire w2_hit = w2_complete && (w2_addr == r_addr);
    wire w1_inc = !w1_complete && (w1_addr == r_addr);
    wire w2_inc = !w2_complete && (w2_addr == r_addr);
    wire [63:0] union_mask = (w1_hit ? w1_strb_full : 64'd0) | (w2_hit ? w2_strb_full : 64'd0);
    wire exp_fwd_elig = (&union_mask) && !w1_inc && !w2_inc;
    wire [7:0] exp_byte_k = (w2_hit && w2_strb_full[k_byte]) ? w2_byte_k : w1_byte_k;

    always @(posedge clk) begin
        if (cyc == 6'd22) begin
            assert (slot_fwd_elig[2] == exp_fwd_elig);
            assert ((&union_mask) || !slot_fwd_elig[2]);
            assert (!(w1_inc || w2_inc) || !slot_fwd_elig[2]);
            cover (!slot_fwd_elig[2] && !(&union_mask) && w1_hit && w2_hit);
            cover (!slot_fwd_elig[2] && (w1_inc || w2_inc));
        end
        if (cyc == 6'd23) begin
            assert (perf_ev_w2r_fwd == exp_fwd_elig);
            if (perf_ev_w2r_fwd) begin
                assert (slot_done[2] == 1'b1);
                assert (r_fetch_data[k_lane*8 +: 8] == exp_byte_k);
            end
            cover (perf_ev_w2r_fwd && w1_hit && w2_hit &&
                   w1_strb_full[k_byte] && w2_strb_full[k_byte] && (w1_byte_k != w2_byte_k) &&
                   (w1_strb_full != 64'hFFFF_FFFF_FFFF_FFFF) &&
                   (w2_strb_full != 64'hFFFF_FFFF_FFFF_FFFF));
        end
    end
endmodule
