// Hard-Deadline All-Bank Refresh Controller (REFab) for v1.0 (G2a)
// - Computes early quiesce margin: max(tRAS, WL+8+tWR, RL+8+tRTP) + tRP + 4
// - Completely independent of AXI R/B stalls and missing WDATA
// - Issues PREA (if any bank open) then REFab strictly before tREFI deadline
`include "lpddr4_mc_defs.vh"

module lpddr4_refresh_ctrl (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        cfg_locked,
    input  wire        init_done,

    // CSR timing parameters
    input  wire [15:0] cfg_trefi,
    input  wire [7:0]  cfg_trp,
    input  wire [7:0]  cfg_tras,
    input  wire [7:0]  cfg_wl,
    input  wire [7:0]  cfg_twr,
    input  wire [7:0]  cfg_rl,
    input  wire [7:0]  cfg_trtp,

    // Bank & DFI status
    input  wire [7:0]  bank_open,
    input  wire        can_prea,
    input  wire        can_refab,
    input  wire        dfi_wr_busy,
    input  wire        dfi_rd_busy,

    // Command fire feedback
    input  wire        cmd_fire,
    input  wire [2:0]  cmd_type,

    // Refresh arbitration outputs to scheduler
    output wire        ref_quiesce,
    output wire        ref_req_prea,
    output wire        ref_req_refab,
    output wire        ref_busy,
    output reg         err_ref_deadline_pulse,
    output wire        perf_ev_refab
);
    reg [15:0] ref_timer_q;
    reg        ref_active_q;
    reg        deadline_warned_q;

    // Early quiesce margin = max(tRAS, WL+8+tWR, RL+8+tRTP) + tRP + 4
    wire [10:0] m_tras = {3'd0, cfg_tras};
    wire [10:0] m_wr   = {3'd0, cfg_wl} + 11'd8 + {3'd0, cfg_twr};
    wire [10:0] m_rd   = {3'd0, cfg_rl} + 11'd8 + {3'd0, cfg_trtp};
    wire [10:0] m_max1 = (m_tras > m_wr) ? m_tras : m_wr;
    wire [10:0] m_max2 = (m_max1 > m_rd) ? m_max1 : m_rd;
    wire [15:0] quiesce_margin = {5'd0, m_max2} + {8'd0, cfg_trp} + 16'd4;

    wire any_bank_open = (bank_open != 8'd0);
    wire dfi_idle      = !dfi_wr_busy && !dfi_rd_busy;
    wire refab_fired   = cmd_fire && (cmd_type == `DFI_CMD_REFAB);

    assign ref_quiesce   = cfg_locked && init_done && (ref_active_q || (ref_timer_q <= quiesce_margin));
    assign ref_req_prea  = ref_quiesce && any_bank_open && can_prea && dfi_idle;
`ifdef MUT_KILL_REFAB
    assign ref_req_refab = 1'b0;
`else
    assign ref_req_refab = ref_quiesce && !any_bank_open && can_refab && dfi_idle;
`endif
    assign ref_busy      = ref_quiesce;
    assign perf_ev_refab = refab_fired;

    always @(posedge clk) begin
        if (!rst_n) begin
            ref_timer_q            <= (cfg_trefi > 16'd1) ? (cfg_trefi - 16'd1) : 16'd0;
            ref_active_q           <= 1'b0;
            deadline_warned_q      <= 1'b0;
            err_ref_deadline_pulse <= 1'b0;
        end else begin
            err_ref_deadline_pulse <= 1'b0;

            if (!cfg_locked || !init_done) begin
                // Reload from locked cfg_trefi on BOTH cold and warm reset release!
                ref_timer_q       <= (cfg_trefi > 16'd1) ? (cfg_trefi - 16'd1) : 16'd0;
                ref_active_q      <= 1'b0;
                deadline_warned_q <= 1'b0;
            end else if (refab_fired) begin
                ref_timer_q       <= (cfg_trefi > 16'd1) ? (cfg_trefi - 16'd1) : 16'd0;
                ref_active_q      <= 1'b0;
                deadline_warned_q <= 1'b0;
            end else begin
                if (ref_timer_q <= quiesce_margin)
                    ref_active_q <= 1'b1;

                if (ref_timer_q > 16'd0) begin
                    ref_timer_q <= ref_timer_q - 16'd1;
                end else if (!deadline_warned_q) begin
                    err_ref_deadline_pulse <= 1'b1;
                    deadline_warned_q      <= 1'b1;
                end
            end
        end
    end
endmodule
