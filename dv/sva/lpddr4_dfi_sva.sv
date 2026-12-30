// LPDDR4 DFI-style 1:1 Protocol & Timing SVA Checker (v2.0 / Gate G4)
// Scope: All v1.0 + v2.0 active commands (ACT, PRE, PREA, RD, WR, REFAB, REFPB).
// Clearly separates PROCEDURAL_CHECK (exact cycle-gap counters) and CONCURRENT_SVA
// (SVA properties with anti-vacuity cover properties).
// Deferred items:
//   - SREF_EXIT (self-refresh exit): DEFERRED (out of v1.0/v2.0 digital scope)
`include "lpddr4_mc_defs.vh"

module lpddr4_dfi_sva #(
    parameter P_TRP    = 20,
    parameter P_TRCD   = 20,
    parameter P_TRAS   = 45,
    parameter P_TRC    = 65,
    parameter P_TRTP   = 8,
    parameter P_WL     = 10,
    parameter P_TWR    = 20,
    parameter P_RL     = 20,
    parameter P_R2W    = 25,
    parameter P_W2R    = 30,
    parameter P_TRRD   = 11,
    parameter P_TFAW   = 43,
    parameter P_TCCD   = 8,
    parameter P_TRFCAB = 192,
    parameter P_TRFCPB = 96
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        dfi_cmd_valid,
    input  wire [2:0]  dfi_cmd,
    input  wire [2:0]  dfi_bank,
    input  wire [14:0] dfi_row,
    input  wire [5:0]  dfi_col,
    input  wire        dfi_wrdata_en,
    input  wire        dfi_rddata_valid,
    output reg  [31:0] sva_fail_cnt,
    output reg  [31:0] proc_fail_cnt,
    output reg  [31:0] cov_act_cnt,
    output reg  [31:0] cov_wr_cnt,
    output reg  [31:0] cov_rd_cnt,
    output reg  [31:0] cov_refab_cnt,
    output reg  [31:0] cov_refpb_cnt
);
    integer cyc;
    reg [7:0] bank_open;
    integer last_act_b   [0:7];
    integer last_pre_b   [0:7];
    integer last_rd_b    [0:7];
    integer last_wr_b    [0:7];
    integer last_refpb_b [0:7];
    integer last_act_g;
    integer last_refpb_g;
    integer last_rd_g;
    integer last_wr_g;
    integer last_prea;
    integer last_refab;
    integer faw_hist [0:3];
    integer faw_cnt;

    // 4-state X/Z detection on active DFI control pins
    always @(posedge clk) begin
        if (rst_n) begin
            if ($isunknown(dfi_cmd_valid) || (dfi_cmd_valid && ($isunknown(dfi_cmd) || $isunknown(dfi_bank)))) begin
                $display("[SVA_FAIL][PROCEDURAL] X/Z on DFI command pins at cyc=%0d", cyc);
                proc_fail_cnt <= proc_fail_cnt + 1;
                sva_fail_cnt  <= sva_fail_cnt + 1;
            end
            if ($isunknown(dfi_wrdata_en) || $isunknown(dfi_rddata_valid)) begin
                $display("[SVA_FAIL][PROCEDURAL] X/Z on DFI data valid pins at cyc=%0d", cyc);
                proc_fail_cnt <= proc_fail_cnt + 1;
                sva_fail_cnt  <= sva_fail_cnt + 1;
            end
        end
    end

    integer k;
    always @(posedge clk) begin
        if (!rst_n) begin
            cyc           <= 0;
            bank_open     <= 8'd0;
            last_act_g    <= -10000;
            last_refpb_g  <= -10000;
            last_rd_g     <= -10000;
            last_wr_g     <= -10000;
            last_prea     <= -10000;
            last_refab    <= -10000;
            faw_cnt       <= 0;
            sva_fail_cnt  <= 32'd0;
            proc_fail_cnt <= 32'd0;
            cov_act_cnt   <= 32'd0;
            cov_wr_cnt    <= 32'd0;
            cov_rd_cnt    <= 32'd0;
            cov_refab_cnt <= 32'd0;
            cov_refpb_cnt <= 32'd0;
            for (k = 0; k < 4; k = k + 1) faw_hist[k] <= -10000;
            for (k = 0; k < 8; k = k + 1) begin
                last_act_b[k]   <= -10000;
                last_pre_b[k]   <= -10000;
                last_rd_b[k]    <= -10000;
                last_wr_b[k]    <= -10000;
                last_refpb_b[k] <= -10000;
            end
        end else begin
            cyc <= cyc + 1;
            if (dfi_cmd_valid) begin
                if (dfi_cmd != `DFI_CMD_NOP && (cyc - last_refab) < P_TRFCAB) begin
                    $display("[SVA_FAIL][PROCEDURAL] tRFCab violation cyc=%0d gap=%0d", cyc, cyc - last_refab);
                    proc_fail_cnt <= proc_fail_cnt + 1;
                    sva_fail_cnt  <= sva_fail_cnt + 1;
                end

                case (dfi_cmd)
                    `DFI_CMD_ACT: begin
                        cov_act_cnt <= cov_act_cnt + 1;
                        if ((cyc - last_refpb_b[dfi_bank]) < P_TRFCPB) begin
                            $display("[SVA_FAIL][PROCEDURAL] ACT during tRFCpb b=%0d cyc=%0d gap=%0d", dfi_bank, cyc, cyc - last_refpb_b[dfi_bank]);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if (bank_open[dfi_bank]) begin
                            $display("[SVA_FAIL][PROCEDURAL] ACT on open bank %0d cyc=%0d", dfi_bank, cyc);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_pre_b[dfi_bank]) < P_TRP) begin
                            $display("[SVA_FAIL][PROCEDURAL] tRP violation b=%0d cyc=%0d gap=%0d", dfi_bank, cyc, cyc - last_pre_b[dfi_bank]);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_prea) < P_TRP) begin
                            $display("[SVA_FAIL][PROCEDURAL] tRP(PREA) violation cyc=%0d gap=%0d", cyc, cyc - last_prea);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_act_b[dfi_bank]) < P_TRC) begin
                            $display("[SVA_FAIL][PROCEDURAL] tRC violation b=%0d cyc=%0d gap=%0d", dfi_bank, cyc, cyc - last_act_b[dfi_bank]);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_act_g) < P_TRRD) begin
                            $display("[SVA_FAIL][PROCEDURAL] tRRD violation cyc=%0d gap=%0d", cyc, cyc - last_act_g);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_refpb_g) < P_TRRD) begin
                            $display("[SVA_FAIL][PROCEDURAL] tRRD(REFPB->ACT) violation cyc=%0d gap=%0d", cyc, cyc - last_refpb_g);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if (faw_cnt >= 4 && (cyc - faw_hist[3]) < P_TFAW) begin
                            $display("[SVA_FAIL][PROCEDURAL] tFAW violation cyc=%0d gap=%0d", cyc, cyc - faw_hist[3]);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        bank_open[dfi_bank]  <= 1'b1;
                        last_act_b[dfi_bank] <= cyc;
                        last_act_g           <= cyc;
                        faw_hist[3]          <= faw_hist[2];
                        faw_hist[2]          <= faw_hist[1];
                        faw_hist[1]          <= faw_hist[0];
                        faw_hist[0]          <= cyc;
                        if (faw_cnt < 4) faw_cnt <= faw_cnt + 1;
                    end
                    `DFI_CMD_PRE: begin
                        if ((cyc - last_act_b[dfi_bank]) < P_TRAS) begin
                            $display("[SVA_FAIL][PROCEDURAL] tRAS violation b=%0d cyc=%0d gap=%0d", dfi_bank, cyc, cyc - last_act_b[dfi_bank]);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_rd_b[dfi_bank]) < P_TRTP) begin
                            $display("[SVA_FAIL][PROCEDURAL] tRTP violation b=%0d cyc=%0d gap=%0d", dfi_bank, cyc, cyc - last_rd_b[dfi_bank]);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_wr_b[dfi_bank]) < (P_WL + 8 + P_TWR)) begin
                            $display("[SVA_FAIL][PROCEDURAL] WR->PRE violation b=%0d cyc=%0d gap=%0d", dfi_bank, cyc, cyc - last_wr_b[dfi_bank]);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        bank_open[dfi_bank]  <= 1'b0;
                        last_pre_b[dfi_bank] <= cyc;
                    end
                    `DFI_CMD_PREA: begin
                        for (k = 0; k < 8; k = k + 1) begin
                            if (bank_open[k]) begin
                                if ((cyc - last_act_b[k]) < P_TRAS) begin
                                    $display("[SVA_FAIL][PROCEDURAL] PREA tRAS violation b=%0d cyc=%0d", k, cyc);
                                    proc_fail_cnt <= proc_fail_cnt + 1;
                                    sva_fail_cnt  <= sva_fail_cnt + 1;
                                end
                                if ((cyc - last_rd_b[k]) < P_TRTP) begin
                                    $display("[SVA_FAIL][PROCEDURAL] PREA tRTP violation b=%0d cyc=%0d", k, cyc);
                                    proc_fail_cnt <= proc_fail_cnt + 1;
                                    sva_fail_cnt  <= sva_fail_cnt + 1;
                                end
                                if ((cyc - last_wr_b[k]) < (P_WL + 8 + P_TWR)) begin
                                    $display("[SVA_FAIL][PROCEDURAL] PREA WR->PRE violation b=%0d cyc=%0d", k, cyc);
                                    proc_fail_cnt <= proc_fail_cnt + 1;
                                    sva_fail_cnt  <= sva_fail_cnt + 1;
                                end
                            end
                        end
                        bank_open <= 8'd0;
                        last_prea <= cyc;
                    end
                    `DFI_CMD_REFAB: begin
                        cov_refab_cnt <= cov_refab_cnt + 1;
                        if (bank_open != 8'd0) begin
                            $display("[SVA_FAIL][PROCEDURAL] REFAB with open bank=%b cyc=%0d", bank_open, cyc);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_prea) < P_TRP) begin
                            $display("[SVA_FAIL][PROCEDURAL] REFAB tRP(PREA) violation cyc=%0d gap=%0d", cyc, cyc - last_prea);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        for (k = 0; k < 8; k = k + 1) begin
                            if ((cyc - last_pre_b[k]) < P_TRP) begin
                                $display("[SVA_FAIL][PROCEDURAL] REFAB tRP(PRE b=%0d) violation cyc=%0d gap=%0d", k, cyc, cyc - last_pre_b[k]);
                                proc_fail_cnt <= proc_fail_cnt + 1;
                                sva_fail_cnt  <= sva_fail_cnt + 1;
                            end
                            if ((cyc - last_refpb_b[k]) < P_TRFCPB) begin
                                $display("[SVA_FAIL][PROCEDURAL] REFAB during tRFCpb(b=%0d) cyc=%0d gap=%0d", k, cyc, cyc - last_refpb_b[k]);
                                proc_fail_cnt <= proc_fail_cnt + 1;
                                sva_fail_cnt  <= sva_fail_cnt + 1;
                            end
                        end
                        last_refab <= cyc;
                    end
                    `DFI_CMD_REFPB: begin
                        cov_refpb_cnt <= cov_refpb_cnt + 1;
                        if (bank_open[dfi_bank]) begin
                            $display("[SVA_FAIL][PROCEDURAL] REFPB on open bank %0d cyc=%0d", dfi_bank, cyc);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_pre_b[dfi_bank]) < P_TRP) begin
                            $display("[SVA_FAIL][PROCEDURAL] REFPB tRP(PRE b=%0d) violation cyc=%0d gap=%0d", dfi_bank, cyc, cyc - last_pre_b[dfi_bank]);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_prea) < P_TRP) begin
                            $display("[SVA_FAIL][PROCEDURAL] REFPB tRP(PREA b=%0d) violation cyc=%0d gap=%0d", dfi_bank, cyc, cyc - last_prea);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_refpb_b[dfi_bank]) < P_TRFCPB) begin
                            $display("[SVA_FAIL][PROCEDURAL] REFPB tRFCpb(b=%0d) violation cyc=%0d gap=%0d", dfi_bank, cyc, cyc - last_refpb_b[dfi_bank]);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_refpb_g) < ((P_TRFCPB > P_TRRD) ? P_TRFCPB : P_TRRD)) begin
                            $display("[SVA_FAIL][PROCEDURAL] REFPB->REFPB global spacing violation cyc=%0d gap=%0d", cyc, cyc - last_refpb_g);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_act_g) < P_TRRD) begin
                            $display("[SVA_FAIL][PROCEDURAL] ACT->REFPB tRRD violation cyc=%0d gap=%0d", cyc, cyc - last_act_g);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        last_refpb_b[dfi_bank] <= cyc;
                        last_refpb_g           <= cyc;
                    end
                    `DFI_CMD_RD: begin
                        cov_rd_cnt <= cov_rd_cnt + 1;
                        if (!bank_open[dfi_bank]) begin
                            $display("[SVA_FAIL][PROCEDURAL] RD on closed bank %0d cyc=%0d", dfi_bank, cyc);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_act_b[dfi_bank]) < P_TRCD) begin
                            $display("[SVA_FAIL][PROCEDURAL] tRCD(RD) violation b=%0d cyc=%0d gap=%0d", dfi_bank, cyc, cyc - last_act_b[dfi_bank]);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_rd_g) < P_TCCD) begin
                            $display("[SVA_FAIL][PROCEDURAL] tCCD(RD) violation cyc=%0d gap=%0d", cyc, cyc - last_rd_g);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_wr_g) < P_W2R) begin
                            $display("[SVA_FAIL][PROCEDURAL] W2R violation cyc=%0d gap=%0d", cyc, cyc - last_wr_g);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        last_rd_b[dfi_bank] <= cyc;
                        last_rd_g           <= cyc;
                    end
                    `DFI_CMD_WR: begin
                        cov_wr_cnt <= cov_wr_cnt + 1;
                        if (!bank_open[dfi_bank]) begin
                            $display("[SVA_FAIL][PROCEDURAL] WR on closed bank %0d cyc=%0d", dfi_bank, cyc);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_act_b[dfi_bank]) < P_TRCD) begin
                            $display("[SVA_FAIL][PROCEDURAL] tRCD(WR) violation b=%0d cyc=%0d gap=%0d", dfi_bank, cyc, cyc - last_act_b[dfi_bank]);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_wr_g) < P_TCCD) begin
                            $display("[SVA_FAIL][PROCEDURAL] tCCD(WR) violation cyc=%0d gap=%0d", cyc, cyc - last_wr_g);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        if ((cyc - last_rd_g) < P_R2W) begin
                            $display("[SVA_FAIL][PROCEDURAL] R2W violation cyc=%0d gap=%0d", cyc, cyc - last_rd_g);
                            proc_fail_cnt <= proc_fail_cnt + 1;
                            sva_fail_cnt  <= sva_fail_cnt + 1;
                        end
                        last_wr_b[dfi_bank] <= cyc;
                        last_wr_g           <= cyc;
                    end
                    default: ;
                endcase
            end
        end
    end

    // =========================================================================
    // CONCURRENT_SVA Properties + Anti-Vacuity Cover Properties (Questa 2025.2)
    // =========================================================================
    property p_legal_cmd_encoding;
        @(posedge clk) disable iff (!rst_n)
        dfi_cmd_valid |-> (dfi_cmd != `DFI_CMD_NOP);
    endproperty
    a_legal_cmd_encoding: assert property (p_legal_cmd_encoding)
        else begin
            $display("[SVA_FAIL][CONCURRENT] cmd_valid with NOP encoding at cyc=%0d", cyc);
            sva_fail_cnt <= sva_fail_cnt + 1;
        end

    // Global REFab blackout: no command for P_TRFCAB-1 cycles after REFAB
    property p_refab_blackout;
        @(posedge clk) disable iff (!rst_n)
        (dfi_cmd_valid && dfi_cmd == `DFI_CMD_REFAB) |=> (!dfi_cmd_valid)[*(P_TRFCAB-1)];
    endproperty
    a_refab_blackout: assert property (p_refab_blackout)
        else begin
            $display("[SVA_FAIL][CONCURRENT] command during tRFCab blackout at cyc=%0d", cyc);
            sva_fail_cnt <= sva_fail_cnt + 1;
        end
    c_refab_seen: cover property (@(posedge clk) disable iff (!rst_n) (dfi_cmd_valid && dfi_cmd == `DFI_CMD_REFAB));

    // Write latency + exact 8-beat burst duration
    property p_wr_wl_8beat;
        @(posedge clk) disable iff (!rst_n)
        (dfi_cmd_valid && dfi_cmd == `DFI_CMD_WR) |-> ##P_WL (dfi_wrdata_en[*8]);
    endproperty
    a_wr_wl_8beat: assert property (p_wr_wl_8beat)
        else begin
            $display("[SVA_FAIL][CONCURRENT] WR WL=%0d 8-beat window violated at cyc=%0d", P_WL, cyc);
            sva_fail_cnt <= sva_fail_cnt + 1;
        end
    c_wr_seen: cover property (@(posedge clk) disable iff (!rst_n) (dfi_cmd_valid && dfi_cmd == `DFI_CMD_WR));

    // Read latency + exact 8-beat burst duration
    property p_rd_rl_8beat;
        @(posedge clk) disable iff (!rst_n)
        (dfi_cmd_valid && dfi_cmd == `DFI_CMD_RD) |-> ##P_RL (dfi_rddata_valid[*8]);
    endproperty
    a_rd_rl_8beat: assert property (p_rd_rl_8beat)
        else begin
            $display("[SVA_FAIL][CONCURRENT] RD RL=%0d 8-beat window violated at cyc=%0d", P_RL, cyc);
            sva_fail_cnt <= sva_fail_cnt + 1;
        end
    c_rd_seen: cover property (@(posedge clk) disable iff (!rst_n) (dfi_cmd_valid && dfi_cmd == `DFI_CMD_RD));

    // Per-bank concurrent tRCD: ACT(b) -> no RD/WR(b) for P_TRCD-1 cycles
    genvar gb;
    generate
        for (gb = 0; gb < 8; gb = gb + 1) begin : g_bank_sva
            property p_trcd_bank;
                @(posedge clk) disable iff (!rst_n)
                (dfi_cmd_valid && dfi_cmd == `DFI_CMD_ACT && dfi_bank == gb[2:0]) |=>
                    !(dfi_cmd_valid && (dfi_cmd == `DFI_CMD_RD || dfi_cmd == `DFI_CMD_WR) && dfi_bank == gb[2:0])[*(P_TRCD-1)];
            endproperty
            a_trcd_bank: assert property (p_trcd_bank)
                else begin
                    $display("[SVA_FAIL][CONCURRENT] tRCD violation bank=%0d at cyc=%0d", gb, cyc);
                    sva_fail_cnt <= sva_fail_cnt + 1;
                end
            c_act_bank: cover property (@(posedge clk) disable iff (!rst_n)
                (dfi_cmd_valid && dfi_cmd == `DFI_CMD_ACT && dfi_bank == gb[2:0]));

            property p_refpb_same_bank_blackout;
                @(posedge clk) disable iff (!rst_n)
                (dfi_cmd_valid && dfi_cmd == `DFI_CMD_REFPB && dfi_bank == gb[2:0]) |=>
                    !(dfi_cmd_valid && (dfi_cmd == `DFI_CMD_ACT || dfi_cmd == `DFI_CMD_PRE ||
                                        dfi_cmd == `DFI_CMD_RD  || dfi_cmd == `DFI_CMD_WR  ||
                                        dfi_cmd == `DFI_CMD_REFPB) && dfi_bank == gb[2:0])[*(P_TRFCPB-1)];
            endproperty
            a_refpb_same_bank_blackout: assert property (p_refpb_same_bank_blackout)
                else begin
                    $display("[SVA_FAIL][CONCURRENT] tRFCpb same-bank violation bank=%0d at cyc=%0d", gb, cyc);
                    sva_fail_cnt <= sva_fail_cnt + 1;
                end
            c_refpb_bank: cover property (@(posedge clk) disable iff (!rst_n)
                (dfi_cmd_valid && dfi_cmd == `DFI_CMD_REFPB && dfi_bank == gb[2:0]));
        end
    endgenerate
    c_refpb_seen: cover property (@(posedge clk) disable iff (!rst_n)
        (dfi_cmd_valid && dfi_cmd == `DFI_CMD_REFPB));
endmodule
