// Gate G8 (v2.1) — Reusable AXI4 UVM 1.2 Agent (Sequencer/Driver/Monitor/Config) + Independent Scoreboard
// Preserves all v2.0 directed & negative behaviors (INJECT_SVA_FAIL / INJECT_EARLY_BVALID, compile & runtime plusarg),
// supports active/passive agent mode, pipelined 1-4 outstanding, AW/W skew, B/R stalls, and global watchdog.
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

class axi4_agent_cfg extends uvm_object;
    uvm_active_passive_enum is_active = UVM_ACTIVE;
    int max_outstanding   = 4;
    bit enable_aw_w_skew  = 1'b1;
    bit enable_backpress  = 1'b1;
    `uvm_object_utils(axi4_agent_cfg)
    function new(string name = "axi4_agent_cfg"); super.new(name); endfunction
endclass

class axi4_seq_item extends uvm_sequence_item;
    rand bit        is_write;
    rand bit [3:0]  id;
    rand bit [29:0] addr;
    rand bit [63:0] data_beats[8];
    rand bit [7:0]  strb_beats[8];
    rand int        aw_w_skew;
    rand int        b_stall_cyc;
    rand int        r_stall_cyc;
    bit             raw_aw_only = 1'b0;
    bit             raw_w_only  = 1'b0;
    bit             hold_b_until_valid = 1'b0;
    bit             hold_r_until_valid = 1'b0;
    `uvm_object_utils(axi4_seq_item)
    function new(string name = "axi4_seq_item"); super.new(name); endfunction
    constraint c_align {
        addr[5:0] == 6'b0;
        addr[11:6] inside {[0:3]};
        addr[14:12] inside {[0:7]};
        addr[29:15] inside {15'd0, 15'd1};
        aw_w_skew   inside {[0:2]};
        b_stall_cyc inside {[0:4]};
        r_stall_cyc inside {[0:4]};
    }
endclass

class axi4_obs_item extends uvm_sequence_item;
    obs_kind_e  kind;
    bit [3:0]   id;
    bit [29:0]  addr;
    bit [63:0]  data_beats[8];
    bit [7:0]   strb_beats[8];
    bit [1:0]   resp;
    int         cyc;
    int         active_outst;
    bit         had_stall;
    `uvm_object_utils(axi4_obs_item)
    function new(string name = "axi4_obs_item"); super.new(name); endfunction
endclass

class axi4_sequencer extends uvm_sequencer #(axi4_seq_item);
    `uvm_component_utils(axi4_sequencer)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
endclass

class axi4_driver extends uvm_driver #(axi4_seq_item);
    `uvm_component_utils(axi4_driver)
    virtual g2a_if vif;
    axi4_agent_cfg cfg;
    bit            rand_backpress_en = 1'b0;

    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual g2a_if)::get(this, "", "vif", vif))
            `uvm_fatal("NOVIF", "axi4_driver missing g2a_if")
        if (!uvm_config_db#(axi4_agent_cfg)::get(this, "", "cfg", cfg))
            cfg = axi4_agent_cfg::type_id::create("cfg");
    endfunction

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

    task drive_ar(bit [29:0] addr, bit [3:0] id);
        @(negedge vif.clk);
        vif.arid = id; vif.araddr = {2'b00, addr}; vif.arlen = 7; vif.arsize = 3; vif.arburst = 1; vif.arvalid = 1;
        do @(posedge vif.clk); while (vif.arready !== 1'b1);
        @(negedge vif.clk);
        vif.arvalid = 0;
    endtask

    task backpressure_loop();
        int b_stall_run = 0;
        int r_stall_run = 0;
        forever begin
            @(negedge vif.clk);
            if (vif.por_rst_n !== 1'b1) begin
                b_stall_run = 0; r_stall_run = 0;
                continue;
            end
            if (cfg.enable_backpress && rand_backpress_en) begin
                if (b_stall_run >= 3 || $urandom_range(0, 2) != 0) begin
                    vif.bready = 1'b1;
                    b_stall_run = 0;
                end else begin
                    vif.bready = 1'b0;
                    b_stall_run++;
                end
                if (r_stall_run >= 3 || $urandom_range(0, 2) != 0) begin
                    vif.rready = 1'b1;
                    r_stall_run = 0;
                end else begin
                    vif.rready = 1'b0;
                    r_stall_run++;
                end
            end
        end
    endtask

    task run_phase(uvm_phase phase);
        axi4_seq_item req;
        fork
            backpressure_loop();
        join_none
        forever begin
            seq_item_port.get_next_item(req);
            if (req.raw_aw_only) begin
                drive_aw_only(req.addr, req.id);
            end else if (req.raw_w_only) begin
                drive_w_only(req.data_beats, req.strb_beats);
            end else if (req.is_write) begin
                if (req.hold_b_until_valid) begin
                    @(negedge vif.clk); vif.bready = 0;
                end
                drive_aw_only(req.addr, req.id);
                if (cfg.enable_aw_w_skew && req.aw_w_skew > 0)
                    repeat (req.aw_w_skew) @(negedge vif.clk);
                drive_w_only(req.data_beats, req.strb_beats);
                if (req.hold_b_until_valid) begin
                    do @(posedge vif.clk); while (vif.bvalid !== 1'b1);
                    repeat (6) @(negedge vif.clk);
                    vif.bready = 1;
                end
            end else begin
                if (req.hold_r_until_valid) begin
                    @(negedge vif.clk); vif.rready = 0;
                end
                drive_ar(req.addr, req.id);
                if (req.hold_r_until_valid) begin
                    do @(posedge vif.clk); while (vif.rvalid !== 1'b1);
                    repeat (6) @(negedge vif.clk);
                    vif.rready = 1;
                end
            end
            seq_item_port.item_done();
        end
    endtask
endclass

class axi4_monitor extends uvm_monitor;
    `uvm_component_utils(axi4_monitor)
    virtual g2a_if vif;
    axi4_agent_cfg cfg;
    uvm_analysis_port #(axi4_obs_item) ap;

    int mon_err_cnt  = 0;
    int refab_seen   = 0;
    int refpb_seen   = 0;
    int r_stall_cyc  = 0;
    int b_stall_cyc  = 0;
    int cyc_cnt      = 0;
    int active_outst = 0;
    int max_outst    = 0;
    bit g9_window_en = 1'b0;
    int g9_max_outst = 0;
    int g9_b_stall_cyc = 0;
    int g9_r_stall_cyc = 0;
    int g9_skew_cnt    = 0;
    int bin_skew_eq2   = 0;
    int bin_skew_gt2   = 0;
    bit bvalid_first_seen = 0;

    typedef struct { bit [3:0] id; bit [29:0] addr; int aw_cyc; } aw_meta_t;
    aw_meta_t  aw_q[$];
    bit [63:0] w_buf[8];
    bit [7:0]  s_buf[8];
    int        w_beat_idx = 0;

    bit        r_active = 0;
    bit        r_had_stall = 0;
    bit [3:0]  r_id_hold;
    bit [63:0] r_data_hold;
    bit [1:0]  r_resp_hold;
    bit        r_last_hold;
    bit [3:0]  r_id_cur;
    bit [1:0]  r_resp_cur;
    bit [63:0] r_buf[8];
    int        r_beat_idx = 0;

    bit        b_hold = 0;
    bit [3:0]  b_id_hold;
    bit [1:0]  b_resp_hold;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        ap = new("ap", this);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual g2a_if)::get(this, "", "vif", vif))
            `uvm_fatal("NOVIF", "axi4_monitor missing g2a_if")
        if (!uvm_config_db#(axi4_agent_cfg)::get(this, "", "cfg", cfg))
            cfg = axi4_agent_cfg::type_id::create("cfg");
    endfunction

    function void chk_unk(bit unk, string tag);
        if (unk) begin
            mon_err_cnt++;
            `uvm_error("X_VAL", $sformatf("%s unknown (X/Z) at cyc=%0d", tag, cyc_cnt))
        end
    endfunction

    task run_phase(uvm_phase phase);
        forever begin
            @(posedge vif.clk);
            cyc_cnt++;
            if (vif.por_rst_n !== 1'b1) begin
                aw_q.delete(); w_beat_idx = 0; r_beat_idx = 0;
                r_active = 0; r_had_stall = 0; b_hold = 0; bvalid_first_seen = 0;
                active_outst = 0;
                continue;
            end

            chk_unk($isunknown({vif.awvalid, vif.awready, vif.wvalid, vif.wready,
                                vif.bvalid, vif.bready, vif.arvalid, vif.arready,
                                vif.rvalid, vif.rready}), "AXI_CTRL");
            chk_unk($isunknown({vif.dfi_cmd_valid, vif.dfi_wrdata_en, vif.dfi_rddata_valid}), "DFI_CTRL");

            if (vif.dfi_cmd_valid === 1'b1) begin
                chk_unk($isunknown({vif.dfi_cmd, vif.dfi_bank}), "DFI_CMD");
                if (vif.dfi_cmd == `DFI_CMD_REFAB) refab_seen++;
                if (vif.dfi_cmd == `DFI_CMD_REFPB) refpb_seen++;
            end

            begin
                bit aw_hs = (vif.awvalid === 1'b1 && vif.awready === 1'b1);
                bit ar_hs = (vif.arvalid === 1'b1 && vif.arready === 1'b1);
                bit b_hs  = (vif.bvalid  === 1'b1 && vif.bready  === 1'b1);
                bit rl_hs = (vif.rvalid  === 1'b1 && vif.rready  === 1'b1 && vif.rlast === 1'b1);
                active_outst = active_outst + (aw_hs ? 1 : 0) + (ar_hs ? 1 : 0) - (b_hs ? 1 : 0) - (rl_hs ? 1 : 0);
                if (active_outst < 0 || active_outst > cfg.max_outstanding) begin
                    mon_err_cnt++;
                    `uvm_error("OUTST_RANGE", $sformatf("active_outst=%0d out of [0..%0d]", active_outst, cfg.max_outstanding))
                end
                if (active_outst > max_outst) max_outst = active_outst;
                if (g9_window_en && active_outst > g9_max_outst) g9_max_outst = active_outst;
            end

            if (vif.awvalid === 1'b1 && vif.awready === 1'b1) begin
                aw_meta_t m;
                axi4_obs_item item = axi4_obs_item::type_id::create("obs_aw");
                chk_unk($isunknown({vif.awid, vif.awaddr}), "AW_PAYLOAD");
                m.id = vif.awid; m.addr = vif.awaddr[29:0]; m.aw_cyc = cyc_cnt;
                aw_q.push_back(m);
                item.kind = OBS_AW_META; item.id = m.id; item.addr = m.addr; item.cyc = cyc_cnt;
                item.active_outst = active_outst;
                ap.write(item);
            end

            if (vif.wvalid === 1'b1 && vif.wready === 1'b1) begin
                chk_unk($isunknown({vif.wstrb, vif.wlast}), "W_CTRL");
                for (int k = 0; k < 8; k++) begin
                    if (vif.wstrb[k] === 1'b1 && $isunknown(vif.wdata[k*8 +: 8]))
                        chk_unk(1'b1, $sformatf("W_DATA_B%0d", k));
                end
                if (g9_window_en && w_beat_idx == 0 && aw_q.size() > 0) begin
                    int gap = cyc_cnt - aw_q[0].aw_cyc;
                    if (gap == 2) bin_skew_eq2++;
                    else if (gap > 2) bin_skew_gt2++;
                    if (gap > 1) g9_skew_cnt++;
                end
                w_buf[w_beat_idx] = vif.wdata;
                s_buf[w_beat_idx] = vif.wstrb;
                w_beat_idx++;
                if (vif.wlast === 1'b1) begin
                    if (w_beat_idx != 8 || aw_q.size() == 0) begin
                        mon_err_cnt++;
                        `uvm_error("W_PROTO", $sformatf("WLAST at beat=%0d aw_q=%0d", w_beat_idx, aw_q.size()))
                    end else begin
                        aw_meta_t m = aw_q.pop_front();
                        axi4_obs_item item = axi4_obs_item::type_id::create("obs_wr");
                        item.kind = OBS_WR_DATA; item.id = m.id; item.addr = m.addr; item.cyc = cyc_cnt;
                        item.active_outst = active_outst;
                        for (int i = 0; i < 8; i++) begin
                            item.data_beats[i] = w_buf[i];
                            item.strb_beats[i] = s_buf[i];
                        end
                        ap.write(item);
                    end
                    w_beat_idx = 0;
                end else if (w_beat_idx >= 8) begin
                    mon_err_cnt++;
                    `uvm_error("W_LEN", "Missing WLAST at beat 8")
                    w_beat_idx = 0;
                end
            end

            if (b_hold && (vif.bvalid !== 1'b1 || vif.bid !== b_id_hold || vif.bresp !== b_resp_hold)) begin
                mon_err_cnt++;
                `uvm_error("B_STAB", "BVALID dropped or B payload changed while BVALID && !BREADY")
            end
            if (vif.bvalid === 1'b1) begin
                chk_unk($isunknown({vif.bid, vif.bresp}), "B_PAYLOAD");
                if (!bvalid_first_seen) begin
                    axi4_obs_item bf = axi4_obs_item::type_id::create("obs_bf");
                    bf.kind = OBS_B_FIRST; bf.id = vif.bid; bf.resp = vif.bresp; bf.cyc = cyc_cnt;
                    ap.write(bf);
                    bvalid_first_seen = 1;
                end
                if (vif.bready === 1'b1) begin
                    axi4_obs_item item = axi4_obs_item::type_id::create("obs_b");
                    item.kind = OBS_B_RSP; item.id = vif.bid; item.resp = vif.bresp; item.cyc = cyc_cnt;
                    item.had_stall = b_hold;
                    ap.write(item);
                    b_hold = 0; bvalid_first_seen = 0;
                end else begin
                    b_hold = 1; b_id_hold = vif.bid; b_resp_hold = vif.bresp; b_stall_cyc++;
                    if (g9_window_en) g9_b_stall_cyc++;
                end
            end else begin
                b_hold = 0; bvalid_first_seen = 0;
            end

            if (vif.arvalid === 1'b1 && vif.arready === 1'b1) begin
                axi4_obs_item item = axi4_obs_item::type_id::create("obs_ar");
                chk_unk($isunknown({vif.arid, vif.araddr}), "AR_PAYLOAD");
                item.kind = OBS_RD_REQ; item.id = vif.arid; item.addr = vif.araddr[29:0]; item.cyc = cyc_cnt;
                item.active_outst = active_outst;
                ap.write(item);
            end

            if (r_active && (vif.rvalid !== 1'b1 || vif.rid !== r_id_hold || vif.rdata !== r_data_hold ||
                             vif.rresp !== r_resp_hold || vif.rlast !== r_last_hold)) begin
                mon_err_cnt++;
                `uvm_error("R_STAB", "RVALID dropped or R payload changed while RVALID && !RREADY")
            end
            if (vif.rvalid === 1'b1) begin
                chk_unk($isunknown({vif.rid, vif.rdata, vif.rresp, vif.rlast}), "R_PAYLOAD");
                if (vif.rready === 1'b1) begin
                    if (r_beat_idx == 0) begin
                        r_id_cur    = vif.rid;
                        r_resp_cur  = vif.rresp;
                        r_had_stall = r_active;
                    end else begin
                        r_had_stall |= r_active;
                        if (vif.rid !== r_id_cur || vif.rresp !== r_resp_cur) begin
                            mon_err_cnt++;
                            `uvm_error("R_INTERLEAVE", "RID/RRESP changed mid-burst")
                        end
                    end
                    r_buf[r_beat_idx] = vif.rdata;
                    r_beat_idx++;
                    if (vif.rlast === 1'b1) begin
                        if (r_beat_idx != 8) begin
                            mon_err_cnt++;
                            `uvm_error("R_LEN", $sformatf("RLAST at beat=%0d", r_beat_idx))
                        end else begin
                            axi4_obs_item item = axi4_obs_item::type_id::create("obs_r");
                            item.kind = OBS_R_RSP; item.id = r_id_cur; item.resp = r_resp_cur; item.cyc = cyc_cnt;
                            item.had_stall = r_had_stall;
                            for (int i = 0; i < 8; i++) item.data_beats[i] = r_buf[i];
                            ap.write(item);
                        end
                        r_beat_idx = 0;
                        r_had_stall = 0;
                    end else if (r_beat_idx >= 8) begin
                        mon_err_cnt++;
                        `uvm_error("R_LEN", "Missing RLAST at beat 8")
                        r_beat_idx = 0;
                        r_had_stall = 0;
                    end
                    r_active = 0;
                end else begin
                    r_had_stall = 1;
                    r_active = 1; r_id_hold = vif.rid; r_data_hold = vif.rdata;
                    r_resp_hold = vif.rresp; r_last_hold = vif.rlast; r_stall_cyc++;
                    if (g9_window_en) g9_r_stall_cyc++;
                end
            end else begin
                r_active = 0;
            end
        end
    endtask
endclass

class axi4_agent extends uvm_agent;
    `uvm_component_utils(axi4_agent)
    axi4_agent_cfg cfg;
    axi4_sequencer sqr;
    axi4_driver    drv;
    axi4_monitor   mon;

    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(axi4_agent_cfg)::get(this, "", "cfg", cfg))
            cfg = axi4_agent_cfg::type_id::create("cfg");
        mon = axi4_monitor::type_id::create("mon", this);
        if (cfg.is_active == UVM_ACTIVE) begin
            sqr = axi4_sequencer::type_id::create("sqr", this);
            drv = axi4_driver::type_id::create("drv", this);
        end
    endfunction

    function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        if (cfg.is_active == UVM_ACTIVE)
            drv.seq_item_port.connect(sqr.seq_item_export);
    endfunction
endclass

class v21_scoreboard extends uvm_scoreboard;
    `uvm_component_utils(v21_scoreboard)
    uvm_analysis_imp #(axi4_obs_item, v21_scoreboard) imp;

    byte mem_bytes[bit[29:0]];
    typedef struct {
        bit [29:0] addr;
        bit        w_ready;
        int        w7_cyc;
        bit        b_first_ok;
        int        wr_seq;
        int        active_outst;
        bit [1:0]  haz_kind;
        bit        full_mask;
    } exp_wr_t;

    typedef struct {
        bit [29:0] addr;
        bit        resolved;
        int        wait_wr_seq;
        int        active_outst;
        bit [1:0]  haz_kind;
        bit [63:0] exp_beats[8];
    } exp_rd_t;

    int        next_wr_seq = 1;
    int        committed_wr_seq = 0;
    exp_wr_t   aw_w_order[$];
    exp_wr_t   pend_wr[bit [3:0]][$];
    exp_rd_t   pend_rd[bit [3:0]][$];

    // G10 fixed-denominator (28 bins) observation-based coverage counters
    int cov_dd_wr[4];   // depth 1..4
    int cov_dd_rd[4];   // depth 1..4
    int cov_ds_wc = 0, cov_ds_ws = 0, cov_ds_rc = 0, cov_ds_rs = 0;
    int cov_hd_n1 = 0, cov_hd_nm = 0; // NONE x {1, 2..4}
    int cov_hd_r2 = 0, cov_hd_rm = 0; // RAW  x {2, 3..4}
    int cov_hd_w2 = 0, cov_hd_wm = 0; // WAR  x {2, 3..4}
    int cov_hd_a2 = 0, cov_hd_am = 0; // WAW  x {2, 3..4}
    int cov_fm_wf = 0, cov_fm_wp = 0, cov_fm_rf = 0, cov_fm_rd = 0;

    int sb_pass = 0, sb_mismatch = 0;
    int bin_wr = 0, bin_rd = 0, bin_b0_3 = 0, bin_b4_7 = 0;
    int bin_row0 = 0, bin_row1 = 0;
    bit [31:0] trace_hash = 32'h811C_9DC5;

    bit        cur_is_wr;
    bit [29:0] cur_addr;
    int        cur_outst;
    bit        cur_stall;

    covergroup cg_axi;
        cp_dir   : coverpoint cur_is_wr { bins wr = {1}; bins rd = {0}; }
        cp_bank  : coverpoint cur_addr[14:12] { bins b_lo = {[0:3]}; bins b_hi = {[4:7]}; }
        cp_row   : coverpoint cur_addr[15] { bins r0 = {0}; bins r1 = {1}; }
        cp_outst : coverpoint cur_outst { bins single = {1}; bins multi = {[2:4]}; }
        cp_stall : coverpoint cur_stall { bins clean = {0}; bins stalled = {1}; }
        cx_dir_bank  : cross cp_dir, cp_bank;
        cx_dir_outst : cross cp_dir, cp_outst;
    endgroup

    function new(string name, uvm_component parent);
        super.new(name, parent);
        imp = new("imp", this);
        cg_axi = new();
    endfunction

    function void mix_hash(bit [31:0] v);
        trace_hash = (trace_hash ^ v) * 32'h0100_0193;
    endfunction

    function void sample_cov(bit is_wr, bit [29:0] addr, int outst, bit stall);
        if (outst < 0 || outst > 4) begin
            sb_mismatch++;
            `uvm_error("OUTST_COV", $sformatf("Observed outst=%0d outside [0..4] (no clamp)", outst))
        end
        cur_is_wr = is_wr; cur_addr = addr;
        cur_outst = outst;
        cur_stall = stall;
        cg_axi.sample();
        if (is_wr) bin_wr++; else bin_rd++;
        if (addr[14:12] <= 3) bin_b0_3++; else bin_b4_7++;
        if (addr[15] == 1'b0) bin_row0++; else bin_row1++;
        mix_hash({is_wr, addr[15:0], 15'd0});
    endfunction

    function void apply_write_mem(bit [29:0] addr, bit [63:0] data[8], bit [7:0] strb[8]);
        for (int b = 0; b < 8; b++)
            for (int k = 0; k < 8; k++)
                if (strb[b][k]) mem_bytes[addr + b*8 + k] = data[b][k*8 +: 8];
    endfunction

    function void snapshot_read_mem(bit [29:0] addr, output bit [63:0] exp_d[8]);
        for (int b = 0; b < 8; b++) begin
            exp_d[b] = 64'd0;
            for (int k = 0; k < 8; k++) begin
                bit [29:0] a = addr + b*8 + k;
                byte val = mem_bytes.exists(a) ? mem_bytes[a] : 8'h00;
                exp_d[b][k*8 +: 8] = val;
            end
        end
    endfunction

    function int pending_count();
        int cnt = aw_w_order.size();
        foreach (pend_wr[id]) cnt += pend_wr[id].size();
        foreach (pend_rd[id]) cnt += pend_rd[id].size();
        return cnt;
    endfunction

    function void write(axi4_obs_item item);
        case (item.kind)
            OBS_AW_META: begin
                exp_wr_t pw;
                bit has_war = 1'b0, has_waw = 1'b0;
                foreach (pend_rd[rid])
                    for (int j = 0; j < pend_rd[rid].size(); j++)
                        if (pend_rd[rid][j].addr == item.addr) has_war = 1'b1;
                foreach (pend_wr[wid])
                    for (int j = 0; j < pend_wr[wid].size(); j++)
                        if (pend_wr[wid][j].addr == item.addr) has_waw = 1'b1;
                pw.addr         = item.addr;
                pw.w_ready      = 0;
                pw.w7_cyc       = -1;
                pw.b_first_ok   = 0;
                pw.wr_seq       = next_wr_seq++;
                pw.active_outst = item.active_outst;
                pw.haz_kind     = has_war ? 2'd2 : (has_waw ? 2'd3 : 2'd0);
                pw.full_mask    = 1'b0;
                aw_w_order.push_back(pw);
                pend_wr[item.id].push_back(pw);
                mix_hash({2'b00, item.addr});
                mix_hash({28'd0, item.id});
            end
            OBS_WR_DATA: begin
                if (aw_w_order.size() == 0) begin
                    sb_mismatch++;
                    `uvm_error("WR_ORDER", "W data arrived with empty aw_w_order")
                end else begin
                    exp_wr_t pw = aw_w_order.pop_front();
                    bit is_full = 1'b1;
                    apply_write_mem(pw.addr, item.data_beats, item.strb_beats);
                    mix_hash({2'b01, pw.addr});
                    mix_hash({28'd1, item.id});
                    for (int b = 0; b < 8; b++) begin
                        if (item.strb_beats[b] !== 8'hFF) is_full = 1'b0;
                        mix_hash(item.data_beats[b][31:0]);
                        mix_hash(item.data_beats[b][63:32]);
                        mix_hash({24'd0, item.strb_beats[b]});
                    end
                    committed_wr_seq = pw.wr_seq;
                    foreach (pend_wr[wid]) begin
                        for (int j = 0; j < pend_wr[wid].size(); j++) begin
                            if (pend_wr[wid][j].wr_seq == pw.wr_seq) begin
                                pend_wr[wid][j].w_ready   = 1;
                                pend_wr[wid][j].w7_cyc    = item.cyc;
                                pend_wr[wid][j].full_mask = is_full;
                            end
                        end
                    end
                    foreach (pend_rd[rid]) begin
                        for (int j = 0; j < pend_rd[rid].size(); j++) begin
                            if (!pend_rd[rid][j].resolved && committed_wr_seq >= pend_rd[rid][j].wait_wr_seq) begin
                                snapshot_read_mem(pend_rd[rid][j].addr, pend_rd[rid][j].exp_beats);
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
                    `uvm_error("B_BEFORE_W7", $sformatf("Early BVALID BID=%0d at cyc=%0d (w_ready=%0b w7_cyc=%0d)!",
                               item.id, item.cyc, pend_wr[item.id][0].w_ready, pend_wr[item.id][0].w7_cyc))
                end else begin
                    pend_wr[item.id][0].b_first_ok = 1;
                    mix_hash({3'd5, item.id, item.resp, 23'd0});
                end
            end
            OBS_B_RSP: begin
                if (!pend_wr.exists(item.id) || pend_wr[item.id].size() == 0) begin
                    sb_mismatch++;
                    `uvm_error("B_UNEXP", $sformatf("No pending WR for BID=%0d", item.id))
                end else begin
                    exp_wr_t pw = pend_wr[item.id].pop_front();
                    if (!pw.w_ready || !pw.b_first_ok) begin
                        sb_mismatch++;
                        `uvm_error("B_BEFORE_W7", $sformatf("BID=%0d completed without valid W7 < first BVALID!", item.id))
                    end else if (item.resp !== `AXI_RESP_OKAY) begin
                        sb_mismatch++;
                        `uvm_error("B_RESP", $sformatf("Non-OKAY BRESP=%0d", item.resp))
                    end else begin
                        sb_pass++;
                        mix_hash({3'd2, item.id, item.resp, 23'd0});
                    end
                    if (item.resp === `AXI_RESP_OKAY && pw.w_ready && pw.b_first_ok) begin
                        int d_idx = (pw.active_outst >= 1 && pw.active_outst <= 4) ? (pw.active_outst - 1) : 0;
                        sample_cov(1'b1, pw.addr, pw.active_outst, item.had_stall);
                        cov_dd_wr[d_idx]++;
                        if (item.had_stall) cov_ds_ws++; else cov_ds_wc++;
                        if (pw.haz_kind == 2'd0) begin
                            if (pw.active_outst == 1) cov_hd_n1++; else cov_hd_nm++;
                        end else if (pw.haz_kind == 2'd2) begin
                            if (pw.active_outst == 2) cov_hd_w2++; else if (pw.active_outst >= 3) cov_hd_wm++;
                        end else if (pw.haz_kind == 2'd3) begin
                            if (pw.active_outst == 2) cov_hd_a2++; else if (pw.active_outst >= 3) cov_hd_am++;
                        end
                        if (pw.full_mask) cov_fm_wf++; else cov_fm_wp++;
                    end
                end
            end
            OBS_RD_REQ: begin
                exp_rd_t pr;
                int max_dep = 0;
                bit has_wr_inflight = 1'b0;
                pr.addr         = item.addr;
                pr.active_outst = item.active_outst;
                for (int i = 0; i < aw_w_order.size(); i++) begin
                    if (aw_w_order[i].addr == item.addr && aw_w_order[i].wr_seq > max_dep)
                        max_dep = aw_w_order[i].wr_seq;
                end
                foreach (pend_wr[wid])
                    for (int j = 0; j < pend_wr[wid].size(); j++)
                        if (pend_wr[wid][j].addr == item.addr) has_wr_inflight = 1'b1;
                pr.haz_kind = (max_dep > 0 || has_wr_inflight) ? 2'd1 : 2'd0;
                pr.wait_wr_seq = max_dep;
                if (max_dep == 0) begin
                    snapshot_read_mem(item.addr, pr.exp_beats);
                    pr.resolved = 1;
                end else begin
                    pr.resolved = 0;
                end
                pend_rd[item.id].push_back(pr);
                mix_hash({2'b10, item.addr});
                mix_hash({28'd2, item.id});
            end
            OBS_R_RSP: begin
                if (!pend_rd.exists(item.id) || pend_rd[item.id].size() == 0) begin
                    sb_mismatch++;
                    `uvm_error("R_UNEXP", $sformatf("No pending RD for RID=%0d", item.id))
                end else begin
                    exp_rd_t pr = pend_rd[item.id].pop_front();
                    if (!pr.resolved) begin
                        sb_mismatch++;
                        `uvm_error("RAW_EARLY", $sformatf("RD rid=%0d addr=0x%08h returned BEFORE prior AW W7!", item.id, pr.addr))
                    end else begin
                        bit ok = (item.resp === `AXI_RESP_OKAY);
                        for (int b = 0; b < 8; b++) begin
                            if (item.data_beats[b] !== pr.exp_beats[b]) begin
                                ok = 0;
                                `uvm_error("R_DATA", $sformatf("RID=%0d addr=0x%08h beat=%0d exp=0x%016h got=0x%016h",
                                           item.id, pr.addr, b, pr.exp_beats[b], item.data_beats[b]))
                            end
                            mix_hash(item.data_beats[b][31:0]);
                            mix_hash(item.data_beats[b][63:32]);
                        end
                        mix_hash({2'b11, pr.addr});
                        mix_hash({28'd3, item.id});
                        if (ok) sb_pass++; else sb_mismatch++;
                    end
                    if (pr.resolved && item.resp === `AXI_RESP_OKAY) begin
                        int d_idx = (pr.active_outst >= 1 && pr.active_outst <= 4) ? (pr.active_outst - 1) : 0;
                        sample_cov(1'b0, pr.addr, pr.active_outst, item.had_stall);
                        cov_dd_rd[d_idx]++;
                        if (item.had_stall) cov_ds_rs++; else cov_ds_rc++;
                        if (pr.haz_kind == 2'd0) begin
                            if (pr.active_outst == 1) cov_hd_n1++; else cov_hd_nm++;
                        end else begin
                            if (pr.active_outst == 2) cov_hd_r2++; else if (pr.active_outst >= 3) cov_hd_rm++;
                        end
                    end
                end
            end
        endcase
    endfunction
endclass

class v21_env extends uvm_env;
    `uvm_component_utils(v21_env)
    axi4_agent     agent;
    v21_scoreboard sb;
    axi4_agent_cfg cfg;

    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(axi4_agent_cfg)::get(this, "", "cfg", cfg))
            cfg = axi4_agent_cfg::type_id::create("cfg");
        uvm_config_db#(axi4_agent_cfg)::set(this, "agent*", "cfg", cfg);
        agent = axi4_agent::type_id::create("agent", this);
        sb    = v21_scoreboard::type_id::create("sb", this);
    endfunction

    function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        agent.mon.ap.connect(sb.imp);
    endfunction
endclass

class v21_rand_seq extends uvm_sequence #(axi4_seq_item);
    `uvm_object_utils(v21_rand_seq)
    int unsigned num_ops = 16;

    function new(string name = "v21_rand_seq");
        super.new(name);
    endfunction

    task body();
        for (int i = 0; i < num_ops; i++) begin
            axi4_seq_item req = axi4_seq_item::type_id::create($sformatf("seq_tx_%0d", i));
            start_item(req);
            if (!req.randomize()) `uvm_fatal("RAND", "v21_rand_seq randomize failed")
            req.aw_w_skew = 0;
            finish_item(req);
        end
    endtask
endclass

class v21_g9_concurrent_seq extends uvm_sequence #(axi4_seq_item);
    `uvm_object_utils(v21_g9_concurrent_seq)
    int unsigned num_ops = 48;

    function new(string name = "v21_g9_concurrent_seq");
        super.new(name);
    endfunction

    task body();
        bit [29:0] hot_addrs[3] = '{30'h0000_0000, 30'h0000_1000, 30'h0000_2000};
        for (int i = 0; i < num_ops; i++) begin
            axi4_seq_item req = axi4_seq_item::type_id::create($sformatf("g9_tx_%0d", i));
            start_item(req);
            if (!req.randomize()) `uvm_fatal("RAND", "v21_g9_concurrent_seq randomize failed")
            if ((i % 3) != 2) begin
                // Mix hot hazard lines for RAW/WAR/WAW + same-ID/diff-ID ordering
                req.addr = hot_addrs[i % 3];
                req.id   = (i % 4 == 0) ? 4'd1 : req.id[2:0];
            end
            finish_item(req);
        end
    endtask
endclass

class v21_base_test extends uvm_test;
    `uvm_component_utils(v21_base_test)
    v21_env        env;
    axi4_agent_cfg cfg;
    virtual g2a_if vif;

    bit [31:0] ip_ver, refpb_cnt, w2r_fwd_cnt, wr_drain_cnt, idle_pre_cnt;
    int p1_refab = 0, p1_sva_fail = 0, p1_proc_fail = 0, p1_dram_err = 0;
    int expected_pass = 0;
    bit require_g9_checks = 1'b0;
    bit g9_ooo_raw_nonblock_ok = 1'b0;

    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        cfg = axi4_agent_cfg::type_id::create("cfg");
        cfg.is_active = UVM_ACTIVE;
        uvm_config_db#(axi4_agent_cfg)::set(this, "env*", "cfg", cfg);
        env = v21_env::type_id::create("env", this);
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

    task send_item(axi4_seq_item it);
        env.agent.sqr.execute_item(it);
    endtask

    task wait_drain(int max_cycles = 800);
        for (int c = 0; c < max_cycles; c++) begin
            if (env.sb.pending_count() == 0 && env.agent.mon.aw_q.size() == 0 &&
                env.agent.mon.w_beat_idx == 0 && env.agent.mon.r_beat_idx == 0)
                return;
            @(posedge vif.clk);
        end
        `uvm_fatal("WATCHDOG", $sformatf("Drain timeout! pend=%0d aw_q=%0d w_b=%0d r_b=%0d",
                   env.sb.pending_count(), env.agent.mon.aw_q.size(),
                   env.agent.mon.w_beat_idx, env.agent.mon.r_beat_idx))
    endtask

    task run_v20_body();
        bit [63:0] d[8];
        bit [7:0]  s[8];
        bit [29:0] addrs[12];
        bit [31:0] ctrl_rb, err_rb;
        axi4_seq_item it;

        vif.por_rst_n = 0; vif.warm_rst_n = 1;
        vif.psel = 0; vif.penable = 0; vif.pwrite = 0; vif.paddr = 0; vif.pwdata = 0;
        vif.awvalid = 0; vif.wvalid = 0; vif.bready = 1; vif.arvalid = 0; vif.rready = 1;
        repeat (5) @(negedge vif.clk);
        vif.por_rst_n = 1;
        repeat (28) @(negedge vif.clk);
        apb_rd(`CSR_VERSION, ip_ver);
        if (ip_ver !== 32'h0002_0004)
            `uvm_error("VER_ERR", $sformatf("Expected IP_VERSION=0x00020004 got=0x%08h", ip_ver))

        apb_wr(`CSR_ADDR_MAP_CFG, 32'd0);
        apb_wr(`CSR_REF_CFG, 32'h0018_00F0);
        apb_wr(`CSR_CTRL, 32'h0000_0043);
        @(negedge vif.clk);

        // 1) Directed RAW missing-W: AW(A), AR(A) before W7, then W7
        for (int b = 0; b < 8; b++) begin d[b] = 64'hCAFE_0000_0000_0000 + b; s[b] = 8'hFF; end
        it = axi4_seq_item::type_id::create("raw_aw");
        it.raw_aw_only = 1; it.addr = 30'h0000_0000; it.id = 4'd1; send_item(it);
        it = axi4_seq_item::type_id::create("raw_ar");
        it.is_write = 0; it.addr = 30'h0000_0000; it.id = 4'd2; send_item(it);
        repeat (10) @(negedge vif.clk);
        it = axi4_seq_item::type_id::create("raw_w");
        it.raw_w_only = 1; it.data_beats = d; it.strb_beats = s; send_item(it);
        wait_drain();
        expected_pass += 2;

        // 2) Pipelined 12 writes across 8 banks x 2 rows + REAL BVALID stall
        for (int i = 0; i < 12; i++) begin
            bit [2:0] bk = i[2:0];
            bit       rw = i[3];
            addrs[i] = {14'd0, rw, bk, 6'd0, 6'd0};
            for (int b = 0; b < 8; b++) begin
                d[b] = {$urandom(), $urandom()};
                s[b] = (i < 4) ? 8'hFF : $urandom_range(0, 255);
            end
            it = axi4_seq_item::type_id::create($sformatf("wr_%0d", i));
            it.is_write = 1; it.addr = addrs[i]; it.id = i[3:0]; it.aw_w_skew = 0;
            it.data_beats = d; it.strb_beats = s; it.hold_b_until_valid = (i == 0);
            send_item(it);
            expected_pass++;
            if ((i % 3) == 2) wait_drain();
        end
        wait_drain();

        // 3) Pipelined 12 reads + REAL RVALID stall
        for (int i = 0; i < 12; i++) begin
            it = axi4_seq_item::type_id::create($sformatf("rd_%0d", i));
            it.is_write = 0; it.addr = addrs[i]; it.id = (i + 4) & 4'hF;
            it.hold_r_until_valid = (i == 0);
            send_item(it);
            expected_pass++;
            if ((i % 3) == 2) wait_drain();
        end
        wait_drain();

        // 4) 16 constrained-random ops via sequencer/driver
        for (int i = 0; i < 16; i++) begin
            it = axi4_seq_item::type_id::create($sformatf("tx_%0d", i));
            if (!it.randomize()) `uvm_fatal("RAND", "axi4_seq_item randomize failed")
            it.aw_w_skew = 0;
            send_item(it);
            expected_pass++;
            wait_drain();
        end

        wait_drain();
        if (env.sb.pending_count() != 0)
            `uvm_error("POR_PEND", $sformatf("Pending before POR: %0d", env.sb.pending_count()))
        @(negedge vif.clk);
        p1_refab     = vif.cov_refab_cnt;
        p1_sva_fail  = vif.sva_fail_cnt;
        p1_proc_fail = vif.proc_fail_cnt;
        p1_dram_err  = vif.dram_proto_err;

        // 5) v2.0 Integrated Phase
        vif.por_rst_n = 0;
        env.sb.mem_bytes.delete();
        repeat (5) @(negedge vif.clk);
        vif.por_rst_n = 1;
        repeat (28) @(negedge vif.clk);
        apb_wr(`CSR_ADDR_MAP_CFG, 32'd0);
        apb_wr(`CSR_POLICY_CFG_0, 32'd64);
        apb_wr(`CSR_POLICY_CFG_1, 32'h0008_3313);
        apb_wr(`CSR_REF_CFG,      32'h0018_05A0);
        apb_wr(`CSR_REF_CFG_1,    32'h0010_0001);
        apb_wr(`CSR_CTRL,         32'h0000_0143);
        apb_rd(`CSR_CTRL,       ctrl_rb);
        apb_rd(`CSR_ERR_STATUS, err_rb);
        if (ctrl_rb[0] !== 1'b1 || err_rb !== 32'd0)
            `uvm_error("LOCK_ERR", $sformatf("Phase 5 lock failed! ctrl=0x%08h err=0x%08h", ctrl_rb, err_rb))
        @(negedge vif.clk);

        // 5a) Directed overlapping W1 -> W2 -> R (actual full-union W2R forwarding)
        begin
            bit [31:0] fwd_pre, fwd_post;
            int dfi_rd_pre, dfi_rd_post;
            apb_rd(`CSR_PERF_W2R_FWD_CNT, fwd_pre);
            dfi_rd_pre = vif.cov_rd_cnt;
            @(negedge vif.clk); vif.bready = 0;
            for (int b = 0; b < 8; b++) begin d[b] = 64'h1111_2222_3333_4400 + b; s[b] = 8'hF0; end
            it = axi4_seq_item::type_id::create("fwd_w1");
            it.is_write = 1; it.addr = 30'h0000_1000; it.id = 4'd1; it.aw_w_skew = 0; it.data_beats = d; it.strb_beats = s;
            send_item(it);
            for (int b = 0; b < 8; b++) begin d[b] = 64'hAAAA_BBBB_CCCC_DD00 + b; s[b] = 8'hAF; end
            it = axi4_seq_item::type_id::create("fwd_w2");
            it.is_write = 1; it.addr = 30'h0000_1000; it.id = 4'd2; it.aw_w_skew = 0; it.data_beats = d; it.strb_beats = s;
            send_item(it);
            it = axi4_seq_item::type_id::create("fwd_r");
            it.is_write = 0; it.addr = 30'h0000_1000; it.id = 4'd3;
            send_item(it);
            @(negedge vif.clk); vif.bready = 1;
            wait_drain();
            expected_pass += 3;
            apb_rd(`CSR_PERF_W2R_FWD_CNT, fwd_post);
            dfi_rd_post = vif.cov_rd_cnt;
            if ((fwd_post > fwd_pre) && (dfi_rd_post == dfi_rd_pre)) env.sb.cov_fm_rf++;
        end

        // 5b) Directed partial W -> R (actual safe fallback to DRAM)
        begin
            bit [31:0] fwd_pre, fwd_post;
            int dfi_rd_pre, dfi_rd_post;
            apb_rd(`CSR_PERF_W2R_FWD_CNT, fwd_pre);
            dfi_rd_pre = vif.cov_rd_cnt;
            for (int b = 0; b < 8; b++) begin d[b] = 64'h5555_6666_7777_8800 + b; s[b] = 8'h0F; end
            it = axi4_seq_item::type_id::create("fb_w");
            it.is_write = 1; it.addr = 30'h0000_2000; it.id = 4'd4; it.aw_w_skew = 0; it.data_beats = d; it.strb_beats = s;
            send_item(it);
            it = axi4_seq_item::type_id::create("fb_r");
            it.is_write = 0; it.addr = 30'h0000_2000; it.id = 4'd5;
            send_item(it);
            wait_drain();
            expected_pass += 2;
            apb_rd(`CSR_PERF_W2R_FWD_CNT, fwd_post);
            dfi_rd_post = vif.cov_rd_cnt;
            if ((fwd_post == fwd_pre) && (dfi_rd_post > dfi_rd_pre)) env.sb.cov_fm_rd++;
        end

        // 5c) 32 constrained-random ops under v2.0 via uvm_sequence (start_item/finish_item)
        begin
            v21_rand_seq rseq = v21_rand_seq::type_id::create("rseq");
            rseq.num_ops = 32;
            rseq.start(env.agent.sqr);
            expected_pass += 32;
            wait_drain();
        end
    endtask

    task emit_summary();
        uvm_report_server rs;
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
            bit g9_ok         = (!require_g9_checks) || (env.agent.mon.g9_max_outst == 4 && env.agent.mon.g9_b_stall_cyc > 0 && env.agent.mon.g9_r_stall_cyc > 0 && env.agent.mon.g9_skew_cnt > 0 && g9_ooo_raw_nonblock_ok);
            $display("[V21_SUMMARY] ver=0x%08h sb_pass=%0d exp_pass=%0d sb_mismatch=%0d mon_err=%0d pending=%0d aw_q=%0d w_b=%0d r_b=%0d b_stall=%0d r_stall=%0d max_outst=%0d g9_max_outst=%0d g9_b_stall=%0d g9_r_stall=%0d g9_skew=%0d g9_ooo=%0d uvm_err=%0d sva_fail=%0d proc_fail=%0d dram_err=%0d cg_cov=%0.2f trace_hash=0x%08h",
                     ip_ver, env.sb.sb_pass, expected_pass, env.sb.sb_mismatch, env.agent.mon.mon_err_cnt,
                     pend, env.agent.mon.aw_q.size(), env.agent.mon.w_beat_idx, env.agent.mon.r_beat_idx,
                     env.agent.mon.b_stall_cyc, env.agent.mon.r_stall_cyc, env.agent.mon.max_outst,
                     env.agent.mon.g9_max_outst, env.agent.mon.g9_b_stall_cyc, env.agent.mon.g9_r_stall_cyc,
                     env.agent.mon.g9_skew_cnt, g9_ooo_raw_nonblock_ok,
                     uvm_errs, tot_sva_fail, tot_proc_fail, tot_dram_err,
                     env.sb.cg_axi.get_coverage(), env.sb.trace_hash);
            $display("[V21_BINS] wr=%0d rd=%0d b0_3=%0d b4_7=%0d row0=%0d row1=%0d refab=%0d refpb=%0d cov_act=%0d cov_wr=%0d cov_rd=%0d cov_refab=%0d cov_refpb=%0d csr_refpb=%0d csr_fwd=%0d csr_wd=%0d csr_idle_pre=%0d",
                     env.sb.bin_wr, env.sb.bin_rd, env.sb.bin_b0_3, env.sb.bin_b4_7,
                     env.sb.bin_row0, env.sb.bin_row1, env.agent.mon.refab_seen, env.agent.mon.refpb_seen,
                     vif.cov_act_cnt, vif.cov_wr_cnt, vif.cov_rd_cnt, tot_refab, vif.cov_refpb_cnt,
                     refpb_cnt, w2r_fwd_cnt, wr_drain_cnt, idle_pre_cnt);
            begin
                string build_tag = "local";
                int    seed_tag  = 0;
                void'($value$plusargs("BUILD_TAG=%s", build_tag));
                void'($value$plusargs("ntb_random_seed=%d", seed_tag));
                $display("[V21_G10_COV] build_tag=%s seed=%0d dd_w1=%0d dd_w2=%0d dd_w3=%0d dd_w4=%0d dd_r1=%0d dd_r2=%0d dd_r3=%0d dd_r4=%0d ds_wc=%0d ds_ws=%0d ds_rc=%0d ds_rs=%0d hd_n1=%0d hd_nm=%0d hd_r2=%0d hd_rm=%0d hd_w2=%0d hd_wm=%0d hd_a2=%0d hd_am=%0d fm_wf=%0d fm_wp=%0d fm_rf=%0d fm_rd=%0d sk_eq2=%0d sk_gt2=%0d rf_ab=%0d rf_pb=%0d",
                         build_tag, seed_tag,
                         env.sb.cov_dd_wr[0], env.sb.cov_dd_wr[1], env.sb.cov_dd_wr[2], env.sb.cov_dd_wr[3],
                         env.sb.cov_dd_rd[0], env.sb.cov_dd_rd[1], env.sb.cov_dd_rd[2], env.sb.cov_dd_rd[3],
                         env.sb.cov_ds_wc, env.sb.cov_ds_ws, env.sb.cov_ds_rc, env.sb.cov_ds_rs,
                         env.sb.cov_hd_n1, env.sb.cov_hd_nm, env.sb.cov_hd_r2, env.sb.cov_hd_rm,
                         env.sb.cov_hd_w2, env.sb.cov_hd_wm, env.sb.cov_hd_a2, env.sb.cov_hd_am,
                         env.sb.cov_fm_wf, env.sb.cov_fm_wp, env.sb.cov_fm_rf, env.sb.cov_fm_rd,
                         env.agent.mon.bin_skew_eq2, env.agent.mon.bin_skew_gt2,
                         tot_refab, vif.cov_refpb_cnt);
            end
            if (ip_ver == 32'h0002_0004 &&
                env.sb.sb_pass == expected_pass && env.sb.sb_mismatch == 0 &&
                env.agent.mon.mon_err_cnt == 0 && pend == 0 && env.agent.mon.aw_q.size() == 0 &&
                env.agent.mon.w_beat_idx == 0 && env.agent.mon.r_beat_idx == 0 &&
                env.agent.mon.b_stall_cyc > 0 && env.agent.mon.r_stall_cyc > 0 &&
                uvm_errs == 0 && tot_sva_fail == 0 && tot_proc_fail == 0 &&
                tot_dram_err == 0 && tot_refab > 0 &&
                vif.cov_refpb_cnt > 0 && refpb_cnt > 0 && w2r_fwd_cnt > 0 && g9_ok)
                $display("V21_UVM_PASS");
            else
                $display("V21_UVM_FAIL");
        end
    endtask

    task run_phase(uvm_phase phase);
        phase.raise_objection(this);
        run_v20_body();
        emit_summary();
        phase.drop_objection(this);
    endtask
endclass

class v21_g9_test extends v21_base_test;
    `uvm_component_utils(v21_g9_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    task run_g9_body();
        bit [63:0] d[8];
        bit [7:0]  s[8];
        axi4_seq_item it;
        int sb_before;
        require_g9_checks = 1'b1;

        run_v20_body();

        // G9a: Prove AR(Y) completes BEFORE W of AW(X) when AW(X) is missing W (Y != X)
        for (int b = 0; b < 8; b++) begin d[b] = 64'hDEAD_BEEF_0000_0000 + b; s[b] = 8'hFF; end
        it = axi4_seq_item::type_id::create("g9_pre_y");
        it.is_write = 1; it.addr = 30'h0000_0040; it.id = 4'd6; it.aw_w_skew = 0;
        it.data_beats = d; it.strb_beats = s;
        send_item(it);
        wait_drain();
        expected_pass++;

        sb_before = env.sb.sb_pass;
        it = axi4_seq_item::type_id::create("g9_aw_x_no_w");
        it.raw_aw_only = 1; it.addr = 30'h0000_0000; it.id = 4'd1;
        send_item(it);
        it = axi4_seq_item::type_id::create("g9_ar_y_before_w");
        it.is_write = 0; it.addr = 30'h0000_0040; it.id = 4'd2;
        send_item(it);
        for (int c = 0; c < 500; c++) begin
            if (env.sb.sb_pass == sb_before + 1) begin
                g9_ooo_raw_nonblock_ok = 1'b1;
                break;
            end
            @(posedge vif.clk);
        end
        if (!g9_ooo_raw_nonblock_ok)
            `uvm_error("G9_OOO_RAW_BLOCKED", "AR(Y) did not complete before W of AW(X)")
        for (int b = 0; b < 8; b++) begin d[b] = 64'hBEEF_CAFE_1111_0000 + b; s[b] = 8'hFF; end
        it = axi4_seq_item::type_id::create("g9_w_x");
        it.raw_w_only = 1; it.data_beats = d; it.strb_beats = s;
        send_item(it);
        wait_drain();
        expected_pass += 2;

        // G9b: Concurrent 1..4 outstanding traffic + real AW/W skew + random B/R stalls + same-ID/diff-ID + RAW/WAR/WAW
        env.agent.mon.g9_max_outst   = 0;
        env.agent.mon.g9_b_stall_cyc = 0;
        env.agent.mon.g9_r_stall_cyc = 0;
        env.agent.mon.g9_skew_cnt    = 0;
        env.agent.mon.g9_window_en   = 1'b1;
        env.agent.drv.rand_backpress_en = 1'b1;
        begin
            v21_g9_concurrent_seq g9_seq = v21_g9_concurrent_seq::type_id::create("g9_seq");
            g9_seq.num_ops = 48;
            g9_seq.start(env.agent.sqr);
            expected_pass += 48;
        end
        env.agent.drv.rand_backpress_en = 1'b0;
        @(negedge vif.clk);
        vif.bready = 1'b1;
        vif.rready = 1'b1;
        wait_drain(2000);
        env.agent.mon.g9_window_en   = 1'b0;
    endtask

    task run_phase(uvm_phase phase);
        phase.raise_objection(this);
        run_g9_body();
        emit_summary();
        phase.drop_objection(this);
    endtask
endclass

class v21_g10_test extends v21_g9_test;
    `uvm_component_utils(v21_g10_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    task send_wr(bit [3:0] id, bit [29:0] addr, int skew, bit full_m, bit [63:0] base);
        axi4_seq_item it = axi4_seq_item::type_id::create("g10_wr");
        it.is_write = 1; it.id = id; it.addr = addr; it.aw_w_skew = skew;
        for (int b = 0; b < 8; b++) begin
            it.data_beats[b] = base + b;
            it.strb_beats[b] = full_m ? 8'hFF : 8'h0F;
        end
        send_item(it);
        expected_pass++;
    endtask

    task send_rd(bit [3:0] id, bit [29:0] addr);
        axi4_seq_item it = axi4_seq_item::type_id::create("g10_rd");
        it.is_write = 0; it.id = id; it.addr = addr;
        send_item(it);
        expected_pass++;
    endtask

    task run_phase(uvm_phase phase);
        phase.raise_objection(this);
        run_g9_body();

        // G10 targeted hazard x depth + skew > 2 closure bursts
        // 1) WAR x d2: AR(A) then AW(A) with skew=2
        send_rd(4'd1, 30'h0000_0080);
        send_wr(4'd2, 30'h0000_0080, 2, 1'b1, 64'hC100_0000_0000_0000);
        wait_drain();

        // 2) WAR x d3..4: AR(A), AR(B), AW(A) with skew=2
        send_rd(4'd1, 30'h0000_0080);
        send_rd(4'd2, 30'h0000_1080);
        send_wr(4'd3, 30'h0000_0080, 2, 1'b1, 64'hC200_0000_0000_0000);
        wait_drain();

        // 3) WAW x d2: AW(A), AW(A)
        send_wr(4'd1, 30'h0000_00C0, 1, 1'b1, 64'hC300_0000_0000_0000);
        send_wr(4'd2, 30'h0000_00C0, 2, 1'b1, 64'hC400_0000_0000_0000);
        wait_drain();

        // 4) WAW x d3..4: AW(A), AR(B), AW(A)
        send_wr(4'd1, 30'h0000_00C0, 1, 1'b1, 64'hC500_0000_0000_0000);
        send_rd(4'd2, 30'h0000_10C0);
        send_wr(4'd3, 30'h0000_00C0, 2, 1'b1, 64'hC600_0000_0000_0000);
        wait_drain();

        // 5) RAW x d3..4: AW(A), AR(B), AR(A)
        send_wr(4'd1, 30'h0000_0100, 2, 1'b1, 64'hC700_0000_0000_0000);
        send_rd(4'd2, 30'h0000_1100);
        send_rd(4'd3, 30'h0000_0100);
        wait_drain();

        emit_summary();
        phase.drop_objection(this);
    endtask
endclass

module tb_v21_uvm;
    logic clk = 0;
    always #5 clk = ~clk;

    g2a_if vif(clk);

    wire        dut_dfi_cmd_valid, dut_dfi_wrdata_en, dut_dfi_rddata_valid;
    wire [2:0]  dut_dfi_cmd, dut_dfi_bank;
    wire [14:0] dut_dfi_row;
    wire [5:0]  dut_dfi_col;
    wire [63:0] dut_dfi_wrdata, dut_dfi_rddata;
    wire [7:0]  dut_dfi_wrdata_strb;
    wire        dut_bvalid;
    wire [3:0]  dut_bid;
    wire [1:0]  dut_bresp;

    bit inj_sva_rt = 1'b0;
    bit inj_eb_rt  = 1'b0;
    initial begin
        if ($test$plusargs("INJECT_SVA_FAIL_RT"))    inj_sva_rt = 1'b1;
        if ($test$plusargs("INJECT_EARLY_BVALID_RT")) inj_eb_rt = 1'b1;
    end

    lpddr4_mc_top #(
        .POOL_LINES(4),
        .CQ_DEPTH  (4)
    ) u_dut (
        .clk             (clk),
        .por_rst_n       (vif.por_rst_n),
        .warm_rst_n      (vif.warm_rst_n),
        .psel            (vif.psel),
        .penable         (vif.penable),
        .pwrite          (vif.pwrite),
        .paddr           (vif.paddr),
        .pwdata          (vif.pwdata),
        .prdata          (vif.prdata),
        .pready          (vif.pready),
        .pslverr         (vif.pslverr),
        .s_axi_awid      (vif.awid),
        .s_axi_awaddr    (vif.awaddr),
        .s_axi_awlen     (vif.awlen),
        .s_axi_awsize    (vif.awsize),
        .s_axi_awburst   (vif.awburst),
        .s_axi_awvalid   (vif.awvalid),
        .s_axi_awready   (vif.awready),
        .s_axi_wdata     (vif.wdata),
        .s_axi_wstrb     (vif.wstrb),
        .s_axi_wlast     (vif.wlast),
        .s_axi_wvalid    (vif.wvalid),
        .s_axi_wready    (vif.wready),
        .s_axi_bid       (dut_bid),
        .s_axi_bresp     (dut_bresp),
        .s_axi_bvalid    (dut_bvalid),
        .s_axi_bready    (vif.bready),
        .s_axi_arid      (vif.arid),
        .s_axi_araddr    (vif.araddr),
        .s_axi_arlen     (vif.arlen),
        .s_axi_arsize    (vif.arsize),
        .s_axi_arburst   (vif.arburst),
        .s_axi_arvalid   (vif.arvalid),
        .s_axi_arready   (vif.arready),
        .s_axi_rid       (vif.rid),
        .s_axi_rdata     (vif.rdata),
        .s_axi_rresp     (vif.rresp),
        .s_axi_rlast     (vif.rlast),
        .s_axi_rvalid    (vif.rvalid),
        .s_axi_rready    (vif.rready),
        .dfi_cmd_valid   (dut_dfi_cmd_valid),
        .dfi_cmd         (dut_dfi_cmd),
        .dfi_bank        (dut_dfi_bank),
        .dfi_row         (dut_dfi_row),
        .dfi_col         (dut_dfi_col),
        .dfi_wrdata_en   (dut_dfi_wrdata_en),
        .dfi_wrdata      (dut_dfi_wrdata),
        .dfi_wrdata_strb (dut_dfi_wrdata_strb),
        .dfi_rddata_valid(dut_dfi_rddata_valid),
        .dfi_rddata      (dut_dfi_rddata)
    );

    reg inj_early_bvalid_q;
    always @(posedge clk) begin
        if (!vif.por_rst_n) inj_early_bvalid_q <= 1'b0;
        else                inj_early_bvalid_q <= vif.awvalid && vif.awready && !dut_bvalid;
    end
`ifdef INJECT_EARLY_BVALID
    wire early_b_active = 1'b1;
`else
    wire early_b_active = inj_eb_rt;
`endif
    assign vif.bvalid = (early_b_active && inj_early_bvalid_q) ? 1'b1     : dut_bvalid;
    assign vif.bid    = (early_b_active && inj_early_bvalid_q) ? vif.awid : dut_bid;
    assign vif.bresp  = (early_b_active && inj_early_bvalid_q) ? 2'b00    : dut_bresp;

`ifdef INJECT_SVA_FAIL
    wire sva_inj_active = 1'b1;
`else
    wire sva_inj_active = inj_sva_rt;
`endif
    assign vif.dfi_cmd_valid    = sva_inj_active ? 1'b1 : dut_dfi_cmd_valid;
    assign vif.dfi_cmd          = sva_inj_active ? `DFI_CMD_NOP : dut_dfi_cmd;
    assign vif.dfi_bank         = dut_dfi_bank;
    assign vif.dfi_row          = dut_dfi_row;
    assign vif.dfi_col          = dut_dfi_col;
    assign vif.dfi_wrdata_en    = dut_dfi_wrdata_en;
    assign vif.dfi_wrdata       = dut_dfi_wrdata;
    assign vif.dfi_wrdata_strb  = dut_dfi_wrdata_strb;
    assign vif.dfi_rddata_valid = dut_dfi_rddata_valid;
    assign vif.dfi_rddata       = dut_dfi_rddata;

    lpddr4_dram_model #(.MAX_LINES(4096), .RL_CFG(20)) u_dram (
        .clk             (clk),
        .rst_n           (vif.por_rst_n),
        .warm_rst_n      (vif.warm_rst_n),
        .dfi_cmd_valid   (dut_dfi_cmd_valid),
        .dfi_cmd         (dut_dfi_cmd),
        .dfi_bank        (dut_dfi_bank),
        .dfi_row         (dut_dfi_row),
        .dfi_col         (dut_dfi_col),
        .dfi_wrdata_en   (dut_dfi_wrdata_en),
        .dfi_wrdata      (dut_dfi_wrdata),
        .dfi_wrdata_strb (dut_dfi_wrdata_strb),
        .dfi_rddata_valid(dut_dfi_rddata_valid),
        .dfi_rddata      (dut_dfi_rddata),
        .proto_err_cnt   (vif.dram_proto_err)
    );

    lpddr4_dfi_sva #(
        .P_TRFCAB(24), .P_TRFCPB(16)
    ) u_sva (
        .clk             (clk),
        .rst_n           (vif.por_rst_n & vif.warm_rst_n),
        .dfi_cmd_valid   (vif.dfi_cmd_valid),
        .dfi_cmd         (vif.dfi_cmd),
        .dfi_bank        (vif.dfi_bank),
        .dfi_row         (vif.dfi_row),
        .dfi_col         (vif.dfi_col),
        .dfi_wrdata_en   (vif.dfi_wrdata_en),
        .dfi_rddata_valid(vif.dfi_rddata_valid),
        .sva_fail_cnt    (vif.sva_fail_cnt),
        .proc_fail_cnt   (vif.proc_fail_cnt),
        .cov_act_cnt     (vif.cov_act_cnt),
        .cov_wr_cnt      (vif.cov_wr_cnt),
        .cov_rd_cnt      (vif.cov_rd_cnt),
        .cov_refab_cnt   (vif.cov_refab_cnt),
        .cov_refpb_cnt   (vif.cov_refpb_cnt)
    );

    // Global simulation watchdog
    int wd_limit = 50000;
    int wd_cyc   = 0;
    initial void'($value$plusargs("WATCHDOG_CYC=%d", wd_limit));
    always @(posedge clk) begin
        wd_cyc <= wd_cyc + 1;
        if (wd_cyc >= wd_limit)
            `uvm_fatal("GLOBAL_WD", $sformatf("Global simulation watchdog expired at cyc=%0d", wd_cyc))
    end

    initial begin
        uvm_config_db#(virtual g2a_if)::set(null, "*", "vif", vif);
        run_test("v21_g10_test");
    end
endmodule
