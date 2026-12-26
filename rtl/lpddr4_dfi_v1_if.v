// DFI-style 1:1 multi-outstanding backend interface for v1.0 (G2a)
// - 4-deep WR/RD command FIFOs tracking pool slot indices
// - Zero-gap back-to-back 8+8 cycle WR+WR and RD+RD bursts at tCCD=8
// - Streams 64b beats directly from/to shared data pool (saves ~1,152 FFs on Sky130A)
`include "lpddr4_mc_defs.vh"

module lpddr4_dfi_v1_if #(
    parameter SLOT_W = 2
) (
    input  wire              clk,
    input  wire              rst_n,

    // Single cmd_fire truth from scheduler
    input  wire              cmd_fire,
    input  wire [2:0]        cmd_type,
    input  wire [2:0]        cmd_bank,
    input  wire [14:0]       cmd_row,
    input  wire [5:0]        cmd_col,
    input  wire [SLOT_W-1:0] cmd_slot,
    input  wire [7:0]        cfg_wl,

    // Shared Data Pool beat-level WR readback (combinational mux)
    output wire              wr_fetch_active,
    output wire [SLOT_W-1:0] wr_fetch_slot,
    output wire [2:0]        wr_fetch_beat,
    input  wire [63:0]       wr_fetch_data,
    input  wire [7:0]        wr_fetch_strb,

    // Shared Data Pool beat-level RD writeback
    output wire              rd_beat_we,
    output wire [SLOT_W-1:0] rd_beat_slot,
    output wire [2:0]        rd_beat_idx,
    output wire [63:0]       rd_beat_data,

    // Burst completion pulses (used to mark pool slot done + release bank/hazard)
    output reg               wr_done_pulse,
    output reg  [SLOT_W-1:0] wr_done_slot,
    output reg               rd_done_pulse,
    output reg  [SLOT_W-1:0] rd_done_slot,

    // Busy indicators for refresh quiesce & FIFO room backpressure to scheduler
    output wire              dfi_wr_busy,
    output wire              dfi_rd_busy,
    output wire              dfi_wr_fifo_room,
    output wire              dfi_rd_fifo_room,

    // External DFI-style 1:1 pins
    output wire              dfi_cmd_valid,
    output wire [2:0]        dfi_cmd,
    output wire [2:0]        dfi_bank,
    output wire [14:0]       dfi_row,
    output wire [5:0]        dfi_col,
    output reg               dfi_wrdata_en,
    output reg  [63:0]       dfi_wrdata,
    output reg  [7:0]        dfi_wrdata_strb,
    input  wire              dfi_rddata_valid,
    input  wire [63:0]       dfi_rddata
);
    assign dfi_cmd_valid = cmd_fire;
    assign dfi_cmd       = cmd_fire ? cmd_type : `DFI_CMD_NOP;
    assign dfi_bank      = cmd_bank;
    assign dfi_row       = cmd_row;
    assign dfi_col       = cmd_col;

    // 4-deep WR command FIFO: {slot, WL countdown}
    reg [3:0]        wr_valid_q;
    reg [SLOT_W-1:0] wr_slot_q [0:3];
    reg [7:0]        wr_cnt_q  [0:3];
    reg [1:0]        wr_head, wr_tail;
    reg [2:0]        wr_fifo_cnt;

    reg              wr_active_q;
    reg [SLOT_W-1:0] wr_active_slot_q;
    reg [2:0]        wr_beat_q;

    // 4-deep RD command FIFO: {slot} (strictly FIFO for fixed RL)
    reg [SLOT_W-1:0] rd_slot_q [0:3];
    reg [1:0]        rd_head, rd_tail;
    reg [2:0]        rd_fifo_cnt;
    reg [2:0]        rd_beat_q;

    wire wr_push = cmd_fire && (cmd_type == `DFI_CMD_WR) && (wr_fifo_cnt < 3'd4);
    wire rd_push = cmd_fire && (cmd_type == `DFI_CMD_RD) && (rd_fifo_cnt < 3'd4);

    wire wr_head_due  = (wr_fifo_cnt > 3'd0) && wr_valid_q[wr_head] && (wr_cnt_q[wr_head] == 8'd0);
    wire wr_can_start = !wr_active_q || (wr_beat_q == 3'd7);
    wire wr_pop       = wr_head_due && wr_can_start;

    wire rd_pop = dfi_rddata_valid && (rd_beat_q == 3'd7) && (rd_fifo_cnt > 3'd0);

    // Beat-level WR fetch to pool
    assign wr_fetch_active = wr_active_q;
    assign wr_fetch_slot   = wr_active_slot_q;
    assign wr_fetch_beat   = wr_beat_q;

    // Beat-level RD write directly into pool
    assign rd_beat_we   = dfi_rddata_valid && (rd_fifo_cnt > 3'd0);
    assign rd_beat_slot = rd_slot_q[rd_head];
    assign rd_beat_idx  = rd_beat_q;
    assign rd_beat_data = dfi_rddata;

    assign dfi_wr_busy      = (wr_fifo_cnt != 3'd0) || wr_active_q || dfi_wrdata_en;
    assign dfi_rd_busy      = (rd_fifo_cnt != 3'd0);
    assign dfi_wr_fifo_room = (wr_fifo_cnt < 3'd4);
    assign dfi_rd_fifo_room = (rd_fifo_cnt < 3'd4);

    integer i;
    always @(posedge clk) begin
        if (!rst_n) begin
            wr_valid_q       <= 4'd0;
            wr_head          <= 2'd0;
            wr_tail          <= 2'd0;
            wr_fifo_cnt      <= 3'd0;
            wr_active_q      <= 1'b0;
            wr_active_slot_q <= {SLOT_W{1'b0}};
            wr_beat_q        <= 3'd0;
            rd_head          <= 2'd0;
            rd_tail          <= 2'd0;
            rd_fifo_cnt      <= 3'd0;
            rd_beat_q        <= 3'd0;
            for (i = 0; i < 4; i = i + 1) begin
                wr_slot_q[i] <= {SLOT_W{1'b0}};
                wr_cnt_q[i]  <= 8'd0;
                rd_slot_q[i] <= {SLOT_W{1'b0}};
            end
            dfi_wrdata_en   <= 1'b0;
            dfi_wrdata      <= 64'd0;
            dfi_wrdata_strb <= 8'd0;
            wr_done_pulse   <= 1'b0;
            wr_done_slot    <= {SLOT_W{1'b0}};
            rd_done_pulse   <= 1'b0;
            rd_done_slot    <= {SLOT_W{1'b0}};
        end else begin
            dfi_wrdata_en <= 1'b0;
            wr_done_pulse <= 1'b0;
            rd_done_pulse <= 1'b0;

            // Single-delta FIFO count updates
            wr_fifo_cnt <= wr_fifo_cnt + (wr_push ? 3'd1 : 3'd0) - (wr_pop ? 3'd1 : 3'd0);
            rd_fifo_cnt <= rd_fifo_cnt + (rd_push ? 3'd1 : 3'd0) - (rd_pop ? 3'd1 : 3'd0);

            // Countdown existing valid WR entries
            for (i = 0; i < 4; i = i + 1) begin
                if (wr_valid_q[i] && !(wr_pop && (wr_head == i[1:0]))) begin
                    if (wr_cnt_q[i] > 8'd0)
                        wr_cnt_q[i] <= wr_cnt_q[i] - 8'd1;
                end
            end

            // Push new WR command
            if (wr_push) begin
                wr_valid_q[wr_tail] <= 1'b1;
                wr_slot_q[wr_tail]  <= cmd_slot;
                wr_cnt_q[wr_tail]   <= (cfg_wl <= 8'd2) ? 8'd0 : (cfg_wl - 8'd3);
                wr_tail             <= wr_tail + 2'd1;
            end

            // Drive active WR burst beats
            if (wr_active_q) begin
                dfi_wrdata_en   <= 1'b1;
                dfi_wrdata      <= wr_fetch_data;
`ifdef MUT_INVERT_WSTRB
                dfi_wrdata_strb <= ~wr_fetch_strb;
`else
                dfi_wrdata_strb <= wr_fetch_strb;
`endif
                if (wr_beat_q == 3'd7) begin
                    wr_done_pulse <= 1'b1;
                    wr_done_slot  <= wr_active_slot_q;
                    if (!wr_pop) begin
                        wr_active_q <= 1'b0;
                        wr_beat_q   <= 3'd0;
                    end
                end else begin
                    wr_beat_q <= wr_beat_q + 3'd1;
                end
            end

            // Launch next WR burst seamlessly (idle OR beat 7 of prior WR -> 16-cycle b2b!)
            if (wr_pop) begin
                wr_valid_q[wr_head] <= 1'b0;
                wr_active_slot_q    <= wr_slot_q[wr_head];
                wr_head             <= wr_head + 2'd1;
                wr_active_q         <= 1'b1;
                wr_beat_q           <= 3'd0;
            end

            // Push new RD command
            if (rd_push) begin
                rd_slot_q[rd_tail]  <= cmd_slot;
                rd_tail             <= rd_tail + 2'd1;
            end

            // Advance RD burst capture (supports back-to-back 16-cycle dfi_rddata_valid!)
            if (dfi_rddata_valid && (rd_fifo_cnt > 3'd0)) begin
                if (rd_beat_q == 3'd7) begin
                    rd_beat_q           <= 3'd0;
                    rd_head             <= rd_head + 2'd1;
                    rd_done_pulse       <= 1'b1;
                    rd_done_slot        <= rd_slot_q[rd_head];
                end else begin
                    rd_beat_q <= rd_beat_q + 3'd1;
                end
            end
        end
    end
endmodule
