// Compositional worst-case envelope formal proof for real lpddr4_refresh_ctrl in REFpb mode (G3c).
// ABSTRACT FORMAL HARNESS — NOT a runtime CSR config!
//   Models the REAL 1-stage registered cmd_fire pipeline (nxt_cmd_fire gated by !cmd_fire)
//   matching lpddr4_scheduler.v + lpddr4_timing_guard.v (D-2 sub2 reload semantics).
//   Reduced profile: P_TREFI=224 => pb_period = floor(224/8) = 28 CK,
//     tRFCpb=4, tRP=2, tRAS=3, WL=1, tWR=1, RL=1, tRTP=1, tRRD=2.
//   pb_quiesce_margin = max(3, 1+8+1, 1+8+1) + 2 + 2 + 6 = 20 cycles.
//   BMC depth=40 (> pb_period + tRFCpb), cover depth=64 (reaches >=2 consecutive REFpb + pre_pb).
`include "lpddr4_mc_defs.vh"

module v2_refpb_formal (
    input  wire       clk,
    input  wire       rst_n,
    input  wire [2:0] host_bank,
    input  wire [1:0] host_op   // 0=NOP, 1=ACT, 2=WR, 3=RD (blocked on quiesced/busy bank)
);
    localparam [15:0] P_TREFI  = 16'd224;  // floor(224/8) = 28
    localparam [6:0]  P_PERIOD = 7'd28;
    localparam [11:0] P_TRFCPB = 12'd4;
    localparam [7:0]  P_TRP    = 8'd2;
    localparam [7:0]  P_TRAS   = 8'd3;
    localparam [7:0]  P_WL     = 8'd1;
    localparam [7:0]  P_TWR    = 8'd1;
    localparam [7:0]  P_RL     = 8'd1;
    localparam [7:0]  P_TRTP   = 8'd1;
    localparam [7:0]  P_TRRD   = 8'd2;

    // Conservative D-2 loads: max(tRAS=3, WL+8+tWR=10, tRTP=1) - 2 = 8; tRFCpb=4 -> 2; tRRD=2 -> 0
    localparam [3:0] MAX_PRE_LOAD = 4'd8;
    localparam [2:0] MAX_RFC_LOAD = 3'd2;

    reg [7:0] bank_open;
    reg [3:0] pre_wait [0:7];
    reg [2:0] rp_wait  [0:7];
    reg [2:0] rfc_bank [0:7];
    reg [2:0] rfc_glob;
    reg [2:0] rr_wait;

    wire [7:0] can_pre;
    wire [7:0] can_refpb;
    genvar gb;
    generate
        for (gb = 0; gb < 8; gb = gb + 1) begin : g_leg
            assign can_pre[gb]   = bank_open[gb] && (pre_wait[gb] == 4'd0) && (rfc_bank[gb] == 3'd0);
            assign can_refpb[gb] = !bank_open[gb] && (rp_wait[gb] == 3'd0) &&
                                   (rfc_bank[gb] == 3'd0) && (rfc_glob == 3'd0) && (rr_wait == 3'd0);
        end
    endgenerate

    wire ref_quiesce, ref_req_prea, ref_req_refab, ref_req_pre_pb, ref_req_refpb, ref_busy;
    wire [7:0] ref_quiesce_mask;
    wire [2:0] ref_pb_bank;
    wire err_ref_deadline_pulse, perf_ev_refab, perf_ev_refpb;

    // Registered 1-stage cmd_fire output pipeline matching lpddr4_scheduler.v
    reg       nxt_cmd_fire;
    reg [2:0] nxt_cmd_type;
    reg [2:0] nxt_cmd_bank;
    reg       cmd_fire;
    reg [2:0] cmd_type;
    reg [2:0] cmd_bank;

    always @(*) begin
        nxt_cmd_fire = 1'b0;
        nxt_cmd_type = `DFI_CMD_NOP;
        nxt_cmd_bank = host_bank;
        if (!cmd_fire) begin
            if (ref_req_refpb) begin
                nxt_cmd_fire = 1'b1;
                nxt_cmd_type = `DFI_CMD_REFPB;
                nxt_cmd_bank = ref_pb_bank;
            end else if (ref_req_pre_pb) begin
                nxt_cmd_fire = 1'b1;
                nxt_cmd_type = `DFI_CMD_PRE;
                nxt_cmd_bank = ref_pb_bank;
            end else if (!ref_quiesce_mask[host_bank] && (rfc_bank[host_bank] == 3'd0)) begin
                if (host_op == 2'd1 && !bank_open[host_bank] && (rp_wait[host_bank] == 3'd0) && (rr_wait == 3'd0)) begin
                    nxt_cmd_fire = 1'b1;
                    nxt_cmd_type = `DFI_CMD_ACT;
                end else if (host_op == 2'd2 && bank_open[host_bank]) begin
                    nxt_cmd_fire = 1'b1;
                    nxt_cmd_type = `DFI_CMD_WR;
                end else if (host_op == 2'd3 && bank_open[host_bank]) begin
                    nxt_cmd_fire = 1'b1;
                    nxt_cmd_type = `DFI_CMD_RD;
                end
            end
        end
    end

    integer k;
    always @(posedge clk) begin
        if (!rst_n) begin
            bank_open <= 8'd0;
            rfc_glob  <= 3'd0;
            rr_wait   <= 3'd0;
            cmd_fire  <= 1'b0;
            cmd_type  <= `DFI_CMD_NOP;
            cmd_bank  <= 3'd0;
            for (k = 0; k < 8; k = k + 1) begin
                pre_wait[k] <= 4'd0;
                rp_wait[k]  <= 3'd0;
                rfc_bank[k] <= 3'd0;
            end
        end else begin
            cmd_fire <= nxt_cmd_fire;
            cmd_type <= nxt_cmd_type;
            cmd_bank <= nxt_cmd_bank;

            if (rfc_glob > 3'd0) rfc_glob <= rfc_glob - 3'd1;
            if (rr_wait  > 3'd0) rr_wait  <= rr_wait  - 3'd1;
            for (k = 0; k < 8; k = k + 1) begin
                if (pre_wait[k] > 4'd0) pre_wait[k] <= pre_wait[k] - 4'd1;
                if (rp_wait[k]  > 3'd0) rp_wait[k]  <= rp_wait[k]  - 3'd1;
                if (rfc_bank[k] > 3'd0) rfc_bank[k] <= rfc_bank[k] - 3'd1;
            end

            if (cmd_fire) begin
                case (cmd_type)
                    `DFI_CMD_ACT: begin
                        bank_open[cmd_bank] <= 1'b1;
                        if (pre_wait[cmd_bank] < 4'd1) pre_wait[cmd_bank] <= 4'd1; // tRAS=3 -> D-2 = 1
                    end
                    `DFI_CMD_WR: begin
                        pre_wait[cmd_bank] <= MAX_PRE_LOAD;
                    end
                    `DFI_CMD_PRE: begin
                        bank_open[cmd_bank] <= 1'b0;
                        rp_wait[cmd_bank]   <= 3'd0; // tRP=2 -> D-2 = 0
                    end
                    `DFI_CMD_REFPB: begin
                        rfc_bank[cmd_bank] <= MAX_RFC_LOAD;
                        rfc_glob           <= MAX_RFC_LOAD;
                    end
                    default: ;
                endcase
            end
        end
    end

    lpddr4_refresh_ctrl u_ref (
        .clk                  (clk),
        .rst_n                (rst_n),
        .cfg_locked           (1'b1),
        .init_done            (1'b1),
        .cfg_ref_mode_pb      (1'b1),
        .cfg_trefi            (P_TREFI),
        .cfg_trp              (P_TRP),
        .cfg_tras             (P_TRAS),
        .cfg_wl               (P_WL),
        .cfg_twr              (P_TWR),
        .cfg_rl               (P_RL),
        .cfg_trtp             (P_TRTP),
        .cfg_trrd             (P_TRRD),
        .bank_open            (bank_open),
        .can_pre              (can_pre),
        .can_prea             (1'b0),
        .can_refab            (1'b0),
        .can_refpb            (can_refpb),
        .dfi_wr_busy          (1'b0),
        .dfi_rd_busy          (1'b0),
        .cmd_fire             (cmd_fire),
        .cmd_type             (cmd_type),
        .cmd_bank             (cmd_bank),
        .ref_quiesce          (ref_quiesce),
        .ref_quiesce_mask     (ref_quiesce_mask),
        .ref_req_prea         (ref_req_prea),
        .ref_req_refab        (ref_req_refab),
        .ref_req_pre_pb       (ref_req_pre_pb),
        .ref_req_refpb        (ref_req_refpb),
        .ref_pb_bank          (ref_pb_bank),
        .ref_busy             (ref_busy),
        .err_ref_deadline_pulse(err_ref_deadline_pulse),
        .perf_ev_refab        (perf_ev_refab),
        .perf_ev_refpb        (perf_ev_refpb)
    );

    reg past_valid = 1'b0;
    reg [6:0] cycles_since_refpb = 7'd0;
    reg [2:0] exp_bank = 3'd0;
    reg [2:0] refpb_count = 3'd0;

    always @(posedge clk) begin
        past_valid <= 1'b1;
        if (!rst_n) begin
            cycles_since_refpb <= 7'd0;
            exp_bank           <= 3'd0;
            refpb_count        <= 3'd0;
        end else if (cmd_fire && (cmd_type == `DFI_CMD_REFPB)) begin
            cycles_since_refpb <= 7'd1; // exact 1-cycle-later count (ZERO +1 loophole)
            exp_bank           <= exp_bank + 3'd1;
            if (refpb_count < 3'd7) refpb_count <= refpb_count + 3'd1;
        end else begin
            cycles_since_refpb <= cycles_since_refpb + 7'd1;
        end
    end

    always @(posedge clk) begin
        if (!past_valid) begin
            assume(!rst_n);
        end else begin
            assume(rst_n);
            assert(!ref_quiesce);
            assert(!ref_req_refab);
            assert(!err_ref_deadline_pulse);
            assert(cycles_since_refpb <= P_PERIOD);
            if (!(cmd_fire && (cmd_type == `DFI_CMD_REFPB)))
                assert(cycles_since_refpb < P_PERIOD);
            if (cmd_fire && (cmd_type == `DFI_CMD_REFPB)) begin
                assert(cmd_bank == exp_bank);
                assert(!bank_open[cmd_bank]);
                assert(can_refpb[cmd_bank]);
            end
            cover(perf_ev_refpb);
            cover(ref_req_pre_pb);
            cover(refpb_count >= 3'd2);
        end
    end
endmodule
