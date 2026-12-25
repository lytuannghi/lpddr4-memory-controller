// DFI-style 1:1 backend interface (logical x32 = 2x16 lockstep, 64-bit x 8 beats = 64 B)
// Single cmd_fire event drives command output and schedules WL/RL 8-beat data windows.
`include "lpddr4_mc_defs.vh"

module lpddr4_dfi_if (
    input  wire        clk,
    input  wire        rst_n,

    // Internal command fire interface (single source of truth)
    input  wire        cmd_fire,
    input  wire [2:0]  cmd_type,
    input  wire [2:0]  cmd_bank,
    input  wire [14:0] cmd_row,
    input  wire [5:0]  cmd_col,
    input  wire [7:0]  cfg_wl,
    input  wire [7:0]  cfg_rl,
    input  wire [511:0] wr_line_data,
    input  wire [63:0]  wr_line_strb,

    // Captured read line completion
    output reg         rd_done_pulse,
    output reg  [511:0] rd_line_data,
    output reg         wr_done_pulse,

    // External DFI-style 1:1 pins
    output wire        dfi_cmd_valid,
    output wire [2:0]  dfi_cmd,
    output wire [2:0]  dfi_bank,
    output wire [14:0] dfi_row,
    output wire [5:0]  dfi_col,
    output reg         dfi_wrdata_en,
    output reg  [63:0] dfi_wrdata,
    output reg  [7:0]  dfi_wrdata_strb,
    input  wire        dfi_rddata_valid,
    input  wire [63:0] dfi_rddata
);
    assign dfi_cmd_valid = cmd_fire;
    assign dfi_cmd       = cmd_fire ? cmd_type : `DFI_CMD_NOP;
    assign dfi_bank      = cmd_bank;
    assign dfi_row       = cmd_row;
    assign dfi_col       = cmd_col;

    // Write launch delay countdown & 8-beat burst serializer
    reg        wr_wait_q;
    reg [7:0]  wr_cnt_q;
    reg [2:0]  wr_beat_q;
    reg        wr_active_q;
    reg [511:0] wr_buf_q;
    reg [63:0]  wr_strb_q;

    // Read 8-beat capture (cfg_rl reserved for G2a RL window guard inside timing_guard)
    reg [2:0]  rd_beat_q;
    wire _unused_dfi_ok = &{1'b0, cfg_rl, 1'b0};

    always @(posedge clk) begin
        if (!rst_n) begin
            wr_wait_q       <= 1'b0;
            wr_cnt_q        <= 8'd0;
            wr_beat_q       <= 3'd0;
            wr_active_q     <= 1'b0;
            wr_buf_q        <= 512'd0;
            wr_strb_q       <= 64'd0;
            dfi_wrdata_en   <= 1'b0;
            dfi_wrdata      <= 64'd0;
            dfi_wrdata_strb <= 8'd0;
            rd_beat_q       <= 3'd0;
            rd_line_data    <= 512'd0;
            rd_done_pulse   <= 1'b0;
            wr_done_pulse   <= 1'b0;
        end else begin
            rd_done_pulse <= 1'b0;
            wr_done_pulse <= 1'b0;
            dfi_wrdata_en <= 1'b0;

            if (cmd_fire && (cmd_type == `DFI_CMD_WR)) begin
                wr_buf_q  <= wr_line_data;
                wr_strb_q <= wr_line_strb;
                wr_beat_q <= 3'd0;
                if (cfg_wl <= 8'd2) begin
                    wr_active_q <= 1'b1;
                    wr_wait_q   <= 1'b0;
                end else begin
                    wr_wait_q   <= 1'b1;
                    wr_cnt_q    <= cfg_wl - 8'd3;
                end
            end else if (wr_wait_q) begin
                if (wr_cnt_q == 8'd0) begin
                    wr_wait_q   <= 1'b0;
                    wr_active_q <= 1'b1;
                end else begin
                    wr_cnt_q <= wr_cnt_q - 8'd1;
                end
            end else if (wr_active_q) begin
                dfi_wrdata_en   <= 1'b1;
                dfi_wrdata      <= wr_buf_q[wr_beat_q*64 +: 64];
                dfi_wrdata_strb <= wr_strb_q[wr_beat_q*8 +: 8];
                if (wr_beat_q == 3'd7) begin
                    wr_active_q   <= 1'b0;
                    wr_beat_q     <= 3'd0;
                    wr_done_pulse <= 1'b1;
                end else begin
                    wr_beat_q <= wr_beat_q + 3'd1;
                end
            end

            // Read burst capture (8 consecutive beats from DRAM model)
            if (dfi_rddata_valid) begin
                rd_line_data[rd_beat_q*64 +: 64] <= dfi_rddata;
                if (rd_beat_q == 3'd7) begin
                    rd_beat_q     <= 3'd0;
                    rd_done_pulse <= 1'b1;
                end else begin
                    rd_beat_q <= rd_beat_q + 3'd1;
                end
            end
        end
    end
endmodule
