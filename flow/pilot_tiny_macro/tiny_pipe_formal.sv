// Bounded formal harness for G0 tiny_pipe smoke (BMC + Cover anti-vacuity)
module tiny_pipe_formal (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       in_valid,
    input  wire [7:0] in_a,
    input  wire [7:0] in_b
);
    wire       out_valid;
    wire [7:0] out_y;

    tiny_pipe dut (
        .clk(clk),
        .rst_n(rst_n),
        .in_valid(in_valid),
        .in_a(in_a),
        .in_b(in_b),
        .out_valid(out_valid),
        .out_y(out_y)
    );

    reg [2:0] past_valid = 3'd0;
    reg       init_done  = 1'b0;

    always @(posedge clk) begin
        if (!init_done) begin
            assume(!rst_n);
            init_done <= 1'b1;
        end
        if (!rst_n)
            past_valid <= 3'd0;
        else if (past_valid < 3'd4)
            past_valid <= past_valid + 3'd1;

        if (init_done && past_valid >= 3'd2 && $past(rst_n, 1) && $past(rst_n, 2)) begin
            assert(out_valid == $past(in_valid, 2));
            if ($past(in_valid, 2)) begin
                assert(out_y == (($past(in_a, 2) + $past(in_b, 2)) ^ {$past(in_a[3:0], 2), $past(in_b[7:4], 2)}));
            end else begin
                assert(out_y == 8'h00);
            end
        end

        // Anti-vacuity cover properties
        if (init_done && past_valid >= 3'd3) begin
            cover(out_valid && out_y != 8'h00);
            cover(!out_valid && out_y == 8'h00);
        end
    end
endmodule
