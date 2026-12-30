`timescale 1ps/1ps
`include "lpddr4_mc_defs.vh"

module tb_g5_mc_gls;
    reg         clk;
    reg         por_rst_n;
    reg         warm_rst_n;

    reg         psel, penable, pwrite;
    reg  [11:0] paddr;
    reg  [31:0] pwdata;
    wire [31:0] prdata;
    wire        pready, pslverr;

    reg  [3:0]  awid, arid;
    reg  [31:0] awaddr, araddr;
    reg  [7:0]  awlen, arlen;
    reg  [2:0]  awsize, arsize;
    reg  [1:0]  awburst, arburst;
    reg         awvalid, wlast, wvalid, bready, arvalid, rready;
    reg  [63:0] wdata;
    reg  [7:0]  wstrb;
    wire        awready, wready, bvalid, arready, rlast, rvalid;
    wire [3:0]  bid, rid;
    wire [1:0]  bresp, rresp;
    wire [63:0] rdata;

    wire        dfi_cmd_valid, dfi_wrdata_en, dfi_rddata_valid;
    wire [2:0]  dfi_cmd, dfi_bank;
    wire [14:0] dfi_row;
    wire [5:0]  dfi_col;
    wire [63:0] dfi_wrdata, dfi_rddata, dfi_rddata_raw;
    wire        dfi_rddata_valid_raw;
    wire [7:0]  dfi_wrdata_strb;
    wire [31:0] dram_proto_err;

    // 5.0 ns PHY DFI CK->Q delay so u_dut samples past post-CTS clock-tree latency (~1.3 ns)
    assign #5000 dfi_rddata_valid = dfi_rddata_valid_raw;
    assign #5000 dfi_rddata       = dfi_rddata_raw;

    // Post-layout Sky130A netlist (no module parameters after synthesis/P&R)
    lpddr4_mc_top u_dut (
        .clk(clk), .por_rst_n(por_rst_n), .warm_rst_n(warm_rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite),
        .paddr(paddr), .pwdata(pwdata), .prdata(prdata),
        .pready(pready), .pslverr(pslverr),
        .s_axi_awid(awid), .s_axi_awaddr(awaddr), .s_axi_awlen(awlen),
        .s_axi_awsize(awsize), .s_axi_awburst(awburst),
        .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wlast(wlast),
        .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bid(bid), .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_arid(arid), .s_axi_araddr(araddr), .s_axi_arlen(arlen),
        .s_axi_arsize(arsize), .s_axi_arburst(arburst),
        .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rid(rid), .s_axi_rdata(rdata), .s_axi_rresp(rresp),
        .s_axi_rlast(rlast), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .dfi_cmd_valid(dfi_cmd_valid), .dfi_cmd(dfi_cmd),
        .dfi_bank(dfi_bank), .dfi_row(dfi_row), .dfi_col(dfi_col),
        .dfi_wrdata_en(dfi_wrdata_en), .dfi_wrdata(dfi_wrdata),
        .dfi_wrdata_strb(dfi_wrdata_strb),
        .dfi_rddata_valid(dfi_rddata_valid), .dfi_rddata(dfi_rddata)
    );

    lpddr4_dram_model #(.MAX_LINES(4096), .RL_CFG(20)) u_dram (
        .clk(clk), .rst_n(por_rst_n), .warm_rst_n(warm_rst_n),
        .dfi_cmd_valid(dfi_cmd_valid), .dfi_cmd(dfi_cmd),
        .dfi_bank(dfi_bank), .dfi_row(dfi_row), .dfi_col(dfi_col),
        .dfi_wrdata_en(dfi_wrdata_en), .dfi_wrdata(dfi_wrdata),
        .dfi_wrdata_strb(dfi_wrdata_strb),
        .dfi_rddata_valid(dfi_rddata_valid_raw), .dfi_rddata(dfi_rddata_raw),
        .proto_err_cnt(dram_proto_err)
    );

    // 20.0 MHz physical Sky130A clock = 50,000 ps period (25,000 ps half-period)
    initial begin
        clk = 1'b0;
        forever #25000 clk = ~clk;
    end

`ifdef USE_SDF
    initial begin
        $display("GLS_INFO: annotating %s onto u_dut", `SDF_PATH); $fflush;
        $sdf_annotate(`SDF_PATH, u_dut);
    end
`endif

    // Optional FF-level CK->Q monitor (auto-discovered by run_g2b_gls.sh)
`ifdef MON_FF_INST
    time ff_clk_ps = 0;
    integer ff_ck2q_prints = 0;
    always @(posedge u_dut.`MON_FF_INST.CLK) ff_clk_ps = $time;
    always @(u_dut.`MON_FF_INST.Q) begin
        if (ff_clk_ps > 0 && $time >= ff_clk_ps && ($time - ff_clk_ps) < 5000 && ff_ck2q_prints < 8) begin
            ff_ck2q_prints = ff_ck2q_prints + 1;
            $display("MON_FF_CK2Q: t=%0tps Q=%b delta=%0tps", $time, u_dut.`MON_FF_INST.Q, ($time - ff_clk_ps));
        end
    end
`endif

    // Independent DFI cycle counter & REFab gap tracker
    integer cyc = 0;
    integer ref_arm = 0;
    integer ref_last_cyc = 0;
    integer ref_count = 0;
    integer ref_max_gap = 0;
    integer ref_trefi_lim = 125;
    integer ref_wd_errs = 0;
    integer gap_tmp;

    always @(posedge clk) begin
        cyc <= cyc + 1;
        if (ref_arm) begin
            if (dfi_cmd_valid === 1'b1 && dfi_cmd === `DFI_CMD_REFAB) begin
                gap_tmp = cyc - ref_last_cyc;
                ref_count = ref_count + 1;
                if (gap_tmp > ref_max_gap) ref_max_gap = gap_tmp;
                if (gap_tmp > ref_trefi_lim) begin
                    ref_wd_errs = ref_wd_errs + 1;
                    $display("GLS_REF_VIO: cyc=%0d gap=%0d > tREFI=%0d", cyc, gap_tmp, ref_trefi_lim); $fflush;
                end
                ref_last_cyc = cyc;
            end else if ((cyc - ref_last_cyc) > ref_trefi_lim) begin
                ref_wd_errs = ref_wd_errs + 1;
                $display("GLS_REF_MISS: cyc=%0d elapsed=%0d > tREFI=%0d", cyc, (cyc - ref_last_cyc), ref_trefi_lim); $fflush;
            end
        end
    end

    // Top-level CK->Q timing edge tracker on dfi_cmd_valid
    time last_top_clk_ps = 0;
    integer top_edge_prints = 0;
    always @(posedge clk) last_top_clk_ps = $time;
    always @(dfi_cmd_valid or pready) begin
        if ($time > 200000 && top_edge_prints < 10) begin
            top_edge_prints = top_edge_prints + 1;
            $display("GLS_TOP_EDGE: t=%0tps rel_clk=%0tps dfi_cmd_valid=%b pready=%b",
                     $time, ($time - last_top_clk_ps), dfi_cmd_valid, pready); $fflush;
        end
    end

    integer checks = 0;
    integer mismatches = 0;

    task init_pins;
        begin
            por_rst_n = 0; warm_rst_n = 1;
            psel = 0; penable = 0; pwrite = 0; paddr = 0; pwdata = 0;
            awid = 0; awaddr = 0; awlen = 0; awsize = 0; awburst = 0; awvalid = 0;
            wdata = 0; wstrb = 0; wlast = 0; wvalid = 0; bready = 1;
            arid = 0; araddr = 0; arlen = 0; arsize = 0; arburst = 0; arvalid = 0; rready = 1;
        end
    endtask

    task apb_wr(input [11:0] addr, input [31:0] data);
        begin
            @(negedge clk);
            psel = 1; penable = 0; pwrite = 1; paddr = addr; pwdata = data;
            @(negedge clk);
            penable = 1;
            @(negedge clk);
            psel = 0; penable = 0; pwrite = 0;
        end
    endtask

    task apb_rd(input [11:0] addr, output [31:0] val);
        begin
            @(negedge clk);
            psel = 1; penable = 0; pwrite = 0; paddr = addr;
            @(negedge clk);
            penable = 1;
            @(posedge clk); #5000;
            val = prdata;
            @(negedge clk);
            psel = 0; penable = 0;
        end
    endtask

    task send_aw(input [31:0] addr, input [3:0] id);
        integer t;
        begin
            @(negedge clk);
            awid = id; awaddr = addr; awlen = 8'd7; awsize = 3'd3; awburst = 2'd1; awvalid = 1'b1;
            t = 0;
            while (t < 1000) begin
                @(posedge clk);
                if (awready === 1'b1) begin
                    @(negedge clk); awvalid = 1'b0;
                    t = 9999;
                end else t = t + 1;
            end
            if (t == 1000) begin mismatches = mismatches + 1; $display("GLS_TIMEOUT: AW"); end
        end
    endtask

    task send_w_burst(input [63:0] base_val, input [7:0] mask);
        integer b, t;
        begin
            for (b = 0; b < 8; b = b + 1) begin
                @(negedge clk);
                wdata = base_val + b;
                wstrb = mask;
                wlast = (b == 7);
                wvalid = 1'b1;
                t = 0;
                while (t < 1000) begin
                    @(posedge clk);
                    if (wready === 1'b1) t = 9999;
                    else t = t + 1;
                end
                if (t == 1000) begin mismatches = mismatches + 1; $display("GLS_TIMEOUT: W%0d", b); end
            end
            @(negedge clk); wvalid = 1'b0; wlast = 1'b0;
        end
    endtask

    task wait_b(input [3:0] exp_id, input [1:0] exp_resp, input integer stall_cyc);
        integer t, k;
        reg [3:0] h_id;
        reg [1:0] h_resp;
        begin
            if (stall_cyc > 0) begin @(negedge clk); bready = 1'b0; end
            @(posedge clk);
            t = 0;
            while (t < 1000 && bvalid !== 1'b1) begin
                @(posedge clk); t = t + 1;
            end
            checks = checks + 1;
            if (bvalid !== 1'b1) begin
                mismatches = mismatches + 1;
                $display("GLS_TIMEOUT: BVALID");
            end else begin
                h_id = bid; h_resp = bresp;
                for (k = 0; k < stall_cyc; k = k + 1) begin
                    @(posedge clk);
                    if (bvalid !== 1'b1 || bid !== h_id || bresp !== h_resp) begin
                        mismatches = mismatches + 1;
                        $display("GLS_B_STAB_ERR: bid=%0d bresp=%0d", bid, bresp);
                    end
                end
                if (stall_cyc > 0) begin @(negedge clk); bready = 1'b1; @(posedge clk); end
                if (h_id !== exp_id || h_resp !== exp_resp) begin
                    mismatches = mismatches + 1;
                    $display("GLS_B_MISMATCH: got=(%0d,%0d) exp=(%0d,%0d)", h_id, h_resp, exp_id, exp_resp);
                end else begin
                    $display("GLS_B_OK: bid=%0d bresp=%0d stall=%0d", h_id, h_resp, stall_cyc);
                end
            end
        end
    endtask

    task send_ar(input [31:0] addr, input [3:0] id);
        integer t;
        begin
            @(negedge clk);
            arid = id; araddr = addr; arlen = 8'd7; arsize = 3'd3; arburst = 2'd1; arvalid = 1'b1;
            t = 0;
            while (t < 1000) begin
                @(posedge clk);
                if (arready === 1'b1) begin
                    @(negedge clk); arvalid = 1'b0;
                    t = 9999;
                end else t = t + 1;
            end
            if (t == 1000) begin mismatches = mismatches + 1; $display("GLS_TIMEOUT: AR"); end
        end
    endtask

    task check_r_burst(input [3:0] exp_id, input [63:0] exp_base, input [63:0] exp_mask64, input [63:0] old_base, input integer stall_cyc);
        integer b, t, k;
        reg [63:0] exp_w, h_data;
        reg [3:0]  h_id;
        reg [1:0]  h_resp;
        reg        h_last;
        begin
            for (b = 0; b < 8; b = b + 1) begin
                if (b == 0 && stall_cyc > 0) begin @(negedge clk); rready = 1'b0; end
                t = 0;
                while (t < 1200 && rvalid !== 1'b1) begin
                    @(posedge clk); t = t + 1;
                end
                if (b == 0 && stall_cyc > 0) begin
                    h_id = rid; h_resp = rresp; h_data = rdata; h_last = rlast;
                    for (k = 0; k < stall_cyc; k = k + 1) begin
                        @(posedge clk);
                        if (rvalid !== 1'b1 || rid !== h_id || rresp !== h_resp || rdata !== h_data || rlast !== h_last) begin
                            mismatches = mismatches + 1;
                            $display("GLS_R_STAB_ERR: b=%0d", b);
                        end
                    end
                    @(negedge clk); rready = 1'b1;
                    @(posedge clk);
                end
                checks = checks + 1;
                exp_w = ((exp_base + b) & exp_mask64) | ((old_base + b) & ~exp_mask64);
                if (rvalid !== 1'b1 || rid !== exp_id || rresp !== 2'b00 || rdata !== exp_w || rlast !== (b == 7)) begin
                    mismatches = mismatches + 1;
                    $display("GLS_R_MISMATCH: b=%0d got=(id=%0d r=%0d l=%b d=0x%016h) exp=(id=%0d r=0 l=%b d=0x%016h)",
                             b, rid, rresp, rlast, rdata, exp_id, (b == 7), exp_w);
                end
                if (b < 7) @(posedge clk);
            end
            $display("GLS_R_OK: rid=%0d stall=%0d", exp_id, stall_cyc);
        end
    endtask

    reg [31:0] rval, fwd_cnt, refpb_cnt;
    integer offset;

    initial begin
        init_pins();
        repeat (5) @(posedge clk);
        @(negedge clk); por_rst_n = 1'b1;
        repeat (28) @(posedge clk);

`ifdef VIOLATE_TIMING
        $display("GLS_MODE: INTENTIONAL_TIMING_VIOLATION (sweeping writable APB + AXI inputs near posedge clk)"); $fflush;
        for (offset = -500; offset <= 2500; offset = offset + 50) begin
            @(negedge clk);
            psel = 1'b1; penable = 1'b1; pwrite = 1'b1; paddr = `CSR_ADDR_MAP_CFG; pwdata = 32'h0;
            awvalid = 1'b0; arvalid = 1'b0; wvalid = 1'b0; wdata = 64'h0;
            #(25000 + offset);
            pwdata = 32'h0000_0003;
            awvalid = 1'b1; arvalid = 1'b1; wvalid = 1'b1; wdata = 64'hFFFF_FFFF_FFFF_FFFF;
            #2000;
            psel = 1'b0; penable = 1'b0; pwrite = 1'b0; pwdata = 32'h0;
            awvalid = 1'b0; arvalid = 1'b0; wvalid = 1'b0; wdata = 64'h0;
        end
        repeat (4) @(posedge clk);
        $display("GLS_VIOL_END: t=%0tps", $time); $fflush;
        $finish;
`else
        $display("GLS_MODE: FULL_POST_LAYOUT_CHECK (20.0 MHz / 50.0 ns)"); $fflush;

        // 1) Cold POR unlocked check -> IP_VERSION=0x00020004 -> Configure & Lock -> Warm Reset preserves lock + tREFI
        apb_rd(`CSR_VERSION, rval);
        checks = checks + 1;
        if (rval !== 32'h0002_0004) begin mismatches = mismatches + 1; $display("GLS_VER_ERR: VERSION=0x%08h", rval); $fflush; end
        apb_rd(`CSR_STATUS, rval);
        checks = checks + 1;
        if (rval[0] !== 1'b0) begin mismatches = mismatches + 1; $display("GLS_POR_ERR: STATUS=0x%08h", rval); $fflush; end
        apb_wr(`CSR_ADDR_MAP_CFG, 32'd0);
        apb_wr(`CSR_REF_CFG, 32'h0018_007D); // tRFCab=24, tREFI=125 (>= min_trefi 114!)
        apb_wr(`CSR_CTRL, 32'h0000_0043);    // lock=1, FR-FCFS=1, hit_cap=4
        apb_rd(`CSR_STATUS, rval);
        checks = checks + 1;
        if (rval[0] !== 1'b1) begin mismatches = mismatches + 1; $display("GLS_LOCK_ERR: STATUS=0x%08h", rval); $fflush; end

        @(negedge clk); warm_rst_n = 1'b0;
        repeat (5) @(posedge clk);
        @(negedge clk); warm_rst_n = 1'b1;
        repeat (28) @(posedge clk);
        apb_rd(`CSR_STATUS, rval);
        checks = checks + 1;
        if (rval[0] !== 1'b1) begin mismatches = mismatches + 1; $display("GLS_WARM_LOCK_ERR: STATUS=0x%08h", rval); $fflush; end
        apb_rd(`CSR_REF_CFG, rval);
        checks = checks + 1;
        if (rval !== 32'h0018_007D) begin mismatches = mismatches + 1; $display("GLS_WARM_REF_ERR: REF_CFG=0x%08h", rval); $fflush; end
        $display("GLS_RESET_OK: cold+warm lock & REF_CFG preserved"); $fflush;

        // 2) Full 64B WR + partial WSTRB overwrite across 2 banks + AXI B/R stalls (10 cyc)
        send_aw(32'h0000_0000, 4'd1);
        send_w_burst(64'hA0A1_A2A3_A4A5_A6A0, 8'hFF);
        wait_b(4'd1, 2'b00, 10);

        send_aw(32'h0000_1000, 4'd2);
        send_w_burst(64'hB0B1_B2B3_B4B5_B6B0, 8'hFF);
        wait_b(4'd2, 2'b00, 0);

        // Partial strobe overwrite on bank 0 (alternating bytes 0xAA mask)
        send_aw(32'h0000_0000, 4'd3);
        send_w_burst(64'h5555_5555_5555_5550, 8'hAA);
        wait_b(4'd3, 2'b00, 0);

        send_ar(32'h0000_0000, 4'd4);
        check_r_burst(4'd4, 64'h5555_5555_5555_5550, 64'hFF00_FF00_FF00_FF00, 64'hA0A1_A2A3_A4A5_A6A0, 10);

        send_ar(32'h0000_1000, 4'd5);
        check_r_burst(4'd5, 64'hB0B1_B2B3_B4B5_B6B0, 64'hFFFF_FFFF_FFFF_FFFF, 64'h0, 0);

        // 3) Refresh deadline under 270-cycle RREADY=0 stall (independent DFI watchdog!)
        ref_trefi_lim = 125;
        ref_last_cyc  = cyc;
        ref_count     = 0;
        ref_max_gap   = 0;
        ref_wd_errs   = 0;
        ref_arm       = 1;
        @(negedge clk); rready = 1'b0;
        send_ar(32'h0000_1000, 4'd6);
        repeat (270) @(posedge clk);
        ref_arm = 0;
        @(negedge clk); rready = 1'b1;
        @(posedge clk);
        check_r_burst(4'd6, 64'hB0B1_B2B3_B4B5_B6B0, 64'hFFFF_FFFF_FFFF_FFFF, 64'h0, 0);

        apb_rd(`CSR_ERR_STATUS, rval);
        checks = checks + 1;
        if ((rval & 32'h8) != 0 || ref_count < 2 || ref_wd_errs != 0) begin
            mismatches = mismatches + 1;
            $display("GLS_REF_FAIL: ref_cnt=%0d max_gap=%0d wd_errs=%0d err=0x%08h",
                     ref_count, ref_max_gap, ref_wd_errs, rval); $fflush;
        end else begin
            $display("GLS_REF_OK: ref_cnt=%0d max_gap=%0d/%0d err=0x%08h",
                     ref_count, ref_max_gap, ref_trefi_lim, rval); $fflush;
        end

        // 4) v2.0 Features in GLS: Check dram_proto_err BEFORE Cold POR -> T=64 + WD + REFpb + W2R Forwarding
        checks = checks + 1;
        if (dram_proto_err !== 32'd0) begin
            mismatches = mismatches + 1;
            $display("GLS_DRAM_ERR_PRE_POR: %0d", dram_proto_err); $fflush;
        end
        @(negedge clk); por_rst_n = 1'b0;
        repeat (5) @(posedge clk);
        @(negedge clk); por_rst_n = 1'b1;
        repeat (28) @(posedge clk);
        apb_wr(`CSR_ADDR_MAP_CFG, 32'd0);
        apb_wr(`CSR_POLICY_CFG_0, 32'd64);
        apb_wr(`CSR_POLICY_CFG_1, 32'h0008_3313); // hi=3, lo=1, idle_drain=1, w2r_fwd=1, cap=3, starve=8
        apb_wr(`CSR_REF_CFG,      32'h0018_05A0); // tRFCab=24, tREFI=1440 (tREFIpb=180)
        apb_wr(`CSR_REF_CFG_1,    32'h0010_0001); // ref_mode_pb=1, tRFCpb=16
        apb_wr(`CSR_CTRL,         32'h0000_0143); // lock=1, FR-FCFS=1, hit_cap=4, row_policy=1 (TIMEOUT)
        apb_rd(`CSR_CTRL, rval);
        checks = checks + 1;
        if (rval[0] !== 1'b1) begin mismatches = mismatches + 1; $display("GLS_V2_LOCK_ERR: CTRL=0x%08h", rval); $fflush; end

        // Overlapping W1(0xF0) -> W2(0xAF) -> R while holding bready=0 -> exercises W2R forwarding!
        @(negedge clk); bready = 1'b0;
        send_aw(32'h0000_2000, 4'd7);
        send_w_burst(64'h1111_2222_3333_4400, 8'hF0);
        send_aw(32'h0000_2000, 4'd8);
        send_w_burst(64'hAAAA_BBBB_CCCC_DD00, 8'hAF);
        send_ar(32'h0000_2000, 4'd9);
        // Combined expected: upper nibble 0xF0 from W1, overwritten by W2's 0xAF ->
        // mask 0xAF = bytes {7,5,3,2,1,0} from W2, bytes {6,4} from W1!
        check_r_burst(4'd9, 64'hAAAA_BBBB_CCCC_DD00, 64'hFF00_FF00_FFFF_FFFF, 64'h1111_2222_3333_4400, 0);
        @(negedge clk); bready = 1'b1;
        wait_b(4'd7, 2'b00, 0);
        wait_b(4'd8, 2'b00, 0);

        // Wait 200 cycles for REFpb + Idle Timeout T=64 to fire
        repeat (200) @(posedge clk);
        apb_wr(`CSR_PERF_CTRL, 32'd1);
        apb_rd(`CSR_PERF_W2R_FWD_CNT, fwd_cnt);
        apb_rd(`CSR_PERF_REFPB_CNT,   refpb_cnt);
        checks = checks + 1;
        if (^fwd_cnt === 1'bx || ^refpb_cnt === 1'bx || fwd_cnt < 1 || refpb_cnt < 1) begin
            mismatches = mismatches + 1;
            $display("GLS_V2_FEAT_FAIL: fwd_cnt=%0d refpb_cnt=%0d", fwd_cnt, refpb_cnt); $fflush;
        end else begin
            $display("GLS_V2_FEAT_OK: fwd_cnt=%0d refpb_cnt=%0d", fwd_cnt, refpb_cnt); $fflush;
        end

        checks = checks + 1;
        if (dram_proto_err !== 32'd0) begin
            mismatches = mismatches + 1;
            $display("GLS_DRAM_ERR: %0d", dram_proto_err); $fflush;
        end

        $display("GLS_SUMMARY: status=%s checks=%0d mismatches=%0d dram_err=%0d ref_cnt=%0d ref_max_gap=%0d v2_fwd=%0d v2_refpb=%0d",
                 (mismatches == 0) ? "PASS" : "FAIL", checks, mismatches, dram_proto_err, ref_count, ref_max_gap, fwd_cnt, refpb_cnt); $fflush;
        $finish;
`endif
    end
endmodule
