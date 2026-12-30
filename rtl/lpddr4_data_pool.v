// Shared Data Pool & Global Descriptor Table for v1.0 (G2a)
// - Parameterized POOL_LINES (2/4/8) x 64 B lines
// - Reserve-on-ACCEPT with single-delta used_cnt (supports simultaneous alloc + dual free!)
// - Dual-free ports (free_wr_* for B, free_rd_* for RLAST) eliminate lost-free replay race
// - POOL_LINES x POOL_LINES age matrix for exact global ordering (zero wrap bugs)
// - Global RAW/WAR/WAW hazard blocking (incl. AW missing WDATA) + same-ID ordering
`include "lpddr4_mc_defs.vh"

module lpddr4_data_pool #(
    parameter POOL_LINES = 4,
    parameter SLOT_W     = 2,
    parameter AXI_ID_W   = 4
) (
    input  wire                     clk,
    input  wire                     rst_n,
    input  wire                     cfg_w2r_fwd_en,

    // Reserve-on-ACCEPT (from axi_v1_if)
    input  wire                     alloc_fire,
    input  wire                     alloc_is_wr,
    input  wire [AXI_ID_W-1:0]      alloc_id,
    input  wire [14:0]              alloc_row,
    input  wire [2:0]               alloc_bank,
    input  wire [5:0]               alloc_col,
    output reg  [SLOT_W-1:0]        alloc_slot,
    output wire                     pool_has_free,
    output wire [SLOT_W:0]          pool_used_cnt,
    output wire [SLOT_W:0]          pool_free_cnt,

    // Dual retire ports (B and RLAST can handshake on the EXACT same cycle!)
    input  wire                     free_wr_fire,
    input  wire [SLOT_W-1:0]        free_wr_slot,
    input  wire                     free_rd_fire,
    input  wire [SLOT_W-1:0]        free_rd_slot,

    // AXI W beat writeback directly into pool slot
    input  wire                     w_beat_we,
    input  wire [SLOT_W-1:0]        w_beat_slot,
    input  wire [2:0]               w_beat_idx,
    input  wire [63:0]              w_beat_data,
    input  wire [7:0]               w_beat_strb,
    input  wire                     w_line_done,
    input  wire [SLOT_W-1:0]        w_line_done_slot,

    // DFI beat-level WR fetch (combinational)
    input  wire [SLOT_W-1:0]        wr_fetch_slot,
    input  wire [2:0]               wr_fetch_beat,
    output wire [63:0]              wr_fetch_data,
    output wire [7:0]               wr_fetch_strb,

    // DFI beat-level RD writeback directly into pool slot
    input  wire                     rd_beat_we,
    input  wire [SLOT_W-1:0]        rd_beat_slot,
    input  wire [2:0]               rd_beat_idx,
    input  wire [63:0]              rd_beat_data,

    // DFI burst completion pulses
    input  wire                     wr_done_pulse,
    input  wire [SLOT_W-1:0]        wr_done_slot,
    input  wire                     rd_done_pulse,
    input  wire [SLOT_W-1:0]        rd_done_slot,

    // Bank-queue enqueue handshake
    input  wire                     enq_fire,
    input  wire [SLOT_W-1:0]        enq_slot,

    // Scheduler CAS issue & pre-ACT classification mark
    input  wire                     issue_fire,
    input  wire [SLOT_W-1:0]        issue_slot,
    input  wire                     classify_fire,
    input  wire [SLOT_W-1:0]        classify_slot,

    // AXI R beat readback (combinational)
    input  wire [SLOT_W-1:0]        r_fetch_slot,
    input  wire [2:0]               r_fetch_beat,
    output wire [63:0]              r_fetch_data,

    // Exported flat descriptor arrays (Verilog-2005 packed)
    output reg  [POOL_LINES-1:0]    slot_valid,
    output reg  [POOL_LINES-1:0]    slot_is_wr,
    output reg  [POOL_LINES-1:0]    slot_wdata_ready,
    output reg  [POOL_LINES-1:0]    slot_enqueued,
    output reg  [POOL_LINES-1:0]    slot_issued,
    output reg  [POOL_LINES-1:0]    slot_done,
    output reg  [POOL_LINES-1:0]    slot_classified,
    output reg  [POOL_LINES-1:0]    slot_hazard_blk,
    output reg  [POOL_LINES-1:0]    slot_fwd_elig,
    output reg                      perf_ev_w2r_fwd,
    output wire [POOL_LINES*AXI_ID_W-1:0] slot_id_flat,
    output wire [POOL_LINES*15-1:0] slot_row_flat,
    output wire [POOL_LINES*3-1:0]  slot_bank_flat,
    output wire [POOL_LINES*6-1:0]  slot_col_flat,
    output wire [POOL_LINES*POOL_LINES-1:0] age_flat,

    // Oldest ready response selectors for AXI B/R
    output reg                      b_rsp_avail,
    output reg  [SLOT_W-1:0]        b_rsp_slot,
    output reg  [AXI_ID_W-1:0]      b_rsp_id,
    output reg                      r_rsp_avail,
    output reg  [SLOT_W-1:0]        r_rsp_slot,
    output reg  [AXI_ID_W-1:0]      r_rsp_id
);
    localparam [SLOT_W:0] POOL_DEPTH_VAL = POOL_LINES[SLOT_W:0];

    reg [AXI_ID_W-1:0]   slot_id   [0:POOL_LINES-1];
    reg [14:0]           slot_row  [0:POOL_LINES-1];
    reg [2:0]            slot_bank [0:POOL_LINES-1];
    reg [5:0]            slot_col  [0:POOL_LINES-1];
    reg [511:0]          slot_data [0:POOL_LINES-1];
    reg [63:0]           slot_strb [0:POOL_LINES-1];
    // age_q[i][j] == 1 means slot i is strictly older than slot j
    reg [POOL_LINES-1:0] age_q     [0:POOL_LINES-1];
    reg [SLOT_W:0]       used_cnt;

    assign pool_used_cnt = used_cnt;
    assign pool_free_cnt = POOL_DEPTH_VAL - used_cnt;
    assign pool_has_free = (used_cnt < POOL_DEPTH_VAL);

    // Pack flat outputs
    genvar g;
    generate
        for (g = 0; g < POOL_LINES; g = g + 1) begin : g_pack
            assign slot_id_flat[g*AXI_ID_W +: AXI_ID_W] = slot_id[g];
            assign slot_row_flat[g*15 +: 15]            = slot_row[g];
            assign slot_bank_flat[g*3 +: 3]             = slot_bank[g];
            assign slot_col_flat[g*6 +: 6]              = slot_col[g];
            assign age_flat[g*POOL_LINES +: POOL_LINES] = age_q[g];
        end
    endgenerate

    // Beat-level combinational muxes
    assign wr_fetch_data = slot_data[wr_fetch_slot][{wr_fetch_beat, 6'b0} +: 64];
    assign wr_fetch_strb = slot_strb[wr_fetch_slot][{wr_fetch_beat, 3'b0} +:  8];
    assign r_fetch_data  = slot_data[r_fetch_slot][{r_fetch_beat, 6'b0} +: 64];

    // Pick lowest free slot index (own loop index fi avoids shared-variable dlatch)
    integer fi;
    reg found_free;
    always @(*) begin
        alloc_slot = {SLOT_W{1'b0}};
        found_free = 1'b0;
        for (fi = 0; fi < POOL_LINES; fi = fi + 1) begin
            if (!found_free && !slot_valid[fi]) begin
                alloc_slot = fi[SLOT_W-1:0];
                found_free = 1'b1;
            end
        end
    end

    // Global hazard detection: RAW/WAR/WAW (incl. AW missing WDATA) + same-ID ordering
    integer hi, hj;
    reg hz, same_line, same_id;
    always @(*) begin
        hz        = 1'b0;
        same_line = 1'b0;
        same_id   = 1'b0;
        for (hi = 0; hi < POOL_LINES; hi = hi + 1) begin
            hz = 1'b0;
            for (hj = 0; hj < POOL_LINES; hj = hj + 1) begin
                if ((hi != hj) && slot_valid[hj] && age_q[hj][hi]) begin
                    same_line = (slot_bank[hi] == slot_bank[hj]) &&
                                (slot_row[hi]  == slot_row[hj])  &&
                                (slot_col[hi]  == slot_col[hj]);
                    same_id   = (slot_id[hi] == slot_id[hj]) && (slot_is_wr[hi] == slot_is_wr[hj]);
                    if (same_line && (slot_is_wr[hi] || slot_is_wr[hj]) && !slot_done[hj])
                        hz = 1'b1;
                    if (same_id && !slot_done[hj])
                        hz = 1'b1;
                end
            end
            slot_hazard_blk[hi] = hz;
        end
    end

    // Stage A: Per-slot byte-accurate W2R forward eligibility
    // Requires: cfg_w2r_fwd_en, valid un-enqueued unissued undone RD, ZERO incomplete older same-line WR,
    // and full 64-byte union mask covered by ready older same-line WRs.
    integer fwr_r, fwr_j;
    reg [63:0] fwd_union_mask;
    reg        fwd_inc_older;
    reg        fwd_same_l;
    reg [POOL_LINES-1:0] fwd_src_mask [0:POOL_LINES-1];
    always @(*) begin
        fwd_union_mask = 64'd0;
        fwd_inc_older  = 1'b0;
        fwd_same_l     = 1'b0;
        for (fwr_r = 0; fwr_r < POOL_LINES; fwr_r = fwr_r + 1) begin
            fwd_union_mask      = 64'd0;
            fwd_inc_older       = 1'b0;
            fwd_src_mask[fwr_r] = {POOL_LINES{1'b0}};
            for (fwr_j = 0; fwr_j < POOL_LINES; fwr_j = fwr_j + 1) begin
                if ((fwr_j != fwr_r) && slot_valid[fwr_j] && slot_is_wr[fwr_j] && age_q[fwr_j][fwr_r]) begin
                    fwd_same_l = (slot_bank[fwr_r] == slot_bank[fwr_j]) &&
                                 (slot_row[fwr_r]  == slot_row[fwr_j])  &&
                                 (slot_col[fwr_r]  == slot_col[fwr_j]);
                    if (fwd_same_l) begin
                        if (slot_wdata_ready[fwr_j]) begin
                            fwd_union_mask           = fwd_union_mask | slot_strb[fwr_j];
                            fwd_src_mask[fwr_r][fwr_j] = 1'b1;
                        end else begin
                            fwd_inc_older = 1'b1;
                        end
                    end
                end
            end
            slot_fwd_elig[fwr_r] = cfg_w2r_fwd_en &&
                                   slot_valid[fwr_r] && !slot_is_wr[fwr_r] &&
                                   !slot_enqueued[fwr_r] && !slot_issued[fwr_r] && !slot_done[fwr_r] &&
                                   (&fwd_union_mask) && !fwd_inc_older;
        end
    end

    // Stage B: Select oldest forward-eligible Read (defense-in-depth excludes same-cycle enq_fire)
    integer fws_i, fws_j;
    reg              w2r_fwd_fire;
    reg [SLOT_W-1:0] w2r_fwd_slot;
    reg              fws_older;
    always @(*) begin
        w2r_fwd_fire = 1'b0;
        w2r_fwd_slot = {SLOT_W{1'b0}};
        fws_older    = 1'b0;
        for (fws_i = 0; fws_i < POOL_LINES; fws_i = fws_i + 1) begin
            if (!w2r_fwd_fire && slot_fwd_elig[fws_i] && !(enq_fire && (enq_slot == fws_i[SLOT_W-1:0]))) begin
                fws_older = 1'b0;
                for (fws_j = 0; fws_j < POOL_LINES; fws_j = fws_j + 1) begin
                    if ((fws_i != fws_j) && slot_fwd_elig[fws_j] && age_q[fws_j][fws_i])
                        fws_older = 1'b1;
                end
                if (!fws_older) begin
                    w2r_fwd_fire = 1'b1;
                    w2r_fwd_slot = fws_i[SLOT_W-1:0];
                end
            end
        end
    end

    // Stage C: Single 64-byte newest-older-write merge ONLY for w2r_fwd_slot
    // Uses constant-index mux over fwd_src_mask so Yosys/smt2 sees ZERO false $mem loops!
    integer fbi, fmj, fmk, fmr;
    reg [POOL_LINES-1:0] fwd_src_ok;
    reg [511:0]          fwd_line_data;
    reg                  fwd_beaten;
    always @(*) begin
        fwd_src_ok    = {POOL_LINES{1'b0}};
        fwd_line_data = 512'd0;
        fwd_beaten    = 1'b0;
        for (fmr = 0; fmr < POOL_LINES; fmr = fmr + 1) begin
            if (w2r_fwd_slot == fmr[SLOT_W-1:0])
                fwd_src_ok = fwd_src_mask[fmr];
        end
        for (fbi = 0; fbi < 64; fbi = fbi + 1) begin
            for (fmj = 0; fmj < POOL_LINES; fmj = fmj + 1) begin
                if (fwd_src_ok[fmj] && slot_strb[fmj][fbi]) begin
                    fwd_beaten = 1'b0;
                    for (fmk = 0; fmk < POOL_LINES; fmk = fmk + 1) begin
                        if ((fmk != fmj) && fwd_src_ok[fmk] && slot_strb[fmk][fbi]) begin
`ifdef MUT_W2R_OLDEST
                            // Mutation #5: picks OLDEST overlapping write instead of NEWEST
                            if (age_q[fmk][fmj])
                                fwd_beaten = 1'b1;
`else
                            if (age_q[fmj][fmk])
                                fwd_beaten = 1'b1;
`endif
                        end
                    end
                    if (!fwd_beaten)
                        fwd_line_data[fbi*8 +: 8] = slot_data[fmj][fbi*8 +: 8];
                end
            end
        end
    end

    // Select oldest done WR (for B) and oldest done RD (for R, preserving same-ID order even if older RD not yet done!)
    integer ri, rj;
    reg has_older_b, has_older_r;
    always @(*) begin
        b_rsp_avail = 1'b0;
        b_rsp_slot  = {SLOT_W{1'b0}};
        b_rsp_id    = {AXI_ID_W{1'b0}};
        r_rsp_avail = 1'b0;
        r_rsp_slot  = {SLOT_W{1'b0}};
        r_rsp_id    = {AXI_ID_W{1'b0}};
        has_older_b = 1'b0;
        has_older_r = 1'b0;

        for (ri = 0; ri < POOL_LINES; ri = ri + 1) begin
            if (slot_valid[ri] && slot_is_wr[ri] && slot_done[ri]) begin
                has_older_b = 1'b0;
                for (rj = 0; rj < POOL_LINES; rj = rj + 1) begin
                    if ((ri != rj) && slot_valid[rj] && slot_is_wr[rj] && slot_done[rj] && age_q[rj][ri])
                        has_older_b = 1'b1;
                end
                if (!has_older_b && !b_rsp_avail) begin
                    b_rsp_avail = 1'b1;
                    b_rsp_slot  = ri[SLOT_W-1:0];
                    b_rsp_id    = slot_id[ri];
                end
            end

            if (slot_valid[ri] && !slot_is_wr[ri] && slot_done[ri]) begin
                has_older_r = 1'b0;
                for (rj = 0; rj < POOL_LINES; rj = rj + 1) begin
                    // Block younger done RD behind older done RD OR any older undone same-ID RD
                    if ((ri != rj) && slot_valid[rj] && !slot_is_wr[rj] && age_q[rj][ri] &&
                        (slot_done[rj] || (slot_id[rj] == slot_id[ri])))
                        has_older_r = 1'b1;
                end
                if (!has_older_r && !r_rsp_avail) begin
                    r_rsp_avail = 1'b1;
                    r_rsp_slot  = ri[SLOT_W-1:0];
                    r_rsp_id    = slot_id[ri];
                end
            end
        end
    end

    wire [SLOT_W:0] one_val = 1;

    // Sequential state updates (own loop index si avoids shared-integer Yosys driver warning)
    integer si;
    always @(posedge clk) begin
        if (!rst_n) begin
            slot_valid       <= {POOL_LINES{1'b0}};
            slot_is_wr       <= {POOL_LINES{1'b0}};
            slot_wdata_ready <= {POOL_LINES{1'b0}};
            slot_enqueued    <= {POOL_LINES{1'b0}};
            slot_issued      <= {POOL_LINES{1'b0}};
            slot_done        <= {POOL_LINES{1'b0}};
            slot_classified  <= {POOL_LINES{1'b0}};
            perf_ev_w2r_fwd  <= 1'b0;
            used_cnt         <= {(SLOT_W+1){1'b0}};
            for (si = 0; si < POOL_LINES; si = si + 1) begin
                slot_id[si]   <= {AXI_ID_W{1'b0}};
                slot_row[si]  <= 15'd0;
                slot_bank[si] <= 3'd0;
                slot_col[si]  <= 6'd0;
                slot_data[si] <= 512'd0;
                slot_strb[si] <= 64'd0;
                age_q[si]     <= {POOL_LINES{1'b0}};
            end
        end else begin
            // Exact single-delta popcount update handling alloc + free_wr + free_rd simultaneously!
            perf_ev_w2r_fwd <= 1'b0;
`ifdef MUT_DROP_CREDIT
            used_cnt <= used_cnt + (alloc_fire ? one_val : {(SLOT_W+1){1'b0}});
`else
            used_cnt <= used_cnt
                        + (alloc_fire   ? one_val : {(SLOT_W+1){1'b0}})
                        - (free_wr_fire ? one_val : {(SLOT_W+1){1'b0}})
                        - (free_rd_fire ? one_val : {(SLOT_W+1){1'b0}});
`endif

            // Free retiring WR slot (B handshake)
            if (free_wr_fire) begin
                slot_valid[free_wr_slot]       <= 1'b0;
                slot_wdata_ready[free_wr_slot] <= 1'b0;
                slot_enqueued[free_wr_slot]    <= 1'b0;
                slot_issued[free_wr_slot]      <= 1'b0;
                slot_done[free_wr_slot]        <= 1'b0;
                slot_classified[free_wr_slot]  <= 1'b0;
                for (si = 0; si < POOL_LINES; si = si + 1) begin
                    age_q[si][free_wr_slot] <= 1'b0;
                    age_q[free_wr_slot][si] <= 1'b0;
                end
            end

            // Free retiring RD slot (RLAST handshake)
            if (free_rd_fire) begin
                slot_valid[free_rd_slot]       <= 1'b0;
                slot_wdata_ready[free_rd_slot] <= 1'b0;
                slot_enqueued[free_rd_slot]    <= 1'b0;
                slot_issued[free_rd_slot]      <= 1'b0;
                slot_done[free_rd_slot]        <= 1'b0;
                slot_classified[free_rd_slot]  <= 1'b0;
                for (si = 0; si < POOL_LINES; si = si + 1) begin
                    age_q[si][free_rd_slot] <= 1'b0;
                    age_q[free_rd_slot][si] <= 1'b0;
                end
            end

            // Reserve-on-ACCEPT
            if (alloc_fire && found_free) begin
                slot_valid[alloc_slot]       <= 1'b1;
                slot_is_wr[alloc_slot]       <= alloc_is_wr;
                slot_wdata_ready[alloc_slot] <= !alloc_is_wr;
                slot_enqueued[alloc_slot]    <= 1'b0;
                slot_issued[alloc_slot]      <= 1'b0;
                slot_done[alloc_slot]        <= 1'b0;
                slot_classified[alloc_slot]  <= 1'b0;
                slot_id[alloc_slot]          <= alloc_id;
                slot_row[alloc_slot]         <= alloc_row;
                slot_bank[alloc_slot]        <= alloc_bank;
                slot_col[alloc_slot]         <= alloc_col;
                if (alloc_is_wr) begin
                    slot_strb[alloc_slot] <= 64'd0;
                end
                for (si = 0; si < POOL_LINES; si = si + 1) begin
                    if (si[SLOT_W-1:0] == alloc_slot) begin
                        age_q[si][alloc_slot] <= 1'b0;
                    end else begin
                        age_q[si][alloc_slot] <= slot_valid[si] &&
                                                 !(free_wr_fire && (free_wr_slot == si[SLOT_W-1:0])) &&
                                                 !(free_rd_fire && (free_rd_slot == si[SLOT_W-1:0]));
                        age_q[alloc_slot][si] <= 1'b0;
                    end
                end
            end

            // AXI W beat writeback
            if (w_beat_we) begin
                slot_data[w_beat_slot][{w_beat_idx, 6'b0} +: 64] <= w_beat_data;
                slot_strb[w_beat_slot][{w_beat_idx, 3'b0} +:  8] <= w_beat_strb;
            end
            if (w_line_done) begin
                slot_wdata_ready[w_line_done_slot] <= 1'b1;
            end

            // DFI RD beat writeback
            if (rd_beat_we) begin
                slot_data[rd_beat_slot][{rd_beat_idx, 6'b0} +: 64] <= rd_beat_data;
            end

            // Lifecycle marks
            if (enq_fire)      slot_enqueued[enq_slot]       <= 1'b1;
            if (issue_fire)    slot_issued[issue_slot]       <= 1'b1;
            if (classify_fire) slot_classified[classify_slot] <= 1'b1;
            if (wr_done_pulse) slot_done[wr_done_slot]       <= 1'b1;
            if (rd_done_pulse) slot_done[rd_done_slot]       <= 1'b1;

            // Byte-accurate W2R forwarding commit (bypasses bank_queue & DFI DRAM read cleanly)
            if (w2r_fwd_fire) begin
                slot_data[w2r_fwd_slot]   <= fwd_line_data;
                slot_issued[w2r_fwd_slot] <= 1'b1;
                slot_done[w2r_fwd_slot]   <= 1'b1;
                perf_ev_w2r_fwd           <= 1'b1;
            end
        end
    end
endmodule
