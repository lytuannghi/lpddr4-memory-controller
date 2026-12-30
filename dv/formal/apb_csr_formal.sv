// Bounded formal harness for lpddr4_apb_csr:
// 1. Atomic init-lock prevents any change to addr_map_sel or timing regs while por_rst_n==1
// 2. Writing locked config reg sets sticky ERR_STATUS[0]
// 3. warm_rst_n preserves cfg_locked and cfg_addr_map_sel when locked
// 4. Same-cycle SW W1C takes priority over HW error set
// 5. Anti-vacuity covers reach lock, locked write err, warm reset while locked, and W1C race
`include "lpddr4_mc_defs.vh"

module apb_csr_formal (
    input wire        clk,
    input wire        por_rst_n,
    input wire        warm_rst_n,
    input wire        psel,
    input wire        penable,
    input wire        pwrite,
    input wire [11:0] paddr,
    input wire [31:0] pwdata,
    input wire        hw_err_axi_unsup_wr,
    input wire        hw_err_axi_unsup_rd,
    input wire        hw_err_ref_deadline
);
    wire [31:0] prdata;
    wire        pready, pslverr;
    wire        cfg_locked, cfg_sched_frfcfs, cfg_idle_drain_en, cfg_w2r_fwd_en, cfg_ref_mode_pb;
    wire [3:0]  cfg_hit_cap, err_status, cfg_wr_hi_wm, cfg_wr_lo_wm, cfg_wr_drain_cap;
    wire [7:0]  cfg_wr_starve_cap;
    wire [1:0]  cfg_row_policy, cfg_addr_map_sel;
    wire [7:0]  cfg_trp, cfg_trcd, cfg_tras, cfg_trc, cfg_rl, cfg_wl, cfg_twr, cfg_trtp;
    wire [7:0]  cfg_r2w, cfg_w2r, cfg_trrd, cfg_tfaw, cfg_tccd;
    wire [15:0] cfg_trefi;
    wire [11:0] cfg_trfcab, cfg_trfcpb, cfg_idle_timeout;

    lpddr4_apb_csr dut (
        .clk(clk), .por_rst_n(por_rst_n), .warm_rst_n(warm_rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .hw_idle(1'b1), .hw_busy(1'b0), .hw_refresh_busy(1'b0),
        .hw_err_axi_unsup_wr(hw_err_axi_unsup_wr),
        .hw_err_axi_unsup_rd(hw_err_axi_unsup_rd),
        .hw_err_ref_deadline(hw_err_ref_deadline),
        .perf_ev_rd(1'b0), .perf_ev_wr(1'b0),
        .perf_ev_row_hit(1'b0), .perf_ev_row_miss(1'b0), .perf_ev_row_empty(1'b0),
        .perf_ev_refab(1'b0), .perf_ev_refpb(1'b0), .perf_ev_axi_stall(1'b0), .perf_ev_idle_pre(1'b0),
        .perf_ev_wr_drain(1'b0), .perf_ev_w2r_fwd(1'b0),
        .cfg_locked(cfg_locked), .cfg_sched_frfcfs(cfg_sched_frfcfs),
        .cfg_hit_cap(cfg_hit_cap), .cfg_row_policy(cfg_row_policy),
        .cfg_idle_timeout(cfg_idle_timeout),
        .cfg_wr_hi_wm(cfg_wr_hi_wm), .cfg_wr_lo_wm(cfg_wr_lo_wm),
        .cfg_idle_drain_en(cfg_idle_drain_en),
        .cfg_w2r_fwd_en(cfg_w2r_fwd_en),
        .cfg_wr_drain_cap(cfg_wr_drain_cap),
        .cfg_wr_starve_cap(cfg_wr_starve_cap),
        .cfg_addr_map_sel(cfg_addr_map_sel),
        .cfg_trp(cfg_trp), .cfg_trcd(cfg_trcd), .cfg_tras(cfg_tras), .cfg_trc(cfg_trc),
        .cfg_rl(cfg_rl), .cfg_wl(cfg_wl), .cfg_twr(cfg_twr), .cfg_trtp(cfg_trtp),
        .cfg_r2w(cfg_r2w), .cfg_w2r(cfg_w2r), .cfg_trrd(cfg_trrd), .cfg_tfaw(cfg_tfaw),
        .cfg_tccd(cfg_tccd), .cfg_trefi(cfg_trefi), .cfg_trfcab(cfg_trfcab),
        .cfg_ref_mode_pb(cfg_ref_mode_pb), .cfg_trfcpb(cfg_trfcpb),
        .err_status(err_status)
    );

    reg f_init = 1'b0;
    always @(posedge clk) begin
        if (!f_init) begin
            assume(!por_rst_n);
            f_init <= 1'b1;
        end else if (por_rst_n) begin
            // 1. Once locked, stays locked & preserves ENTIRE config group (incl. across warm_rst_n!)
            if ($past(por_rst_n) && $past(cfg_locked)) begin
                assert(cfg_locked == 1'b1);
                assert($stable(cfg_sched_frfcfs));
                assert($stable(cfg_hit_cap));
                assert($stable(cfg_row_policy));
                assert($stable(cfg_idle_timeout));
                assert($stable(cfg_wr_hi_wm));
                assert($stable(cfg_wr_lo_wm));
                assert($stable(cfg_idle_drain_en));
                assert($stable(cfg_w2r_fwd_en));
                assert($stable(cfg_wr_drain_cap));
                assert($stable(cfg_wr_starve_cap));
                assert($stable(cfg_addr_map_sel));
                assert($stable(cfg_trp));
                assert($stable(cfg_trcd));
                assert($stable(cfg_tras));
                assert($stable(cfg_trc));
                assert($stable(cfg_rl));
                assert($stable(cfg_wl));
                assert($stable(cfg_twr));
                assert($stable(cfg_trtp));
                assert($stable(cfg_r2w));
                assert($stable(cfg_w2r));
                assert($stable(cfg_trrd));
                assert($stable(cfg_tfaw));
                assert($stable(cfg_tccd));
                assert($stable(cfg_trefi));
                assert($stable(cfg_trfcab));
                assert($stable(cfg_ref_mode_pb));
                assert($stable(cfg_trfcpb));
            end

            // 2. Same-cycle W1C priority over HW error set (bit 1: axi_unsup_wr)
            if ($past(por_rst_n) && $past(warm_rst_n) &&
                $past(psel && penable && pwrite && pready &&
                      paddr == `CSR_ERR_STATUS && pwdata[1])) begin
                assert(err_status[1] == 1'b0);
            end

            // 3. Writing locked ADDR_MAP_CFG, POLICY_CFG_0, POLICY_CFG_1 or REF_CFG_1 sets err_status[0] (W1C cannot hit same addr)
            if ($past(por_rst_n) && $past(warm_rst_n) &&
                $past(cfg_locked && psel && penable && pwrite && pready &&
                      (paddr == `CSR_ADDR_MAP_CFG || paddr == `CSR_POLICY_CFG_0 ||
                       paddr == `CSR_POLICY_CFG_1 || paddr == `CSR_REF_CFG_1))) begin
                assert(err_status[0] == 1'b1);
            end

            // Anti-vacuity covers
            cover(cfg_locked && cfg_addr_map_sel == `MAP_ROBACO_XOR1);
            cover(cfg_locked && !warm_rst_n && cfg_addr_map_sel == `MAP_ROBACO_XOR);
            cover(cfg_locked && !warm_rst_n && cfg_row_policy == 2'd1 && cfg_idle_timeout == 12'd32);
            cover(cfg_locked && !warm_rst_n && cfg_wr_hi_wm == 4'd2 && cfg_idle_drain_en == 1'b1);
            cover(cfg_locked && !warm_rst_n && cfg_w2r_fwd_en == 1'b1);
            cover(cfg_locked && !warm_rst_n && cfg_ref_mode_pb == 1'b1 && cfg_trfcpb == 12'd96);
            cover(err_status[0] == 1'b1);
            cover(warm_rst_n && psel && penable && pwrite && paddr == `CSR_ERR_STATUS && pwdata[1] && hw_err_axi_unsup_wr);
        end
    end
endmodule
