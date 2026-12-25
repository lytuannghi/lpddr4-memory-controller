`timescale 1ps/1ps

module tb_tiny_pipe_gls;
    reg        clk;
    reg        rst_n;
    reg        in_valid;
    reg  [7:0] in_a;
    reg  [7:0] in_b;
    wire       out_valid;
    wire [7:0] out_y;

    tiny_pipe dut (
        .clk      (clk),
        .rst_n    (rst_n),
        .in_valid (in_valid),
        .in_a     (in_a),
        .in_b     (in_b),
        .out_valid(out_valid),
        .out_y    (out_y)
    );

    // 100 MHz clock = 10,000 ps period (5,000 ps half-period)
    initial begin
        clk = 1'b0;
        forever #5000 clk = ~clk;
    end

`ifdef USE_SDF
    initial begin
        $display("GLS_INFO: calling $sdf_annotate on %s", `SDF_PATH);
        $sdf_annotate(`SDF_PATH, dut);
    end
`endif

    // Direct FF-level timing monitor on dut._148_ (b_q[0], SDF CK->Q rise=356ps, fall=326ps)
    time ff_clk_rise_ps = 0;
    time ff_d_change_ps = 0;
    always @(posedge dut._148_.CLK) begin
        ff_clk_rise_ps = $time;
        $display("FF148_CLK_RISE: t=%0tps D=%b Q=%b", $time, dut._148_.D, dut._148_.Q);
    end
    always @(dut._148_.D) begin
        ff_d_change_ps = $time;
        $display("FF148_D_CHG: t=%0tps D=%b", $time, dut._148_.D);
    end
    always @(dut._148_.Q) begin
        if (ff_clk_rise_ps > 0 && $time >= ff_clk_rise_ps && ($time - ff_clk_rise_ps) < 2000) begin
            $display("FF148_CK2Q: t=%0tps Q=%b delta=%0tps", $time, dut._148_.Q, ($time - ff_clk_rise_ps));
        end
    end

    // Track output edge relative to top-level posedge clk
    time last_clk_rise_ps = 0;
    always @(posedge clk) last_clk_rise_ps = $time;
    always @(out_y or out_valid) begin
        if ($time >= 25000 && $time <= 100000) begin
            $display("GLS_EDGE: t=%0tps top_clk_rel=%0tps out_valid=%b out_y=0x%02h",
                     $time, ($time - last_clk_rise_ps), out_valid, out_y);
        end
    end

    function [7:0] ref_fn(input [7:0] a, input [7:0] b);
        reg [7:0] s;
        begin
            s = a + b;
            ref_fn = s ^ {a[3:0], b[7:4]};
        end
    endfunction

    integer mismatches = 0;
    integer checks = 0;
    reg [7:0] exp_y;
    reg       exp_v;
    reg [7:0] vec_a [0:4];
    reg [7:0] vec_b [0:4];
    integer i;
    integer offset;

    initial begin
        vec_a[0] = 8'h12; vec_b[0] = 8'h34; // b_q[0]=0
        vec_a[1] = 8'hAA; vec_b[1] = 8'h55; // b_q[0]=1 (0->1 CK->Q rise on _148_)
        vec_a[2] = 8'hFF; vec_b[2] = 8'h00; // b_q[0]=0 (1->0 CK->Q fall on _148_)
        vec_a[3] = 8'h7E; vec_b[3] = 8'h9D; // b_q[0]=1 (0->1 CK->Q rise on _148_)
        vec_a[4] = 8'h00; vec_b[4] = 8'h00;

        rst_n    = 1'b0;
        in_valid = 1'b0;
        in_a     = 8'h00;
        in_b     = 8'h00;

        repeat (3) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;

`ifdef VIOLATE_TIMING
        $display("GLS_MODE: INTENTIONAL_TIMING_VIOLATION (sweeping in_b[0] near posedge clk)");
        // Sweep toggle offset around posedge clk across CTS/input delay window
        for (offset = -200; offset <= 400; offset = offset + 50) begin
            @(negedge clk);
            in_valid = 1'b1;
            in_b[0]  = ~in_b[0];
            # (5000 + offset);
            in_b[0]  = ~in_b[0];
            $display("VIOL_SWEEP: top_offset=%0dps last_ff_d=%0tps last_ff_clk=%0tps delta_D_minus_CLK=%0tps Q=%b",
                     offset, ff_d_change_ps, ff_clk_rise_ps,
                     $signed(ff_d_change_ps) - $signed(ff_clk_rise_ps), dut._148_.Q);
        end
        repeat (3) @(posedge clk);
        $display("GLS_VIOL_END: t=%0tps out_valid=%b out_y=0x%02h", $time, out_valid, out_y);
        $finish;
`else
        $display("GLS_MODE: FUNCTIONAL_CHECK");
        for (i = 0; i < 5; i = i + 1) begin
            in_valid = (i < 4) ? 1'b1 : 1'b0;
            in_a     = vec_a[i];
            in_b     = vec_b[i];
            @(negedge clk);
            if (i >= 1) begin
                exp_v = ((i - 1) < 4) ? 1'b1 : 1'b0;
                exp_y = exp_v ? ref_fn(vec_a[i-1], vec_b[i-1]) : 8'h00;
                checks = checks + 1;
                if (out_valid !== exp_v || out_y !== exp_y) begin
                    mismatches = mismatches + 1;
                    $display("GLS_MISMATCH: i=%0d t=%0tps got=(%b,0x%02h) exp=(%b,0x%02h)",
                             i, $time, out_valid, out_y, exp_v, exp_y);
                end else begin
                    $display("GLS_OK: i=%0d t=%0tps got=(%b,0x%02h)", i, $time, out_valid, out_y);
                end
            end
        end
        @(negedge clk);
        checks = checks + 1;
        if (out_valid !== 1'b0 || out_y !== 8'h00) begin
            mismatches = mismatches + 1;
            $display("GLS_MISMATCH: drain got=(%b,0x%02h) exp=(0,0x00)", out_valid, out_y);
        end
        $display("GLS_SUMMARY: status=%s checks=%0d mismatches=%0d",
                 (mismatches == 0) ? "PASS" : "FAIL", checks, mismatches);
        $finish;
`endif
    end
endmodule
