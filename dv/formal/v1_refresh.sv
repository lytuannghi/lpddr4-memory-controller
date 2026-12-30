// Compositional worst-case envelope formal proof for real lpddr4_refresh_ctrl.
// ABSTRACT FORMAL HARNESS — NOT a runtime CSR config!
//   Upgraded for Gate G2a Attempt 2 (G2a-F3):
//     1) Models the REAL 1-stage registered cmd_fire pipeline (nxt_cmd_fire gated by !cmd_fire)
//        matching lpddr4_scheduler.v + lpddr4_timing_guard.v (D-2 sub2 reload semantics).
//     2) Tight ghost deadline counter (resets to 1 on REFab) asserting BOTH:
//        - cycles_since_ref <= P_TREFI always, AND
//        - !(cmd_fire && REFab) -> cycles_since_ref < P_TREFI (ZERO +1 loophole at REF edge!).
//   Reduced profile: tREFI=28, tRFCab=4, tRP=2, tRAS=4, WL=2, tWR=2, RL=2, tRTP=1.
//   quiesce_margin = max(4, 2+8+2, 2+8+1) + 2 + 4 = 18 cycles.
//   BMC depth=42 (> tREFI + tRFCab), cover depth=60 (reaches 2 consecutive REFab pulses).
`include "lpddr4_mc_defs.vh"

module v1_refresh_formal (
    input  wire       clk,
    input  wire       rst_n,
    input  wire [2:0] host_bank,
    input  wire [1:0] host_op   // 0=NOP, 1=ACT, 2=WR, 3=RD (blocked when ref_quiesce=1)
);
    localparam [15:0] P_TREFI  = 16'd28;
    localparam [11:0] P_TRFCAB = 12'd4;
    localparam [7:0]  P_TRP    = 8'd2;
    localparam [7:0]  P_TRAS   = 8'd4;
    localparam [7:0]  P_WL     = 8'd2;
    localparam [7:0]  P_TWR    = 8'd2;
    localparam [7:0]  P_RL     = 8'd2;
    localparam [7:0]  P_TRTP   = 8'd1;

    // Worst-case envelope bounds covering ALL 8 banks with registered cmd_fire (D-2 where D>=2)
    localparam [3:0] MAX_PREA_LOAD = 4'd10; // max(tRAS=4, WL+8+tWR=12, tRTP=1) - 2 (D-2)
    localparam [3:0] MAX_DFI_LOAD  = 4'd10; // conservative max(WL=2, RL=2) + 8
    localparam [2:0] MAX_RP_LOAD   = 3'd0;  // tRP=2 -> D-2 = 0 (registered PREA already spent 1 cyc)
    localparam [2:0] MAX_RFC_LOAD  = 3'd2;  // tRFCab=4 -> D-2 = 2

    reg [7:0] bank_open;
    reg [3:0] prea_wait;
    reg [3:0] dfi_wait;
    reg [2:0] rp_wait;
    reg [2:0] rfc_wait;

    wire can_prea  = (rfc_wait == 3'd0) && (prea_wait == 4'd0);
    wire can_refab = (rfc_wait == 3'd0) && (bank_open == 8'd0) && (rp_wait == 3'd0);
    wire dfi_busy  = (dfi_wait != 4'd0);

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
            if (ref_req_refab) begin
                nxt_cmd_fire = 1'b1;
                nxt_cmd_type = `DFI_CMD_REFAB;
            end else if (ref_req_prea) begin
                nxt_cmd_fire = 1'b1;
                nxt_cmd_type = `DFI_CMD_PREA;
            end else if (!ref_quiesce && (rfc_wait == 3'd0)) begin
                if (host_op == 2'd1 && !bank_open[host_bank] && (rp_wait == 3'd0)) begin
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

    always @(posedge clk) begin
        if (!rst_n) begin
            bank_open <= 8'd0;
            prea_wait <= 4'd0;
            dfi_wait  <= 4'd0;
            rp_wait   <= 3'd0;
            rfc_wait  <= 3'd0;
            cmd_fire  <= 1'b0;
            cmd_type  <= `DFI_CMD_NOP;
            cmd_bank  <= 3'd0;
        end else begin
            cmd_fire <= nxt_cmd_fire;
            cmd_type <= nxt_cmd_type;
            cmd_bank <= nxt_cmd_bank;

            if (prea_wait > 4'd0) prea_wait <= prea_wait - 4'd1;
            if (dfi_wait  > 4'd0) dfi_wait  <= dfi_wait  - 4'd1;
            if (rp_wait   > 3'd0) rp_wait   <= rp_wait   - 3'd1;
            if (rfc_wait  > 3'd0) rfc_wait  <= rfc_wait  - 3'd1;

            if (cmd_fire) begin
                case (cmd_type)
                    `DFI_CMD_ACT: begin
                        bank_open[cmd_bank] <= 1'b1;
                        if (prea_wait < 4'd2) prea_wait <= 4'd2; // tRAS=4 -> D-2 = 2
                    end
                    `DFI_CMD_WR: begin
                        prea_wait <= MAX_PREA_LOAD;
                        dfi_wait  <= MAX_DFI_LOAD;
                    end
                    `DFI_CMD_RD: begin
                        dfi_wait  <= MAX_DFI_LOAD;
                    end
                    `DFI_CMD_PREA: begin
                        bank_open <= 8'd0;
                        rp_wait   <= MAX_RP_LOAD;
                    end
                    `DFI_CMD_REFAB: begin
                        rfc_wait  <= MAX_RFC_LOAD;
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
        .cfg_ref_mode_pb      (1'b0),
        .cfg_trefi            (P_TREFI),
        .cfg_trp              (P_TRP),
        .cfg_tras             (P_TRAS),
        .cfg_wl               (P_WL),
        .cfg_twr              (P_TWR),
        .cfg_rl               (P_RL),
        .cfg_trtp             (P_TRTP),
        .cfg_trrd             (8'd2),
        .bank_open            (bank_open),
        .can_pre              (8'hFF),
        .can_prea             (can_prea),
        .can_refab            (can_refab),
        .can_refpb            (8'hFF),
        .dfi_wr_busy          (dfi_busy),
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
    reg [6:0] cycles_since_ref = 7'd0;
    reg [1:0] refab_count = 2'd0;

    always @(posedge clk) begin
        past_valid <= 1'b1;
        if (!rst_n) begin
            cycles_since_ref <= 7'd0;
            refab_count      <= 2'd0;
        end else if (cmd_fire && (cmd_type == `DFI_CMD_REFAB)) begin
            cycles_since_ref <= 7'd1; // exact 1-cycle-later count (eliminates +1 loophole)
            if (refab_count < 2'd3) refab_count <= refab_count + 2'd1;
        end else begin
            cycles_since_ref <= cycles_since_ref + 7'd1;
        end
    end

    always @(posedge clk) begin
        if (!past_valid) begin
            assume(!rst_n);
        end else begin
            assume(rst_n);
            assert(!err_ref_deadline_pulse);
            assert(cycles_since_ref <= P_TREFI[6:0]);
            if (!(cmd_fire && (cmd_type == `DFI_CMD_REFAB)))
                assert(cycles_since_ref < P_TREFI[6:0]);
            if (cmd_fire && (cmd_type == `DFI_CMD_REFAB)) begin
                assert(bank_open == 8'd0);
                assert(can_refab);
            end
            cover(perf_ev_refab);
            cover(ref_req_prea);
            cover(refab_count >= 2'd2);
        end
    end
endmodule
