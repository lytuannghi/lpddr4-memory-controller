// Hard-Deadline Refresh Controller supporting REFab (v1.0) and Per-Bank REFpb (G3c)
// - REFab mode (cfg_ref_mode_pb=0): identical to G2a/G3a/G3b
// - REFpb mode (cfg_ref_mode_pb=1): round-robin bank 0->1->...->7->0 every tREFIpb = floor(tREFI/8)
//   so each bank is refreshed strictly within per-bank tREFI while the other 7 banks remain accessible!
// - Per-bank quiesce margin: max(tRAS, WL+8+tWR, RL+8+tRTP) + tRP + tRRD + 6
`include "lpddr4_mc_defs.vh"

module lpddr4_refresh_ctrl (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        cfg_locked,
    input  wire        init_done,

    // CSR timing & mode parameters
    input  wire        cfg_ref_mode_pb,
    input  wire [15:0] cfg_trefi,
    input  wire [7:0]  cfg_trp,
    input  wire [7:0]  cfg_tras,
    input  wire [7:0]  cfg_wl,
    input  wire [7:0]  cfg_twr,
    input  wire [7:0]  cfg_rl,
    input  wire [7:0]  cfg_trtp,
    input  wire [7:0]  cfg_trrd,

    // Bank & DFI status
    input  wire [7:0]  bank_open,
    input  wire [7:0]  can_pre,
    input  wire        can_prea,
    input  wire        can_refab,
    input  wire [7:0]  can_refpb,
    input  wire        dfi_wr_busy,
    input  wire        dfi_rd_busy,

    // Command fire feedback
    input  wire        cmd_fire,
    input  wire [2:0]  cmd_type,
    input  wire [2:0]  cmd_bank,

    // Refresh arbitration outputs to scheduler
    output wire        ref_quiesce,
    output wire [7:0]  ref_quiesce_mask,
    output wire        ref_req_prea,
    output wire        ref_req_refab,
    output wire        ref_req_pre_pb,
    output wire        ref_req_refpb,
    output wire [2:0]  ref_pb_bank,
    output wire        ref_busy,
    output reg         err_ref_deadline_pulse,
    output wire        perf_ev_refab,
    output wire        perf_ev_refpb
);
    reg [15:0] ref_timer_q;
    reg        ref_active_q;
    reg        deadline_warned_q;
    reg [2:0]  ref_pb_bank_q;

    // Early quiesce margins
    wire [10:0] m_tras = {3'd0, cfg_tras};
    wire [10:0] m_wr   = {3'd0, cfg_wl} + 11'd8 + {3'd0, cfg_twr};
    wire [10:0] m_rd   = {3'd0, cfg_rl} + 11'd8 + {3'd0, cfg_trtp};
    wire [10:0] m_max1 = (m_tras > m_wr) ? m_tras : m_wr;
    wire [10:0] m_max2 = (m_max1 > m_rd) ? m_max1 : m_rd;
    wire [15:0] quiesce_margin    = {5'd0, m_max2} + {8'd0, cfg_trp} + 16'd4;
    wire [15:0] pb_quiesce_margin = {5'd0, m_max2} + {8'd0, cfg_trp} + {8'd0, cfg_trrd} + 16'd6;

    // Per-bank interval tREFIpb = floor(tREFI / 8), distinct from per-bank tREFI
    wire [15:0] pb_period      = {3'd0, cfg_trefi[15:3]};
    wire [15:0] active_period  = cfg_ref_mode_pb ? pb_period : cfg_trefi;
    wire [15:0] active_qmargin = cfg_ref_mode_pb ? pb_quiesce_margin : quiesce_margin;
    wire [15:0] timer_reload   = (active_period > 16'd1) ? (active_period - 16'd1) : 16'd0;

    wire any_bank_open = (bank_open != 8'd0);
    wire dfi_idle      = !dfi_wr_busy && !dfi_rd_busy;
    wire refab_fired   = cmd_fire && (cmd_type == `DFI_CMD_REFAB);
    wire refpb_fired   = cmd_fire && (cmd_type == `DFI_CMD_REFPB) && (cmd_bank == ref_pb_bank_q);

    // REFab outputs (active only when cfg_ref_mode_pb == 0)
    assign ref_quiesce   = !cfg_ref_mode_pb && cfg_locked && init_done && (ref_active_q || (ref_timer_q <= quiesce_margin));
    assign ref_req_prea  = ref_quiesce && any_bank_open && can_prea && dfi_idle;
`ifdef MUT_KILL_REFAB
    assign ref_req_refab = 1'b0;
`else
    assign ref_req_refab = ref_quiesce && !any_bank_open && can_refab && dfi_idle;
`endif

    // REFpb outputs (active only when cfg_ref_mode_pb == 1)
    wire pb_quiesce_now  = cfg_ref_mode_pb && cfg_locked && init_done && (ref_active_q || (ref_timer_q <= pb_quiesce_margin));
    assign ref_pb_bank      = ref_pb_bank_q;
    assign ref_quiesce_mask = ref_quiesce ? 8'hFF : (pb_quiesce_now ? (8'd1 << ref_pb_bank_q) : 8'd0);
    assign ref_req_pre_pb   = pb_quiesce_now && bank_open[ref_pb_bank_q] && can_pre[ref_pb_bank_q];
    assign ref_req_refpb    = pb_quiesce_now && !bank_open[ref_pb_bank_q] && can_refpb[ref_pb_bank_q];

    assign ref_busy      = ref_quiesce || pb_quiesce_now;
    assign perf_ev_refab = refab_fired;
    assign perf_ev_refpb = refpb_fired;

    always @(posedge clk) begin
        if (!rst_n) begin
            ref_timer_q            <= timer_reload;
            ref_active_q           <= 1'b0;
            deadline_warned_q      <= 1'b0;
            err_ref_deadline_pulse <= 1'b0;
            ref_pb_bank_q          <= 3'd0;
        end else begin
            err_ref_deadline_pulse <= 1'b0;

            if (!cfg_locked || !init_done) begin
                // Reload from locked cfg_trefi on BOTH cold and warm reset release!
                ref_timer_q       <= timer_reload;
                ref_active_q      <= 1'b0;
                deadline_warned_q <= 1'b0;
                ref_pb_bank_q     <= 3'd0;
            end else if ((!cfg_ref_mode_pb && refab_fired) || (cfg_ref_mode_pb && refpb_fired)) begin
                ref_timer_q       <= timer_reload;
                ref_active_q      <= 1'b0;
                deadline_warned_q <= 1'b0;
                if (cfg_ref_mode_pb && refpb_fired)
                    ref_pb_bank_q <= ref_pb_bank_q + 3'd1;
            end else begin
                if (ref_timer_q <= active_qmargin)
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
