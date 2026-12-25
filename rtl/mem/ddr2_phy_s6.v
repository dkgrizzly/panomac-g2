// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-Room Spartan-6 Dual-Bank Lockstep DDR2 PHY (2 x MT47H32M16, 32-bit)
// Supports two build-time modes:
//   DDR2_CLK_MHZ == 50  : panobsd 2x-SDR PHY (clk_100 driving 50 MHz DDR2 CK/DQS/DQ)
//   DDR2_CLK_MHZ == 100 : native Spartan-6 ODDR2/IDDR2 PHY (clk_100 + clk_100_90, 100 MHz DDR2)

`timescale 1ns / 1ps

module ddr2_phy_s6 #(
    parameter integer DDR2_CLK_MHZ = 100
) (
    input  wire        clk_100,
    input  wire        clk_100_90,
    input  wire        clk_100_rd,
    input  wire        clk_50,
    input  wire        rst_ddr_n,

    // Controller Interface (clk_ddr domain: clk_50 @ 50 MHz, clk_100 @ 100 MHz)
    input  wire        cmd_cke,
    input  wire        cmd_odt,
    input  wire        cmd_ras_n,
    input  wire        cmd_cas_n,
    input  wire        cmd_we_n,
    input  wire [2:0]  cmd_ba,
    input  wire [12:0] cmd_a,

    input  wire        wr_dq_oe,
    input  wire [31:0] wr_dq0,
    input  wire [31:0] wr_dq1,
    input  wire [3:0]  wr_dm0,
    input  wire [3:0]  wr_dm1,

    input  wire        wr_dqs_oe,
    input  wire        wr_dqs_hi,
    input  wire [2:0]  rd_tap,

    output wire [31:0] rd_dq0,
    output wire [31:0] rd_dq1,

    // DDR2A Pads (Bank 3, Lower 16-bit Lane DQ[15:0])
    output wire        ddr2a_ck_p,
    output wire        ddr2a_ck_n,
    output wire        ddr2a_cke,
    output wire        ddr2a_odt,
    output wire        ddr2a_ras_n,
    output wire        ddr2a_cas_n,
    output wire        ddr2a_we_n,
    output wire [2:0]  ddr2a_ba,
    output wire [12:0] ddr2a_a,
    output wire [1:0]  ddr2a_dm,
    inout  wire [15:0] ddr2a_dq,
    inout  wire [1:0]  ddr2a_dqs_p,
    inout  wire [1:0]  ddr2a_dqs_n,

    // DDR2B Pads (Bank 1, Upper 16-bit Lane DQ[31:16])
    output wire        ddr2b_ck_p,
    output wire        ddr2b_ck_n,
    output wire        ddr2b_cke,
    output wire        ddr2b_odt,
    output wire        ddr2b_ras_n,
    output wire        ddr2b_cas_n,
    output wire        ddr2b_we_n,
    output wire [2:0]  ddr2b_ba,
    output wire [12:0] ddr2b_a,
    output wire [1:0]  ddr2b_dm,
    inout  wire [15:0] ddr2b_dq,
    inout  wire [1:0]  ddr2b_dqs_p,
    inout  wire [1:0]  ddr2b_dqs_n
);

    generate
        if (DDR2_CLK_MHZ == 50) begin : gen_phy_50
            // -----------------------------------------------------------------
            // Synchronous 1:2 Phase Marker (clk_50 vs clk_100)
            // -----------------------------------------------------------------
            reg tog50       = 1'b0;
            reg tog50_n100  = 1'b0;
            reg tog50_p100  = 1'b0;
            reg phase_t10_r = 1'b0;

            always @(posedge clk_50)  tog50      <= ~tog50;
            always @(negedge clk_100) tog50_n100 <= tog50;
            always @(posedge clk_100) begin
                tog50_p100  <= tog50_n100;
                phase_t10_r <= (tog50_n100 == tog50_p100);
            end

            wire phase_t10 = phase_t10_r;
            wire phase_t0  = ~phase_t10_r;

            // -----------------------------------------------------------------
            // Differential Clocks (50 MHz DDR2 CK on both Bank 3 and Bank 1)
            // -----------------------------------------------------------------
`ifdef SIMULATION
            reg ck_p_sim = 1'b0;
            always @(posedge clk_100) ck_p_sim <= phase_t0;
            assign ddr2a_ck_p = ck_p_sim;
            assign ddr2a_ck_n = ~ck_p_sim;
            assign ddr2b_ck_p = ck_p_sim;
            assign ddr2b_ck_n = ~ck_p_sim;
`else
            (* keep = "true" *) reg ck_a_q = 1'b0;
            (* keep = "true" *) reg ck_b_q = 1'b0;
            always @(posedge clk_100) begin
                ck_a_q <= phase_t0;
                ck_b_q <= phase_t0;
            end
            OBUFDS #(.IOSTANDARD("DIFF_SSTL18_II")) u_obufds_cka (
                .I  (ck_a_q),
                .O  (ddr2a_ck_p),
                .OB (ddr2a_ck_n)
            );
            OBUFDS #(.IOSTANDARD("DIFF_SSTL18_II")) u_obufds_ckb (
                .I  (ck_b_q),
                .O  (ddr2b_ck_p),
                .OB (ddr2b_ck_n)
            );
`endif

            // -----------------------------------------------------------------
            // Replicated Command / Address Registers (10 ns setup & hold around CK)
            // -----------------------------------------------------------------
            (* IOB = "TRUE", keep = "true" *) reg        a_cke_r   = 1'b0;
            (* IOB = "TRUE", keep = "true" *) reg        a_odt_r   = 1'b0;
            (* IOB = "TRUE", keep = "true" *) reg        a_ras_n_r = 1'b1;
            (* IOB = "TRUE", keep = "true" *) reg        a_cas_n_r = 1'b1;
            (* IOB = "TRUE", keep = "true" *) reg        a_we_n_r  = 1'b1;
            (* IOB = "TRUE", keep = "true" *) reg [2:0]  a_ba_r    = 3'b000;
            (* IOB = "TRUE", keep = "true" *) reg [12:0] a_a_r     = 13'd0;

            (* IOB = "TRUE", keep = "true" *) reg        b_cke_r   = 1'b0;
            (* IOB = "TRUE", keep = "true" *) reg        b_odt_r   = 1'b0;
            (* IOB = "TRUE", keep = "true" *) reg        b_ras_n_r = 1'b1;
            (* IOB = "TRUE", keep = "true" *) reg        b_cas_n_r = 1'b1;
            (* IOB = "TRUE", keep = "true" *) reg        b_we_n_r  = 1'b1;
            (* IOB = "TRUE", keep = "true" *) reg [2:0]  b_ba_r    = 3'b000;
            (* IOB = "TRUE", keep = "true" *) reg [12:0] b_a_r     = 13'd0;

            always @(posedge clk_100) begin
                if (!rst_ddr_n) begin
                    a_cke_r   <= 1'b0; a_odt_r <= 1'b0; a_ras_n_r <= 1'b1;
                    a_cas_n_r <= 1'b1; a_we_n_r <= 1'b1; a_ba_r <= 3'b000; a_a_r <= 13'd0;
                    b_cke_r   <= 1'b0; b_odt_r <= 1'b0; b_ras_n_r <= 1'b1;
                    b_cas_n_r <= 1'b1; b_we_n_r <= 1'b1; b_ba_r <= 3'b000; b_a_r <= 13'd0;
                end else if (phase_t10) begin
                    a_cke_r   <= cmd_cke;   a_odt_r   <= cmd_odt;
                    a_ras_n_r <= cmd_ras_n; a_cas_n_r <= cmd_cas_n; a_we_n_r <= cmd_we_n;
                    a_ba_r    <= cmd_ba;    a_a_r     <= cmd_a;
                    b_cke_r   <= cmd_cke;   b_odt_r   <= cmd_odt;
                    b_ras_n_r <= cmd_ras_n; b_cas_n_r <= cmd_cas_n; b_we_n_r <= cmd_we_n;
                    b_ba_r    <= cmd_ba;    b_a_r     <= cmd_a;
                end
            end

            assign ddr2a_cke   = a_cke_r;   assign ddr2a_odt   = a_odt_r;
            assign ddr2a_ras_n = a_ras_n_r; assign ddr2a_cas_n = a_cas_n_r;
            assign ddr2a_we_n  = a_we_n_r;  assign ddr2a_ba    = a_ba_r;
            assign ddr2a_a     = a_a_r;

            assign ddr2b_cke   = b_cke_r;   assign ddr2b_odt   = b_odt_r;
            assign ddr2b_ras_n = b_ras_n_r; assign ddr2b_cas_n = b_cas_n_r;
            assign ddr2b_we_n  = b_we_n_r;  assign ddr2b_ba    = b_ba_r;
            assign ddr2b_a     = b_a_r;

            // -----------------------------------------------------------------
            // Write DQS & DQ/DM Pre-Stage
            // -----------------------------------------------------------------
            reg dqs_o_pre = 1'b0;
            reg dqs_t_pre = 1'b1;

            always @(posedge clk_100) begin
                if (!rst_ddr_n) begin
                    dqs_o_pre <= 1'b0;
                    dqs_t_pre <= 1'b1;
                end else if (phase_t10) begin
                    dqs_o_pre <= wr_dqs_hi;
                    dqs_t_pre <= ~wr_dqs_oe;
                end else begin
                    dqs_o_pre <= 1'b0;
                end
            end

            reg [31:0] wr_dq1_hold = 32'd0;
            reg [3:0]  wr_dm1_hold = 4'b1111;
            reg        wr_oe1_hold = 1'b1;
            reg [31:0] dq_mux_r    = 32'd0;
`ifdef SIMULATION
            reg [3:0]  dm_mux_r    = 4'b1111;
            reg [3:0]  oe_mux_b    = 4'b1111;
`else
            wire [3:0] dm_mux_r;
            wire [3:0] oe_mux_b;
            wire [3:0] dm_mux_d = phase_t10 ? wr_dm0 : wr_dm1_hold;
            wire       oe_mux_d = phase_t10 ? ~wr_dq_oe : wr_oe1_hold;
            genvar bi;
            for (bi = 0; bi < 4; bi = bi + 1) begin : gen_oe_mux_ff
                (* keep = "true" *) FDPE #(.INIT(1'b1)) u_oe_mux_ff (
                    .Q   (oe_mux_b[bi]),
                    .C   (clk_100),
                    .CE  (1'b1),
                    .PRE (!rst_ddr_n),
                    .D   (oe_mux_d)
                );
            end
            for (bi = 0; bi < 4; bi = bi + 1) begin : gen_dm_mux_ff
                (* keep = "true" *) FDPE #(.INIT(1'b1)) u_dm_mux_ff (
                    .Q   (dm_mux_r[bi]),
                    .C   (clk_100),
                    .CE  (1'b1),
                    .PRE (!rst_ddr_n),
                    .D   (dm_mux_d[bi])
                );
            end
`endif

            always @(posedge clk_100) begin
                if (!rst_ddr_n) begin
                    wr_dq1_hold <= 32'd0;
                    wr_dm1_hold <= 4'b1111;
                    wr_oe1_hold <= 1'b1;
                    dq_mux_r    <= 32'd0;
`ifdef SIMULATION
                    dm_mux_r    <= 4'b1111;
                    oe_mux_b    <= 4'b1111;
`endif
                end else if (phase_t10) begin
                    dq_mux_r    <= wr_dq0;
`ifdef SIMULATION
                    dm_mux_r    <= wr_dm0;
                    oe_mux_b    <= {4{~wr_dq_oe}};
`endif
                    wr_dq1_hold <= wr_dq1;
                    wr_dm1_hold <= wr_dm1;
                    wr_oe1_hold <= ~wr_dq_oe;
                end else begin
                    dq_mux_r    <= wr_dq1_hold;
`ifdef SIMULATION
                    dm_mux_r    <= wr_dm1_hold;
                    oe_mux_b    <= {4{wr_oe1_hold}};
`endif
                end
            end

            wire [31:0] dq_i;
            wire [31:0] dq_in_r;

`ifdef SIMULATION
            reg [3:0] dqs_o_r = 4'b0000;
            reg [3:0] dqs_t_r = 4'b1111;
            always @(posedge clk_100) begin
                if (!rst_ddr_n) begin
                    dqs_o_r <= 4'b0000;
                    dqs_t_r <= 4'b1111;
                end else begin
                    dqs_o_r <= {4{dqs_o_pre}};
                    dqs_t_r <= {4{dqs_t_pre}};
                end
            end

            reg [3:0]  dm_o_r = 4'b1111;
            reg [31:0] dq_o_r = 32'd0;
            reg [31:0] dq_t_r = 32'hFFFF_FFFF;
            always @(negedge clk_100) begin
                dm_o_r <= dm_mux_r;
                dq_o_r <= dq_mux_r;
                dq_t_r <= {{8{oe_mux_b[3]}}, {8{oe_mux_b[2]}}, {8{oe_mux_b[1]}}, {8{oe_mux_b[0]}}};
            end

            assign ddr2a_dm = dm_o_r[1:0];
            assign ddr2b_dm = dm_o_r[3:2];

            genvar gd;
            for (gd = 0; gd < 2; gd = gd + 1) begin : gen_sim_dqs
                assign ddr2a_dqs_p[gd] = dqs_t_r[gd]     ? 1'bz :  dqs_o_r[gd];
                assign ddr2a_dqs_n[gd] = dqs_t_r[gd]     ? 1'bz : ~dqs_o_r[gd];
                assign ddr2b_dqs_p[gd] = dqs_t_r[gd + 2] ? 1'bz :  dqs_o_r[gd + 2];
                assign ddr2b_dqs_n[gd] = dqs_t_r[gd + 2] ? 1'bz : ~dqs_o_r[gd + 2];
            end

            genvar gq;
            for (gq = 0; gq < 16; gq = gq + 1) begin : gen_sim_dq
                assign ddr2a_dq[gq] = dq_t_r[gq]      ? 1'bz : dq_o_r[gq];
                assign ddr2b_dq[gq] = dq_t_r[gq + 16] ? 1'bz : dq_o_r[gq + 16];
            end

            assign dq_i = {ddr2b_dq, ddr2a_dq};

            reg [31:0] dq_in_sim_d = 32'd0;
            reg [31:0] dq_in_sim_r = 32'd0;
            always @(negedge clk_100) begin
                dq_in_sim_d <= dq_i;
                dq_in_sim_r <= dq_in_sim_d;
            end
            assign dq_in_r = dq_in_sim_r;
`else
            wire [3:0] dm_pad;
            assign ddr2a_dm = dm_pad[1:0];
            assign ddr2b_dm = dm_pad[3:2];

            genvar b;
            for (b = 0; b < 4; b = b + 1) begin : gen_byte_pads
                wire dqs_o_q, dqs_t_q, dqs_i_unused;
                (* IOB = "TRUE", keep = "true" *) FDRE #(.INIT(1'b0)) u_dqs_o_ff (
                    .C(clk_100), .CE(1'b1), .R(1'b0), .D(dqs_o_pre), .Q(dqs_o_q)
                );
                (* IOB = "TRUE", keep = "true" *) FDSE #(.INIT(1'b1)) u_dqs_t_ff (
                    .C(clk_100), .CE(1'b1), .S(1'b0), .D(dqs_t_pre), .Q(dqs_t_q)
                );
                if (b < 2) begin : gen_dqs_a
                    IOBUFDS #(.IOSTANDARD("DIFF_SSTL18_II")) u_dqs_a (
                        .I(dqs_o_q), .O(dqs_i_unused), .T(dqs_t_q),
                        .IO(ddr2a_dqs_p[b]), .IOB(ddr2a_dqs_n[b])
                    );
                end else begin : gen_dqs_b
                    IOBUFDS #(.IOSTANDARD("DIFF_SSTL18_II")) u_dqs_b (
                        .I(dqs_o_q), .O(dqs_i_unused), .T(dqs_t_q),
                        .IO(ddr2b_dqs_p[b - 2]), .IOB(ddr2b_dqs_n[b - 2])
                    );
                end

                (* IOB = "TRUE", keep = "true" *) FDSE_1 #(.INIT(1'b1)) u_dm_ff (
                    .C(clk_100), .CE(1'b1), .S(1'b0), .D(dm_mux_r[b]), .Q(dm_pad[b])
                );
            end

            genvar i;
            for (i = 0; i < 32; i = i + 1) begin : gen_dq_pads
                wire dq_o_q, dq_t_q;
                (* IOB = "TRUE", keep = "true" *) FDRE_1 #(.INIT(1'b0)) u_dq_o_ff (
                    .C(clk_100), .CE(1'b1), .R(1'b0), .D(dq_mux_r[i]), .Q(dq_o_q)
                );
                (* IOB = "TRUE", keep = "true" *) FDSE_1 #(.INIT(1'b1)) u_dq_t_ff (
                    .C(clk_100), .CE(1'b1), .S(1'b0), .D(oe_mux_b[i >> 3]), .Q(dq_t_q)
                );
                (* IOB = "TRUE", keep = "true" *) FDRE_1 #(.INIT(1'b0)) u_dq_i_ff (
                    .C(clk_100), .CE(1'b1), .R(1'b0), .D(dq_i[i]), .Q(dq_in_r[i])
                );
                if (i < 16) begin : gen_dq_a
                    IOBUF #(.IOSTANDARD("SSTL18_II")) u_dq_a (
                        .I(dq_o_q), .O(dq_i[i]), .T(dq_t_q), .IO(ddr2a_dq[i])
                    );
                end else begin : gen_dq_b
                    IOBUF #(.IOSTANDARD("SSTL18_II")) u_dq_b (
                        .I(dq_o_q), .O(dq_i[i]), .T(dq_t_q), .IO(ddr2b_dq[i - 16])
                    );
                end
            end
`endif

            reg [31:0] s0 = 32'd0, s1 = 32'd0, s2 = 32'd0, s3 = 32'd0;
            reg [31:0] s4 = 32'd0, s5 = 32'd0, s6 = 32'd0, s7 = 32'd0;
            reg [31:0] rd_q0_r = 32'd0;
            reg [31:0] rd_q1_r = 32'd0;

            always @(posedge clk_100) begin
                s0 <= dq_in_r;
                s1 <= s0;
                s2 <= s1;
                s3 <= s2;
                s4 <= s3;
                s5 <= s4;
                s6 <= s5;
                s7 <= s6;
                if (phase_t0) begin
                    case (rd_tap)
                        3'd0:    begin rd_q0_r <= s7; rd_q1_r <= s6; end
                        3'd1:    begin rd_q0_r <= s6; rd_q1_r <= s5; end
                        3'd2:    begin rd_q0_r <= s5; rd_q1_r <= s4; end
                        3'd3:    begin rd_q0_r <= s4; rd_q1_r <= s3; end
                        3'd4:    begin rd_q0_r <= s3; rd_q1_r <= s2; end
                        3'd5:    begin rd_q0_r <= s2; rd_q1_r <= s1; end
                        default: begin rd_q0_r <= s1; rd_q1_r <= s0; end
                    endcase
                end
            end

            assign rd_dq0 = rd_q0_r;
            assign rd_dq1 = rd_q1_r;

        end else begin : gen_phy_100
            // =================================================================
            // 100 MHz Native Spartan-6 ODDR2 / IDDR2 DDR2 PHY
            // =================================================================
            // - CK_P / CK_N : ODDR2 (C0=clk_100, C1=~clk_100) -> 100 MHz differential
            // - CMD / ADDR  : negedge clk_100 IOB FFs (5 ns setup, 5 ns hold)
            // - DQS         : ODDR2 (C0=clk_100, C1=~clk_100) aligned with CK
            // - DQ / DM     : ODDR2 (C0=~clk_100_90, C1=clk_100_90) center-aligned
            //                 with 2.5 ns setup & 2.5 ns hold on both DQS edges
            // - Read DQ     : IDDR2 (C0=~clk_100_90, C1=clk_100_90) sharing exact
            //                 PINFEED clock pair with ODDR2 (Spartan-6 IOB rule);
            //                 rd_tap[1:0] selects half-cycle (5 ns) tap.
            // =================================================================

            wire clk_100_n    = ~clk_100;
            wire clk_100_90_n = ~clk_100_90;

`ifdef SIMULATION
            assign ddr2a_ck_p = clk_100;
            assign ddr2a_ck_n = clk_100_n;
            assign ddr2b_ck_p = clk_100;
            assign ddr2b_ck_n = clk_100_n;
`else
            wire ck_a_q, ck_b_q;
            ODDR2 #(.DDR_ALIGNMENT("C0"), .INIT(1'b0), .SRTYPE("ASYNC")) u_oddr_cka (
                .Q(ck_a_q), .C0(clk_100), .C1(clk_100_n), .CE(1'b1), .D0(1'b1), .D1(1'b0), .R(1'b0), .S(1'b0)
            );
            ODDR2 #(.DDR_ALIGNMENT("C0"), .INIT(1'b0), .SRTYPE("ASYNC")) u_oddr_ckb (
                .Q(ck_b_q), .C0(clk_100), .C1(clk_100_n), .CE(1'b1), .D0(1'b1), .D1(1'b0), .R(1'b0), .S(1'b0)
            );
            OBUFDS #(.IOSTANDARD("DIFF_SSTL18_II")) u_obufds_cka (
                .I(ck_a_q), .O(ddr2a_ck_p), .OB(ddr2a_ck_n)
            );
            OBUFDS #(.IOSTANDARD("DIFF_SSTL18_II")) u_obufds_ckb (
                .I(ck_b_q), .O(ddr2b_ck_p), .OB(ddr2b_ck_n)
            );
`endif

            // -----------------------------------------------------------------
            // Replicated Per-Bank posedge clk_100 Pre-Stage
            // Bakes !rst_ddr_n here so downstream negedge clk_100 and clk_100_90
            // IOB FFs / ODDR2s have zero LUTs and .R(0)/.S(0) (clears c100 & c100_90).
            // -----------------------------------------------------------------
            (* equivalent_register_removal = "no", keep = "true" *) reg        a_cke_p    = 1'b0;
            (* equivalent_register_removal = "no", keep = "true" *) reg        a_odt_p    = 1'b0;
            (* equivalent_register_removal = "no", keep = "true" *) reg        a_ras_n_p  = 1'b1;
            (* equivalent_register_removal = "no", keep = "true" *) reg        a_cas_n_p  = 1'b1;
            (* equivalent_register_removal = "no", keep = "true" *) reg        a_we_n_p   = 1'b1;
            (* equivalent_register_removal = "no", keep = "true" *) reg [2:0]  a_ba_p     = 3'b000;
            (* equivalent_register_removal = "no", keep = "true" *) reg [12:0] a_a_p      = 13'd0;
            (* equivalent_register_removal = "no", keep = "true" *) reg        a_dqs_hi_p = 1'b0;
            (* equivalent_register_removal = "no", keep = "true" *) reg        a_dqs_t_p  = 1'b1;
            (* equivalent_register_removal = "no", keep = "true" *) reg [1:0]  a_dm0_p    = 2'b11;
            (* equivalent_register_removal = "no", keep = "true" *) reg [1:0]  a_dm1_p    = 2'b11;
            (* equivalent_register_removal = "no", keep = "true" *) reg [15:0] a_dq0_p    = 16'd0;
            (* equivalent_register_removal = "no", keep = "true" *) reg [15:0] a_dq1_p    = 16'd0;
            (* equivalent_register_removal = "no", keep = "true" *) reg [1:0]  a_dq_t_p   = 2'b11;

            (* equivalent_register_removal = "no", keep = "true" *) reg        b_cke_p    = 1'b0;
            (* equivalent_register_removal = "no", keep = "true" *) reg        b_odt_p    = 1'b0;
            (* equivalent_register_removal = "no", keep = "true" *) reg        b_ras_n_p  = 1'b1;
            (* equivalent_register_removal = "no", keep = "true" *) reg        b_cas_n_p  = 1'b1;
            (* equivalent_register_removal = "no", keep = "true" *) reg        b_we_n_p   = 1'b1;
            (* equivalent_register_removal = "no", keep = "true" *) reg [2:0]  b_ba_p     = 3'b000;
            (* equivalent_register_removal = "no", keep = "true" *) reg [12:0] b_a_p      = 13'd0;
            (* equivalent_register_removal = "no", keep = "true" *) reg        b_dqs_hi_p = 1'b0;
            (* equivalent_register_removal = "no", keep = "true" *) reg        b_dqs_t_p  = 1'b1;
            (* equivalent_register_removal = "no", keep = "true" *) reg [1:0]  b_dm0_p    = 2'b11;
            (* equivalent_register_removal = "no", keep = "true" *) reg [1:0]  b_dm1_p    = 2'b11;
            (* equivalent_register_removal = "no", keep = "true" *) reg [15:0] b_dq0_p    = 16'd0;
            (* equivalent_register_removal = "no", keep = "true" *) reg [15:0] b_dq1_p    = 16'd0;
            (* equivalent_register_removal = "no", keep = "true" *) reg [1:0]  b_dq_t_p   = 2'b11;

            always @(posedge clk_100) begin
                a_cke_p    <= rst_ddr_n ? cmd_cke   : 1'b0;
                a_odt_p    <= rst_ddr_n ? cmd_odt   : 1'b0;
                a_ras_n_p  <= rst_ddr_n ? cmd_ras_n : 1'b1;
                a_cas_n_p  <= rst_ddr_n ? cmd_cas_n : 1'b1;
                a_we_n_p   <= rst_ddr_n ? cmd_we_n  : 1'b1;
                a_ba_p     <= rst_ddr_n ? cmd_ba    : 3'b000;
                a_a_p      <= rst_ddr_n ? cmd_a     : 13'd0;
                a_dqs_hi_p <= rst_ddr_n ? wr_dqs_hi : 1'b0;
                a_dqs_t_p  <= (~rst_ddr_n) | (~wr_dqs_oe);
                a_dm0_p    <= {2{~rst_ddr_n}} | wr_dm0[1:0];
                a_dm1_p    <= {2{~rst_ddr_n}} | wr_dm1[1:0];
                a_dq0_p    <= wr_dq0[15:0];
                a_dq1_p    <= wr_dq1[15:0];
                a_dq_t_p   <= {2{(~rst_ddr_n) | (~wr_dq_oe)}};

                b_cke_p    <= rst_ddr_n ? cmd_cke   : 1'b0;
                b_odt_p    <= rst_ddr_n ? cmd_odt   : 1'b0;
                b_ras_n_p  <= rst_ddr_n ? cmd_ras_n : 1'b1;
                b_cas_n_p  <= rst_ddr_n ? cmd_cas_n : 1'b1;
                b_we_n_p   <= rst_ddr_n ? cmd_we_n  : 1'b1;
                b_ba_p     <= rst_ddr_n ? cmd_ba    : 3'b000;
                b_a_p      <= rst_ddr_n ? cmd_a     : 13'd0;
                b_dqs_hi_p <= rst_ddr_n ? wr_dqs_hi : 1'b0;
                b_dqs_t_p  <= (~rst_ddr_n) | (~wr_dqs_oe);
                b_dm0_p    <= {2{~rst_ddr_n}} | wr_dm0[3:2];
                b_dm1_p    <= {2{~rst_ddr_n}} | wr_dm1[3:2];
                b_dq0_p    <= wr_dq0[31:16];
                b_dq1_p    <= wr_dq1[31:16];
                b_dq_t_p   <= {2{(~rst_ddr_n) | (~wr_dq_oe)}};
            end

            // Replicated per-bank Command / Address registers on negedge clk_100
            (* IOB = "TRUE", keep = "true" *) reg        a_cke_r   = 1'b0;
            (* IOB = "TRUE", keep = "true" *) reg        a_odt_r   = 1'b0;
            (* IOB = "TRUE", keep = "true" *) reg        a_ras_n_r = 1'b1;
            (* IOB = "TRUE", keep = "true" *) reg        a_cas_n_r = 1'b1;
            (* IOB = "TRUE", keep = "true" *) reg        a_we_n_r  = 1'b1;
            (* IOB = "TRUE", keep = "true" *) reg [2:0]  a_ba_r    = 3'b000;
            (* IOB = "TRUE", keep = "true" *) reg [12:0] a_a_r     = 13'd0;

            (* IOB = "TRUE", keep = "true" *) reg        b_cke_r   = 1'b0;
            (* IOB = "TRUE", keep = "true" *) reg        b_odt_r   = 1'b0;
            (* IOB = "TRUE", keep = "true" *) reg        b_ras_n_r = 1'b1;
            (* IOB = "TRUE", keep = "true" *) reg        b_cas_n_r = 1'b1;
            (* IOB = "TRUE", keep = "true" *) reg        b_we_n_r  = 1'b1;
            (* IOB = "TRUE", keep = "true" *) reg [2:0]  b_ba_r    = 3'b000;
            (* IOB = "TRUE", keep = "true" *) reg [12:0] b_a_r     = 13'd0;

            always @(negedge clk_100) begin
                a_cke_r   <= a_cke_p;   a_odt_r   <= a_odt_p;
                a_ras_n_r <= a_ras_n_p; a_cas_n_r <= a_cas_n_p; a_we_n_r <= a_we_n_p;
                a_ba_r    <= a_ba_p;    a_a_r     <= a_a_p;
                b_cke_r   <= b_cke_p;   b_odt_r   <= b_odt_p;
                b_ras_n_r <= b_ras_n_p; b_cas_n_r <= b_cas_n_p; b_we_n_r <= b_we_n_p;
                b_ba_r    <= b_ba_p;    b_a_r     <= b_a_p;
            end

            assign ddr2a_cke   = a_cke_r;   assign ddr2a_odt   = a_odt_r;
            assign ddr2a_ras_n = a_ras_n_r; assign ddr2a_cas_n = a_cas_n_r;
            assign ddr2a_we_n  = a_we_n_r;  assign ddr2a_ba    = a_ba_r;
            assign ddr2a_a     = a_a_r;

            assign ddr2b_cke   = b_cke_r;   assign ddr2b_odt   = b_odt_r;
            assign ddr2b_ras_n = b_ras_n_r; assign ddr2b_cas_n = b_cas_n_r;
            assign ddr2b_we_n  = b_we_n_r;  assign ddr2b_ba    = b_ba_r;
            assign ddr2b_a     = b_a_r;

            wire [31:0] q0_raw;
            wire [31:0] q1_raw;

`ifdef SIMULATION
            // DQS: ODDR2 DDR_ALIGNMENT="C0" behavioral equivalent (C0=clk_100, C1=~clk_100)
            reg dqs_o_sim = 1'b0;
            reg dqs_t_sim = 1'b1;
            always @(posedge clk_100) begin
                dqs_o_sim <= a_dqs_hi_p;
                dqs_t_sim <= a_dqs_t_p;
            end
            always @(negedge clk_100) begin
                if (rst_ddr_n)
                    dqs_o_sim <= 1'b0;
            end

            // DQ/DM: ODDR2 DDR_ALIGNMENT="C0" behavioral equivalent (C0=~clk_100_90, C1=clk_100_90)
            reg [31:0] dq_o_sim   = 32'd0;
            reg [31:0] dq1_hold   = 32'd0;
            reg [3:0]  dm_o_sim   = 4'b1111;
            reg [3:0]  dm1_hold   = 4'b1111;
            reg        dq_t_sim   = 1'b1;

            always @(negedge clk_100_90) begin
                dq_o_sim <= {b_dq0_p, a_dq0_p};
                dq1_hold <= {b_dq1_p, a_dq1_p};
                dm_o_sim <= {b_dm0_p, a_dm0_p};
                dm1_hold <= {b_dm1_p, a_dm1_p};
                dq_t_sim <= a_dq_t_p[0];
            end
            always @(posedge clk_100_90) begin
                dq_o_sim <= dq1_hold;
                dm_o_sim <= dm1_hold;
            end

            assign ddr2a_dm = dm_o_sim[1:0];
            assign ddr2b_dm = dm_o_sim[3:2];

            genvar gd;
            for (gd = 0; gd < 2; gd = gd + 1) begin : gen_sim_dqs100
                assign ddr2a_dqs_p[gd] = dqs_t_sim ? 1'bz :  dqs_o_sim;
                assign ddr2a_dqs_n[gd] = dqs_t_sim ? 1'bz : ~dqs_o_sim;
                assign ddr2b_dqs_p[gd] = dqs_t_sim ? 1'bz :  dqs_o_sim;
                assign ddr2b_dqs_n[gd] = dqs_t_sim ? 1'bz : ~dqs_o_sim;
            end

            genvar gq;
            for (gq = 0; gq < 16; gq = gq + 1) begin : gen_sim_dq100
                assign ddr2a_dq[gq] = dq_t_sim ? 1'bz : dq_o_sim[gq];
                assign ddr2b_dq[gq] = dq_t_sim ? 1'bz : dq_o_sim[gq + 16];
            end

            wire [31:0] dq_i = {ddr2b_dq, ddr2a_dq};

            // IDDR2 DDR_ALIGNMENT="C0" behavioral equivalent (C0=~clk_100_90, C1=clk_100_90)
            // C1 (posedge clk_100_90) captures earlier beat into Q1;
            // C0 (negedge clk_100_90) captures later beat into Q0 and aligns Q1 to C0.
            reg [31:0] q0_sim  = 32'd0;
            reg [31:0] q1_pos  = 32'd0;
            reg [31:0] q1_sim  = 32'd0;
            always @(posedge clk_100_90)
                q1_pos <= dq_i;
            always @(negedge clk_100_90) begin
                q0_sim <= dq_i;
                q1_sim <= q1_pos;
            end
            assign q0_raw = q0_sim;
            assign q1_raw = q1_sim;
`else
            wire [3:0] dm_pad;
            assign ddr2a_dm = dm_pad[1:0];
            assign ddr2b_dm = dm_pad[3:2];

            genvar b;
            for (b = 0; b < 4; b = b + 1) begin : gen_byte_pads100
                wire dqs_o_q, dqs_t_q, dqs_i_unused;
                wire dqs_hi_src = (b < 2) ? a_dqs_hi_p : b_dqs_hi_p;
                wire dqs_t_src  = (b < 2) ? a_dqs_t_p  : b_dqs_t_p;
                wire dm0_src    = (b < 2) ? a_dm0_p[b] : b_dm0_p[b - 2];
                wire dm1_src    = (b < 2) ? a_dm1_p[b] : b_dm1_p[b - 2];
                ODDR2 #(.DDR_ALIGNMENT("C0"), .INIT(1'b0), .SRTYPE("ASYNC")) u_dqs_oddr (
                    .Q(dqs_o_q), .C0(clk_100), .C1(clk_100_n), .CE(1'b1),
                    .D0(dqs_hi_src), .D1(1'b0), .R(1'b0), .S(1'b0)
                );
                ODDR2 #(.DDR_ALIGNMENT("C0"), .INIT(1'b1), .SRTYPE("ASYNC")) u_dqs_t_oddr (
                    .Q(dqs_t_q), .C0(clk_100), .C1(clk_100_n), .CE(1'b1),
                    .D0(dqs_t_src), .D1(dqs_t_src),
                    .R(1'b0), .S(1'b0)
                );
                if (b < 2) begin : gen_dqs_a
                    IOBUFDS #(.IOSTANDARD("DIFF_SSTL18_II")) u_dqs_a (
                        .I(dqs_o_q), .O(dqs_i_unused), .T(dqs_t_q),
                        .IO(ddr2a_dqs_p[b]), .IOB(ddr2a_dqs_n[b])
                    );
                end else begin : gen_dqs_b
                    IOBUFDS #(.IOSTANDARD("DIFF_SSTL18_II")) u_dqs_b (
                        .I(dqs_o_q), .O(dqs_i_unused), .T(dqs_t_q),
                        .IO(ddr2b_dqs_p[b - 2]), .IOB(ddr2b_dqs_n[b - 2])
                    );
                end

                ODDR2 #(.DDR_ALIGNMENT("C0"), .INIT(1'b1), .SRTYPE("ASYNC")) u_dm_oddr (
                    .Q(dm_pad[b]), .C0(clk_100_90_n), .C1(clk_100_90), .CE(1'b1),
                    .D0(dm0_src), .D1(dm1_src), .R(1'b0), .S(1'b0)
                );
            end

            genvar i;
            for (i = 0; i < 32; i = i + 1) begin : gen_dq_pads100
                wire dq_i_pin, dq_o_q, dq_t_q;
                wire dq0_src  = (i < 16) ? a_dq0_p[i]      : b_dq0_p[i - 16];
                wire dq1_src  = (i < 16) ? a_dq1_p[i]      : b_dq1_p[i - 16];
                wire dq_t_src = (i < 16) ? a_dq_t_p[i>>3]  : b_dq_t_p[(i-16)>>3];
                ODDR2 #(.DDR_ALIGNMENT("C0"), .INIT(1'b0), .SRTYPE("ASYNC")) u_dq_oddr (
                    .Q(dq_o_q), .C0(clk_100_90_n), .C1(clk_100_90), .CE(1'b1),
                    .D0(dq0_src), .D1(dq1_src), .R(1'b0), .S(1'b0)
                );
                ODDR2 #(.DDR_ALIGNMENT("C0"), .INIT(1'b1), .SRTYPE("ASYNC")) u_dq_t_oddr (
                    .Q(dq_t_q), .C0(clk_100_90_n), .C1(clk_100_90), .CE(1'b1),
                    .D0(dq_t_src), .D1(dq_t_src),
                    .R(1'b0), .S(1'b0)
                );
                IDDR2 #(.DDR_ALIGNMENT("C0"), .INIT_Q0(1'b0), .INIT_Q1(1'b0), .SRTYPE("ASYNC")) u_dq_iddr (
                    .Q0(q0_raw[i]), .Q1(q1_raw[i]),
                    .C0(clk_100_90_n), .C1(clk_100_90), .CE(1'b1),
                    .D(dq_i_pin), .R(1'b0), .S(1'b0)
                );
                if (i < 16) begin : gen_dq_a
                    IOBUF #(.IOSTANDARD("SSTL18_II")) u_dq_a (
                        .I(dq_o_q), .O(dq_i_pin), .T(dq_t_q), .IO(ddr2a_dq[i])
                    );
                end else begin : gen_dq_b
                    IOBUF #(.IOSTANDARD("SSTL18_II")) u_dq_b (
                        .I(dq_o_q), .O(dq_i_pin), .T(dq_t_q), .IO(ddr2b_dq[i - 16])
                    );
                end
            end
`endif

            // -----------------------------------------------------------------
            // Re-time IDDR2 outputs (launched at negedge clk_100_90 = 7.5 ns)
            // via negedge clk_100 (7.5 ns setup margin!) into clk_100, then
            // align half-cycle pair via rd_tap[1:0].
            // Q1 holds earlier beat (2.5 ns); Q0 holds later beat (7.5 ns).
            // -----------------------------------------------------------------
            reg [31:0] pn_q0 = 32'd0, pn_q1 = 32'd0;
            reg [31:0] p0_q0 = 32'd0, p0_q1 = 32'd0;
            reg [31:0] p1_q0 = 32'd0, p1_q1 = 32'd0;
            reg [31:0] p2_q0 = 32'd0, p2_q1 = 32'd0;
            reg [31:0] p3_q0 = 32'd0;

            always @(negedge clk_100) begin
                pn_q0 <= q1_raw;
                pn_q1 <= q0_raw;
            end

            always @(posedge clk_100) begin
                p0_q0 <= pn_q0;
                p0_q1 <= pn_q1;
                p1_q0 <= p0_q0;
                p1_q1 <= p0_q1;
                p2_q0 <= p1_q0;
                p2_q1 <= p1_q1;
                p3_q0 <= p2_q0;
            end

            reg [31:0] rd_q0_mux = 32'd0;
            reg [31:0] rd_q1_mux = 32'd0;
            always @(*) begin
                case (rd_tap[1:0])
                    2'd0:    begin rd_q0_mux = p2_q0; rd_q1_mux = p2_q1; end
                    2'd1:    begin rd_q0_mux = p2_q1; rd_q1_mux = p1_q0; end
                    2'd2:    begin rd_q0_mux = p1_q0; rd_q1_mux = p1_q1; end
                    default: begin rd_q0_mux = p1_q1; rd_q1_mux = p0_q0; end
                endcase
            end

            assign rd_dq0 = rd_q0_mux;
            assign rd_dq1 = rd_q1_mux;
        end
    endgenerate

endmodule
