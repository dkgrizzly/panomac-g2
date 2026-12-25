// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-Room Dual-Bank Lockstep DDR2 Controller (2 x MT47H32M16NF-25E = 128 MB)
// Synchronous clk_50 SoC bus interface with build-time DDR2_CLK_MHZ = 50 | 100.
// Supports single R/W, BL=4 (4-word / 16-byte) burst R/W, and wide streaming R/W.

`timescale 1ns / 1ps

module ddr2_ctrl #(
    parameter integer SIM_FAST_INIT = 0,
    parameter integer MEM_ADDR_W    = 27,  // [26:2] -> 128 MB
    parameter integer DDR2_CLK_MHZ  = 100  // 50 or 100
) (
    input  wire                  clk_50,
    input  wire                  clk_100,
    input  wire                  clk_100_90,
    input  wire                  clk_100_rd,
    input  wire                  rst_n,
    input  wire [2:0]            rd_tap,

    // Memory Bus Slave (clk_50 domain)
    output wire                  mem_init_done,
    input  wire                  mem_req,
    input  wire                  mem_we,
    input  wire                  mem_burst,
    input  wire [1:0]            mem_stream,
    input  wire [MEM_ADDR_W-1:2] mem_addr,
    input  wire [31:0]           mem_wdata,
    input  wire [31:0]           mem_wdata1,
    input  wire [31:0]           mem_wdata2,
    input  wire [31:0]           mem_wdata3,
    input  wire [3:0]            mem_wstrb,
    input  wire [3:0]            mem_wstrb1,
    input  wire [3:0]            mem_wstrb2,
    input  wire [3:0]            mem_wstrb3,
    output reg  [31:0]           mem_rdata,
    output reg  [31:0]           mem_rdata_hi,
    output reg                   mem_rvalid,
    output reg                   mem_rvalid_wide,
    output wire                  mem_ready,

    // DDR2A Pads (Bank 3)
    output wire                  ddr2a_ck_p,
    output wire                  ddr2a_ck_n,
    output wire                  ddr2a_cke,
    output wire                  ddr2a_odt,
    output wire                  ddr2a_ras_n,
    output wire                  ddr2a_cas_n,
    output wire                  ddr2a_we_n,
    output wire [2:0]            ddr2a_ba,
    output wire [12:0]           ddr2a_a,
    output wire [1:0]            ddr2a_dm,
    inout  wire [15:0]           ddr2a_dq,
    inout  wire [1:0]            ddr2a_dqs_p,
    inout  wire [1:0]            ddr2a_dqs_n,

    // DDR2B Pads (Bank 1)
    output wire                  ddr2b_ck_p,
    output wire                  ddr2b_ck_n,
    output wire                  ddr2b_cke,
    output wire                  ddr2b_odt,
    output wire                  ddr2b_ras_n,
    output wire                  ddr2b_cas_n,
    output wire                  ddr2b_we_n,
    output wire [2:0]            ddr2b_ba,
    output wire [12:0]           ddr2b_a,
    output wire [1:0]            ddr2b_dm,
    inout  wire [15:0]           ddr2b_dq,
    inout  wire [1:0]            ddr2b_dqs_p,
    inout  wire [1:0]            ddr2b_dqs_n
);

    localparam integer IS_100 = (DDR2_CLK_MHZ == 100);

    // -------------------------------------------------------------------------
    // Timing Constants (scaled for DDR2_CLK_MHZ = 50 or 100, DLL disabled, CL=3)
    // -------------------------------------------------------------------------
    localparam [15:0] INIT_WAIT_CYCLES = (SIM_FAST_INIT != 0) ? (IS_100 ? 16'd64 : 16'd32) :
                                         (IS_100 ? 16'd20400 : 16'd10200);
    localparam [15:0] INIT_CKE_CYCLES  = (SIM_FAST_INIT != 0) ? (IS_100 ? 16'd16 : 16'd8) :
                                         (IS_100 ? 16'd48 : 16'd24);
    localparam [9:0]  TREFI_CYCLES     = IS_100 ? 10'd640 : 10'd280; // <=7.8 us with stream headroom

    localparam [3:0]
        WAIT_TRP  = IS_100 ? 4'd2  : 4'd1, // >=15 ns
        WAIT_TRCD = IS_100 ? 4'd2  : 4'd1, // >=15 ns
        WAIT_TRFC = IS_100 ? 4'd11 : 4'd5, // >=105 ns (512Mb DDR2)
        WAIT_TMRD = IS_100 ? 4'd2  : 4'd1, // >=2 tCK
        WAIT_TWR  = IS_100 ? 4'd3  : 4'd2, // >=15 ns write recovery
        WAIT_RD   = IS_100 ? 4'd8  : 4'd5; // CL=3 + PHY pipeline latency

    // EMR1 = 0x0001 (DLL Disabled <= 125 MHz, AL=0)
    // MR   = 0x0432 (WR=3 tCK, CL=3, Sequential, BL=4)
    localparam [12:0] EMR2_VAL     = 13'h0000;
    localparam [12:0] EMR3_VAL     = 13'h0000;
    localparam [12:0] EMR1_OCD_DEF = 13'h0381;
    localparam [12:0] EMR1_OCD_EX  = 13'h0001;
    localparam [12:0] MR_VAL       = 13'h0432;

    wire clk_ddr = IS_100 ? clk_100 : clk_50;

    // -------------------------------------------------------------------------
    // Reset Synchronizers (clk_50 and clk_ddr)
    // -------------------------------------------------------------------------
    reg rst50_s1 = 1'b0, rst_50_n  = 1'b0;
    reg rstdd_s1 = 1'b0, rst_ddr_n = 1'b0;

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            rst50_s1 <= 1'b0;
            rst_50_n <= 1'b0;
        end else begin
            rst50_s1 <= 1'b1;
            rst_50_n <= rst50_s1;
        end
    end

    always @(posedge clk_ddr or negedge rst_n) begin
        if (!rst_n) begin
            rstdd_s1  <= 1'b0;
            rst_ddr_n <= 1'b0;
        end else begin
            rstdd_s1  <= 1'b1;
            rst_ddr_n <= rstdd_s1;
        end
    end

    // -------------------------------------------------------------------------
    // clk_50 Bus Staging & clk_100<->clk_50 Phase-Locked Bridge (when IS_100)
    // -------------------------------------------------------------------------
    reg                  req_tog50    = 1'b0;
    reg                  ack_s1_50    = 1'b0;
    reg                  ack_seen_50  = 1'b0;
    reg                  init_50_s1   = 1'b0;
    reg                  init_done_50 = 1'b0;
    reg                  rd_stream_50 = 1'b0;
    reg [1:0]            rd_out_idx50 = 2'd0;
    reg                  bus_busy_50  = 1'b0;
    reg                  wide_s1_50   = 1'b0;
    reg                  wide_seen_50 = 1'b0;

    reg                  s_we_50      = 1'b0;
    reg                  s_burst_50   = 1'b0;
    reg [1:0]            s_stream_50  = 2'd0;
    reg [MEM_ADDR_W-1:2] s_addr_50    = {(MEM_ADDR_W-2){1'b0}};
    reg [31:0]           s_wdata0_50  = 32'd0;
    reg [31:0]           s_wdata1_50  = 32'd0;
    reg [31:0]           s_wdata2_50  = 32'd0;
    reg [31:0]           s_wdata3_50  = 32'd0;
    reg [3:0]            s_wstrb0_50  = 4'b0000;
    reg [3:0]            s_wstrb1_50  = 4'b0000;
    reg [3:0]            s_wstrb2_50  = 4'b0000;
    reg [3:0]            s_wstrb3_50  = 4'b0000;

    // DDR2 FSM State & Registers (clk_ddr domain)
    localparam [4:0]
        ST_INIT_WAIT   = 5'd0,
        ST_INIT_CKE_HI = 5'd1,
        ST_INIT_PRE1   = 5'd2,
        ST_INIT_EMR2   = 5'd3,
        ST_INIT_EMR3   = 5'd4,
        ST_INIT_EMR1   = 5'd5,
        ST_INIT_MR     = 5'd6,
        ST_INIT_PRE2   = 5'd7,
        ST_INIT_REF1   = 5'd8,
        ST_INIT_REF2   = 5'd9,
        ST_INIT_OCD_D  = 5'd10,
        ST_INIT_OCD_E  = 5'd11,
        ST_IDLE        = 5'd12,
        ST_WAIT_NEXT   = 5'd13,
        ST_ACT_WAIT    = 5'd14,
        ST_WR_CMD      = 5'd15,
        ST_WR_PRE      = 5'd16,
        ST_WR_B01      = 5'd17,
        ST_WR_B23      = 5'd18,
        ST_WR_POST     = 5'd19,
        ST_WR_RECOV    = 5'd20,
        ST_RD_CMD      = 5'd21,
        ST_RD_WAIT     = 5'd22,
        ST_RD_CAP01    = 5'd23,
        ST_RD_CAP23    = 5'd24,
        ST_PRE         = 5'd25,
        ST_STREAM_RD   = 5'd26,
        ST_STREAM_PRE  = 5'd27,
        ST_STREAM_WR   = 5'd28;

    reg [4:0]  state      = ST_INIT_WAIT;
    reg [4:0]  next_state = ST_IDLE;
    reg [15:0] wait_cnt   = INIT_WAIT_CYCLES;
    reg [9:0]  ref_cnt    = 10'd0;
    reg        ref_req    = 1'b0;

    reg        init_done_r  = 1'b0;
    reg        busy_r       = 1'b0;
    reg        rd_streaming = 1'b0;
    reg [1:0]  rd_out_idx   = 2'd0;

    reg        req_we_r     = 1'b0;
    reg        req_burst_r  = 1'b0;
    reg [1:0]  req_stream_r = 2'd0;
    reg [MEM_ADDR_W-1:2] req_addr_r = {(MEM_ADDR_W-2){1'b0}};
    reg [31:0] req_wdata0_r = 32'd0;
    reg [31:0] req_wdata1_r = 32'd0;
    reg [31:0] req_wdata2_r = 32'd0;
    reg [31:0] req_wdata3_r = 32'd0;
    reg [3:0]  req_wstrb0_r = 4'b0000;
    reg [3:0]  req_wstrb1_r = 4'b0000;
    reg [3:0]  req_wstrb2_r = 4'b0000;
    reg [3:0]  req_wstrb3_r = 4'b0000;

    reg [7:0]  stream_cyc     = 8'd0;
    reg [7:0]  stream_cmd_end = 8'd0;
    reg [7:0]  stream_end_cyc = 8'd0;
    reg [9:0]  stream_col     = 10'd0;

    reg [31:0] rbuf0 = 32'd0, rbuf1 = 32'd0, rbuf2 = 32'd0, rbuf3 = 32'd0;
    reg [31:0] wide_buf0 [0:1];
    reg [31:0] wide_buf1 [0:1];
    reg [31:0] wide_hold0 = 32'd0, wide_hold1 = 32'd0;
    reg        wide_tog_ddr = 1'b0;
    reg        ack_tog_ddr  = 1'b0;

    reg        req_n_100   = 1'b0;
    reg        req_s_100   = 1'b0;
    reg        req_seen_100 = 1'b0;
    reg        req_pend_100 = 1'b0;

    reg        cmd_cke    = 1'b0;
    reg        cmd_odt    = 1'b0;
    reg        cmd_ras_n  = 1'b1;
    reg        cmd_cas_n  = 1'b1;
    reg        cmd_we_n   = 1'b1;
    reg [2:0]  cmd_ba     = 3'b000;
    reg [12:0] cmd_a      = 13'd0;

    reg        wr_dq_oe   = 1'b0;
    reg [31:0] wr_dq0     = 32'd0;
    reg [31:0] wr_dq1     = 32'd0;
    reg [3:0]  wr_dm0     = 4'b1111;
    reg [3:0]  wr_dm1     = 4'b1111;
    reg        wr_dqs_oe  = 1'b0;
    reg        wr_dqs_hi  = 1'b0;

    wire [31:0] rd_dq0, rd_dq1;

    // 2 x MT47H32M16 (4 banks -> BA[1:0], BA[2]=0; 13 rows; 10 cols -> 128 MB)
    wire [2:0]  req_bank = {1'b0, req_addr_r[26:25]};
    wire [12:0] req_row  = req_addr_r[24:12];
    wire [12:0] req_col  = {3'b000, req_addr_r[11:2]}; // A10=0

    ddr2_phy_s6 #(
        .DDR2_CLK_MHZ (DDR2_CLK_MHZ)
    ) u_phy (
        .clk_100     (clk_100),
        .clk_100_90  (clk_100_90),
        .clk_100_rd  (clk_100_rd),
        .clk_50      (clk_50),
        .rst_ddr_n   (rst_ddr_n),
        .cmd_cke     (cmd_cke),
        .cmd_odt     (cmd_odt),
        .cmd_ras_n   (cmd_ras_n),
        .cmd_cas_n   (cmd_cas_n),
        .cmd_we_n    (cmd_we_n),
        .cmd_ba      (cmd_ba),
        .cmd_a       (cmd_a),
        .wr_dq_oe    (wr_dq_oe),
        .wr_dq0      (wr_dq0),
        .wr_dq1      (wr_dq1),
        .wr_dm0      (wr_dm0),
        .wr_dm1      (wr_dm1),
        .wr_dqs_oe   (wr_dqs_oe),
        .wr_dqs_hi   (wr_dqs_hi),
        .rd_tap      (rd_tap),
        .rd_dq0      (rd_dq0),
        .rd_dq1      (rd_dq1),
        .ddr2a_ck_p  (ddr2a_ck_p),
        .ddr2a_ck_n  (ddr2a_ck_n),
        .ddr2a_cke   (ddr2a_cke),
        .ddr2a_odt   (ddr2a_odt),
        .ddr2a_ras_n (ddr2a_ras_n),
        .ddr2a_cas_n (ddr2a_cas_n),
        .ddr2a_we_n  (ddr2a_we_n),
        .ddr2a_ba    (ddr2a_ba),
        .ddr2a_a     (ddr2a_a),
        .ddr2a_dm    (ddr2a_dm),
        .ddr2a_dq    (ddr2a_dq),
        .ddr2a_dqs_p (ddr2a_dqs_p),
        .ddr2a_dqs_n (ddr2a_dqs_n),
        .ddr2b_ck_p  (ddr2b_ck_p),
        .ddr2b_ck_n  (ddr2b_ck_n),
        .ddr2b_cke   (ddr2b_cke),
        .ddr2b_odt   (ddr2b_odt),
        .ddr2b_ras_n (ddr2b_ras_n),
        .ddr2b_cas_n (ddr2b_cas_n),
        .ddr2b_we_n  (ddr2b_we_n),
        .ddr2b_ba    (ddr2b_ba),
        .ddr2b_a     (ddr2b_a),
        .ddr2b_dm    (ddr2b_dm),
        .ddr2b_dq    (ddr2b_dq),
        .ddr2b_dqs_p (ddr2b_dqs_p),
        .ddr2b_dqs_n (ddr2b_dqs_n)
    );

    task issue_nop;
        begin
            cmd_ras_n <= 1'b1;
            cmd_cas_n <= 1'b1;
            cmd_we_n  <= 1'b1;
        end
    endtask

    // -------------------------------------------------------------------------
    // Ready / Init Outputs
    // -------------------------------------------------------------------------
    assign mem_init_done = IS_100 ? init_done_50 : init_done_r;
    assign mem_ready     = IS_100
                         ? (init_done_50 && !bus_busy_50 && !rd_stream_50)
                         : (init_done_r && (state == ST_IDLE) && !ref_req && !busy_r && !rd_streaming);

    // -------------------------------------------------------------------------
    // 100 MHz <-> 50 MHz Bus Adapter (when IS_100 != 0)
    // -------------------------------------------------------------------------
    // Negedge clk_100 sample gives 5.0 ns setup/hold from clk_50 req_tog50 toggle.
    always @(negedge clk_100 or negedge rst_ddr_n) begin
        if (!rst_ddr_n)
            req_n_100 <= 1'b0;
        else
            req_n_100 <= req_tog50;
    end

    always @(posedge clk_50 or negedge rst_50_n) begin
        if (!rst_50_n) begin
            req_tog50    <= 1'b0;
            ack_s1_50    <= 1'b0;
            ack_seen_50  <= 1'b0;
            init_50_s1   <= 1'b0;
            init_done_50 <= 1'b0;
            rd_stream_50 <= 1'b0;
            rd_out_idx50 <= 2'd0;
            bus_busy_50  <= 1'b0;
            wide_s1_50   <= 1'b0;
            wide_seen_50 <= 1'b0;
            s_we_50      <= 1'b0;
            s_burst_50   <= 1'b0;
            s_stream_50  <= 2'd0;
            s_addr_50    <= {(MEM_ADDR_W-2){1'b0}};
            s_wdata0_50  <= 32'd0; s_wdata1_50 <= 32'd0;
            s_wdata2_50  <= 32'd0; s_wdata3_50 <= 32'd0;
            s_wstrb0_50  <= 4'd0;  s_wstrb1_50 <= 4'd0;
            s_wstrb2_50  <= 4'd0;  s_wstrb3_50 <= 4'd0;
            if (IS_100) begin
                mem_rvalid      <= 1'b0;
                mem_rvalid_wide <= 1'b0;
                mem_rdata       <= 32'd0;
                mem_rdata_hi    <= 32'd0;
            end
        end else if (IS_100) begin
            mem_rvalid      <= 1'b0;
            mem_rvalid_wide <= 1'b0;
            init_50_s1      <= init_done_r;
            init_done_50    <= init_50_s1;
            ack_s1_50       <= ack_tog_ddr;
            wide_s1_50      <= wide_tog_ddr;

            if (rd_stream_50) begin
                mem_rvalid <= 1'b1;
                case (rd_out_idx50)
                    2'd1:    mem_rdata <= rbuf1;
                    2'd2:    mem_rdata <= rbuf2;
                    default: mem_rdata <= rbuf3;
                endcase
                if (rd_out_idx50 == 2'd3) begin
                    rd_stream_50 <= 1'b0;
                    bus_busy_50  <= 1'b0;
                end else begin
                    rd_out_idx50 <= rd_out_idx50 + 2'd1;
                end
            end

            if (wide_s1_50 != wide_seen_50) begin
                wide_seen_50    <= wide_s1_50;
                mem_rvalid      <= 1'b1;
                mem_rvalid_wide <= 1'b1;
                mem_rdata       <= wide_buf0[wide_seen_50];
                mem_rdata_hi    <= wide_buf1[wide_seen_50];
            end

            if (bus_busy_50 && (ack_s1_50 != ack_seen_50)) begin
                ack_seen_50 <= ack_s1_50;
                if (s_we_50 || (s_stream_50 != 2'd0)) begin
                    bus_busy_50 <= 1'b0;
                end else begin
                    mem_rvalid <= 1'b1;
                    mem_rdata  <= rbuf0;
                    if (!s_burst_50) begin
                        bus_busy_50 <= 1'b0;
                    end else begin
                        rd_stream_50 <= 1'b1;
                        rd_out_idx50 <= 2'd1;
                    end
                end
            end else if (init_done_50 && mem_req && !bus_busy_50 && !rd_stream_50) begin
                s_we_50     <= mem_we;
                s_burst_50  <= mem_burst;
                s_stream_50 <= mem_stream;
                s_addr_50   <= mem_addr;
                s_wdata0_50 <= mem_wdata;
                s_wdata1_50 <= mem_wdata1;
                s_wdata2_50 <= mem_wdata2;
                s_wdata3_50 <= mem_wdata3;
                s_wstrb0_50 <= mem_wstrb;
                s_wstrb1_50 <= mem_wstrb1;
                s_wstrb2_50 <= mem_wstrb2;
                s_wstrb3_50 <= mem_wstrb3;
                bus_busy_50 <= 1'b1;
                req_tog50   <= ~req_tog50;
            end
        end
    end

    // -------------------------------------------------------------------------
    // Core JEDEC DDR2 FSM (runs on clk_ddr: clk_50 @ 50 MHz, clk_100 @ 100 MHz)
    // -------------------------------------------------------------------------
    always @(posedge clk_ddr or negedge rst_ddr_n) begin
        if (!rst_ddr_n) begin
            state           <= ST_INIT_WAIT;
            next_state      <= ST_IDLE;
            wait_cnt        <= INIT_WAIT_CYCLES;
            init_done_r     <= 1'b0;
            busy_r          <= 1'b0;
            rd_streaming    <= 1'b0;
            rd_out_idx      <= 2'd0;
            req_we_r        <= 1'b0;
            req_burst_r     <= 1'b0;
            req_stream_r    <= 2'd0;
            req_addr_r      <= {(MEM_ADDR_W-2){1'b0}};
            req_wdata0_r    <= 32'd0;
            req_wdata1_r    <= 32'd0;
            req_wdata2_r    <= 32'd0;
            req_wdata3_r    <= 32'd0;
            req_wstrb0_r    <= 4'b0000;
            req_wstrb1_r    <= 4'b0000;
            req_wstrb2_r    <= 4'b0000;
            req_wstrb3_r    <= 4'b0000;
            stream_cyc      <= 8'd0;
            stream_cmd_end  <= 8'd0;
            stream_end_cyc  <= 8'd0;
            stream_col      <= 10'd0;
            ref_cnt         <= 10'd0;
            ref_req         <= 1'b0;

            cmd_cke         <= 1'b0;
            cmd_odt         <= 1'b0;
            cmd_ras_n       <= 1'b1;
            cmd_cas_n       <= 1'b1;
            cmd_we_n        <= 1'b1;
            cmd_ba          <= 3'b000;
            cmd_a           <= 13'd0;

            wr_dq_oe        <= 1'b0;
            wr_dq0          <= 32'd0;
            wr_dq1          <= 32'd0;
            wr_dm0          <= 4'b1111;
            wr_dm1          <= 4'b1111;
            wr_dqs_oe       <= 1'b0;
            wr_dqs_hi       <= 1'b0;
            rbuf0           <= 32'd0;
            rbuf1           <= 32'd0;
            rbuf2           <= 32'd0;
            rbuf3           <= 32'd0;
            wide_buf0[0]    <= 32'd0;
            wide_buf0[1]    <= 32'd0;
            wide_buf1[0]    <= 32'd0;
            wide_buf1[1]    <= 32'd0;
            wide_hold0      <= 32'd0;
            wide_hold1      <= 32'd0;
            wide_tog_ddr    <= 1'b0;
            ack_tog_ddr     <= 1'b0;
            req_s_100       <= 1'b0;
            req_seen_100    <= 1'b0;
            req_pend_100    <= 1'b0;

            if (!IS_100) begin
                mem_rvalid      <= 1'b0;
                mem_rvalid_wide <= 1'b0;
                mem_rdata       <= 32'd0;
                mem_rdata_hi    <= 32'd0;
            end
        end else begin
            issue_nop();
            wr_dq_oe  <= 1'b0;
            wr_dqs_oe <= 1'b0;
            wr_dqs_hi <= 1'b0;
            wr_dm0    <= 4'b1111;
            wr_dm1    <= 4'b1111;

            if (!IS_100) begin
                mem_rvalid      <= 1'b0;
                mem_rvalid_wide <= 1'b0;
            end

            req_s_100 <= req_n_100;
            if (IS_100 && (req_s_100 != req_seen_100)) begin
                req_seen_100 <= req_s_100;
                req_pend_100 <= 1'b1;
            end

            if (init_done_r) begin
                if (ref_cnt == (TREFI_CYCLES - 10'd1)) begin
                    ref_cnt <= 10'd0;
                    ref_req <= 1'b1;
                end else begin
                    ref_cnt <= ref_cnt + 10'd1;
                end
            end

            if (!IS_100 && rd_streaming) begin
                mem_rvalid <= 1'b1;
                case (rd_out_idx)
                    2'd1:    mem_rdata <= rbuf1;
                    2'd2:    mem_rdata <= rbuf2;
                    default: mem_rdata <= rbuf3;
                endcase
                if (rd_out_idx == 2'd3) begin
                    rd_streaming <= 1'b0;
                    busy_r       <= 1'b0;
                end else begin
                    rd_out_idx <= rd_out_idx + 2'd1;
                end
            end

            case (state)
                ST_INIT_WAIT: begin
                    cmd_cke <= 1'b0;
                    if (wait_cnt == 16'd0) begin
                        cmd_cke  <= 1'b1;
                        wait_cnt <= INIT_CKE_CYCLES;
                        state    <= ST_INIT_CKE_HI;
                    end else begin
                        wait_cnt <= wait_cnt - 16'd1;
                    end
                end

                ST_INIT_CKE_HI: begin
                    cmd_cke <= 1'b1;
                    if (wait_cnt == 16'd0)
                        state <= ST_INIT_PRE1;
                    else
                        wait_cnt <= wait_cnt - 16'd1;
                end

                ST_INIT_PRE1: begin
                    cmd_cke    <= 1'b1;
                    cmd_ras_n  <= 1'b0; cmd_cas_n <= 1'b1; cmd_we_n <= 1'b0;
                    cmd_ba     <= 3'b000;
                    cmd_a      <= 13'h0400;
                    wait_cnt   <= {12'd0, WAIT_TRP};
                    next_state <= ST_INIT_EMR2;
                    state      <= ST_WAIT_NEXT;
                end

                ST_INIT_EMR2: begin
                    cmd_ras_n  <= 1'b0; cmd_cas_n <= 1'b0; cmd_we_n <= 1'b0;
                    cmd_ba     <= 3'b010; cmd_a <= EMR2_VAL;
                    wait_cnt   <= {12'd0, WAIT_TMRD};
                    next_state <= ST_INIT_EMR3;
                    state      <= ST_WAIT_NEXT;
                end

                ST_INIT_EMR3: begin
                    cmd_ras_n  <= 1'b0; cmd_cas_n <= 1'b0; cmd_we_n <= 1'b0;
                    cmd_ba     <= 3'b011; cmd_a <= EMR3_VAL;
                    wait_cnt   <= {12'd0, WAIT_TMRD};
                    next_state <= ST_INIT_EMR1;
                    state      <= ST_WAIT_NEXT;
                end

                ST_INIT_EMR1: begin
                    cmd_ras_n  <= 1'b0; cmd_cas_n <= 1'b0; cmd_we_n <= 1'b0;
                    cmd_ba     <= 3'b001; cmd_a <= EMR1_OCD_EX;
                    wait_cnt   <= {12'd0, WAIT_TMRD};
                    next_state <= ST_INIT_MR;
                    state      <= ST_WAIT_NEXT;
                end

                ST_INIT_MR: begin
                    cmd_ras_n  <= 1'b0; cmd_cas_n <= 1'b0; cmd_we_n <= 1'b0;
                    cmd_ba     <= 3'b000; cmd_a <= MR_VAL;
                    wait_cnt   <= {12'd0, WAIT_TMRD};
                    next_state <= ST_INIT_PRE2;
                    state      <= ST_WAIT_NEXT;
                end

                ST_INIT_PRE2: begin
                    cmd_ras_n  <= 1'b0; cmd_cas_n <= 1'b1; cmd_we_n <= 1'b0;
                    cmd_ba     <= 3'b000; cmd_a <= 13'h0400;
                    wait_cnt   <= {12'd0, WAIT_TRP};
                    next_state <= ST_INIT_REF1;
                    state      <= ST_WAIT_NEXT;
                end

                ST_INIT_REF1: begin
                    cmd_ras_n  <= 1'b0; cmd_cas_n <= 1'b0; cmd_we_n <= 1'b1;
                    wait_cnt   <= {12'd0, WAIT_TRFC};
                    next_state <= ST_INIT_REF2;
                    state      <= ST_WAIT_NEXT;
                end

                ST_INIT_REF2: begin
                    cmd_ras_n  <= 1'b0; cmd_cas_n <= 1'b0; cmd_we_n <= 1'b1;
                    wait_cnt   <= {12'd0, WAIT_TRFC};
                    next_state <= ST_INIT_OCD_D;
                    state      <= ST_WAIT_NEXT;
                end

                ST_INIT_OCD_D: begin
                    cmd_ras_n  <= 1'b0; cmd_cas_n <= 1'b0; cmd_we_n <= 1'b0;
                    cmd_ba     <= 3'b001; cmd_a <= EMR1_OCD_DEF;
                    wait_cnt   <= {12'd0, WAIT_TMRD};
                    next_state <= ST_INIT_OCD_E;
                    state      <= ST_WAIT_NEXT;
                end

                ST_INIT_OCD_E: begin
                    cmd_ras_n  <= 1'b0; cmd_cas_n <= 1'b0; cmd_we_n <= 1'b0;
                    cmd_ba     <= 3'b001; cmd_a <= EMR1_OCD_EX;
                    wait_cnt   <= {12'd0, WAIT_TMRD};
                    next_state <= ST_IDLE;
                    state      <= ST_WAIT_NEXT;
                end

                ST_WAIT_NEXT: begin
                    if (wait_cnt == 16'd0) begin
                        if (next_state == ST_IDLE) begin
                            init_done_r <= 1'b1;
                            if ((req_we_r || (req_stream_r != 2'd0)) && busy_r) begin
                                busy_r <= 1'b0;
                                if (IS_100)
                                    ack_tog_ddr <= ~ack_tog_ddr;
                            end
                        end
                        state <= next_state;
                    end else begin
                        wait_cnt <= wait_cnt - 16'd1;
                    end
                end

                ST_IDLE: begin
                    init_done_r <= 1'b1;
                    if (ref_req) begin
                        ref_req    <= 1'b0;
                        cmd_ras_n  <= 1'b0; cmd_cas_n <= 1'b0; cmd_we_n <= 1'b1;
                        wait_cnt   <= {12'd0, WAIT_TRFC};
                        next_state <= ST_IDLE;
                        state      <= ST_WAIT_NEXT;
                    end else if (IS_100 ? (req_pend_100 && !busy_r) : (mem_req && !busy_r && !rd_streaming)) begin
                        if (IS_100) begin
                            req_pend_100 <= 1'b0;
                            req_we_r     <= s_we_50;
                            req_burst_r  <= s_burst_50;
                            req_stream_r <= s_stream_50;
                            req_addr_r   <= s_addr_50;
                            req_wdata0_r <= s_wdata0_50;
                            req_wdata1_r <= s_wdata1_50;
                            req_wdata2_r <= s_wdata2_50;
                            req_wdata3_r <= s_wdata3_50;
                            req_wstrb0_r <= s_wstrb0_50;
                            req_wstrb1_r <= s_wstrb1_50;
                            req_wstrb2_r <= s_wstrb2_50;
                            req_wstrb3_r <= s_wstrb3_50;
                            cmd_ba       <= {1'b0, s_addr_50[26:25]};
                            cmd_a        <= s_addr_50[24:12];
                        end else begin
                            req_we_r     <= mem_we;
                            req_burst_r  <= mem_burst;
                            req_stream_r <= mem_stream;
                            req_addr_r   <= mem_addr;
                            req_wdata0_r <= mem_wdata;
                            req_wdata1_r <= mem_wdata1;
                            req_wdata2_r <= mem_wdata2;
                            req_wdata3_r <= mem_wdata3;
                            req_wstrb0_r <= mem_wstrb;
                            req_wstrb1_r <= mem_wstrb1;
                            req_wstrb2_r <= mem_wstrb2;
                            req_wstrb3_r <= mem_wstrb3;
                            cmd_ba       <= {1'b0, mem_addr[26:25]};
                            cmd_a        <= mem_addr[24:12];
                        end
                        busy_r    <= 1'b1;
                        cmd_ras_n <= 1'b0; cmd_cas_n <= 1'b1; cmd_we_n <= 1'b1;
                        wait_cnt  <= {12'd0, WAIT_TRCD};
                        state     <= ST_ACT_WAIT;
                    end
                end

                ST_ACT_WAIT: begin
                    if (wait_cnt == 16'd0) begin
                        if (!req_we_r && (req_stream_r != 2'd0)) begin
                            stream_cyc     <= 8'd0;
                            stream_col     <= req_addr_r[11:2];
                            if (IS_100) begin
                                stream_cmd_end <= (req_stream_r == 2'd2) ? 8'd124 : 8'd60;
                                stream_end_cyc <= (req_stream_r == 2'd2) ? 8'd137 : 8'd73;
                            end else begin
                                stream_cmd_end <= (req_stream_r == 2'd2) ? 8'd62 : 8'd30;
                                stream_end_cyc <= (req_stream_r == 2'd2) ? 8'd70 : 8'd38;
                            end
                            state          <= ST_STREAM_RD;
                        end else if (req_we_r && (req_stream_r != 2'd0)) begin
                            stream_cyc     <= 8'd0;
                            stream_col     <= req_addr_r[11:2];
                            stream_cmd_end <= (req_stream_r == 2'd2) ? 8'd62 :
                                              ((req_stream_r == 2'd1) ? 8'd30 : 8'd6);
                            stream_end_cyc <= (req_stream_r == 2'd2) ? 8'd65 :
                                              ((req_stream_r == 2'd1) ? 8'd33 : 8'd9);
                            state          <= ST_STREAM_WR;
                        end else begin
                            state <= req_we_r ? ST_WR_CMD : ST_RD_CMD;
                        end
                    end else begin
                        wait_cnt <= wait_cnt - 16'd1;
                    end
                end

                // DDR2 Write Latency WL = AL(0) + CL(3) - 1 = 2 tCK
                ST_WR_CMD: begin
                    cmd_ras_n <= 1'b1; cmd_cas_n <= 1'b0; cmd_we_n <= 1'b0;
                    cmd_ba    <= req_bank;
                    cmd_a     <= req_col;
                    state     <= ST_WR_PRE;
                end

                ST_WR_PRE: begin
                    wr_dqs_oe <= 1'b1;
                    wr_dqs_hi <= 1'b0;
                    state     <= ST_WR_B01;
                end

                ST_WR_B01: begin
                    wr_dqs_oe <= 1'b1;
                    wr_dqs_hi <= 1'b1;
                    wr_dq_oe  <= 1'b1;
                    wr_dq0    <= req_wdata0_r;
                    wr_dm0    <= ~req_wstrb0_r;
                    wr_dq1    <= req_burst_r ? req_wdata1_r : 32'd0;
                    wr_dm1    <= req_burst_r ? ~req_wstrb1_r : 4'b1111;
                    state     <= ST_WR_B23;
                end

                ST_WR_B23: begin
                    wr_dqs_oe <= 1'b1;
                    wr_dqs_hi <= 1'b1;
                    wr_dq_oe  <= req_burst_r;
                    wr_dq0    <= req_burst_r ? req_wdata2_r : 32'd0;
                    wr_dm0    <= req_burst_r ? ~req_wstrb2_r : 4'b1111;
                    wr_dq1    <= req_burst_r ? req_wdata3_r : 32'd0;
                    wr_dm1    <= req_burst_r ? ~req_wstrb3_r : 4'b1111;
                    state     <= ST_WR_POST;
                end

                ST_WR_POST: begin
                    wr_dqs_oe <= 1'b1;
                    wr_dqs_hi <= 1'b0;
                    wait_cnt  <= {12'd0, WAIT_TWR};
                    state     <= ST_WR_RECOV;
                end

                ST_WR_RECOV: begin
                    if (wait_cnt == 16'd0)
                        state <= ST_PRE;
                    else
                        wait_cnt <= wait_cnt - 16'd1;
                end

                // Read Burst (BL=4, CL=3)
                ST_RD_CMD: begin
                    cmd_ras_n <= 1'b1; cmd_cas_n <= 1'b0; cmd_we_n <= 1'b1;
                    cmd_ba    <= req_bank;
                    cmd_a     <= req_col;
                    wait_cnt  <= {12'd0, WAIT_RD};
                    state     <= ST_RD_WAIT;
                end

                ST_RD_WAIT: begin
                    if (wait_cnt == 16'd0)
                        state <= ST_RD_CAP01;
                    else
                        wait_cnt <= wait_cnt - 16'd1;
                end

                ST_RD_CAP01: begin
                    rbuf0 <= rd_dq0;
                    rbuf1 <= rd_dq1;
                    state <= ST_RD_CAP23;
                end

                ST_RD_CAP23: begin
                    rbuf2 <= rd_dq0;
                    rbuf3 <= rd_dq1;
                    state <= ST_PRE;
                end

                ST_PRE: begin
                    cmd_ras_n <= 1'b0; cmd_cas_n <= 1'b1; cmd_we_n <= 1'b0;
                    cmd_ba    <= req_bank;
                    cmd_a     <= 13'd0;
                    if (!req_we_r) begin
                        if (IS_100) begin
                            busy_r      <= 1'b0;
                            ack_tog_ddr <= ~ack_tog_ddr;
                        end else begin
                            mem_rvalid <= 1'b1;
                            mem_rdata  <= rbuf0;
                            if (!req_burst_r) begin
                                busy_r <= 1'b0;
                            end else begin
                                rd_streaming <= 1'b1;
                                rd_out_idx   <= 2'd1;
                            end
                        end
                    end
                    wait_cnt   <= {12'd0, WAIT_TRP};
                    next_state <= ST_IDLE;
                    state      <= ST_WAIT_NEXT;
                end

                // Open-Page 64-bit Streaming Read (400 MB/s on clk_50 bus)
                ST_STREAM_RD: begin
                    if (IS_100) begin
                        // Issue 1 BL=4 command every 4 clk_100 cycles (= 2 pairs / 2 clk_50)
                        // Emit 1 pair into ping-pong buffer every 2 clk_100 (= 1 clk_50)
                        if ((stream_cyc[1:0] == 2'd0) && (stream_cyc <= stream_cmd_end)) begin
                            cmd_ras_n  <= 1'b1;
                            cmd_cas_n  <= 1'b0;
                            cmd_we_n   <= 1'b1;
                            cmd_ba     <= req_bank;
                            cmd_a      <= {3'b000, stream_col};
                            stream_col <= stream_col + 10'd4;
                        end
                        if (stream_cyc >= 8'd10) begin
                            if (stream_cyc[1:0] == 2'd2) begin
                                wide_buf0[wide_tog_ddr] <= rd_dq0;
                                wide_buf1[wide_tog_ddr] <= rd_dq1;
                                wide_tog_ddr            <= ~wide_tog_ddr;
                            end else if (stream_cyc[1:0] == 2'd3) begin
                                wide_hold0 <= rd_dq0;
                                wide_hold1 <= rd_dq1;
                            end else if (stream_cyc[1:0] == 2'd0) begin
                                wide_buf0[wide_tog_ddr] <= wide_hold0;
                                wide_buf1[wide_tog_ddr] <= wide_hold1;
                                wide_tog_ddr            <= ~wide_tog_ddr;
                            end
                        end
                    end else begin
                        if (!stream_cyc[0] && (stream_cyc <= stream_cmd_end)) begin
                            cmd_ras_n  <= 1'b1;
                            cmd_cas_n  <= 1'b0;
                            cmd_we_n   <= 1'b1;
                            cmd_ba     <= req_bank;
                            cmd_a      <= {3'b000, stream_col};
                            stream_col <= stream_col + 10'd4;
                        end
                        if (stream_cyc >= 8'd7) begin
                            mem_rvalid      <= 1'b1;
                            mem_rvalid_wide <= 1'b1;
                            mem_rdata       <= rd_dq0;
                            mem_rdata_hi    <= rd_dq1;
                        end
                    end
                    if (stream_cyc == stream_end_cyc)
                        state <= ST_STREAM_PRE;
                    else
                        stream_cyc <= stream_cyc + 8'd1;
                end

                ST_STREAM_PRE: begin
                    cmd_ras_n  <= 1'b0; cmd_cas_n <= 1'b1; cmd_we_n <= 1'b0;
                    cmd_ba     <= req_bank;
                    cmd_a      <= 13'd0;
                    wait_cnt   <= {12'd0, WAIT_TRP};
                    next_state <= ST_IDLE;
                    state      <= ST_WAIT_NEXT;
                end

                // Open-Page 64-bit Streaming Write Fill (1 BL4/2 clk_ddr)
                ST_STREAM_WR: begin
                    if (!stream_cyc[0] && (stream_cyc <= stream_cmd_end)) begin
                        cmd_ras_n  <= 1'b1;
                        cmd_cas_n  <= 1'b0;
                        cmd_we_n   <= 1'b0;
                        cmd_ba     <= req_bank;
                        cmd_a      <= {3'b000, stream_col};
                        stream_col <= stream_col + 10'd4;
                    end
                    if (stream_cyc == 8'd1) begin
                        wr_dqs_oe <= 1'b1;
                        wr_dqs_hi <= 1'b0;
                    end else if (stream_cyc >= 8'd2) begin
                        wr_dqs_oe <= 1'b1;
                        wr_dqs_hi <= 1'b1;
                        wr_dq_oe  <= 1'b1;
                        wr_dq0    <= req_wdata0_r;
                        wr_dq1    <= req_wdata0_r;
                        wr_dm0    <= ~req_wstrb0_r;
                        wr_dm1    <= ~req_wstrb0_r;
                    end
                    if (stream_cyc == stream_end_cyc)
                        state <= ST_WR_POST;
                    else
                        stream_cyc <= stream_cyc + 8'd1;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule
