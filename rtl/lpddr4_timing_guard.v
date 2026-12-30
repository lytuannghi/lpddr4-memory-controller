// LPDDR4 Multi-Bank Timing Guard for v1.0 (G2a)
// - 10-bit countdown timers (supports WL+8+tWR safely without 8-bit overflow)
// - Enforces: tRCD, tRP, tRAS, tRC, tRRD, tFAW(4-entry), tCCD(>=8), R2W, W2R,
//             WL+8+tWR, tRTP, tRFCab, plus explicit 8-cycle WR/RD bus reservation
// - Single cmd_fire truth updates bank state and all timers identically
`include "lpddr4_mc_defs.vh"

module lpddr4_timing_guard (
    input  wire         clk,
    input  wire         rst_n,

    // Single command fire truth
    input  wire         cmd_fire,
    input  wire [2:0]   cmd_type,
    input  wire [2:0]   cmd_bank,
    input  wire [14:0]  cmd_row,

    // Dynamic CSR timing configuration
    input  wire [7:0]   cfg_trp,
    input  wire [7:0]   cfg_trcd,
    input  wire [7:0]   cfg_tras,
    input  wire [7:0]   cfg_trc,
    input  wire [7:0]   cfg_rl,
    input  wire [7:0]   cfg_wl,
    input  wire [7:0]   cfg_twr,
    input  wire [7:0]   cfg_trtp,
    input  wire [7:0]   cfg_r2w,
    input  wire [7:0]   cfg_w2r,
    input  wire [7:0]   cfg_trrd,
    input  wire [7:0]   cfg_tfaw,
    input  wire [7:0]   cfg_tccd,
    input  wire [11:0]  cfg_trfcab,
    input  wire [11:0]  cfg_trfcpb,

    // Exported bank state
    output reg  [7:0]   bank_open,
    output wire [8*15-1:0] bank_row_flat,

    // Exported legality vectors
    output wire [7:0]   can_act,
    output wire [7:0]   can_pre,
    output wire [7:0]   can_rd,
    output wire [7:0]   can_wr,
    output wire         can_prea,
    output wire         can_refab,
    output wire [7:0]   can_refpb,
    output wire [7:0]   bank_refpb_busy
);
    reg [14:0] bank_row [0:7];

    // Per-bank 10-bit countdown timers
    reg [9:0] t_act_to_cas [0:7];
    reg [9:0] t_act_to_pre [0:7];
    reg [9:0] t_act_to_act [0:7];
    reg [9:0] t_pre_to_act [0:7];
    reg [9:0] t_rd_to_pre  [0:7];
    reg [9:0] t_wr_to_pre  [0:7];

    // Global timers
    reg [9:0]  t_rr_act;
    reg [9:0]  faw_q [0:3];
    reg [9:0]  t_ccd_rd;
    reg [9:0]  t_ccd_wr;
    reg [9:0]  t_r2w;
    reg [9:0]  t_w2r;
    reg [9:0]  t_prea_rp;
    reg [11:0] t_ref_busy;
    reg [11:0] t_refpb_bank [0:7];
    reg [11:0] t_refpb_glob;

    // Explicit safe data-bus guard bounds even under programmable CSR timing:
    //   eff_tccd >= 8
    //   eff_r2w + WL >= RL + 8  => eff_r2w >= (RL + 8 - WL)
    //   eff_w2r + RL >= WL + 8  => eff_w2r >= (WL + 8 - RL)
    wire [9:0] eff_tccd = (cfg_tccd < 8'd8) ? 10'd8 : {2'd0, cfg_tccd};
    wire [9:0] min_r2w  = (({2'd0, cfg_rl} + 10'd8) > {2'd0, cfg_wl}) ? ({2'd0, cfg_rl} + 10'd8 - {2'd0, cfg_wl}) : 10'd1;
    wire [9:0] min_w2r  = (({2'd0, cfg_wl} + 10'd8) > {2'd0, cfg_rl}) ? ({2'd0, cfg_wl} + 10'd8 - {2'd0, cfg_rl}) : 10'd1;
    wire [9:0] eff_r2w  = ({2'd0, cfg_r2w} < min_r2w) ? min_r2w : {2'd0, cfg_r2w};
    wire [9:0] eff_w2r  = ({2'd0, cfg_w2r} < min_w2r) ? min_w2r : {2'd0, cfg_w2r};
    wire [9:0] wr_to_pre_load = {2'd0, cfg_wl} + 10'd8 + {2'd0, cfg_twr};

    // Registered cmd_fire adds 1 pipeline cycle between can_*==1 and observed cmd_fire==1,
    // so loading (D - 2) yields exact observed cycle gap D on DFI pins!
    function [9:0] sub2_10(input [9:0] val);
        sub2_10 = (val > 10'd2) ? (val - 10'd2) : 10'd0;
    endfunction

    function [11:0] sub2_12(input [11:0] val);
        sub2_12 = (val > 12'd2) ? (val - 12'd2) : 12'd0;
    endfunction

    wire ref_clear = (t_ref_busy == 12'd0);
    wire faw_ok    = (faw_q[3] == 10'd0);

    reg [7:0] bank_can_pre_vec;
    genvar gb;
    generate
        for (gb = 0; gb < 8; gb = gb + 1) begin : g_bank_out
            assign bank_row_flat[gb*15 +: 15] = bank_row[gb];
            assign bank_refpb_busy[gb] = (t_refpb_bank[gb] != 12'd0);

            assign can_act[gb] = ref_clear &&
                                 !bank_open[gb] &&
                                 (t_refpb_bank[gb] == 12'd0) &&
                                 (t_pre_to_act[gb] == 10'd0) &&
                                 (t_prea_rp == 10'd0) &&
                                 (t_act_to_act[gb] == 10'd0) &&
                                 (t_rr_act == 10'd0) &&
                                 faw_ok;

            assign can_refpb[gb] = ref_clear &&
                                   !bank_open[gb] &&
                                   (t_pre_to_act[gb] == 10'd0) &&
                                   (t_prea_rp == 10'd0) &&
                                   (t_refpb_bank[gb] == 12'd0) &&
                                   (t_refpb_glob == 12'd0) &&
                                   (t_rr_act == 10'd0);

            assign can_pre[gb] = ref_clear &&
                                 bank_open[gb] &&
                                 (t_act_to_pre[gb] == 10'd0) &&
                                 (t_rd_to_pre[gb]  == 10'd0) &&
                                 (t_wr_to_pre[gb]  == 10'd0);

            assign can_rd[gb]  = ref_clear &&
                                 bank_open[gb] &&
                                 (t_act_to_cas[gb] == 10'd0) &&
                                 (t_ccd_rd == 10'd0) &&
                                 (t_w2r    == 10'd0);

            assign can_wr[gb]  = ref_clear &&
                                 bank_open[gb] &&
                                 (t_act_to_cas[gb] == 10'd0) &&
                                 (t_ccd_wr == 10'd0) &&
                                 (t_r2w    == 10'd0);
        end
    endgenerate

    integer k;
    always @(*) begin
        bank_can_pre_vec = 8'd0;
        for (k = 0; k < 8; k = k + 1) begin
            bank_can_pre_vec[k] = !bank_open[k] ||
                                  ((t_act_to_pre[k] == 10'd0) &&
                                   (t_rd_to_pre[k]  == 10'd0) &&
                                   (t_wr_to_pre[k]  == 10'd0));
        end
    end

    assign can_prea = ref_clear && (&bank_can_pre_vec);

    wire all_pre_done = (t_pre_to_act[0] == 10'd0) && (t_pre_to_act[1] == 10'd0) &&
                        (t_pre_to_act[2] == 10'd0) && (t_pre_to_act[3] == 10'd0) &&
                        (t_pre_to_act[4] == 10'd0) && (t_pre_to_act[5] == 10'd0) &&
                        (t_pre_to_act[6] == 10'd0) && (t_pre_to_act[7] == 10'd0);

    assign can_refab = ref_clear && (bank_open == 8'd0) && (bank_refpb_busy == 8'd0) && (t_prea_rp == 10'd0) && all_pre_done;

    integer b;
    always @(posedge clk) begin
        if (!rst_n) begin
            bank_open  <= 8'd0;
            t_rr_act   <= 10'd0;
            t_ccd_rd   <= 10'd0;
            t_ccd_wr   <= 10'd0;
            t_r2w      <= 10'd0;
            t_w2r      <= 10'd0;
            t_prea_rp    <= 10'd0;
            t_ref_busy   <= 12'd0;
            t_refpb_glob <= 12'd0;
            for (b = 0; b < 4; b = b + 1) faw_q[b] <= 10'd0;
            for (b = 0; b < 8; b = b + 1) begin
                bank_row[b]     <= 15'd0;
                t_act_to_cas[b] <= 10'd0;
                t_act_to_pre[b] <= 10'd0;
                t_act_to_act[b] <= 10'd0;
                t_pre_to_act[b] <= 10'd0;
                t_rd_to_pre[b]  <= 10'd0;
                t_wr_to_pre[b]  <= 10'd0;
                t_refpb_bank[b] <= 12'd0;
            end
        end else begin
            // Default countdown decrement
            if (t_rr_act     > 10'd0) t_rr_act     <= t_rr_act     - 10'd1;
            if (t_ccd_rd     > 10'd0) t_ccd_rd     <= t_ccd_rd     - 10'd1;
            if (t_ccd_wr     > 10'd0) t_ccd_wr     <= t_ccd_wr     - 10'd1;
            if (t_r2w        > 10'd0) t_r2w        <= t_r2w        - 10'd1;
            if (t_w2r        > 10'd0) t_w2r        <= t_w2r        - 10'd1;
            if (t_prea_rp    > 10'd0) t_prea_rp    <= t_prea_rp    - 10'd1;
            if (t_ref_busy   > 12'd0) t_ref_busy   <= t_ref_busy   - 12'd1;
            if (t_refpb_glob > 12'd0) t_refpb_glob <= t_refpb_glob - 12'd1;
            for (b = 0; b < 4; b = b + 1)
                if (faw_q[b] > 10'd0) faw_q[b] <= faw_q[b] - 10'd1;
            for (b = 0; b < 8; b = b + 1) begin
                if (t_act_to_cas[b] > 10'd0) t_act_to_cas[b] <= t_act_to_cas[b] - 10'd1;
                if (t_act_to_pre[b] > 10'd0) t_act_to_pre[b] <= t_act_to_pre[b] - 10'd1;
                if (t_act_to_act[b] > 10'd0) t_act_to_act[b] <= t_act_to_act[b] - 10'd1;
                if (t_pre_to_act[b] > 10'd0) t_pre_to_act[b] <= t_pre_to_act[b] - 10'd1;
                if (t_rd_to_pre[b]  > 10'd0) t_rd_to_pre[b]  <= t_rd_to_pre[b]  - 10'd1;
                if (t_wr_to_pre[b]  > 10'd0) t_wr_to_pre[b]  <= t_wr_to_pre[b]  - 10'd1;
                if (t_refpb_bank[b] > 12'd0) t_refpb_bank[b] <= t_refpb_bank[b] - 12'd1;
            end

            // Reload timers on single cmd_fire truth
            if (cmd_fire) begin
                case (cmd_type)
                    `DFI_CMD_ACT: begin
                        bank_open[cmd_bank] <= 1'b1;
                        bank_row[cmd_bank]  <= cmd_row;
`ifdef MUT_TRCD_MINUS1
                        t_act_to_cas[cmd_bank] <= (cfg_trcd > 8'd3) ? {2'd0, cfg_trcd - 8'd3} : 10'd0;
`else
                        t_act_to_cas[cmd_bank] <= sub2_10({2'd0, cfg_trcd});
`endif
                        t_act_to_pre[cmd_bank] <= sub2_10({2'd0, cfg_tras});
                        t_act_to_act[cmd_bank] <= sub2_10({2'd0, cfg_trc});
                        t_rr_act               <= sub2_10({2'd0, cfg_trrd});
                        // Shift 4-entry tFAW window (decrement older entries while shifting)
                        faw_q[3] <= (faw_q[2] > 10'd0) ? (faw_q[2] - 10'd1) : 10'd0;
                        faw_q[2] <= (faw_q[1] > 10'd0) ? (faw_q[1] - 10'd1) : 10'd0;
                        faw_q[1] <= (faw_q[0] > 10'd0) ? (faw_q[0] - 10'd1) : 10'd0;
                        faw_q[0] <= sub2_10({2'd0, cfg_tfaw});
                    end
                    `DFI_CMD_PRE: begin
                        bank_open[cmd_bank]    <= 1'b0;
                        t_pre_to_act[cmd_bank] <= sub2_10({2'd0, cfg_trp});
                    end
                    `DFI_CMD_PREA: begin
                        bank_open <= 8'd0;
                        t_prea_rp <= sub2_10({2'd0, cfg_trp});
                    end
                    `DFI_CMD_RD: begin
                        t_ccd_rd              <= sub2_10(eff_tccd);
                        t_r2w                 <= sub2_10(eff_r2w);
                        t_rd_to_pre[cmd_bank] <= sub2_10({2'd0, cfg_trtp});
                    end
                    `DFI_CMD_WR: begin
                        t_ccd_wr              <= sub2_10(eff_tccd);
                        t_w2r                 <= sub2_10(eff_w2r);
                        t_wr_to_pre[cmd_bank] <= sub2_10(wr_to_pre_load);
                    end
                    `DFI_CMD_REFAB: begin
                        t_ref_busy <= sub2_12(cfg_trfcab);
                    end
                    `DFI_CMD_REFPB: begin
                        t_refpb_bank[cmd_bank] <= sub2_12(cfg_trfcpb);
                        t_refpb_glob           <= sub2_12(cfg_trfcpb);
                        t_rr_act               <= sub2_10({2'd0, cfg_trrd});
                    end
                    default: ;
                endcase
            end
        end
    end
endmodule
