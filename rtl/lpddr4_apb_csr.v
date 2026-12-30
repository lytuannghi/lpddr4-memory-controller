// APB3 CSR block with cold/warm reset separation, atomic init-lock,
// warm-reset preservation of mapper/timing when locked, W1C priority on ERR_STATUS,
// and snapshot-capable performance counters.
`include "lpddr4_mc_defs.vh"

module lpddr4_apb_csr #(
    parameter [31:0] IP_VERSION = 32'h0001_0001,
    parameter        CHECK_REF_MIN = 0
) (
    input  wire        clk,
    input  wire        por_rst_n,   // Cold power-on reset (clears everything)
    input  wire        warm_rst_n,  // Warm reset (preserves locked cfg/mapper)

    // APB3 slave interface
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
    output wire        pready,
    output wire        pslverr,

    // Hardware status & error set pulses
    input  wire        hw_idle,
    input  wire        hw_busy,
    input  wire        hw_refresh_busy,
    input  wire        hw_err_axi_unsup_wr,
    input  wire        hw_err_axi_unsup_rd,
    input  wire        hw_err_ref_deadline,

    // Hardware performance event pulses
    input  wire        perf_ev_rd,
    input  wire        perf_ev_wr,
    input  wire        perf_ev_row_hit,
    input  wire        perf_ev_row_miss,
    input  wire        perf_ev_row_empty,
    input  wire        perf_ev_refab,
    input  wire        perf_ev_refpb,
    input  wire        perf_ev_axi_stall,
    input  wire        perf_ev_idle_pre,
    input  wire        perf_ev_wr_drain,
    input  wire        perf_ev_w2r_fwd,

    // Exported configuration
    output reg         cfg_locked,
    output reg         cfg_sched_frfcfs,
    output reg  [3:0]  cfg_hit_cap,
    output reg  [1:0]  cfg_row_policy,
    output reg  [11:0] cfg_idle_timeout,
    output reg  [3:0]  cfg_wr_hi_wm,
    output reg  [3:0]  cfg_wr_lo_wm,
    output reg         cfg_idle_drain_en,
    output reg         cfg_w2r_fwd_en,
    output reg  [3:0]  cfg_wr_drain_cap,
    output reg  [7:0]  cfg_wr_starve_cap,
    output reg  [1:0]  cfg_addr_map_sel,
    output reg  [7:0]  cfg_trp,
    output reg  [7:0]  cfg_trcd,
    output reg  [7:0]  cfg_tras,
    output reg  [7:0]  cfg_trc,
    output reg  [7:0]  cfg_rl,
    output reg  [7:0]  cfg_wl,
    output reg  [7:0]  cfg_twr,
    output reg  [7:0]  cfg_trtp,
    output reg  [7:0]  cfg_r2w,
    output reg  [7:0]  cfg_w2r,
    output reg  [7:0]  cfg_trrd,
    output reg  [7:0]  cfg_tfaw,
    output reg  [7:0]  cfg_tccd,
    output reg  [15:0] cfg_trefi,
    output reg  [11:0] cfg_trfcab,
    output reg         cfg_ref_mode_pb,
    output reg  [11:0] cfg_trfcpb,
    output reg  [3:0]  err_status
);
    assign pready  = 1'b1;
    assign pslverr = 1'b0;

    wire apb_wr = psel && penable && pwrite && pready;

    wire is_locked_cfg_addr =
        (paddr == `CSR_CTRL)         ||
        (paddr == `CSR_ADDR_MAP_CFG) ||
        (paddr == `CSR_TIMING_CFG_0) ||
        (paddr == `CSR_TIMING_CFG_1) ||
        (paddr == `CSR_TIMING_CFG_2) ||
        (paddr == `CSR_TIMING_CFG_3) ||
        (paddr == `CSR_POLICY_CFG_0) ||
        (paddr == `CSR_POLICY_CFG_1) ||
        (paddr == `CSR_REF_CFG_1)    ||
        (paddr == `CSR_REF_CFG);

    wire sw_locked_wr_err = apb_wr && cfg_locked && is_locked_cfg_addr;
    wire sw_err_w1c       = apb_wr && (paddr == `CSR_ERR_STATUS);
    wire sw_perf_ctrl_wr  = apb_wr && (paddr == `CSR_PERF_CTRL);

    // Closed-form minimum tREFI guaranteeing forward progress (ACT -> CAS) after REFab
    // across all active timing constraints + registered cmd_fire pipeline (G2a-F1).
    wire [10:0] rf_m_tras = {3'd0, cfg_tras};
    wire [10:0] rf_m_wr   = {3'd0, cfg_wl} + 11'd8 + {3'd0, cfg_twr};
    wire [10:0] rf_m_rd   = {3'd0, cfg_rl} + 11'd8 + {3'd0, cfg_trtp};
    wire [10:0] rf_m_max1 = (rf_m_tras > rf_m_wr) ? rf_m_tras : rf_m_wr;
    wire [10:0] rf_m_max2 = (rf_m_max1 > rf_m_rd) ? rf_m_max1 : rf_m_rd;
    wire [15:0] rf_quiesce_margin = {5'd0, rf_m_max2} + {8'd0, cfg_trp} + 16'd4;

    wire [15:0] rf_ras_plus_rp = {8'd0, cfg_tras} + {8'd0, cfg_trp};
    wire [15:0] rf_res_rc  = ({8'd0, cfg_trc}  > rf_ras_plus_rp) ? ({8'd0, cfg_trc}  - rf_ras_plus_rp) : 16'd0;
    wire [15:0] rf_res_faw = ({8'd0, cfg_tfaw} > rf_ras_plus_rp) ? ({8'd0, cfg_tfaw} - rf_ras_plus_rp) : 16'd0;
    wire [15:0] rf_res_rrd = ({8'd0, cfg_trrd} > rf_ras_plus_rp) ? ({8'd0, cfg_trrd} - rf_ras_plus_rp) : 16'd0;
    wire [15:0] rf_rfc_min2 = ({4'd0, cfg_trfcab} > 16'd2) ? {4'd0, cfg_trfcab} : 16'd2;
    wire [15:0] rf_act_w1 = (rf_rfc_min2 > rf_res_rc)  ? rf_rfc_min2 : rf_res_rc;
    wire [15:0] rf_act_w2 = (rf_act_w1   > rf_res_faw) ? rf_act_w1   : rf_res_faw;
    wire [15:0] rf_act_wait = (rf_act_w2 > rf_res_rrd) ? rf_act_w2   : rf_res_rrd;

    wire [15:0] rf_rcd_min2 = ({8'd0, cfg_trcd} > 16'd2) ? {8'd0, cfg_trcd} : 16'd2;
    wire [15:0] rf_eff_r2w = (({8'd0, cfg_rl} + 16'd8) > ({8'd0, cfg_wl} + {8'd0, cfg_r2w})) ?
                             (({8'd0, cfg_rl} + 16'd8) - {8'd0, cfg_wl}) : {8'd0, cfg_r2w};
    wire [15:0] rf_eff_w2r = (({8'd0, cfg_wl} + 16'd8) > ({8'd0, cfg_rl} + {8'd0, cfg_w2r})) ?
                             (({8'd0, cfg_wl} + 16'd8) - {8'd0, cfg_rl}) : {8'd0, cfg_w2r};
    wire [15:0] rf_rd_plus_rp = {5'd0, rf_m_rd} + {8'd0, cfg_trp};
    wire [15:0] rf_wr_plus_rp = {5'd0, rf_m_wr} + {8'd0, cfg_trp};
    wire [15:0] rf_res_r2w = (rf_eff_r2w > rf_rd_plus_rp) ? (rf_eff_r2w - rf_rd_plus_rp) : 16'd0;
    wire [15:0] rf_res_w2r = (rf_eff_w2r > rf_wr_plus_rp) ? (rf_eff_w2r - rf_wr_plus_rp) : 16'd0;
    wire [15:0] rf_cas_w0 = rf_act_wait + rf_rcd_min2;
    wire [15:0] rf_cas_w1 = (rf_cas_w0 > rf_res_r2w) ? rf_cas_w0 : rf_res_r2w;
    wire [15:0] rf_cas_wait = (rf_cas_w1 > rf_res_w2r) ? rf_cas_w1 : rf_res_w2r;

    // +1 accounts for worst-case 1-cycle !cmd_fire pipeline collision before CAS issue
    wire [16:0] min_trefi_17 = {1'b0, rf_quiesce_margin} + {1'b0, rf_cas_wait} + 17'd1;
    // REFpb minimum inter-REFpb period = floor(tREFI/8) must cover per-bank quiesce margin (incl. tRRD)
    // plus max(max(tRFCpb,2)+2, tRRD) so shared t_rr_act cannot starve ACT behind back-to-back REFpb (Codex precheck).
    wire [15:0] pb_period_16 = {3'd0, cfg_trefi[15:3]};
    wire [15:0] pb_qmargin_16 = {5'd0, rf_m_max2} + {8'd0, cfg_trp} + {8'd0, cfg_trrd} + 16'd6;
    wire [15:0] pb_rfc_min2 = ({4'd0, cfg_trfcpb} > 16'd2) ? {4'd0, cfg_trfcpb} : 16'd2;
    wire [15:0] pb_act_wait_16 = ((pb_rfc_min2 + 16'd2) > {8'd0, cfg_trrd}) ? (pb_rfc_min2 + 16'd2) : {8'd0, cfg_trrd};
    wire [16:0] min_pb_period_17 = {1'b0, pb_qmargin_16} + {1'b0, pb_act_wait_16};
    wire        ref_cfg_valid = (CHECK_REF_MIN == 0) ||
                                (cfg_ref_mode_pb ? ({1'b0, pb_period_16} >= min_pb_period_17)
                                                 : ({1'b0, cfg_trefi} >= min_trefi_17));
    wire        sw_lock_attempt = apb_wr && !cfg_locked && (paddr == `CSR_CTRL) && pwdata[0];
    wire        sw_cfg_invalid_lock_err = sw_lock_attempt && !ref_cfg_valid;

    // Performance counters & snapshot registers
    reg        perf_snap_freeze;
    reg [31:0] cnt_cycles, cnt_rd, cnt_wr, cnt_hit, cnt_miss, cnt_empty, cnt_refab, cnt_refpb, cnt_stall, cnt_idle_pre, cnt_wr_drain, cnt_w2r_fwd;
    reg [31:0] snap_cycles, snap_rd, snap_wr, snap_hit, snap_miss, snap_empty, snap_refab, snap_refpb, snap_stall, snap_idle_pre, snap_wr_drain, snap_w2r_fwd;

    // Cold-reset-only configuration registers (preserved across warm_rst_n if cfg_locked==1)
    always @(posedge clk) begin
        if (!por_rst_n) begin
            cfg_locked        <= 1'b0;
            cfg_sched_frfcfs  <= 1'b0;
            cfg_hit_cap       <= 4'd4;
            cfg_row_policy    <= 2'd0;
            cfg_idle_timeout  <= 12'd0;
            cfg_wr_hi_wm      <= 4'd0;
            cfg_wr_lo_wm      <= 4'd0;
            cfg_idle_drain_en <= 1'b0;
            cfg_w2r_fwd_en    <= 1'b0;
            cfg_wr_drain_cap  <= 4'd0;
            cfg_wr_starve_cap <= 8'd0;
            cfg_addr_map_sel  <= `MAP_ROBACO;
            cfg_trp          <= `DEF_TRP;
            cfg_trcd         <= `DEF_TRCD;
            cfg_tras         <= `DEF_TRAS;
            cfg_trc          <= `DEF_TRC;
            cfg_rl           <= `DEF_RL;
            cfg_wl           <= `DEF_WL;
            cfg_twr          <= `DEF_TWR;
            cfg_trtp         <= `DEF_TRTP;
            cfg_r2w          <= `DEF_R2W;
            cfg_w2r          <= `DEF_W2R;
            cfg_trrd         <= `DEF_TRRD;
            cfg_tfaw         <= `DEF_TFAW;
            cfg_tccd         <= `DEF_TCCD;
            cfg_trefi         <= `DEF_TREFI;
            cfg_trfcab        <= `DEF_TRFCAB;
            cfg_ref_mode_pb   <= 1'b0;
            cfg_trfcpb        <= `DEF_TRFCPB;
            err_status        <= 4'b0000;
        end else if (!warm_rst_n && !cfg_locked) begin
            // If unlocked during warm reset, restore default config; keep err_status sticky
            cfg_sched_frfcfs  <= 1'b0;
            cfg_hit_cap       <= 4'd4;
            cfg_row_policy    <= 2'd0;
            cfg_idle_timeout  <= 12'd0;
            cfg_wr_hi_wm      <= 4'd0;
            cfg_wr_lo_wm      <= 4'd0;
            cfg_idle_drain_en <= 1'b0;
            cfg_w2r_fwd_en    <= 1'b0;
            cfg_wr_drain_cap  <= 4'd0;
            cfg_wr_starve_cap <= 8'd0;
            cfg_addr_map_sel  <= `MAP_ROBACO;
            cfg_trp           <= `DEF_TRP;
            cfg_trcd          <= `DEF_TRCD;
            cfg_tras          <= `DEF_TRAS;
            cfg_trc           <= `DEF_TRC;
            cfg_rl            <= `DEF_RL;
            cfg_wl            <= `DEF_WL;
            cfg_twr           <= `DEF_TWR;
            cfg_trtp          <= `DEF_TRTP;
            cfg_r2w           <= `DEF_R2W;
            cfg_w2r           <= `DEF_W2R;
            cfg_trrd          <= `DEF_TRRD;
            cfg_tfaw          <= `DEF_TFAW;
            cfg_tccd          <= `DEF_TCCD;
            cfg_trefi         <= `DEF_TREFI;
            cfg_trfcab        <= `DEF_TRFCAB;
            cfg_ref_mode_pb   <= 1'b0;
            cfg_trfcpb        <= `DEF_TRFCPB;
        end else begin
            // Config writes allowed strictly when unlocked (atomic lock on CTRL[0]=1)
            if (apb_wr && !cfg_locked) begin
                case (paddr)
                    `CSR_CTRL: begin
                        if (pwdata[0] && !ref_cfg_valid) begin
                            // Reject lock on provably livelock-prone tREFI (< min_trefi_17)
                            cfg_locked <= 1'b0;
                        end else begin
                            cfg_locked       <= pwdata[0];
                            cfg_sched_frfcfs <= pwdata[1];
                            cfg_hit_cap      <= pwdata[7:4];
                            cfg_row_policy   <= pwdata[9:8];
                        end
                    end
                    `CSR_ADDR_MAP_CFG: begin
                        cfg_addr_map_sel <= pwdata[1:0];
                    end
                    `CSR_TIMING_CFG_0: begin
                        cfg_trp  <= pwdata[7:0];
                        cfg_trcd <= pwdata[15:8];
                        cfg_tras <= pwdata[23:16];
                        cfg_trc  <= pwdata[31:24];
                    end
                    `CSR_TIMING_CFG_1: begin
                        cfg_rl   <= pwdata[7:0];
                        cfg_wl   <= pwdata[15:8];
                        cfg_twr  <= pwdata[23:16];
                        cfg_trtp <= pwdata[31:24];
                    end
                    `CSR_TIMING_CFG_2: begin
                        cfg_r2w  <= pwdata[7:0];
                        cfg_w2r  <= pwdata[15:8];
                        cfg_trrd <= pwdata[23:16];
                        cfg_tfaw <= pwdata[31:24];
                    end
                    `CSR_TIMING_CFG_3: begin
                        cfg_tccd <= pwdata[7:0];
                    end
                    `CSR_POLICY_CFG_0: begin
                        cfg_idle_timeout <= pwdata[11:0];
                    end
                    `CSR_POLICY_CFG_1: begin
                        cfg_wr_hi_wm      <= pwdata[3:0];
                        cfg_wr_lo_wm      <= pwdata[7:4];
                        cfg_idle_drain_en <= pwdata[8];
                        cfg_w2r_fwd_en    <= pwdata[9];
                        cfg_wr_drain_cap  <= pwdata[15:12];
                        cfg_wr_starve_cap <= pwdata[23:16];
                    end
                    `CSR_REF_CFG_1: begin
                        cfg_ref_mode_pb <= pwdata[0];
                        cfg_trfcpb      <= pwdata[27:16];
                    end
                    `CSR_REF_CFG: begin
                        cfg_trefi  <= pwdata[15:0];
                        cfg_trfcab <= pwdata[27:16];
                    end
                    default: ;
                endcase
            end

            // Sticky ERR_STATUS with strict W1C priority over same-cycle HW set
            err_status[0] <= (sw_err_w1c && pwdata[0]) ? 1'b0 : (err_status[0] | sw_locked_wr_err | sw_cfg_invalid_lock_err);
            err_status[1] <= (sw_err_w1c && pwdata[1]) ? 1'b0 : (err_status[1] | hw_err_axi_unsup_wr);
            err_status[2] <= (sw_err_w1c && pwdata[2]) ? 1'b0 : (err_status[2] | hw_err_axi_unsup_rd);
            err_status[3] <= (sw_err_w1c && pwdata[3]) ? 1'b0 : (err_status[3] | hw_err_ref_deadline);
        end
    end

    // Warm-resettable performance counters
    always @(posedge clk) begin
        if (!por_rst_n || !warm_rst_n) begin
            perf_snap_freeze <= 1'b0;
            cnt_cycles       <= 32'd0;
            cnt_rd           <= 32'd0;
            cnt_wr           <= 32'd0;
            cnt_hit          <= 32'd0;
            cnt_miss         <= 32'd0;
            cnt_empty        <= 32'd0;
            cnt_refab        <= 32'd0;
            cnt_refpb        <= 32'd0;
            cnt_stall        <= 32'd0;
            cnt_idle_pre     <= 32'd0;
            cnt_wr_drain     <= 32'd0;
            cnt_w2r_fwd      <= 32'd0;
            snap_cycles      <= 32'd0;
            snap_rd          <= 32'd0;
            snap_wr          <= 32'd0;
            snap_hit         <= 32'd0;
            snap_miss        <= 32'd0;
            snap_empty       <= 32'd0;
            snap_refab       <= 32'd0;
            snap_refpb       <= 32'd0;
            snap_stall       <= 32'd0;
            snap_idle_pre    <= 32'd0;
            snap_wr_drain    <= 32'd0;
            snap_w2r_fwd     <= 32'd0;
        end else if (sw_perf_ctrl_wr && pwdata[1]) begin
            cnt_cycles       <= 32'd0;
            cnt_rd           <= 32'd0;
            cnt_wr           <= 32'd0;
            cnt_hit          <= 32'd0;
            cnt_miss         <= 32'd0;
            cnt_empty        <= 32'd0;
            cnt_refab        <= 32'd0;
            cnt_refpb        <= 32'd0;
            cnt_stall        <= 32'd0;
            cnt_idle_pre     <= 32'd0;
            cnt_wr_drain     <= 32'd0;
            cnt_w2r_fwd      <= 32'd0;
            snap_cycles      <= 32'd0;
            snap_rd          <= 32'd0;
            snap_wr          <= 32'd0;
            snap_hit         <= 32'd0;
            snap_miss        <= 32'd0;
            snap_empty       <= 32'd0;
            snap_refab       <= 32'd0;
            snap_refpb       <= 32'd0;
            snap_stall       <= 32'd0;
            snap_idle_pre    <= 32'd0;
            snap_wr_drain    <= 32'd0;
            snap_w2r_fwd     <= 32'd0;
            perf_snap_freeze <= pwdata[0];
        end else begin
            cnt_cycles <= cnt_cycles + 32'd1;
            if (perf_ev_rd)        cnt_rd       <= cnt_rd + 32'd1;
            if (perf_ev_wr)        cnt_wr       <= cnt_wr + 32'd1;
            if (perf_ev_row_hit)   cnt_hit      <= cnt_hit + 32'd1;
            if (perf_ev_row_miss)  cnt_miss     <= cnt_miss + 32'd1;
            if (perf_ev_row_empty) cnt_empty    <= cnt_empty + 32'd1;
            if (perf_ev_refab)     cnt_refab    <= cnt_refab + 32'd1;
            if (perf_ev_refpb)     cnt_refpb    <= cnt_refpb + 32'd1;
            if (perf_ev_axi_stall) cnt_stall    <= cnt_stall + 32'd1;
            if (perf_ev_idle_pre)  cnt_idle_pre <= cnt_idle_pre + 32'd1;
            if (perf_ev_wr_drain)  cnt_wr_drain <= cnt_wr_drain + 32'd1;
            if (perf_ev_w2r_fwd)   cnt_w2r_fwd  <= cnt_w2r_fwd + 32'd1;

            if (sw_perf_ctrl_wr) begin
                perf_snap_freeze <= pwdata[0];
                if (pwdata[0] && !perf_snap_freeze) begin
                    snap_cycles   <= cnt_cycles;
                    snap_rd       <= cnt_rd;
                    snap_wr       <= cnt_wr;
                    snap_hit      <= cnt_hit;
                    snap_miss     <= cnt_miss;
                    snap_empty    <= cnt_empty;
                    snap_refab    <= cnt_refab;
                    snap_refpb    <= cnt_refpb;
                    snap_stall    <= cnt_stall;
                    snap_idle_pre <= cnt_idle_pre;
                    snap_wr_drain <= cnt_wr_drain;
                    snap_w2r_fwd  <= cnt_w2r_fwd;
                end
            end
        end
    end

    // APB read mux
    always @(*) begin
        prdata = 32'd0;
        case (paddr)
            `CSR_VERSION:           prdata = IP_VERSION;
            `CSR_CTRL:              prdata = {22'd0, cfg_row_policy, cfg_hit_cap, 2'd0, cfg_sched_frfcfs, cfg_locked};
            `CSR_ADDR_MAP_CFG:      prdata = {30'd0, cfg_addr_map_sel};
            `CSR_TIMING_CFG_0:      prdata = {cfg_trc, cfg_tras, cfg_trcd, cfg_trp};
            `CSR_TIMING_CFG_1:      prdata = {cfg_trtp, cfg_twr, cfg_wl, cfg_rl};
            `CSR_TIMING_CFG_2:      prdata = {cfg_tfaw, cfg_trrd, cfg_w2r, cfg_r2w};
            `CSR_TIMING_CFG_3:      prdata = {24'd0, cfg_tccd};
            `CSR_POLICY_CFG_0:      prdata = {20'd0, cfg_idle_timeout};
            `CSR_POLICY_CFG_1:      prdata = {8'd0, cfg_wr_starve_cap, cfg_wr_drain_cap, 2'd0, cfg_w2r_fwd_en, cfg_idle_drain_en, cfg_wr_lo_wm, cfg_wr_hi_wm};
            `CSR_REF_CFG_1:         prdata = {4'd0, cfg_trfcpb, 15'd0, cfg_ref_mode_pb};
            `CSR_REF_CFG:           prdata = {4'd0, cfg_trfcab, cfg_trefi};
            `CSR_STATUS:            prdata = {28'd0, hw_refresh_busy, hw_busy, hw_idle, cfg_locked};
            `CSR_ERR_STATUS:        prdata = {28'd0, err_status};
            `CSR_PERF_CTRL:         prdata = {31'd0, perf_snap_freeze};
            `CSR_PERF_CYCLES:       prdata = perf_snap_freeze ? snap_cycles   : cnt_cycles;
            `CSR_PERF_RD_CNT:       prdata = perf_snap_freeze ? snap_rd       : cnt_rd;
            `CSR_PERF_WR_CNT:       prdata = perf_snap_freeze ? snap_wr       : cnt_wr;
            `CSR_PERF_ROW_HIT:      prdata = perf_snap_freeze ? snap_hit      : cnt_hit;
            `CSR_PERF_ROW_MISS:     prdata = perf_snap_freeze ? snap_miss     : cnt_miss;
            `CSR_PERF_ROW_EMPTY:    prdata = perf_snap_freeze ? snap_empty    : cnt_empty;
            `CSR_PERF_REFAB_CNT:    prdata = perf_snap_freeze ? snap_refab    : cnt_refab;
            `CSR_PERF_AXI_STALL:    prdata = perf_snap_freeze ? snap_stall    : cnt_stall;
            `CSR_PERF_IDLE_PRE_CNT: prdata = perf_snap_freeze ? snap_idle_pre : cnt_idle_pre;
            `CSR_PERF_WR_DRAIN_CNT: prdata = perf_snap_freeze ? snap_wr_drain : cnt_wr_drain;
            `CSR_PERF_REFPB_CNT:    prdata = perf_snap_freeze ? snap_refpb    : cnt_refpb;
            `CSR_PERF_W2R_FWD_CNT:  prdata = perf_snap_freeze ? snap_w2r_fwd  : cnt_w2r_fwd;
            default:                prdata = 32'd0;
        endcase
    end
endmodule
