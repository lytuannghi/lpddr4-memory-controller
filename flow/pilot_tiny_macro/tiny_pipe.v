// Tiny FF -> logic -> FF pilot design for G0 toolchain & SDF GLS verification
`timescale 1ns/1ps

module tiny_pipe (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       in_valid,
    input  wire [7:0] in_a,
    input  wire [7:0] in_b,
    output reg        out_valid,
    output reg  [7:0] out_y
);
    // Stage 1 flip-flops
    reg       v1_q;
    reg [7:0] a_q;
    reg [7:0] b_q;

    // Combinational logic between Stage 1 and Stage 2
    wire [7:0] sum_w;
    wire [7:0] comb_y;

    assign sum_w  = a_q + b_q;
    assign comb_y = sum_w ^ {a_q[3:0], b_q[7:4]};

    always @(posedge clk) begin
        if (!rst_n) begin
            v1_q      <= 1'b0;
            a_q       <= 8'h00;
            b_q       <= 8'h00;
            out_valid <= 1'b0;
            out_y     <= 8'h00;
        end else begin
            v1_q      <= in_valid;
            a_q       <= in_a;
            b_q       <= in_b;
            out_valid <= v1_q;
            out_y     <= v1_q ? comb_y : 8'h00;
        end
    end
endmodule
