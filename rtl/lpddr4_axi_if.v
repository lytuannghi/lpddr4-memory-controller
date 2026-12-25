// AXI4 64-bit slave subset for G1 (1-line outstanding valid core)
// - Validates AxSIZE==3'b011 (8B), AxLEN==8'd7 (8 beats=64B), AxBURST==2'b01 (INCR),
//   AxADDR[5:0]==0 (64B aligned), AxADDR[31:30]==0 (high-bit decode before truncation),
//   and cfg_locked==1.
// - Any unsupported contract request returns SLVERR (2'b10) for full AxLEN+1 beats
//   (1..256 beats) on BOTH Write and Read without touching DRAM core.
`include "lpddr4_mc_defs.vh"

module lpddr4_axi_if #(
    parameter AXI_ADDR_W = 32,
    parameter AXI_DATA_W = 64,
    parameter AXI_ID_W   = 4
) (
    input  wire                    clk,
    input  wire                    rst_n,       // por_rst_n & warm_rst_n
    input  wire                    cfg_locked,

    // AXI4 Write Address channel
    input  wire [AXI_ID_W-1:0]     s_axi_awid,
    input  wire [AXI_ADDR_W-1:0]   s_axi_awaddr,
    input  wire [7:0]              s_axi_awlen,
    input  wire [2:0]              s_axi_awsize,
    input  wire [1:0]              s_axi_awburst,
    input  wire                    s_axi_awvalid,
    output wire                    s_axi_awready,

    // AXI4 Write Data channel
    input  wire [AXI_DATA_W-1:0]   s_axi_wdata,
    input  wire [AXI_DATA_W/8-1:0] s_axi_wstrb,
    input  wire                    s_axi_wlast,
    input  wire                    s_axi_wvalid,
    output wire                    s_axi_wready,

    // AXI4 Write Response channel
    output reg  [AXI_ID_W-1:0]     s_axi_bid,
    output reg  [1:0]              s_axi_bresp,
    output reg                     s_axi_bvalid,
    input  wire                    s_axi_bready,

    // AXI4 Read Address channel
    input  wire [AXI_ID_W-1:0]     s_axi_arid,
    input  wire [AXI_ADDR_W-1:0]   s_axi_araddr,
    input  wire [7:0]              s_axi_arlen,
    input  wire [2:0]              s_axi_arsize,
    input  wire [1:0]              s_axi_arburst,
    input  wire                    s_axi_arvalid,
    output wire                    s_axi_arready,

    // AXI4 Read Data channel
    output reg  [AXI_ID_W-1:0]     s_axi_rid,
    output reg  [AXI_DATA_W-1:0]   s_axi_rdata,
    output reg  [1:0]              s_axi_rresp,
    output reg                     s_axi_rlast,
    output reg                     s_axi_rvalid,
    input  wire                    s_axi_rready,

    // Core single-line request/response interface
    output reg                     req_valid,
    output reg                     req_is_write,
    output reg  [29:0]             req_addr,
    output reg  [AXI_ID_W-1:0]     req_id,
    output reg  [511:0]            req_wdata,
    output reg  [63:0]             req_wstrb,
    input  wire                    req_ready,
    input  wire                    rsp_valid,
    input  wire [511:0]            rsp_rdata,
    output wire                    rsp_ready,

    // Error & performance pulses
    output reg                     err_unsup_wr_pulse,
    output reg                     err_unsup_rd_pulse,
    output wire                    axi_stall_event,
    output wire                    perf_wr_retire,
    output wire                    perf_rd_retire
);
    // Write FSM
    localparam [1:0] W_IDLE      = 2'd0;
    localparam [1:0] W_RECV_DATA = 2'd1;
    localparam [1:0] W_SEND_REQ  = 2'd2;
    localparam [1:0] W_SEND_RESP = 2'd3;

    // Read FSM
    localparam [1:0] R_IDLE      = 2'd0;
    localparam [1:0] R_WAIT_CORE = 2'd1;
    localparam [1:0] R_SEND_DATA = 2'd2;
    localparam [1:0] R_SEND_ERR  = 2'd3;

    reg [1:0]          w_state, r_state;
    reg [AXI_ID_W-1:0] w_id_q, r_id_q;
    reg [29:0]         w_addr_q, r_addr_q;
    reg                w_err_q;
    reg [8:0]          w_beats_left_q, r_beats_left_q;
    reg [2:0]          w_beat_idx_q, r_beat_idx_q;
    reg [511:0]        w_data_buf_q, r_data_buf_q;
    reg [63:0]         w_strb_buf_q;

    // Check full AXI contract BEFORE truncating high address bits
    wire [2:0] r_next_idx = r_beat_idx_q + 3'd1;
    wire aw_high_ok = (AXI_ADDR_W <= 30) ? 1'b1 : (s_axi_awaddr[AXI_ADDR_W-1:30] == {(AXI_ADDR_W-30){1'b0}});
    wire ar_high_ok = (AXI_ADDR_W <= 30) ? 1'b1 : (s_axi_araddr[AXI_ADDR_W-1:30] == {(AXI_ADDR_W-30){1'b0}});

    wire aw_valid_contract = cfg_locked && aw_high_ok &&
                             (s_axi_awsize  == `AXI_SIZE_8B) &&
                             (s_axi_awlen   == `AXI_LEN_64B) &&
                             (s_axi_awburst == `AXI_BURST_INCR) &&
                             (s_axi_awaddr[5:0] == 6'b0);

    wire ar_valid_contract = cfg_locked && ar_high_ok &&
                             (s_axi_arsize  == `AXI_SIZE_8B) &&
                             (s_axi_arlen   == `AXI_LEN_64B) &&
                             (s_axi_arburst == `AXI_BURST_INCR) &&
                             (s_axi_araddr[5:0] == 6'b0);

    // Serialize valid DRAM core requests between W and R (errors never block valid side)
    wire core_busy_by_r = (r_state == R_WAIT_CORE);
    assign s_axi_awready = (w_state == W_IDLE) && !s_axi_bvalid;
    assign s_axi_wready  = (w_state == W_RECV_DATA);
    assign s_axi_arready = (r_state == R_IDLE) && !s_axi_rvalid;
    assign rsp_ready     = (w_state == W_SEND_REQ && req_is_write) || (r_state == R_WAIT_CORE);

    assign axi_stall_event = (s_axi_wready && !s_axi_wvalid) ||
                             (s_axi_bvalid && !s_axi_bready) ||
                             (s_axi_rvalid && !s_axi_rready);

    // Retire counters strictly fire at AXI B / RLAST handshake for VALID transactions only
    assign perf_wr_retire = s_axi_bvalid && s_axi_bready && (w_state == W_SEND_RESP) && !w_err_q;
    assign perf_rd_retire = s_axi_rvalid && s_axi_rready && s_axi_rlast && (r_state == R_SEND_DATA);

    // Track whether W has already launched its valid request to core
    reg w_req_launched_q;
    reg r_req_launched_q;

    // Arbitrate req_* cleanly: W has strict priority over R when neither is in flight (spec §6)
    wire w_wants_core = (w_state == W_SEND_REQ) && !w_req_launched_q;
    wire r_wants_core = (r_state == R_WAIT_CORE) && !r_req_launched_q;
    wire core_inflight = w_req_launched_q || r_req_launched_q;
    // s_axi_wlast is validated externally as master stimulus (spec §4.1)
    wire _unused_axi_ok = &{1'b0, s_axi_wlast, core_busy_by_r, 1'b0};

    always @(posedge clk) begin
        if (!rst_n) begin
            w_state            <= W_IDLE;
            r_state            <= R_IDLE;
            w_id_q             <= {AXI_ID_W{1'b0}};
            r_id_q             <= {AXI_ID_W{1'b0}};
            w_addr_q           <= 30'd0;
            r_addr_q           <= 30'd0;
            w_err_q            <= 1'b0;
            w_beats_left_q     <= 9'd0;
            r_beats_left_q     <= 9'd0;
            w_beat_idx_q       <= 3'd0;
            r_beat_idx_q       <= 3'd0;
            w_data_buf_q       <= 512'd0;
            r_data_buf_q       <= 512'd0;
            w_strb_buf_q       <= 64'd0;
            s_axi_bid          <= {AXI_ID_W{1'b0}};
            s_axi_bresp        <= `AXI_RESP_OKAY;
            s_axi_bvalid       <= 1'b0;
            s_axi_rid          <= {AXI_ID_W{1'b0}};
            s_axi_rdata        <= {AXI_DATA_W{1'b0}};
            s_axi_rresp        <= `AXI_RESP_OKAY;
            s_axi_rlast        <= 1'b0;
            s_axi_rvalid       <= 1'b0;
            req_valid          <= 1'b0;
            req_is_write       <= 1'b0;
            req_addr           <= 30'd0;
            req_id             <= {AXI_ID_W{1'b0}};
            req_wdata          <= 512'd0;
            req_wstrb          <= 64'd0;
            w_req_launched_q   <= 1'b0;
            r_req_launched_q   <= 1'b0;
            err_unsup_wr_pulse <= 1'b0;
            err_unsup_rd_pulse <= 1'b0;
        end else begin
            err_unsup_wr_pulse <= 1'b0;
            err_unsup_rd_pulse <= 1'b0;

            // Default clear req_valid once accepted
            if (req_valid && req_ready) begin
                req_valid <= 1'b0;
            end

            // Core launch arbiter (single request in flight at a time in G1; W beats R on tie)
            if (!req_valid && !core_inflight) begin
                if (w_wants_core) begin
                    req_valid        <= 1'b1;
                    req_is_write     <= 1'b1;
                    req_addr         <= w_addr_q;
                    req_id           <= w_id_q;
                    req_wdata        <= w_data_buf_q;
                    req_wstrb        <= w_strb_buf_q;
                    w_req_launched_q <= 1'b1;
                end else if (r_wants_core) begin
                    req_valid        <= 1'b1;
                    req_is_write     <= 1'b0;
                    req_addr         <= r_addr_q;
                    req_id           <= r_id_q;
                    req_wdata        <= 512'd0;
                    req_wstrb        <= 64'd0;
                    r_req_launched_q <= 1'b1;
                end
            end

            // Write FSM
            case (w_state)
                W_IDLE: begin
                    if (s_axi_awvalid && s_axi_awready) begin
                        w_id_q         <= s_axi_awid;
                        w_addr_q       <= s_axi_awaddr[29:0];
                        w_err_q        <= !aw_valid_contract;
                        w_beats_left_q <= {1'b0, s_axi_awlen} + 9'd1;
                        w_beat_idx_q   <= 3'd0;
                        w_data_buf_q   <= 512'd0;
                        w_strb_buf_q   <= 64'd0;
                        if (!aw_valid_contract)
                            err_unsup_wr_pulse <= 1'b1;
                        w_state <= W_RECV_DATA;
                    end
                end
                W_RECV_DATA: begin
                    if (s_axi_wvalid && s_axi_wready) begin
                        if (!w_err_q) begin
                            w_data_buf_q[{w_beat_idx_q, 6'b0} +: 64] <= s_axi_wdata;
                            w_strb_buf_q[{w_beat_idx_q, 3'b0} +:  8] <= s_axi_wstrb;
                            w_beat_idx_q <= w_beat_idx_q + 3'd1;
                        end
                        if (w_beats_left_q == 9'd1) begin
                            w_beats_left_q <= 9'd0;
                            if (w_err_q) begin
                                s_axi_bid    <= w_id_q;
                                s_axi_bresp  <= `AXI_RESP_SLVERR;
                                s_axi_bvalid <= 1'b1;
                                w_state      <= W_SEND_RESP;
                            end else begin
                                w_state <= W_SEND_REQ;
                            end
                        end else begin
                            w_beats_left_q <= w_beats_left_q - 9'd1;
                        end
                    end
                end
                W_SEND_REQ: begin
                    if (w_req_launched_q && rsp_valid) begin
                        w_req_launched_q <= 1'b0;
                        s_axi_bid        <= w_id_q;
                        s_axi_bresp      <= `AXI_RESP_OKAY;
                        s_axi_bvalid     <= 1'b1;
                        w_state          <= W_SEND_RESP;
                    end
                end
                W_SEND_RESP: begin
                    if (s_axi_bvalid && s_axi_bready) begin
                        s_axi_bvalid <= 1'b0;
                        w_state      <= W_IDLE;
                    end
                end
                default: w_state <= W_IDLE;
            endcase

            // Read FSM
            case (r_state)
                R_IDLE: begin
                    if (s_axi_arvalid && s_axi_arready) begin
                        r_id_q         <= s_axi_arid;
                        r_addr_q       <= s_axi_araddr[29:0];
                        r_beats_left_q <= {1'b0, s_axi_arlen} + 9'd1;
                        r_beat_idx_q   <= 3'd0;
                        if (!ar_valid_contract) begin
                            err_unsup_rd_pulse <= 1'b1;
                            s_axi_rid          <= s_axi_arid;
                            s_axi_rdata        <= {AXI_DATA_W{1'b0}};
                            s_axi_rresp        <= `AXI_RESP_SLVERR;
                            s_axi_rlast        <= (s_axi_arlen == 8'd0);
                            s_axi_rvalid       <= 1'b1;
                            r_state            <= R_SEND_ERR;
                        end else begin
                            r_state <= R_WAIT_CORE;
                        end
                    end
                end
                R_WAIT_CORE: begin
                    if (r_req_launched_q && rsp_valid) begin
                        r_req_launched_q <= 1'b0;
                        r_data_buf_q     <= rsp_rdata;
                        r_beat_idx_q     <= 3'd0;
                        s_axi_rid        <= r_id_q;
                        s_axi_rdata      <= rsp_rdata[63:0];
                        s_axi_rresp      <= `AXI_RESP_OKAY;
                        s_axi_rlast      <= 1'b0;
                        s_axi_rvalid     <= 1'b1;
                        r_state          <= R_SEND_DATA;
                    end
                end
                R_SEND_DATA: begin
                    if (s_axi_rvalid && s_axi_rready) begin
                        if (r_beat_idx_q == 3'd7) begin
                            s_axi_rvalid <= 1'b0;
                            s_axi_rlast  <= 1'b0;
                            r_state      <= R_IDLE;
                        end else begin
                            r_beat_idx_q <= r_next_idx;
                            s_axi_rdata  <= r_data_buf_q[{r_next_idx, 6'b0} +: 64];
                            s_axi_rlast  <= (r_next_idx == 3'd7);
                        end
                    end
                end
                R_SEND_ERR: begin
                    if (s_axi_rvalid && s_axi_rready) begin
                        if (r_beats_left_q == 9'd1) begin
                            s_axi_rvalid   <= 1'b0;
                            s_axi_rlast    <= 1'b0;
                            r_beats_left_q <= 9'd0;
                            r_state        <= R_IDLE;
                        end else begin
                            r_beats_left_q <= r_beats_left_q - 9'd1;
                            s_axi_rdata    <= {AXI_DATA_W{1'b0}};
                            s_axi_rresp    <= `AXI_RESP_SLVERR;
                            s_axi_rlast    <= (r_beats_left_q == 9'd2);
                        end
                    end
                end
                default: r_state <= R_IDLE;
            endcase
        end
    end
endmodule
