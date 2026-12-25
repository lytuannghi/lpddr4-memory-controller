// APB3 CSR block with cold/warm reset separation, atomic init-lock,
// warm-reset preservation of mapper/timing when locked, W1C priority on ERR_STATUS,
// and snapshot-capable performance counters.
`include "lpddr4_mc_defs.vh"

module lpddr4_apb_csr #(
    parameter [31:0] IP_VERSION = 32'h0001_0001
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
    input  wire        perf_ev_axi_stall,

    // Exported configuration
    output reg         cfg_locked,
    output reg         cfg_sched_frfcfs,
    output reg  [3:0]  cfg_hit_cap,
    output reg  [1:0]  cfg_row_policy,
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
        (paddr == `CSR_REF_CFG);

    wire sw_locked_wr_err = apb_wr && cfg_locked && is_locked_cfg_addr;
    wire sw_err_w1c       = apb_wr && (paddr == `CSR_ERR_STATUS);
    wire sw_perf_ctrl_wr  = apb_wr && (paddr == `CSR_PERF_CTRL);

    // Performance counters & snapshot registers
    reg        perf_snap_freeze;
    reg [31:0] cnt_cycles, cnt_rd, cnt_wr, cnt_hit, cnt_miss, cnt_empty, cnt_refab, cnt_stall;
    reg [31:0] snap_cycles, snap_rd, snap_wr, snap_hit, snap_miss, snap_empty, snap_refab, snap_stall;

    // Cold-reset-only configuration registers (preserved across warm_rst_n if cfg_locked==1)
    always @(posedge clk) begin
        if (!por_rst_n) begin
            cfg_locked       <= 1'b0;
            cfg_sched_frfcfs <= 1'b0;
            cfg_hit_cap      <= 4'd4;
            cfg_row_policy   <= 2'd0;
            cfg_addr_map_sel <= `MAP_ROBACO;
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
            cfg_trefi        <= `DEF_TREFI;
            cfg_trfcab       <= `DEF_TRFCAB;
            err_status       <= 4'b0000;
        end else if (!warm_rst_n && !cfg_locked) begin
            // If unlocked during warm reset, restore default config; keep err_status sticky
            cfg_sched_frfcfs <= 1'b0;
            cfg_hit_cap      <= 4'd4;
            cfg_row_policy   <= 2'd0;
            cfg_addr_map_sel <= `MAP_ROBACO;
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
            cfg_trefi        <= `DEF_TREFI;
            cfg_trfcab       <= `DEF_TRFCAB;
        end else begin
            // Config writes allowed strictly when unlocked (atomic lock on CTRL[0]=1)
            if (apb_wr && !cfg_locked) begin
                case (paddr)
                    `CSR_CTRL: begin
                        cfg_locked       <= pwdata[0];
                        cfg_sched_frfcfs <= pwdata[1];
                        cfg_hit_cap      <= pwdata[7:4];
                        cfg_row_policy   <= pwdata[9:8];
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
                    `CSR_REF_CFG: begin
                        cfg_trefi  <= pwdata[15:0];
                        cfg_trfcab <= pwdata[27:16];
                    end
                    default: ;
                endcase
            end

            // Sticky ERR_STATUS with strict W1C priority over same-cycle HW set
            err_status[0] <= (sw_err_w1c && pwdata[0]) ? 1'b0 : (err_status[0] | sw_locked_wr_err);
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
            cnt_stall        <= 32'd0;
            snap_cycles      <= 32'd0;
            snap_rd          <= 32'd0;
            snap_wr          <= 32'd0;
            snap_hit         <= 32'd0;
            snap_miss        <= 32'd0;
            snap_empty       <= 32'd0;
            snap_refab       <= 32'd0;
            snap_stall       <= 32'd0;
        end else if (sw_perf_ctrl_wr && pwdata[1]) begin
            cnt_cycles       <= 32'd0;
            cnt_rd           <= 32'd0;
            cnt_wr           <= 32'd0;
            cnt_hit          <= 32'd0;
            cnt_miss         <= 32'd0;
            cnt_empty        <= 32'd0;
            cnt_refab        <= 32'd0;
            cnt_stall        <= 32'd0;
            snap_cycles      <= 32'd0;
            snap_rd          <= 32'd0;
            snap_wr          <= 32'd0;
            snap_hit         <= 32'd0;
            snap_miss        <= 32'd0;
            snap_empty       <= 32'd0;
            snap_refab       <= 32'd0;
            snap_stall       <= 32'd0;
            perf_snap_freeze <= pwdata[0];
        end else begin
            cnt_cycles <= cnt_cycles + 32'd1;
            if (perf_ev_rd)        cnt_rd    <= cnt_rd + 32'd1;
            if (perf_ev_wr)        cnt_wr    <= cnt_wr + 32'd1;
            if (perf_ev_row_hit)   cnt_hit   <= cnt_hit + 32'd1;
            if (perf_ev_row_miss)  cnt_miss  <= cnt_miss + 32'd1;
            if (perf_ev_row_empty) cnt_empty <= cnt_empty + 32'd1;
            if (perf_ev_refab)     cnt_refab <= cnt_refab + 32'd1;
            if (perf_ev_axi_stall) cnt_stall <= cnt_stall + 32'd1;

            if (sw_perf_ctrl_wr) begin
                perf_snap_freeze <= pwdata[0];
                if (pwdata[0] && !perf_snap_freeze) begin
                    snap_cycles <= cnt_cycles;
                    snap_rd     <= cnt_rd;
                    snap_wr     <= cnt_wr;
                    snap_hit    <= cnt_hit;
                    snap_miss   <= cnt_miss;
                    snap_empty  <= cnt_empty;
                    snap_refab  <= cnt_refab;
                    snap_stall  <= cnt_stall;
                end
            end
        end
    end

    // APB read mux
    always @(*) begin
        prdata = 32'd0;
        case (paddr)
            `CSR_VERSION:        prdata = IP_VERSION;
            `CSR_CTRL:           prdata = {22'd0, cfg_row_policy, cfg_hit_cap, 2'd0, cfg_sched_frfcfs, cfg_locked};
            `CSR_ADDR_MAP_CFG:   prdata = {30'd0, cfg_addr_map_sel};
            `CSR_TIMING_CFG_0:   prdata = {cfg_trc, cfg_tras, cfg_trcd, cfg_trp};
            `CSR_TIMING_CFG_1:   prdata = {cfg_trtp, cfg_twr, cfg_wl, cfg_rl};
            `CSR_TIMING_CFG_2:   prdata = {cfg_tfaw, cfg_trrd, cfg_w2r, cfg_r2w};
            `CSR_TIMING_CFG_3:   prdata = {24'd0, cfg_tccd};
            `CSR_REF_CFG:        prdata = {4'd0, cfg_trfcab, cfg_trefi};
            `CSR_STATUS:         prdata = {28'd0, hw_refresh_busy, hw_busy, hw_idle, cfg_locked};
            `CSR_ERR_STATUS:     prdata = {28'd0, err_status};
            `CSR_PERF_CTRL:      prdata = {31'd0, perf_snap_freeze};
            `CSR_PERF_CYCLES:    prdata = perf_snap_freeze ? snap_cycles : cnt_cycles;
            `CSR_PERF_RD_CNT:    prdata = perf_snap_freeze ? snap_rd     : cnt_rd;
            `CSR_PERF_WR_CNT:    prdata = perf_snap_freeze ? snap_wr     : cnt_wr;
            `CSR_PERF_ROW_HIT:   prdata = perf_snap_freeze ? snap_hit    : cnt_hit;
            `CSR_PERF_ROW_MISS:  prdata = perf_snap_freeze ? snap_miss   : cnt_miss;
            `CSR_PERF_ROW_EMPTY: prdata = perf_snap_freeze ? snap_empty  : cnt_empty;
            `CSR_PERF_REFAB_CNT: prdata = perf_snap_freeze ? snap_refab  : cnt_refab;
            `CSR_PERF_AXI_STALL: prdata = perf_snap_freeze ? snap_stall  : cnt_stall;
            default:             prdata = 32'd0;
        endcase
    end
endmodule
