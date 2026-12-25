// G0 Siemens Questa 2025.2 Smoke Test (EDA Playground reproducible source)
// Tests: UVM 1.2 + SVA + Covergroup + Deterministic Seed Replay + Intentional SVA Fail
// Pass mode: run twice with -sv_seed 12345 and confirm identical trace_hash.
// Fail mode: compile with +define+INJECT_SVA_FAIL (compile-time fault injection).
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
    reg       v1_q;
    reg [7:0] a_q;
    reg [7:0] b_q;
    wire [7:0] sum_w  = a_q + b_q;
    wire [7:0] comb_y = sum_w ^ {a_q[3:0], b_q[7:4]};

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
`ifdef INJECT_SVA_FAIL
            out_y     <= v1_q ? (comb_y ^ 8'h01) : 8'h00;
`else
            out_y     <= v1_q ? comb_y : 8'h00;
`endif
        end
    end
endmodule

interface tiny_if(input logic clk);
    logic       rst_n;
    logic       in_valid;
    logic [7:0] in_a;
    logic [7:0] in_b;
    logic       out_valid;
    logic [7:0] out_y;
    int unsigned cycle_cnt = 0;
    int unsigned sva_fail_cnt = 0;

    always @(posedge clk) cycle_cnt <= cycle_cnt + 1;

    function automatic logic [7:0] ref_fn(logic [7:0] a, logic [7:0] b);
        logic [7:0] s;
        s = a + b;
        return s ^ {a[3:0], b[7:4]};
    endfunction

    property p_pipe_latency_and_data;
        @(posedge clk) disable iff (!rst_n)
        ($past(rst_n, 1) && $past(rst_n, 2)) |->
            (out_valid == $past(in_valid, 2)) &&
            (out_valid ? (out_y == ref_fn($past(in_a, 2), $past(in_b, 2))) : (out_y == 8'h00));
    endproperty

    a_pipe_latency_and_data: assert property (p_pipe_latency_and_data)
        else begin
            sva_fail_cnt++;
            $error("SVA_FAIL name=a_pipe_latency_and_data cycle=%0d status=FAIL got_v=%0b exp_v=%0b got_y=0x%02h exp_y=0x%02h",
                   $sampled(cycle_cnt), $sampled(out_valid), $past(in_valid, 2), $sampled(out_y),
                   $past(in_valid, 2) ? ref_fn($past(in_a, 2), $past(in_b, 2)) : 8'h00);
        end

    covergroup cg_tiny @(posedge clk);
        option.per_instance = 1;
        cp_valid: coverpoint in_valid iff (rst_n) {
            bins idle   = {0};
            bins active = {1};
        }
        cp_a_range: coverpoint in_a iff (rst_n && in_valid) {
            bins low  = {[8'h00:8'h7F]};
            bins high = {[8'h80:8'hFF]};
        }
        cp_b_range: coverpoint in_b iff (rst_n && in_valid) {
            bins low  = {[8'h00:8'h7F]};
            bins high = {[8'h80:8'hFF]};
        }
        cx_ab: cross cp_a_range, cp_b_range;
    endgroup

    cg_tiny u_cg = new();
endinterface

import uvm_pkg::*;
`include "uvm_macros.svh"

class tiny_item extends uvm_sequence_item;
    rand bit       valid;
    rand bit [7:0] a;
    rand bit [7:0] b;
    `uvm_object_utils_begin(tiny_item)
        `uvm_field_int(valid, UVM_ALL_ON)
        `uvm_field_int(a, UVM_ALL_ON)
        `uvm_field_int(b, UVM_ALL_ON)
    `uvm_object_utils_end
    function new(string name = "tiny_item");
        super.new(name);
    endfunction
endclass

class tiny_smoke_test extends uvm_test;
    `uvm_component_utils(tiny_smoke_test)
    virtual tiny_if vif;
    int checked = 0;
    int sb_mismatches = 0;
    int unsigned trace_hash = 32'h811C9DC5;
    // Explicit TB sample counters matching covergroup bins (for verbatim bin-hit logging)
    int bin_idle = 0, bin_active = 0;
    int bin_a_low = 0, bin_a_high = 0, bin_b_low = 0, bin_b_high = 0;
    int cx_ll = 0, cx_lh = 0, cx_hl = 0, cx_hh = 0;

    function new(string name = "tiny_smoke_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual tiny_if)::get(this, "", "vif", vif))
            `uvm_fatal("NO_VIF", "Virtual interface not found")
    endfunction

    task run_phase(uvm_phase phase);
        bit       exp_v_q[$];
        bit [7:0] exp_y_q[$];
        bit       inject_fail;
        tiny_item tr;
        phase.raise_objection(this);

`ifdef INJECT_SVA_FAIL
        inject_fail = 1'b1;
`else
        inject_fail = 1'b0;
`endif
        `uvm_info("G0_UVM", $sformatf("START inject_fail=%0b", inject_fail), UVM_LOW)

        vif.rst_n    <= 1'b0;
        vif.in_valid <= 1'b0;
        vif.in_a     <= 8'h00;
        vif.in_b     <= 8'h00;
        repeat (3) @(posedge vif.clk);
        vif.rst_n <= 1'b1;

        // Post-NBA sampling at #1 observes 1-cycle-earlier launch, so 2-cycle DUT latency
        // maps to queue depth 1 + drain of final vector.
        exp_v_q = '{0};
        exp_y_q = '{8'h00};

        for (int i = 0; i < 40; i++) begin
            tr = tiny_item::type_id::create($sformatf("tr_%0d", i));
            if (!tr.randomize() with { valid dist {1 := 70, 0 := 30}; })
                `uvm_fatal("RAND", "Randomize failed")
            if (i < 4) begin
                tr.valid = 1'b1;
                tr.a = (i[0]) ? 8'hAA : 8'h25;
                tr.b = (i[1]) ? 8'hC3 : 8'h19;
            end
            trace_hash = (trace_hash ^ {23'h0, tr.valid, tr.a}) * 32'h01000193;
            trace_hash = (trace_hash ^ {24'h0, tr.b}) * 32'h01000193;
            if (tr.valid) begin
                bin_active++;
                if (tr.a < 8'h80) bin_a_low++; else bin_a_high++;
                if (tr.b < 8'h80) bin_b_low++; else bin_b_high++;
                if (tr.a < 8'h80 && tr.b < 8'h80) cx_ll++;
                else if (tr.a < 8'h80 && tr.b >= 8'h80) cx_lh++;
                else if (tr.a >= 8'h80 && tr.b < 8'h80) cx_hl++;
                else cx_hh++;
            end else begin
                bin_idle++;
            end

            vif.in_valid <= tr.valid;
            vif.in_a     <= tr.a;
            vif.in_b     <= tr.b;
            @(posedge vif.clk);
            #1;
            begin
                bit       ev = exp_v_q.pop_front();
                bit [7:0] ey = exp_y_q.pop_front();
                if (vif.out_valid !== ev || vif.out_y !== ey) begin
                    sb_mismatches++;
                    `uvm_error("SB_MISMATCH", $sformatf("cycle=%0d got=(%0b,0x%02h) exp=(%0b,0x%02h)",
                               vif.cycle_cnt, vif.out_valid, vif.out_y, ev, ey))
                end
                checked++;
                exp_v_q.push_back(tr.valid);
                exp_y_q.push_back(tr.valid ? vif.ref_fn(tr.a, tr.b) : 8'h00);
            end
        end

        // Drain the final vector through Stage 2 and check it explicitly
        vif.in_valid <= 1'b0;
        vif.in_a     <= 8'h00;
        vif.in_b     <= 8'h00;
        repeat (2) begin
            @(posedge vif.clk);
            #1;
            begin
                bit       ev = exp_v_q.pop_front();
                bit [7:0] ey = exp_y_q.pop_front();
                if (vif.out_valid !== ev || vif.out_y !== ey) begin
                    sb_mismatches++;
                    `uvm_error("SB_MISMATCH", $sformatf("drain cycle=%0d got=(%0b,0x%02h) exp=(%0b,0x%02h)",
                               vif.cycle_cnt, vif.out_valid, vif.out_y, ev, ey))
                end
                checked++;
                exp_v_q.push_back(1'b0);
                exp_y_q.push_back(8'h00);
            end
        end

        `uvm_info("G0_COV", $sformatf("cp_valid=%0.2f%% cp_a=%0.2f%% cp_b=%0.2f%% cx_ab=%0.2f%% total=%0.2f%%",
                  vif.u_cg.cp_valid.get_inst_coverage(),
                  vif.u_cg.cp_a_range.get_inst_coverage(),
                  vif.u_cg.cp_b_range.get_inst_coverage(),
                  vif.u_cg.cx_ab.get_inst_coverage(),
                  vif.u_cg.get_inst_coverage()), UVM_LOW)
        `uvm_info("G0_BINS", $sformatf("tb_bin_counters valid_idle=%0d valid_active=%0d a_low=%0d a_high=%0d b_low=%0d b_high=%0d cx_ll=%0d cx_lh=%0d cx_hl=%0d cx_hh=%0d cov_merge=%s",
                  bin_idle, bin_active, bin_a_low, bin_a_high, bin_b_low, bin_b_high,
                  cx_ll, cx_lh, cx_hl, cx_hh, inject_fail ? "EXCLUDE_NEGATIVE" : "INCLUDE"), UVM_LOW)
        `uvm_info("G0_UVM", $sformatf("SUMMARY status=%s checked=%0d sb_mismatches=%0d sva_fails=%0d trace_hash=0x%08h cg_cov=%0.2f%%",
                  (sb_mismatches == 0 && vif.sva_fail_cnt == 0) ? "PASS" : "FAIL",
                  checked, sb_mismatches, vif.sva_fail_cnt, trace_hash, vif.u_cg.get_inst_coverage()), UVM_LOW)
        phase.drop_objection(this);
    endtask
endclass

module tb_top;
    logic clk = 1'b0;
    always #5 clk = ~clk;

    tiny_if u_if(.clk(clk));

    tiny_pipe dut (
        .clk      (clk),
        .rst_n    (u_if.rst_n),
        .in_valid (u_if.in_valid),
        .in_a     (u_if.in_a),
        .in_b     (u_if.in_b),
        .out_valid(u_if.out_valid),
        .out_y    (u_if.out_y)
    );

    initial begin
        uvm_config_db#(virtual tiny_if)::set(null, "*", "vif", u_if);
        run_test("tiny_smoke_test");
    end
endmodule
