// Behavioral LPDDR4 DFI-style 1:1 responder for G1/G2 simulation (NOT synthesizable).
// Implements 8-bank row tracking, RL/WL latency FIFO, and per-byte masked storage.
`include "lpddr4_mc_defs.vh"

module lpddr4_dram_model #(
    parameter MAX_LINES = 4096,
    parameter RL_CFG    = 20
) (
    input  wire        clk,
    input  wire        rst_n,           // Cold reset clears memory array
    input  wire        warm_rst_n,      // Warm reset flushes transient pipelines, keeps committed array
    input  wire        dfi_cmd_valid,
    input  wire [2:0]  dfi_cmd,
    input  wire [2:0]  dfi_bank,
    input  wire [14:0] dfi_row,
    input  wire [5:0]  dfi_col,
    input  wire        dfi_wrdata_en,
    input  wire [63:0] dfi_wrdata,
    input  wire [7:0]  dfi_wrdata_strb,
    output reg         dfi_rddata_valid,
    output reg  [63:0] dfi_rddata,
    output reg  [31:0] proto_err_cnt
);
    reg [7:0]  bank_open;
    reg [14:0] bank_row [0:7];

    // Sparse line memory keyed by exact 24-bit {bank[2:0], row[14:0], col[5:0]}
    reg         line_valid [0:MAX_LINES-1];
    reg [23:0]  line_tag   [0:MAX_LINES-1];
    reg [511:0] line_data  [0:MAX_LINES-1];

    // Pending WR key FIFO + ATOMIC 8-beat staging buffer (commits ONLY on beat 7)
    reg [23:0]  wr_key_fifo [0:15];
    reg [3:0]   wr_head, wr_tail;
    reg [4:0]   wr_count;
    reg         wr_burst_active;
    reg [2:0]   wr_beat_q;
    reg [23:0]  wr_cur_key;
    reg [511:0] wr_stage_data;
    reg [63:0]  wr_stage_strb;

    // Pending RD latency queue
    reg [7:0]  rd_delay_q [0:15];
    reg [23:0] rd_key_q   [0:15];
    reg [15:0] rd_pend_q;
    reg        rd_burst_active;
    reg [2:0]  rd_beat_q;
    reg [511:0] rd_cur_line;

    function integer find_line(input [23:0] key);
        integer i;
        begin
            find_line = -1;
            for (i = 0; i < MAX_LINES; i = i + 1)
                if (find_line == -1 && line_valid[i] && line_tag[i] == key)
                    find_line = i;
        end
    endfunction

    function integer alloc_line(input [23:0] key);
        integer i, idx;
        begin
            idx = find_line(key);
            if (idx != -1) begin
                alloc_line = idx;
            end else begin
                alloc_line = -1;
                for (i = 0; i < MAX_LINES; i = i + 1) begin
                    if (alloc_line == -1 && !line_valid[i]) begin
                        line_valid[i] = 1'b1;
                        line_tag[i]   = key;
                        line_data[i]  = 512'd0;
                        alloc_line    = i;
                    end
                end
            end
        end
    endfunction

    integer i, slot, b_idx, b_lane;
    reg [23:0] cmd_key;
    reg [23:0] active_key;

    always @(posedge clk) begin
        if (!rst_n) begin
            bank_open        <= 8'd0;
            for (i = 0; i < 8; i = i + 1) bank_row[i] <= 15'd0;
            for (i = 0; i < MAX_LINES; i = i + 1) begin
                line_valid[i] <= 1'b0;
                line_tag[i]   <= 24'd0;
                line_data[i]  <= 512'd0;
            end
            wr_head          <= 4'd0;
            wr_tail          <= 4'd0;
            wr_count         <= 5'd0;
            wr_burst_active  <= 1'b0;
            wr_beat_q        <= 3'd0;
            wr_cur_key       <= 24'd0;
            wr_stage_data    <= 512'd0;
            wr_stage_strb    <= 64'd0;
            rd_pend_q        <= 16'd0;
            rd_burst_active  <= 1'b0;
            rd_beat_q        <= 3'd0;
            rd_cur_line      <= 512'd0;
            dfi_rddata_valid <= 1'b0;
            dfi_rddata       <= 64'd0;
            proto_err_cnt    <= 32'd0;
        end else if (!warm_rst_n) begin
            // Flush transient WR/RD pipelines, staging buffer & open bank state; preserve committed array
            bank_open        <= 8'd0;
            for (i = 0; i < 8; i = i + 1) bank_row[i] <= 15'd0;
            wr_head          <= 4'd0;
            wr_tail          <= 4'd0;
            wr_count         <= 5'd0;
            wr_burst_active  <= 1'b0;
            wr_beat_q        <= 3'd0;
            wr_cur_key       <= 24'd0;
            wr_stage_data    <= 512'd0;
            wr_stage_strb    <= 64'd0;
            rd_pend_q        <= 16'd0;
            rd_burst_active  <= 1'b0;
            rd_beat_q        <= 3'd0;
            rd_cur_line      <= 512'd0;
            dfi_rddata_valid <= 1'b0;
            dfi_rddata       <= 64'd0;
        end else begin
            dfi_rddata_valid <= 1'b0;
            cmd_key = {dfi_bank, bank_row[dfi_bank], dfi_col};

            if (dfi_cmd_valid) begin
                case (dfi_cmd)
                    `DFI_CMD_ACT: begin
                        if (bank_open[dfi_bank]) proto_err_cnt <= proto_err_cnt + 32'd1;
                        bank_open[dfi_bank] <= 1'b1;
                        bank_row[dfi_bank]  <= dfi_row;
                    end
                    `DFI_CMD_PRE: begin
                        bank_open[dfi_bank] <= 1'b0;
                    end
                    `DFI_CMD_PREA: begin
                        bank_open <= 8'd0;
                    end
                    `DFI_CMD_WR: begin
                        if (!bank_open[dfi_bank]) proto_err_cnt <= proto_err_cnt + 32'd1;
                        if (wr_count < 5'd16) begin
                            wr_key_fifo[wr_tail] <= cmd_key;
                            wr_tail  <= wr_tail + 4'd1;
                            wr_count <= wr_count + 5'd1;
                        end else begin
                            proto_err_cnt <= proto_err_cnt + 32'd1;
                        end
                    end
                    `DFI_CMD_RD: begin
                        if (!bank_open[dfi_bank]) proto_err_cnt <= proto_err_cnt + 32'd1;
                        slot = -1;
                        for (i = 0; i < 16; i = i + 1)
                            if (slot == -1 && !rd_pend_q[i]) slot = i;
                        if (slot != -1) begin
                            rd_pend_q[slot]  <= 1'b1;
                            rd_delay_q[slot] <= (RL_CFG > 2) ? (RL_CFG[7:0] - 8'd3) : 8'd0;
                            rd_key_q[slot]   <= cmd_key;
                        end
                    end
                    default: ;
                endcase
            end

            // Accept masked write data beats into staging buffer; commit ATOMICALLY on beat 7
            if (dfi_wrdata_en) begin
                if (!wr_burst_active) begin
                    if (wr_count == 5'd0) begin
                        proto_err_cnt <= proto_err_cnt + 32'd1;
                        active_key = 24'd0;
                    end else begin
                        active_key = wr_key_fifo[wr_head];
                        wr_cur_key <= active_key;
                        wr_head    <= wr_head + 4'd1;
                        wr_count   <= wr_count - 5'd1;
                    end
                    wr_burst_active      <= 1'b1;
                    wr_beat_q            <= 3'd1;
                    wr_stage_data[63:0]  <= dfi_wrdata;
                    wr_stage_strb[7:0]   <= dfi_wrdata_strb;
                end else begin
                    wr_stage_data[{wr_beat_q, 6'b0} +: 64] <= dfi_wrdata;
                    wr_stage_strb[{wr_beat_q, 3'b0} +:  8] <= dfi_wrdata_strb;
                    if (wr_beat_q == 3'd7) begin
                        // Atomic commit of all 8 beats using staged strobes (plus beat 7 live)
                        b_idx = alloc_line(wr_cur_key);
                        if (b_idx != -1) begin
                            for (i = 0; i < 7; i = i + 1) begin
                                for (b_lane = 0; b_lane < 8; b_lane = b_lane + 1) begin
                                    if (wr_stage_strb[i*8 + b_lane]) begin
                                        line_data[b_idx][(i*64) + (b_lane*8) +: 8] <=
                                            wr_stage_data[(i*64) + (b_lane*8) +: 8];
                                    end
                                end
                            end
                            for (b_lane = 0; b_lane < 8; b_lane = b_lane + 1) begin
                                if (dfi_wrdata_strb[b_lane]) begin
                                    line_data[b_idx][(7*64) + (b_lane*8) +: 8] <=
                                        dfi_wrdata[b_lane*8 +: 8];
                                end
                            end
                        end else begin
                            proto_err_cnt <= proto_err_cnt + 32'd1;
                        end
                        wr_burst_active <= 1'b0;
                        wr_beat_q       <= 3'd0;
                        wr_stage_strb   <= 64'd0;
                    end else begin
                        wr_beat_q <= wr_beat_q + 3'd1;
                    end
                end
            end

            // Countdown RD latency queue and drive 8 consecutive beats
            for (i = 0; i < 16; i = i + 1) begin
                if (rd_pend_q[i]) begin
                    if (rd_delay_q[i] == 8'd0) begin
                        rd_pend_q[i]    <= 1'b0;
                        rd_burst_active <= 1'b1;
                        rd_beat_q       <= 3'd0;
                        b_idx = find_line(rd_key_q[i]);
                        rd_cur_line <= (b_idx != -1) ? line_data[b_idx] : 512'd0;
                    end else begin
                        rd_delay_q[i] <= rd_delay_q[i] - 8'd1;
                    end
                end
            end

            if (rd_burst_active) begin
                dfi_rddata_valid <= 1'b1;
                dfi_rddata       <= rd_cur_line[rd_beat_q*64 +: 64];
                if (rd_beat_q == 3'd7) begin
                    rd_burst_active <= 1'b0;
                    rd_beat_q       <= 3'd0;
                end else begin
                    rd_beat_q <= rd_beat_q + 3'd1;
                end
            end
        end
    end
endmodule
