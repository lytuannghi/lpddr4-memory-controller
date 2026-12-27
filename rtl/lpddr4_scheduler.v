// Multi-Bank Scheduler for v1.0 (G2a)
// - Priority: Init PREA > REFab/PREA > CAS (RD/WR) > ACT > PRE
// - Supports FCFS (global oldest eligible) and FR-FCFS (row-hit priority + intra-bank hit_cap fairness + 8-bank RR)
// - Single pre-ACT hit/miss/empty classification per transaction (never double-counted or misclassified)
`include "lpddr4_mc_defs.vh"

module lpddr4_scheduler #(
    parameter POOL_LINES = 4,
    parameter CQ_DEPTH   = 2,
    parameter SLOT_W     = 2
) (
    input  wire                        clk,
    input  wire                        rst_n,

    // Init sequence
    input  wire                        init_req_prea,

    // Mode configuration
    input  wire                        cfg_sched_frfcfs,
    input  wire [3:0]                  cfg_hit_cap,
    input  wire [1:0]                  cfg_row_policy,
    input  wire [11:0]                 cfg_idle_timeout,

    // Refresh interface
    input  wire                        ref_quiesce,
    input  wire                        ref_req_prea,
    input  wire                        ref_req_refab,

    // Timing guard legality & bank state
    input  wire [7:0]                  bank_open,
    input  wire [8*15-1:0]             bank_row_flat,
    input  wire [7:0]                  can_act,
    input  wire [7:0]                  can_pre,
    input  wire [7:0]                  can_rd,
    input  wire [7:0]                  can_wr,
    input  wire                        dfi_wr_fifo_room,
    input  wire                        dfi_rd_fifo_room,

    // Pool descriptor inputs
    input  wire [POOL_LINES-1:0]       slot_valid,
    input  wire [POOL_LINES-1:0]       slot_is_wr,
    input  wire [POOL_LINES-1:0]       slot_wdata_ready,
    input  wire [POOL_LINES-1:0]       slot_issued,
    input  wire [POOL_LINES-1:0]       slot_done,
    input  wire [POOL_LINES-1:0]       slot_classified,
    input  wire [POOL_LINES-1:0]       slot_hazard_blk,
    input  wire [POOL_LINES*15-1:0]    slot_row_flat,
    input  wire [POOL_LINES*3-1:0]     slot_bank_flat,
    input  wire [POOL_LINES*6-1:0]     slot_col_flat,
    input  wire [POOL_LINES*POOL_LINES-1:0] age_flat,

    // Per-bank queue inputs
    input  wire [8*CQ_DEPTH-1:0]       bq_valid_flat,
    input  wire [8*CQ_DEPTH*SLOT_W-1:0] bq_slot_flat,

    // Single registered cmd_fire output truth (1-stage pipeline breaks scheduler->DFI/guard path!)
    output reg                         cmd_fire,
    output reg  [2:0]                  cmd_type,
    output reg  [2:0]                  cmd_bank,
    output reg  [14:0]                 cmd_row,
    output reg  [5:0]                  cmd_col,
    output reg  [SLOT_W-1:0]           cmd_slot,

    // Pool & queue feedback (aligned with registered cmd_fire)
    output reg                         cas_deq_fire,
    output reg                         classify_fire,
    output reg  [SLOT_W-1:0]           classify_slot,

    // Pre-ACT performance event pulses (aligned with registered cmd_fire)
    output reg                         perf_ev_row_hit,
    output reg                         perf_ev_row_miss,
    output reg                         perf_ev_row_empty,
    output reg                         perf_ev_idle_pre
);
    // Avoid unused warnings on CQ_DEPTH/bq_* if needed
    reg [2:0]  rr_ptr_q;
    reg [3:0]  hit_streak_q [0:7];
    reg [11:0] idle_cnt_q   [0:7];

    wire        idle_en         = (cfg_row_policy == `ROW_POLICY_TIMEOUT) && (cfg_idle_timeout != 12'd0);
    wire [11:0] eff_idle_thresh = (cfg_idle_timeout >= 12'd2) ? (cfg_idle_timeout - 12'd2) : 12'd0;

    // Helper unpack arrays
    wire [14:0] b_row [0:7];
    wire [14:0] s_row [0:POOL_LINES-1];
    wire [2:0]  s_bank[0:POOL_LINES-1];
    wire [5:0]  s_col [0:POOL_LINES-1];
    wire [POOL_LINES-1:0] age_m [0:POOL_LINES-1];

    genvar g;
    generate
        for (g = 0; g < 8; g = g + 1) begin : g_ub
            assign b_row[g] = bank_row_flat[g*15 +: 15];
        end
        for (g = 0; g < POOL_LINES; g = g + 1) begin : g_us
            assign s_row[g]  = slot_row_flat[g*15 +: 15];
            assign s_bank[g] = slot_bank_flat[g*3 +: 3];
            assign s_col[g]  = slot_col_flat[g*6 +: 6];
            assign age_m[g]  = age_flat[g*POOL_LINES +: POOL_LINES];
        end
    endgenerate

    // Per-bank candidate selection from bank_queue
    reg        bk_has_cand      [0:7];
    reg        bk_cand_hit      [0:7];
    reg        bk_cand_miss     [0:7];
    reg        bk_cand_emp      [0:7];
    reg        bk_has_ready_hit [0:7];
    reg [SLOT_W-1:0] bk_cand_slot [0:7];

    integer b, e, p, q, off, rp;
    reg [2:0] bi;
    reg [SLOT_W-1:0] ent_slot, cand_ent_slot, old_slot, hit_slot;
    reg found_old, found_hit, force_miss;
    reg [SLOT_W-1:0] cas_slot, act_slot, pre_slot;
    reg        cas_ok, act_ok, pre_ok, idle_pre_ok;
    reg [2:0]  cas_bank, act_bank, pre_bank, idle_pre_bank;
    reg        cas_is_wr;
    reg        act_is_emp;
    reg        sel_is_older;

    always @(*) begin
        e          = 0;
        rp         = 0;
        found_old  = 1'b0;
        found_hit  = 1'b0;
        old_slot   = {SLOT_W{1'b0}};
        hit_slot   = {SLOT_W{1'b0}};
        ent_slot   = {SLOT_W{1'b0}};
        force_miss = 1'b0;
        // Determine per-bank selected candidate (head oldest non-hazard, or hit unless hit_cap triggers)
        for (b = 0; b < 8; b = b + 1) begin
            bk_has_ready_hit[b] = 1'b0;
            for (rp = 0; rp < POOL_LINES; rp = rp + 1) begin
                if (slot_valid[rp] && !slot_issued[rp] && !slot_done[rp] &&
                    (!slot_is_wr[rp] || slot_wdata_ready[rp]) &&
                    bank_open[b] && (s_bank[rp] == b[2:0]) && (s_row[rp] == b_row[b])) begin
                    bk_has_ready_hit[b] = 1'b1;
                end
            end

            found_old = 1'b0;
            found_hit = 1'b0;
            old_slot  = {SLOT_W{1'b0}};
            hit_slot  = {SLOT_W{1'b0}};
            for (e = 0; e < CQ_DEPTH; e = e + 1) begin
                if (bq_valid_flat[b*CQ_DEPTH + e]) begin
                    ent_slot = bq_slot_flat[(b*CQ_DEPTH + e)*SLOT_W +: SLOT_W];
                    if (slot_valid[ent_slot] && !slot_issued[ent_slot] && !slot_done[ent_slot] && !slot_hazard_blk[ent_slot]) begin
                        if (!found_old) begin
                            found_old = 1'b1;
                            old_slot  = ent_slot;
                        end
                        if (cfg_sched_frfcfs && !found_hit && bank_open[b] && (s_row[ent_slot] == b_row[b])) begin
                            found_hit = 1'b1;
                            hit_slot  = ent_slot;
                        end
                    end
                end
            end

            // Intra-bank hit_cap fairness: if oldest candidate is a MISS and hit_streak >= cfg_hit_cap, pick miss!
            force_miss = (cfg_hit_cap != 4'd0) &&
                         (hit_streak_q[b] >= cfg_hit_cap) &&
                         found_old && bank_open[b] && (s_row[old_slot] != b_row[b]);

            bk_has_cand[b]  = found_old;
            bk_cand_hit[b]  = 1'b0;
            bk_cand_miss[b] = 1'b0;
            bk_cand_emp[b]  = 1'b0;
            bk_cand_slot[b] = old_slot;

            if (found_old) begin
                if (cfg_sched_frfcfs && found_hit && !force_miss) begin
                    bk_cand_slot[b] = hit_slot;
                    bk_cand_hit[b]  = 1'b1;
                end else if (!bank_open[b]) begin
                    bk_cand_emp[b]  = 1'b1;
                end else if (s_row[old_slot] == b_row[b]) begin
                    bk_cand_hit[b]  = 1'b1;
                end else begin
                    bk_cand_miss[b] = 1'b1;
                end
            end
        end
    end

    // Stage-1 combinational next-command candidates (gated by !cmd_fire)
    reg              nxt_cmd_fire;
    reg [2:0]        nxt_cmd_type;
    reg [2:0]        nxt_cmd_bank;
    reg [14:0]       nxt_cmd_row;
    reg [5:0]        nxt_cmd_col;
    reg [SLOT_W-1:0] nxt_cmd_slot;
    reg              nxt_cas_deq_fire;
    reg              nxt_classify_fire;
    reg [SLOT_W-1:0] nxt_classify_slot;
    reg              nxt_ev_hit;
    reg              nxt_ev_miss;
    reg              nxt_ev_empty;
    reg              nxt_ev_idle_pre;

    always @(*) begin
        // Default outputs (incl. all temp vars to guarantee zero Yosys proc_dlatch!)
        p                 = 0;
        q                 = 0;
        off               = 0;
        bi                = 3'd0;
        cand_ent_slot     = {SLOT_W{1'b0}};
        sel_is_older      = 1'b0;
        nxt_cmd_fire      = 1'b0;
        nxt_cmd_type      = `DFI_CMD_NOP;
        nxt_cmd_bank      = 3'd0;
        nxt_cmd_row       = 15'd0;
        nxt_cmd_col       = 6'd0;
        nxt_cmd_slot      = {SLOT_W{1'b0}};
        nxt_cas_deq_fire  = 1'b0;
        nxt_classify_fire = 1'b0;
        nxt_classify_slot = {SLOT_W{1'b0}};
        nxt_ev_hit        = 1'b0;
        nxt_ev_miss       = 1'b0;
        nxt_ev_empty      = 1'b0;
        nxt_ev_idle_pre   = 1'b0;

        // Collect best CAS / ACT / PRE / idle-timeout PRE candidate
        cas_ok = 1'b0; cas_bank = 3'd0; cas_slot = {SLOT_W{1'b0}}; cas_is_wr = 1'b0;
        act_ok = 1'b0; act_bank = 3'd0; act_slot = {SLOT_W{1'b0}}; act_is_emp = 1'b0;
        pre_ok = 1'b0; pre_bank = 3'd0; pre_slot = {SLOT_W{1'b0}};
        idle_pre_ok = 1'b0; idle_pre_bank = 3'd0;

        if (!cfg_sched_frfcfs) begin
            // FCFS: strictly oldest eligible entry across all banks
            for (p = 0; p < POOL_LINES; p = p + 1) begin
                // Check slot p is actually the selected candidate of its bank
                if (bk_has_cand[s_bank[p]] && (bk_cand_slot[s_bank[p]] == p[SLOT_W-1:0])) begin
                    sel_is_older = 1'b1;
                    for (q = 0; q < POOL_LINES; q = q + 1) begin
                        if ((p != q) && bk_has_cand[s_bank[q]] && (bk_cand_slot[s_bank[q]] == q[SLOT_W-1:0])) begin
                            if (age_m[q][p]) sel_is_older = 1'b0;
                        end
                    end
                    if (sel_is_older) begin
                        if (bk_cand_hit[s_bank[p]] && (slot_is_wr[p] ? (can_wr[s_bank[p]] && dfi_wr_fifo_room)
                                                                     : (can_rd[s_bank[p]] && dfi_rd_fifo_room))) begin
                            cas_ok    = 1'b1;
                            cas_bank  = s_bank[p];
                            cas_slot  = p[SLOT_W-1:0];
                            cas_is_wr = slot_is_wr[p];
                        end else if (bk_cand_emp[s_bank[p]] && can_act[s_bank[p]]) begin
                            act_ok     = 1'b1;
                            act_bank   = s_bank[p];
                            act_slot   = p[SLOT_W-1:0];
                            act_is_emp = 1'b1;
                        end else if (bk_cand_miss[s_bank[p]] && can_pre[s_bank[p]]) begin
                            pre_ok   = 1'b1;
                            pre_bank = s_bank[p];
                            pre_slot = p[SLOT_W-1:0];
                        end
                    end
                end
            end
        end else begin
            // FR-FCFS: round-robin across 8 banks for CAS, then ACT, then PRE
            for (off = 0; off < 8; off = off + 1) begin
                bi = rr_ptr_q + off[2:0];
                if (!cas_ok && bk_has_cand[bi] && bk_cand_hit[bi]) begin
                    cand_ent_slot = bk_cand_slot[bi];
                    if (slot_is_wr[cand_ent_slot] ? (can_wr[bi] && dfi_wr_fifo_room)
                                                  : (can_rd[bi] && dfi_rd_fifo_room)) begin
                        cas_ok    = 1'b1;
                        cas_bank  = bi[2:0];
                        cas_slot  = cand_ent_slot;
                        cas_is_wr = slot_is_wr[cand_ent_slot];
                    end
                end
                if (!act_ok && bk_has_cand[bi] && bk_cand_emp[bi] && can_act[bi]) begin
                    act_ok     = 1'b1;
                    act_bank   = bi[2:0];
                    act_slot   = bk_cand_slot[bi];
                    act_is_emp = 1'b1;
                end
                if (!pre_ok && bk_has_cand[bi] && bk_cand_miss[bi] && can_pre[bi]) begin
                    pre_ok   = 1'b1;
                    pre_bank = bi[2:0];
                    pre_slot = bk_cand_slot[bi];
                end
            end
        end

        // Round-robin idle-row timeout PRE candidate (lowest priority, never beats ready hit)
        for (off = 0; off < 8; off = off + 1) begin
            bi = rr_ptr_q + off[2:0];
            if (!idle_pre_ok && idle_en && bank_open[bi] && can_pre[bi] &&
                !bk_has_ready_hit[bi] && (idle_cnt_q[bi] >= eff_idle_thresh)) begin
                idle_pre_ok   = 1'b1;
                idle_pre_bank = bi[2:0];
            end
        end

        // Final strict priority mux: Init PREA > REFab/PREA > CAS > ACT > Demand Miss-PRE > Idle-Timeout PRE
        // Gated by !cmd_fire so registered command issue commits cleanly with zero duplicates!
        if (!cmd_fire) begin
            if (init_req_prea) begin
                nxt_cmd_fire = 1'b1;
                nxt_cmd_type = `DFI_CMD_PREA;
            end else if (ref_req_refab) begin
                nxt_cmd_fire = 1'b1;
                nxt_cmd_type = `DFI_CMD_REFAB;
            end else if (ref_req_prea) begin
                nxt_cmd_fire = 1'b1;
                nxt_cmd_type = `DFI_CMD_PREA;
            end else if (!ref_quiesce) begin
                if (cas_ok) begin
                    nxt_cmd_fire     = 1'b1;
                    nxt_cmd_type     = cas_is_wr ? `DFI_CMD_WR : `DFI_CMD_RD;
                    nxt_cmd_bank     = cas_bank;
                    nxt_cmd_row      = s_row[cas_slot];
                    nxt_cmd_col      = s_col[cas_slot];
                    nxt_cmd_slot     = cas_slot;
                    nxt_cas_deq_fire = 1'b1;
                    if (!slot_classified[cas_slot]) begin
                        nxt_classify_fire = 1'b1;
                        nxt_classify_slot = cas_slot;
                        nxt_ev_hit        = 1'b1;
                    end
                end else if (act_ok) begin
                    nxt_cmd_fire = 1'b1;
                    nxt_cmd_type = `DFI_CMD_ACT;
                    nxt_cmd_bank = act_bank;
                    nxt_cmd_row  = s_row[act_slot];
                    nxt_cmd_col  = s_col[act_slot];
                    nxt_cmd_slot = act_slot;
                    if (act_is_emp && !slot_classified[act_slot]) begin
                        nxt_classify_fire = 1'b1;
                        nxt_classify_slot = act_slot;
                        nxt_ev_empty      = 1'b1;
                    end
                end else if (pre_ok) begin
                    nxt_cmd_fire = 1'b1;
                    nxt_cmd_type = `DFI_CMD_PRE;
                    nxt_cmd_bank = pre_bank;
                    nxt_cmd_row  = s_row[pre_slot];
                    nxt_cmd_col  = s_col[pre_slot];
                    nxt_cmd_slot = pre_slot;
                    if (!slot_classified[pre_slot]) begin
                        nxt_classify_fire = 1'b1;
                        nxt_classify_slot = pre_slot;
                        nxt_ev_miss       = 1'b1;
                    end
                end else if (idle_pre_ok) begin
                    nxt_cmd_fire    = 1'b1;
                    nxt_cmd_type    = `DFI_CMD_PRE;
                    nxt_cmd_bank    = idle_pre_bank;
                    nxt_ev_idle_pre = 1'b1;
                end
            end
        end
    end

    integer hb;
    always @(posedge clk) begin
        if (!rst_n) begin
            rr_ptr_q          <= 3'd0;
            cmd_fire          <= 1'b0;
            cmd_type          <= `DFI_CMD_NOP;
            cmd_bank          <= 3'd0;
            cmd_row           <= 15'd0;
            cmd_col           <= 6'd0;
            cmd_slot          <= {SLOT_W{1'b0}};
            cas_deq_fire      <= 1'b0;
            classify_fire     <= 1'b0;
            classify_slot     <= {SLOT_W{1'b0}};
            perf_ev_row_hit   <= 1'b0;
            perf_ev_row_miss  <= 1'b0;
            perf_ev_row_empty <= 1'b0;
            perf_ev_idle_pre  <= 1'b0;
            for (hb = 0; hb < 8; hb = hb + 1) begin
                hit_streak_q[hb] <= 4'd0;
                idle_cnt_q[hb]   <= 12'd0;
            end
        end else begin
            // Stage-2 registered outputs (launch directly from FFs!)
            cmd_fire          <= nxt_cmd_fire;
            cmd_type          <= nxt_cmd_type;
            cmd_bank          <= nxt_cmd_bank;
            cmd_row           <= nxt_cmd_row;
            cmd_col           <= nxt_cmd_col;
            cmd_slot          <= nxt_cmd_slot;
            cas_deq_fire      <= nxt_cas_deq_fire;
            classify_fire     <= nxt_classify_fire;
            classify_slot     <= nxt_classify_slot;
            perf_ev_row_hit   <= nxt_ev_hit;
            perf_ev_row_miss  <= nxt_ev_miss;
            perf_ev_row_empty <= nxt_ev_empty;
            perf_ev_idle_pre  <= nxt_ev_idle_pre;

            // Per-bank idle timer anchored strictly on cmd_fire
            for (hb = 0; hb < 8; hb = hb + 1) begin
                if (cmd_fire && (cmd_type == `DFI_CMD_PREA)) begin
                    idle_cnt_q[hb] <= 12'd0;
                end else if (cmd_fire && (cmd_bank == hb[2:0]) &&
                             ((cmd_type == `DFI_CMD_ACT) || (cmd_type == `DFI_CMD_RD) ||
                              (cmd_type == `DFI_CMD_WR)  || (cmd_type == `DFI_CMD_PRE))) begin
                    idle_cnt_q[hb] <= 12'd0;
                end else if (!bank_open[hb]) begin
                    idle_cnt_q[hb] <= 12'd0;
                end else if (idle_cnt_q[hb] < 12'hFFF) begin
                    idle_cnt_q[hb] <= idle_cnt_q[hb] + 12'd1;
                end
            end

            if (cmd_fire) begin
                if ((cmd_type == `DFI_CMD_RD) || (cmd_type == `DFI_CMD_WR) ||
                    (cmd_type == `DFI_CMD_ACT) || (cmd_type == `DFI_CMD_PRE)) begin
                    rr_ptr_q <= cmd_bank + 3'd1;
                end
                if (cmd_type == `DFI_CMD_RD || cmd_type == `DFI_CMD_WR) begin
                    if (perf_ev_row_hit) begin
                        if (hit_streak_q[cmd_bank] < 4'd15)
                            hit_streak_q[cmd_bank] <= hit_streak_q[cmd_bank] + 4'd1;
                    end
                end else if (cmd_type == `DFI_CMD_PRE) begin
                    hit_streak_q[cmd_bank] <= 4'd0;
                end
            end
        end
    end
endmodule
