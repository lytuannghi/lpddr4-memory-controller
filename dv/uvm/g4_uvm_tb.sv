// Gate G2a — Passive Monitor-Based UVM 1.2 + SVA + Covergroup + 4-State Testbench (Questa 2025.2)
// Upgrades per Codex pre-Questa review:
//   - Driver drives strictly on @(negedge vif.clk)
//   - Passive monitor checks 4-state $isunknown() BEFORE casting to bit, payload stability
//     during REAL RVALID && !RREADY and BVALID && !BREADY stalls (counted explicitly!),
//     BID/RID/RLAST/BRESP/RRESP, and reconstructs full 64 B requests
//   - Scoreboard resolves RAW/WAR/WAW in EXACT AW/AR handshake order (even when AR arrives
//     after AW(A) and BEFORE W7!), checks pending==0, aw_q==0, partial W/R beat==0,
//     exact expected pass count, and UVM_ERROR/UVM_FATAL count == 0
//   - Watchdog fatals cleanly on hang (never silent timeout!)
//   - Concurrent SVA + Procedural DFI checks tracked & reported separately
`timescale 1ns/1ps

import uvm_pkg::*;
`include "uvm_macros.svh"
`include "lpddr4_mc_defs.vh"

interface g2a_if(input logic clk);
    logic        por_rst_n, warm_rst_n;
    logic        psel, penable, pwrite;
    logic [11:0] paddr;
    logic [31:0] pwdata, prdata;
    logic        pready, pslverr;

    logic [3:0]  awid, bid, arid, rid;
    logic [31:0] awaddr, araddr;
    logic [7:0]  awlen, arlen;
    logic [2:0]  awsize, arsize;
    logic [1:0]  awburst, arburst, bresp, rresp;
    logic        awvalid, awready, wlast, wvalid, wready, bvalid, bready;
    logic        arvalid, arready, rlast, rvalid, rready;
    logic [63:0] wdata, rdata;
    logic [7:0]  wstrb;

    logic        dfi_cmd_valid, dfi_wrdata_en, dfi_rddata_valid;
    logic [2:0]  dfi_cmd, dfi_bank;
    logic [14:0] dfi_row;
    logic [5:0]  dfi_col;
    logic [63:0] dfi_wrdata, dfi_rddata;
    logic [7:0]  dfi_wrdata_strb;
    logic [31:0] dram_proto_err, sva_fail_cnt, proc_fail_cnt;
    logic [31:0] cov_act_cnt, cov_wr_cnt, cov_rd_cnt, cov_refab_cnt, cov_refpb_cnt;
endinterface

typedef enum bit [2:0] {
    OBS_AW_META = 3'd0,
    OBS_WR_DATA = 3'd1,
    OBS_B_RSP   = 3'd2,
    OBS_RD_REQ  = 3'd3,
    OBS_R_RSP   = 3'd4,
    OBS_B_FIRST = 3'd5
} obs_kind_e;

class g2a_obs_item extends uvm_sequence_item;
    obs_kind_e  kind;
    bit [3:0]   id;
    bit [29:0]  addr;
    bit [63:0]  data_beats[8];
    bit [7:0]   strb_beats[8];
    bit [1:0]   resp;
    int         cyc;
    `uvm_object_utils(g2a_obs_item)
    function new(string name = "g2a_obs_item"); super.new(name); endfunction
endclass

class g2a_tx extends uvm_sequence_item;
    rand bit        is_write;
    rand bit [3:0]  id;
    rand bit [29:0] addr;
    rand bit [63:0] data_beats[8];
    rand bit [7:0]  strb_beats[8];
    `uvm_object_utils(g2a_tx)
    function new(string name = "g2a_tx"); super.new(name); endfunction
    constraint c_align {
        addr[5:0] == 6'b0;
        addr[11:6] inside {[0:3]};
        addr[14:12] inside {[0:7]};
        addr[29:15] inside {15'd0, 15'd1};
    }
endclass

class g2a_monitor extends uvm_monitor;
    `uvm_component_utils(g2a_monitor)
    virtual g2a_if vif;
    uvm_analysis_port #(g2a_obs_item) ap;

    int mon_err_cnt  = 0;
    int refab_seen   = 0;
    int refpb_seen   = 0;
    int r_stall_cyc  = 0;
    int b_stall_cyc  = 0;
    int cyc_cnt      = 0;
    bit bvalid_first_seen = 0;

    typedef struct { bit [3:0] id; bit [29:0] addr; } aw_meta_t;
    aw_meta_t  aw_q[$];
    bit [63:0] w_data_cur[8];
    bit [7:0]  w_strb_cur[8];
    int        w_beat_idx = 0;

    bit [63:0] r_data_cur[8];
    bit [3:0]  r_id_cur;
    bit [1:0]  r_resp_cur;
    int        r_beat_idx = 0;

    logic        prev_bvalid = 0, prev_rvalid = 0, prev_rlast = 0;
    logic [3:0]  prev_bid = 0, prev_rid = 0;
    logic [1:0]  prev_bresp = 0, prev_rresp = 0;
    logic [63:0] prev_rdata = 0;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        ap = new("ap", this);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual g2a_if)::get(this, "", "vif", vif))
            `uvm_fatal("NOVIF", "Missing g2a_if in monitor")
    endfunction

    task run_phase(uvm_phase phase);
        forever begin
            @(posedge vif.clk);
            cyc_cnt++;
            if (vif.por_rst_n !== 1'b1 || vif.warm_rst_n !== 1'b1) begin
                aw_q.delete();
                w_beat_idx = 0;
                r_beat_idx = 0;
                prev_bvalid = 0;
                prev_rvalid = 0;
                bvalid_first_seen = 0;
                continue;
            end

            // 4-state X/Z checks on active control/handshake signals BEFORE casting to bit
            if ($isunknown(vif.awvalid) || $isunknown(vif.awready) ||
                $isunknown(vif.wvalid)  || $isunknown(vif.wready)  ||
                $isunknown(vif.bvalid)  || $isunknown(vif.bready)  ||
                $isunknown(vif.arvalid) || $isunknown(vif.arready) ||
                $isunknown(vif.rvalid)  || $isunknown(vif.rready)) begin
                mon_err_cnt++;
                `uvm_error("X_CTRL", "Unknown X/Z detected on AXI control/handshake pin")
            end

            // Count REAL stalls (valid==1 && ready==0) and check payload stability
            if (vif.bvalid === 1'b1 && vif.bready === 1'b0) b_stall_cyc++;
            if (vif.rvalid === 1'b1 && vif.rready === 1'b0) r_stall_cyc++;

            if (prev_bvalid && (vif.bvalid !== 1'b1 || vif.bid !== prev_bid || vif.bresp !== prev_bresp)) begin
                mon_err_cnt++;
                `uvm_error("B_STAB", "B payload changed while BVALID && !BREADY")
            end
            if (prev_rvalid && (vif.rvalid !== 1'b1 || vif.rid !== prev_rid ||
                                vif.rresp !== prev_rresp || vif.rdata !== prev_rdata || vif.rlast !== prev_rlast)) begin
                mon_err_cnt++;
                `uvm_error("R_STAB", "R payload changed while RVALID && !RREADY")
            end
            prev_bvalid = (vif.bvalid === 1'b1) && (vif.bready === 1'b0);
            prev_bid    = vif.bid;
            prev_bresp  = vif.bresp;
            prev_rvalid = (vif.rvalid === 1'b1) && (vif.rready === 1'b0);
            prev_rid    = vif.rid;
            prev_rresp  = vif.rresp;
            prev_rdata  = vif.rdata;
            prev_rlast  = vif.rlast;

            if (vif.dfi_cmd_valid === 1'b1 && vif.dfi_cmd === `DFI_CMD_REFAB)
                refab_seen++;
            if (vif.dfi_cmd_valid === 1'b1 && vif.dfi_cmd === `DFI_CMD_REFPB)
                refpb_seen++;

            // Observe AW handshake immediately (for AW-order RAW dependency resolution!)
            if (vif.awvalid === 1'b1 && vif.awready === 1'b1) begin
                if ($isunknown(vif.awid) || $isunknown(vif.awaddr)) begin
                    mon_err_cnt++;
                    `uvm_error("X_AW", "Unknown X/Z on AW payload")
                end else begin
                    aw_meta_t m;
                    g2a_obs_item item = g2a_obs_item::type_id::create("obs_aw");
                    m.id   = vif.awid;
                    m.addr = vif.awaddr[29:0];
                    aw_q.push_back(m);
                    item.kind = OBS_AW_META;
                    item.id   = m.id;
                    item.addr = m.addr;
                    ap.write(item);
                end
            end

            // Observe W handshake (reconstruct 8-beat burst, emit OBS_WR_DATA on beat 7)
            if (vif.wvalid === 1'b1 && vif.wready === 1'b1) begin
                if ($isunknown(vif.wdata) || $isunknown(vif.wstrb) || $isunknown(vif.wlast)) begin
                    mon_err_cnt++;
                    `uvm_error("X_W", "Unknown X/Z on W payload")
                end else begin
                    w_data_cur[w_beat_idx] = vif.wdata;
                    w_strb_cur[w_beat_idx] = vif.wstrb;
                    if (w_beat_idx == 7) begin
                        if (vif.wlast !== 1'b1) begin
                            mon_err_cnt++;
                            `uvm_error("WLAST_ERR", "Expected WLAST=1 on beat 7")
                        end
                        if (aw_q.size() == 0) begin
                            mon_err_cnt++;
                            `uvm_error("W_ORPHAN", "Observed W burst with empty AW queue")
                        end else begin
                            aw_meta_t m = aw_q.pop_front();
                            g2a_obs_item item = g2a_obs_item::type_id::create("obs_wr");
                            item.kind = OBS_WR_DATA;
                            item.id   = m.id;
                            item.addr = m.addr;
                            item.cyc  = cyc_cnt;
                            for (int i = 0; i < 8; i++) begin
                                item.data_beats[i] = w_data_cur[i];
                                item.strb_beats[i] = w_strb_cur[i];
                            end
                            ap.write(item);
                        end
                        w_beat_idx = 0;
                    end else begin
                        if (vif.wlast !== 1'b0) begin
                            mon_err_cnt++;
                            `uvm_error("WLAST_EARLY", $sformatf("WLAST=1 early at beat %0d", w_beat_idx))
                        end
                        w_beat_idx++;
                    end
                end
            end

            // Detect FIRST BVALID assertion (independent of BREADY stall, catches same-cycle W7+BVALID!)
            if (vif.bvalid === 1'b1 && !bvalid_first_seen) begin
                bvalid_first_seen = 1'b1;
                if ($isunknown(vif.bid) || $isunknown(vif.bresp)) begin
                    mon_err_cnt++;
                    `uvm_error("X_B", "Unknown X/Z on first BVALID payload")
                end else begin
                    g2a_obs_item bf = g2a_obs_item::type_id::create("obs_b_first");
                    bf.kind = OBS_B_FIRST;
                    bf.id   = vif.bid;
                    bf.resp = vif.bresp;
                    bf.cyc  = cyc_cnt;
                    ap.write(bf);
                end
            end

            // Observe B handshake
            if (vif.bvalid === 1'b1 && vif.bready === 1'b1) begin
                bvalid_first_seen = 1'b0;
                if ($isunknown(vif.bid) || $isunknown(vif.bresp)) begin
                    mon_err_cnt++;
                    `uvm_error("X_B", "Unknown X/Z on B payload")
                end else begin
                    g2a_obs_item item = g2a_obs_item::type_id::create("obs_b");
                    item.kind = OBS_B_RSP;
                    item.id   = vif.bid;
                    item.resp = vif.bresp;
                    item.cyc  = cyc_cnt;
                    ap.write(item);
                end
            end

            // Observe AR handshake
            if (vif.arvalid === 1'b1 && vif.arready === 1'b1) begin
                if ($isunknown(vif.arid) || $isunknown(vif.araddr)) begin
                    mon_err_cnt++;
                    `uvm_error("X_AR", "Unknown X/Z on AR payload")
                end else begin
                    g2a_obs_item item = g2a_obs_item::type_id::create("obs_ar");
                    item.kind = OBS_RD_REQ;
                    item.id   = vif.arid;
                    item.addr = vif.araddr[29:0];
                    ap.write(item);
                end
            end

            // Observe R handshake (reconstruct 8-beat burst, verify RLAST strictly on beat 7)
            if (vif.rvalid === 1'b1 && vif.rready === 1'b1) begin
                if ($isunknown(vif.rid) || $isunknown(vif.rdata) || $isunknown(vif.rresp) || $isunknown(vif.rlast)) begin
                    mon_err_cnt++;
                    `uvm_error("X_R", "Unknown X/Z on R payload")
                end else begin
                    if (r_beat_idx == 0) begin
                        r_id_cur   = vif.rid;
                        r_resp_cur = vif.rresp;
                    end else if (vif.rid !== r_id_cur || vif.rresp !== r_resp_cur) begin
                        mon_err_cnt++;
                        `uvm_error("R_INTERLEAVE", "RID/RRESP changed mid-burst")
                    end
                    r_data_cur[r_beat_idx] = vif.rdata;
                    if (r_beat_idx == 7) begin
                        if (vif.rlast !== 1'b1) begin
                            mon_err_cnt++;
                            `uvm_error("RLAST_MISS", "RLAST!=1 on beat 7")
                        end
                        begin
                            g2a_obs_item item = g2a_obs_item::type_id::create("obs_r");
                            item.kind = OBS_R_RSP;
                            item.id   = r_id_cur;
                            item.resp = r_resp_cur;
                            for (int i = 0; i < 8; i++) item.data_beats[i] = r_data_cur[i];
                            ap.write(item);
                        end
                        r_beat_idx = 0;
                    end else begin
                        if (vif.rlast !== 1'b0) begin
                            mon_err_cnt++;
                            `uvm_error("RLAST_EARLY", $sformatf("RLAST=1 early at beat %0d", r_beat_idx))
                        end
                        r_beat_idx++;
                    end
                end
            end
        end
    endtask
endclass

// AW/AR order-exact scoreboard:
//   - An AW accepted before AR(A) creates a placeholder write record (w_ready=0).
//   - AR(A) snapshots its read dependency onto ALL prior pending AW placeholders for A;
//     it resolves expected read data strictly once those prior AWs deliver W7!
//   - Handles concurrent RAW (incl. missing-W AW!), WAR, and WAW deterministically!
class g2a_scoreboard extends uvm_scoreboard;
    `uvm_component_utils(g2a_scoreboard)
    uvm_analysis_imp #(g2a_obs_item, g2a_scoreboard) imp;

    typedef struct {
        bit [29:0] addr;
        bit        w_ready;
        int        w7_cyc;
        bit        b_first_ok;
        int        wr_seq;
        bit [63:0] data_beats[8];
        bit [7:0]  strb_beats[8];
    } exp_wr_t;

    typedef struct {
        bit [29:0] addr;
        bit        resolved;
        int        wait_wr_seq; // highest prior wr_seq to same addr
        bit [63:0] exp_beats[8];
    } exp_rd_t;

    bit [7:0]  mem_bytes [bit [29:0]];
    int        next_wr_seq = 1;
    int        committed_wr_seq = 0;
    exp_wr_t   aw_w_order [$];
    exp_wr_t   pend_wr   [bit [3:0]][$];
    exp_rd_t   pend_rd   [bit [3:0]][$];
    bit [3:0]  rd_id_order[$];
    exp_rd_t   rd_waiting[$];

    int sb_pass = 0, sb_mismatch = 0;
    int bin_wr = 0, bin_rd = 0, bin_b0_3 = 0, bin_b4_7 = 0;
    int bin_row0 = 0, bin_row1 = 0;
    bit [31:0] trace_hash = 32'h811C_9DC5;

    bit        cur_is_wr;
    bit [29:0] cur_addr;

    covergroup cg_axi;
        cp_dir  : coverpoint cur_is_wr { bins wr = {1}; bins rd = {0}; }
        cp_bank : coverpoint cur_addr[14:12] { bins b_lo = {[0:3]}; bins b_hi = {[4:7]}; }
        cp_row  : coverpoint cur_addr[15] { bins r0 = {0}; bins r1 = {1}; }
        cx_dir_bank : cross cp_dir, cp_bank;
    endgroup

    function new(string name, uvm_component parent);
        super.new(name, parent);
        imp = new("imp", this);
        cg_axi = new();
    endfunction

    function void mix_hash(bit [31:0] v);
        trace_hash = (trace_hash ^ v) * 32'h0100_0193;
    endfunction

    function void sample_cov(bit is_wr, bit [29:0] addr);
        cur_is_wr = is_wr;
        cur_addr  = addr;
        cg_axi.sample();
        if (is_wr) bin_wr++; else bin_rd++;
        if (addr[14:12] < 4) bin_b0_3++; else bin_b4_7++;
        if (addr[15] == 0) bin_row0++; else bin_row1++;
        mix_hash({is_wr, 1'b0, addr});
    endfunction

    function void snapshot_addr(bit [29:0] addr, output bit [63:0] beats[8]);
        for (int b = 0; b < 8; b++) begin
            bit [63:0] w = 64'd0;
            for (int k = 0; k < 8; k++)
                w[k*8 +: 8] = mem_bytes.exists(addr + b*8 + k) ? mem_bytes[addr + b*8 + k] : 8'h00;
            beats[b] = w;
        end
    endfunction

    function void resolve_waiting_reads();
        // Resolve reads waiting on newly committed AW(s) strictly in arrival order
        for (int i = 0; i < rd_waiting.size(); i++) begin
            if (!rd_waiting[i].resolved && committed_wr_seq >= rd_waiting[i].wait_wr_seq) begin
                snapshot_addr(rd_waiting[i].addr, rd_waiting[i].exp_beats);
                rd_waiting[i].resolved = 1;
            end
        end
        // Mirror resolved data into pend_rd? Simpler: resolve directly in pend_rd queues!
    endfunction

    function void write(g2a_obs_item item);
        case (item.kind)
            OBS_AW_META: begin
                exp_wr_t pw;
                pw.addr       = item.addr;
                pw.w_ready    = 0;
                pw.w7_cyc     = -1;
                pw.b_first_ok = 0;
                pw.wr_seq     = next_wr_seq++;
                aw_w_order.push_back(pw);
                pend_wr[item.id].push_back(pw);
                sample_cov(1, item.addr);
                mix_hash({3'd0, item.id, 2'd0, 23'd0});
            end
            OBS_WR_DATA: begin
                if (aw_w_order.size() == 0) begin
                    sb_mismatch++;
                    `uvm_error("WR_ORDER", "W data arrived with empty aw_w_order")
                end else begin
                    exp_wr_t pw = aw_w_order.pop_front();
                    for (int b = 0; b < 8; b++)
                        for (int k = 0; k < 8; k++)
                            if (item.strb_beats[b][k])
                                mem_bytes[pw.addr + b*8 + k] = item.data_beats[b][k*8 +: 8];
                    committed_wr_seq = pw.wr_seq;
                    // Mark matching pend_wr entry w_ready=1 with exact W7 cycle timestamp
                    foreach (pend_wr[wid]) begin
                        for (int j = 0; j < pend_wr[wid].size(); j++) begin
                            if (pend_wr[wid][j].wr_seq == pw.wr_seq) begin
                                pend_wr[wid][j].w_ready = 1;
                                pend_wr[wid][j].w7_cyc  = item.cyc;
                            end
                        end
                    end
                    // Resolve any pending reads whose wait_wr_seq <= committed_wr_seq
                    foreach (pend_rd[rid]) begin
                        for (int j = 0; j < pend_rd[rid].size(); j++) begin
                            if (!pend_rd[rid][j].resolved && committed_wr_seq >= pend_rd[rid][j].wait_wr_seq) begin
                                snapshot_addr(pend_rd[rid][j].addr, pend_rd[rid][j].exp_beats);
                                pend_rd[rid][j].resolved = 1;
                            end
                        end
                    end
                end
            end
            OBS_B_FIRST: begin
                if (!pend_wr.exists(item.id) || pend_wr[item.id].size() == 0) begin
                    sb_mismatch++;
                    `uvm_error("B_EARLY_UNEXP", $sformatf("First BVALID for unexpected BID=%0d at cyc=%0d", item.id, item.cyc))
                end else if (!pend_wr[item.id][0].w_ready || !(pend_wr[item.id][0].w7_cyc < item.cyc)) begin
                    sb_mismatch++;
                    `uvm_error("B_BEFORE_W7", $sformatf("Early BVALID BID=%0d at cyc=%0d (w_ready=%0d w7_cyc=%0d)!",
                               item.id, item.cyc, pend_wr[item.id][0].w_ready, pend_wr[item.id][0].w7_cyc))
                end else begin
                    pend_wr[item.id][0].b_first_ok = 1;
                    mix_hash({3'd5, item.id, item.resp, 23'd0});
                end
            end
            OBS_B_RSP: begin
                if (item.resp !== 2'b00) begin
                    sb_mismatch++;
                    `uvm_error("B_RESP_ERR", $sformatf("bid=%0d bresp=%0d", item.id, item.resp))
                end else if (!pend_wr.exists(item.id) || pend_wr[item.id].size() == 0) begin
                    sb_mismatch++;
                    `uvm_error("B_UNEXP", $sformatf("Unexpected BID=%0d", item.id))
                end else begin
                    exp_wr_t pw = pend_wr[item.id].pop_front();
                    if (!pw.w_ready || !pw.b_first_ok) begin
                        sb_mismatch++;
                        `uvm_error("B_BEFORE_W7", $sformatf("BID=%0d completed without valid W7 < first BVALID!", item.id))
                    end else begin
                        sb_pass++;
                        mix_hash({3'd2, item.id, item.resp, 23'd0});
                    end
                end
            end
            OBS_RD_REQ: begin
                exp_rd_t pr;
                int max_dep = 0;
                pr.addr = item.addr;
                // Check if any AW accepted earlier for same address still awaits W7
                for (int i = 0; i < aw_w_order.size(); i++) begin
                    if (aw_w_order[i].addr == item.addr && aw_w_order[i].wr_seq > max_dep)
                        max_dep = aw_w_order[i].wr_seq;
                end
                pr.wait_wr_seq = max_dep;
                if (max_dep == 0) begin
                    snapshot_addr(item.addr, pr.exp_beats);
                    pr.resolved = 1;
                end else begin
                    pr.resolved = 0;
                end
                pend_rd[item.id].push_back(pr);
                sample_cov(0, item.addr);
            end
            OBS_R_RSP: begin
                if (item.resp !== 2'b00) begin
                    sb_mismatch++;
                    `uvm_error("R_RESP_ERR", $sformatf("rid=%0d rresp=%0d", item.id, item.resp))
                end else if (!pend_rd.exists(item.id) || pend_rd[item.id].size() == 0) begin
                    sb_mismatch++;
                    `uvm_error("R_UNEXP", $sformatf("Unexpected RID=%0d", item.id))
                end else begin
                    exp_rd_t pr = pend_rd[item.id].pop_front();
                    if (!pr.resolved) begin
                        sb_mismatch++;
                        `uvm_error("RAW_EARLY", $sformatf("RD rid=%0d addr=0x%08h returned BEFORE prior AW W7!", item.id, pr.addr))
                    end else begin
                        bit ok = 1;
                        for (int b = 0; b < 8; b++) begin
                            if (item.data_beats[b] !== pr.exp_beats[b]) begin
                                ok = 0;
                                `uvm_error("SB_MISMATCH", $sformatf("rid=%0d addr=0x%08h beat=%0d got=0x%016h exp=0x%016h",
                                           item.id, pr.addr, b, item.data_beats[b], pr.exp_beats[b]))
                            end
                        end
                        if (ok) sb_pass++; else sb_mismatch++;
                    end
                end
            end
        endcase
    endfunction

    function int pending_count();
        int cnt = aw_w_order.size();
        foreach (pend_wr[id]) cnt += pend_wr[id].size();
        foreach (pend_rd[id]) cnt += pend_rd[id].size();
        return cnt;
    endfunction
endclass

class g2a_env extends uvm_env;
    `uvm_component_utils(g2a_env)
    g2a_monitor    mon;
    g2a_scoreboard sb;
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        mon = g2a_monitor::type_id::create("mon", this);
        sb  = g2a_scoreboard::type_id::create("sb", this);
    endfunction
    function void connect_phase(uvm_phase phase);
        mon.ap.connect(sb.imp);
    endfunction
endclass

class g2a_test extends uvm_test;
    `uvm_component_utils(g2a_test)
    g2a_env env;
    virtual g2a_if vif;

    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        env = g2a_env::type_id::create("env", this);
        if (!uvm_config_db#(virtual g2a_if)::get(this, "", "vif", vif))
            `uvm_fatal("NOVIF", "Missing g2a_if")
    endfunction

    task apb_wr(bit [11:0] addr, bit [31:0] data);
        @(negedge vif.clk);
        vif.psel = 1; vif.penable = 0; vif.pwrite = 1; vif.paddr = addr; vif.pwdata = data;
        @(negedge vif.clk);
        vif.penable = 1;
        @(negedge vif.clk);
        vif.psel = 0; vif.penable = 0; vif.pwrite = 0;
    endtask

    task apb_rd(input bit [11:0] addr, output bit [31:0] data);
        @(negedge vif.clk);
        vif.psel = 1; vif.penable = 0; vif.pwrite = 0; vif.paddr = addr; vif.pwdata = 32'd0;
        @(negedge vif.clk);
        vif.penable = 1;
        @(posedge vif.clk);
        data = vif.prdata;
        @(negedge vif.clk);
        vif.psel = 0; vif.penable = 0;
    endtask

    task drive_aw_only(bit [29:0] addr, bit [3:0] id);
        @(negedge vif.clk);
        vif.awid = id; vif.awaddr = {2'b00, addr}; vif.awlen = 7; vif.awsize = 3; vif.awburst = 1; vif.awvalid = 1;
        do @(posedge vif.clk); while (vif.awready !== 1'b1);
        @(negedge vif.clk);
        vif.awvalid = 0;
    endtask

    task drive_w_only(bit [63:0] d[8], bit [7:0] s[8]);
        for (int b = 0; b < 8; b++) begin
            @(negedge vif.clk);
            vif.wdata = d[b]; vif.wstrb = s[b]; vif.wlast = (b == 7); vif.wvalid = 1;
            do @(posedge vif.clk); while (vif.wready !== 1'b1);
        end
        @(negedge vif.clk);
        vif.wvalid = 0; vif.wlast = 0;
    endtask

    task drive_aw_w(bit [29:0] addr, bit [3:0] id, bit [63:0] d[8], bit [7:0] s[8]);
        drive_aw_only(addr, id);
        drive_w_only(d, s);
    endtask

    task drive_ar(bit [29:0] addr, bit [3:0] id);
        @(negedge vif.clk);
        vif.arid = id; vif.araddr = {2'b00, addr}; vif.arlen = 7; vif.arsize = 3; vif.arburst = 1; vif.arvalid = 1;
        do @(posedge vif.clk); while (vif.arready !== 1'b1);
        @(negedge vif.clk);
        vif.arvalid = 0;
    endtask

    task wait_drain(int max_cycles = 800);
        for (int c = 0; c < max_cycles; c++) begin
            if (env.sb.pending_count() == 0 && env.mon.aw_q.size() == 0 &&
                env.mon.w_beat_idx == 0 && env.mon.r_beat_idx == 0)
                return;
            @(posedge vif.clk);
        end
        `uvm_fatal("WATCHDOG", $sformatf("Drain timeout! pend=%0d aw_q=%0d w_b=%0d r_b=%0d",
                   env.sb.pending_count(), env.mon.aw_q.size(), env.mon.w_beat_idx, env.mon.r_beat_idx))
    endtask

    task run_phase(uvm_phase phase);
        bit [63:0] d[8];
        bit [7:0]  s[8];
        bit [29:0] addrs[12];
        bit [31:0] ip_ver, ctrl_rb, err_rb, refpb_cnt, w2r_fwd_cnt, wr_drain_cnt, idle_pre_cnt;
        int p1_refab = 0, p1_sva_fail = 0, p1_proc_fail = 0, p1_dram_err = 0;
        int expected_pass = 0;
        uvm_report_server rs;
        phase.raise_objection(this);

        vif.por_rst_n = 0; vif.warm_rst_n = 1;
        vif.psel = 0; vif.penable = 0; vif.pwrite = 0; vif.paddr = 0; vif.pwdata = 0;
        vif.awvalid = 0; vif.wvalid = 0; vif.bready = 1; vif.arvalid = 0; vif.rready = 1;
        repeat (5) @(negedge vif.clk);
        vif.por_rst_n = 1;
        repeat (28) @(negedge vif.clk);
        apb_rd(`CSR_VERSION, ip_ver);
        if (ip_ver !== 32'h0002_0004)
            `uvm_error("VER_ERR", $sformatf("Expected IP_VERSION=0x00020004 got=0x%08h", ip_ver))

        // Configure FR-FCFS, RoBaCo, short tREFI=240, tRFCab=24 to trigger REFab in UVM
        apb_wr(`CSR_ADDR_MAP_CFG, 32'd0);
        apb_wr(`CSR_REF_CFG, 32'h0018_00F0);
        apb_wr(`CSR_CTRL, 32'h0000_0043);
        @(negedge vif.clk);

        // 1) Directed RAW missing-W test: AW(A) accepted, AR(A) accepted BEFORE W7, then W7 delivered!
        for (int b = 0; b < 8; b++) begin d[b] = 64'hCAFE_0000_0000_0000 + b; s[b] = 8'hFF; end
        drive_aw_only(30'h0000_0000, 4'd1);
        drive_ar(30'h0000_0000, 4'd2);
        repeat (10) @(negedge vif.clk);
        drive_w_only(d, s);
        wait_drain();
        expected_pass += 2; // 1 WR + 1 RD

        // 2) Pipelined 12 writes across all 8 banks x 2 rows + REAL BVALID stall
        for (int i = 0; i < 12; i++) begin
            bit [2:0] bk = i[2:0];
            bit       rw = i[3];
            addrs[i] = {14'd0, rw, bk, 6'd0, 6'd0};
            for (int b = 0; b < 8; b++) begin
                d[b] = {$urandom(), $urandom()};
                s[b] = (i < 4) ? 8'hFF : $urandom_range(0, 255);
            end
            if (i == 0) begin
                @(negedge vif.clk); vif.bready = 0;
                drive_aw_w(addrs[i], i[3:0], d, s);
                // Wait until REAL BVALID==1, hold 6 cycles to test stability!
                do @(posedge vif.clk); while (vif.bvalid !== 1'b1);
                repeat (6) @(negedge vif.clk);
                vif.bready = 1;
            end else begin
                drive_aw_w(addrs[i], i[3:0], d, s);
            end
            expected_pass++;
            if ((i % 3) == 2) wait_drain();
        end
        wait_drain();

        // 3) Pipelined 12 reads + REAL RVALID stall (wait until RVALID==1, hold 6 cycles!)
        for (int i = 0; i < 12; i++) begin
            if (i == 0) begin
                @(negedge vif.clk); vif.rready = 0;
                drive_ar(addrs[i], (i + 4) & 4'hF);
                do @(posedge vif.clk); while (vif.rvalid !== 1'b1);
                repeat (6) @(negedge vif.clk);
                vif.rready = 1;
            end else begin
                drive_ar(addrs[i], (i + 4) & 4'hF);
            end
            expected_pass++;
            if ((i % 3) == 2) wait_drain();
        end
        wait_drain();

        // 4) 16 constrained-random ops (serialized per-tx for clean predictor coverage closure)
        for (int i = 0; i < 16; i++) begin
            g2a_tx tx = g2a_tx::type_id::create("tx");
            assert(tx.randomize());
            if (tx.is_write) drive_aw_w(tx.addr, tx.id, tx.data_beats, tx.strb_beats);
            else             drive_ar(tx.addr, tx.id);
            expected_pass++;
            wait_drain();
        end

        // Latch Phase 1-4 counters BEFORE POR reset (POR clears RTL/SVA/DRAM counters & DRAM memory)
        wait_drain();
        if (env.sb.pending_count() != 0)
            `uvm_error("POR_PEND", $sformatf("Pending transactions before POR: %0d", env.sb.pending_count()))
        @(negedge vif.clk);
        p1_refab     = vif.cov_refab_cnt;
        p1_sva_fail  = vif.sva_fail_cnt;
        p1_proc_fail = vif.proc_fail_cnt;
        p1_dram_err  = vif.dram_proto_err;

        // 5) v2.0 Integrated Phase: cold POR resets DRAM, so clear predictor mem_bytes too!
        vif.por_rst_n = 0;
        env.sb.mem_bytes.delete();
        repeat (5) @(negedge vif.clk);
        vif.por_rst_n = 1;
        repeat (28) @(negedge vif.clk);
        apb_wr(`CSR_ADDR_MAP_CFG, 32'd0);
        apb_wr(`CSR_POLICY_CFG_0, 32'd64);
        apb_wr(`CSR_POLICY_CFG_1, 32'h0008_3313); // hi=3, lo=1, idle_drain=1, w2r_fwd=1, cap=3, starve=8
        apb_wr(`CSR_REF_CFG,      32'h0018_05A0); // tREFI=1440 (tREFIpb=180 >= min_pb_period), tRFCab=24
        apb_wr(`CSR_REF_CFG_1,    32'h0010_0001); // ref_mode_pb=1, tRFCpb=16
        apb_wr(`CSR_CTRL,         32'h0000_0143); // lock=1, frfcfs=1, hit_cap=4, row_policy=1(TIMEOUT)
        apb_rd(`CSR_CTRL,       ctrl_rb);
        apb_rd(`CSR_ERR_STATUS, err_rb);
        if (ctrl_rb[0] !== 1'b1 || err_rb !== 32'd0)
            `uvm_error("LOCK_ERR", $sformatf("Phase 5 lock failed! ctrl=0x%08h err=0x%08h", ctrl_rb, err_rb))
        @(negedge vif.clk);

        // 5a) Directed overlapping W1 -> W2 -> R (W2R forwarding) while holding BREADY=0 so pool lines stay live
        @(negedge vif.clk); vif.bready = 0;
        for (int b = 0; b < 8; b++) begin d[b] = 64'h1111_2222_3333_4400 + b; s[b] = 8'hF0; end
        drive_aw_w(30'h0000_1000, 4'd1, d, s);
        for (int b = 0; b < 8; b++) begin d[b] = 64'hAAAA_BBBB_CCCC_DD00 + b; s[b] = 8'hAF; end // overlaps upper nibble [7:4]
        drive_aw_w(30'h0000_1000, 4'd2, d, s);
        drive_ar(30'h0000_1000, 4'd3); // full union (0xF0 | 0xAF = 0xFF) -> forwards newest-older-write per byte!
        @(negedge vif.clk); vif.bready = 1;
        wait_drain();
        expected_pass += 3;

        // 5b) Directed partial W -> R (safe fallback to DRAM)
        for (int b = 0; b < 8; b++) begin d[b] = 64'h5555_6666_7777_8800 + b; s[b] = 8'h0F; end
        drive_aw_w(30'h0000_2000, 4'd4, d, s);
        drive_ar(30'h0000_2000, 4'd5);
        wait_drain();
        expected_pass += 2;

        // 5c) 32 constrained-random ops under v2.0 (triggers multiple REFpb @ tREFIpb=180 + T=64 + WD)
        for (int i = 0; i < 32; i++) begin
            g2a_tx tx = g2a_tx::type_id::create("tx_v2");
            assert(tx.randomize());
            if (tx.is_write) drive_aw_w(tx.addr, tx.id, tx.data_beats, tx.strb_beats);
            else             drive_ar(tx.addr, tx.id);
            expected_pass++;
            wait_drain();
        end

        repeat (160) @(posedge vif.clk);
        apb_wr(`CSR_PERF_CTRL, 32'd1);
        apb_rd(`CSR_PERF_REFPB_CNT,    refpb_cnt);
        apb_rd(`CSR_PERF_W2R_FWD_CNT,  w2r_fwd_cnt);
        apb_rd(`CSR_PERF_WR_DRAIN_CNT, wr_drain_cnt);
        apb_rd(`CSR_PERF_IDLE_PRE_CNT, idle_pre_cnt);

        repeat (10) @(posedge vif.clk);
        rs = uvm_report_server::get_server();
        begin
            int pend = env.sb.pending_count();
            int uvm_errs = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
            int tot_sva_fail  = p1_sva_fail  + vif.sva_fail_cnt;
            int tot_proc_fail = p1_proc_fail + vif.proc_fail_cnt;
            int tot_dram_err  = p1_dram_err  + vif.dram_proto_err;
            int tot_refab     = p1_refab     + vif.cov_refab_cnt;
            $display("[G4_SUMMARY] ver=0x%08h sb_pass=%0d exp_pass=%0d sb_mismatch=%0d mon_err=%0d pending=%0d aw_q=%0d w_b=%0d r_b=%0d b_stall=%0d r_stall=%0d uvm_err=%0d sva_fail=%0d proc_fail=%0d dram_err=%0d cg_cov=%0.2f trace_hash=0x%08h",
                     ip_ver, env.sb.sb_pass, expected_pass, env.sb.sb_mismatch, env.mon.mon_err_cnt,
                     pend, env.mon.aw_q.size(), env.mon.w_beat_idx, env.mon.r_beat_idx,
                     env.mon.b_stall_cyc, env.mon.r_stall_cyc, uvm_errs,
                     tot_sva_fail, tot_proc_fail, tot_dram_err,
                     env.sb.cg_axi.get_coverage(), env.sb.trace_hash);
            $display("[G4_BINS] wr=%0d rd=%0d b0_3=%0d b4_7=%0d row0=%0d row1=%0d refab=%0d refpb=%0d cov_act=%0d cov_wr=%0d cov_rd=%0d cov_refab=%0d cov_refpb=%0d csr_refpb=%0d csr_fwd=%0d csr_wd=%0d csr_idle_pre=%0d",
                     env.sb.bin_wr, env.sb.bin_rd, env.sb.bin_b0_3, env.sb.bin_b4_7,
                     env.sb.bin_row0, env.sb.bin_row1, env.mon.refab_seen, env.mon.refpb_seen,
                     vif.cov_act_cnt, vif.cov_wr_cnt, vif.cov_rd_cnt, tot_refab, vif.cov_refpb_cnt,
                     refpb_cnt, w2r_fwd_cnt, wr_drain_cnt, idle_pre_cnt);
            if (ip_ver == 32'h0002_0004 &&
                env.sb.sb_pass == expected_pass && env.sb.sb_mismatch == 0 &&
                env.mon.mon_err_cnt == 0 && pend == 0 && env.mon.aw_q.size() == 0 &&
                env.mon.w_beat_idx == 0 && env.mon.r_beat_idx == 0 &&
                env.mon.b_stall_cyc > 0 && env.mon.r_stall_cyc > 0 &&
                uvm_errs == 0 && tot_sva_fail == 0 && tot_proc_fail == 0 &&
                tot_dram_err == 0 && tot_refab > 0 &&
                vif.cov_refpb_cnt > 0 && refpb_cnt > 0 && w2r_fwd_cnt > 0)
                $display("G4_UVM_PASS");
            else
                $display("G4_UVM_FAIL");
        end
        phase.drop_objection(this);
    endtask
endclass

module tb_g2a_uvm;
    logic clk = 0;
    always #5 clk = ~clk;

    g2a_if intf(clk);

    wire [3:0] dut_bid;
    wire [1:0] dut_bresp;
    wire       dut_bvalid;

    lpddr4_mc_top #(.POOL_LINES(4), .CQ_DEPTH(4)) u_dut (
        .clk(clk), .por_rst_n(intf.por_rst_n), .warm_rst_n(intf.warm_rst_n),
        .psel(intf.psel), .penable(intf.penable), .pwrite(intf.pwrite),
        .paddr(intf.paddr), .pwdata(intf.pwdata), .prdata(intf.prdata),
        .pready(intf.pready), .pslverr(intf.pslverr),
        .s_axi_awid(intf.awid), .s_axi_awaddr(intf.awaddr), .s_axi_awlen(intf.awlen),
        .s_axi_awsize(intf.awsize), .s_axi_awburst(intf.awburst),
        .s_axi_awvalid(intf.awvalid), .s_axi_awready(intf.awready),
        .s_axi_wdata(intf.wdata), .s_axi_wstrb(intf.wstrb), .s_axi_wlast(intf.wlast),
        .s_axi_wvalid(intf.wvalid), .s_axi_wready(intf.wready),
        .s_axi_bid(dut_bid), .s_axi_bresp(dut_bresp), .s_axi_bvalid(dut_bvalid), .s_axi_bready(intf.bready),
        .s_axi_arid(intf.arid), .s_axi_araddr(intf.araddr), .s_axi_arlen(intf.arlen),
        .s_axi_arsize(intf.arsize), .s_axi_arburst(intf.arburst),
        .s_axi_arvalid(intf.arvalid), .s_axi_arready(intf.arready),
        .s_axi_rid(intf.rid), .s_axi_rdata(intf.rdata), .s_axi_rresp(intf.rresp),
        .s_axi_rlast(intf.rlast), .s_axi_rvalid(intf.rvalid), .s_axi_rready(intf.rready),
        .dfi_cmd_valid(intf.dfi_cmd_valid), .dfi_cmd(intf.dfi_cmd),
        .dfi_bank(intf.dfi_bank), .dfi_row(intf.dfi_row), .dfi_col(intf.dfi_col),
        .dfi_wrdata_en(intf.dfi_wrdata_en), .dfi_wrdata(intf.dfi_wrdata),
        .dfi_wrdata_strb(intf.dfi_wrdata_strb),
        .dfi_rddata_valid(intf.dfi_rddata_valid), .dfi_rddata(intf.dfi_rddata)
    );

`ifdef INJECT_EARLY_BVALID
    wire inj_early_b = (intf.wvalid === 1'b1) && (intf.wready === 1'b1) && (intf.wlast === 1'b1) && (intf.bready === 1'b0);
    assign intf.bvalid = dut_bvalid | inj_early_b;
    assign intf.bid    = inj_early_b ? 4'd0 : dut_bid;
    assign intf.bresp  = inj_early_b ? 2'b00 : dut_bresp;
`else
    assign intf.bvalid = dut_bvalid;
    assign intf.bid    = dut_bid;
    assign intf.bresp  = dut_bresp;
`endif

    lpddr4_dram_model #(.MAX_LINES(4096), .RL_CFG(20)) u_dram (
        .clk(clk), .rst_n(intf.por_rst_n), .warm_rst_n(intf.warm_rst_n),
        .dfi_cmd_valid(intf.dfi_cmd_valid), .dfi_cmd(intf.dfi_cmd),
        .dfi_bank(intf.dfi_bank), .dfi_row(intf.dfi_row), .dfi_col(intf.dfi_col),
        .dfi_wrdata_en(intf.dfi_wrdata_en), .dfi_wrdata(intf.dfi_wrdata),
        .dfi_wrdata_strb(intf.dfi_wrdata_strb),
        .dfi_rddata_valid(intf.dfi_rddata_valid), .dfi_rddata(intf.dfi_rddata),
        .proto_err_cnt(intf.dram_proto_err)
    );

`ifdef INJECT_SVA_FAIL
    wire sva_cmd_v = intf.dfi_cmd_valid;
    wire [2:0] sva_cmd = `DFI_CMD_NOP;
`else
    wire sva_cmd_v = intf.dfi_cmd_valid;
    wire [2:0] sva_cmd = intf.dfi_cmd;
`endif

    lpddr4_dfi_sva #(.P_TRFCAB(24), .P_TRFCPB(16)) u_sva (
        .clk(clk), .rst_n(intf.por_rst_n & intf.warm_rst_n),
        .dfi_cmd_valid(sva_cmd_v), .dfi_cmd(sva_cmd),
        .dfi_bank(intf.dfi_bank), .dfi_row(intf.dfi_row), .dfi_col(intf.dfi_col),
        .dfi_wrdata_en(intf.dfi_wrdata_en), .dfi_rddata_valid(intf.dfi_rddata_valid),
        .sva_fail_cnt(intf.sva_fail_cnt), .proc_fail_cnt(intf.proc_fail_cnt),
        .cov_act_cnt(intf.cov_act_cnt), .cov_wr_cnt(intf.cov_wr_cnt),
        .cov_rd_cnt(intf.cov_rd_cnt), .cov_refab_cnt(intf.cov_refab_cnt),
        .cov_refpb_cnt(intf.cov_refpb_cnt)
    );

    initial begin
        uvm_config_db#(virtual g2a_if)::set(null, "*", "vif", intf);
        run_test("g2a_test");
    end
endmodule
