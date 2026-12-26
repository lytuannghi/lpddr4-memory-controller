// 8 Per-Bank Metadata Queues for v1.0 (G2a)
// - Parameterized CQ_DEPTH (2/4); effective queue cap per bank is min(CQ_DEPTH, POOL_LINES)
// - Stores only pool slot indices (no payload duplication!)
// - Enqueues a slot only when ready (WR has full WDATA, RD always ready) -> missing-W AW never blocks bank queue
// - Dequeues matching slot on CAS fire and compacts in FIFO order
module lpddr4_bank_queue #(
    parameter POOL_LINES = 4,
    parameter CQ_DEPTH   = 2,
    parameter SLOT_W     = 2
) (
    input  wire                  clk,
    input  wire                  rst_n,

    // Enqueue interface (driven by top from pool candidates)
    input  wire                  enq_fire,
    input  wire [2:0]            enq_bank,
    input  wire [SLOT_W-1:0]     enq_slot,

    // Dequeue interface (driven by scheduler CAS fire)
    input  wire                  deq_fire,
    input  wire [2:0]            deq_bank,
    input  wire [SLOT_W-1:0]     deq_slot,

    // Per-bank occupancy & exported entries (Verilog-2005 packed)
    output wire [7:0]            bq_has_room,
    output wire [8*CQ_DEPTH-1:0] bq_valid_flat,
    output wire [8*CQ_DEPTH*SLOT_W-1:0] bq_slot_flat
);
    // Avoid unused warning on POOL_LINES (kept for parameterization consistency)
    wire _unused_bq_ok = &{1'b0, POOL_LINES[0], 1'b0};

    reg [CQ_DEPTH-1:0] bq_valid [0:7];
    reg [SLOT_W-1:0]   bq_slot  [0:7][0:CQ_DEPTH-1];

    genvar gb, ge;
    generate
        for (gb = 0; gb < 8; gb = gb + 1) begin : g_bank
            assign bq_has_room[gb] = !bq_valid[gb][CQ_DEPTH-1];
            assign bq_valid_flat[gb*CQ_DEPTH +: CQ_DEPTH] = bq_valid[gb];
            for (ge = 0; ge < CQ_DEPTH; ge = ge + 1) begin : g_ent
                assign bq_slot_flat[(gb*CQ_DEPTH + ge)*SLOT_W +: SLOT_W] = bq_slot[gb][ge];
            end
        end
    endgenerate

    integer b, e, k, rm_idx, ins_idx;
    reg [CQ_DEPTH-1:0] nxt_valid [0:7];
    reg [SLOT_W-1:0]   nxt_slot  [0:7][0:CQ_DEPTH-1];

    always @(*) begin
        rm_idx  = -1;
        ins_idx = 0;
        k       = 0;
        for (b = 0; b < 8; b = b + 1) begin
            nxt_valid[b] = bq_valid[b];
            for (e = 0; e < CQ_DEPTH; e = e + 1)
                nxt_slot[b][e] = bq_slot[b][e];

            if ((enq_fire && (enq_bank == b[2:0])) || (deq_fire && (deq_bank == b[2:0]))) begin
                nxt_valid[b] = {CQ_DEPTH{1'b0}};
                for (e = 0; e < CQ_DEPTH; e = e + 1)
                    nxt_slot[b][e] = {SLOT_W{1'b0}};

                rm_idx = -1;
                if (deq_fire && (deq_bank == b[2:0])) begin
                    for (e = 0; e < CQ_DEPTH; e = e + 1) begin
                        if ((rm_idx == -1) && bq_valid[b][e] && (bq_slot[b][e] == deq_slot))
                            rm_idx = e;
                    end
                end

                ins_idx = 0;
                for (k = 0; k < CQ_DEPTH; k = k + 1) begin
                    if (bq_valid[b][k] && (k != rm_idx)) begin
                        nxt_valid[b][ins_idx] = 1'b1;
                        nxt_slot[b][ins_idx]  = bq_slot[b][k];
                        ins_idx = ins_idx + 1;
                    end
                end

                if (enq_fire && (enq_bank == b[2:0]) && (ins_idx < CQ_DEPTH)) begin
                    nxt_valid[b][ins_idx] = 1'b1;
                    nxt_slot[b][ins_idx]  = enq_slot;
                end
            end
        end
    end

    integer sb, se;
    always @(posedge clk) begin
        if (!rst_n) begin
            for (sb = 0; sb < 8; sb = sb + 1) begin
                bq_valid[sb] <= {CQ_DEPTH{1'b0}};
                for (se = 0; se < CQ_DEPTH; se = se + 1)
                    bq_slot[sb][se] <= {SLOT_W{1'b0}};
            end
        end else begin
            for (sb = 0; sb < 8; sb = sb + 1) begin
                bq_valid[sb] <= nxt_valid[sb];
                for (se = 0; se < CQ_DEPTH; se = se + 1)
                    bq_slot[sb][se] <= nxt_slot[sb][se];
            end
        end
    end
endmodule
