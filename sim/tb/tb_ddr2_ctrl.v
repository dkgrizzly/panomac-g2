// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Dual-Bank Lockstep 128 MB DDR2 Controller Icarus Testbench
// Exercises DDR2_CLK_MHZ=50 and DDR2_CLK_MHZ=100 (single R/W, BL=4 burst R/W, streaming, rd_tap).

`timescale 1ns / 1ps

module tb_ddr2_ctrl;

    parameter integer DDR2_CLK_MHZ = 100;
    parameter integer RD_TAP_VAL   = 4;
    parameter real    RD_DELAY_NS  = 4.5;

    localparam integer TREFI_MAX = (DDR2_CLK_MHZ == 100) ? 780 : 390;

    reg clk_100 = 1'b0;
    reg clk_50  = 1'b0;
    reg rst_n   = 1'b0;

    always #5.0 clk_100 = ~clk_100;
    always @(posedge clk_100) clk_50 <= ~clk_50;

    // 90-degree shifted 100 MHz clock (delayed 2.5 ns from clk_100)
    wire clk_100_90;
    assign #2.5 clk_100_90 = clk_100;

    reg [2:0] rd_tap = RD_TAP_VAL[2:0];
    wire      clk_100_rd = rd_tap[2] ? clk_100_90 : clk_100;

    reg        mem_req    = 1'b0;
    reg        mem_we     = 1'b0;
    reg        mem_burst  = 1'b0;
    reg [1:0]  mem_stream = 2'd0;
    reg [26:2] mem_addr   = 25'd0;
    reg [31:0] mem_wdata  = 32'd0;
    reg [31:0] mem_wdata1 = 32'd0;
    reg [31:0] mem_wdata2 = 32'd0;
    reg [31:0] mem_wdata3 = 32'd0;
    reg [3:0]  mem_wstrb  = 4'b0000;
    reg [3:0]  mem_wstrb1 = 4'b0000;
    reg [3:0]  mem_wstrb2 = 4'b0000;
    reg [3:0]  mem_wstrb3 = 4'b0000;
    wire [31:0] mem_rdata;
    wire [31:0] mem_rdata_hi;
    wire       mem_rvalid;
    wire       mem_rvalid_wide;
    wire       mem_ready;
    wire       mem_init_done;

    wire        ddr2a_ck_p, ddr2a_ck_n, ddr2a_cke, ddr2a_odt;
    wire        ddr2a_ras_n, ddr2a_cas_n, ddr2a_we_n;
    wire [2:0]  ddr2a_ba;
    wire [12:0] ddr2a_a;
    wire [1:0]  ddr2a_dm;
    wire [15:0] ddr2a_dq;
    wire [1:0]  ddr2a_dqs_p, ddr2a_dqs_n;

    wire        ddr2b_ck_p, ddr2b_ck_n, ddr2b_cke, ddr2b_odt;
    wire        ddr2b_ras_n, ddr2b_cas_n, ddr2b_we_n;
    wire [2:0]  ddr2b_ba;
    wire [12:0] ddr2b_a;
    wire [1:0]  ddr2b_dm;
    wire [15:0] ddr2b_dq;
    wire [1:0]  ddr2b_dqs_p, ddr2b_dqs_n;

    ddr2_ctrl #(
        .SIM_FAST_INIT (1),
        .MEM_ADDR_W    (27),
        .DDR2_CLK_MHZ  (DDR2_CLK_MHZ)
    ) dut (
        .clk_50          (clk_50),
        .clk_100         (clk_100),
        .clk_100_90      (clk_100_90),
        .clk_100_rd      (clk_100_rd),
        .rst_n           (rst_n),
        .rd_tap          (rd_tap),
        .mem_init_done   (mem_init_done),
        .mem_req         (mem_req),
        .mem_we          (mem_we),
        .mem_burst       (mem_burst),
        .mem_stream      (mem_stream),
        .mem_addr        (mem_addr),
        .mem_wdata       (mem_wdata),
        .mem_wdata1      (mem_wdata1),
        .mem_wdata2      (mem_wdata2),
        .mem_wdata3      (mem_wdata3),
        .mem_wstrb       (mem_wstrb),
        .mem_wstrb1      (mem_wstrb1),
        .mem_wstrb2      (mem_wstrb2),
        .mem_wstrb3      (mem_wstrb3),
        .mem_rdata       (mem_rdata),
        .mem_rdata_hi    (mem_rdata_hi),
        .mem_rvalid      (mem_rvalid),
        .mem_rvalid_wide (mem_rvalid_wide),
        .mem_ready       (mem_ready),
        .ddr2a_ck_p      (ddr2a_ck_p),  .ddr2a_ck_n  (ddr2a_ck_n),
        .ddr2a_cke       (ddr2a_cke),   .ddr2a_odt   (ddr2a_odt),
        .ddr2a_ras_n     (ddr2a_ras_n), .ddr2a_cas_n (ddr2a_cas_n),
        .ddr2a_we_n      (ddr2a_we_n),  .ddr2a_ba    (ddr2a_ba),
        .ddr2a_a         (ddr2a_a),     .ddr2a_dm    (ddr2a_dm),
        .ddr2a_dq        (ddr2a_dq),    .ddr2a_dqs_p (ddr2a_dqs_p), .ddr2a_dqs_n (ddr2a_dqs_n),
        .ddr2b_ck_p      (ddr2b_ck_p),  .ddr2b_ck_n  (ddr2b_ck_n),
        .ddr2b_cke       (ddr2b_cke),   .ddr2b_odt   (ddr2b_odt),
        .ddr2b_ras_n     (ddr2b_ras_n), .ddr2b_cas_n (ddr2b_cas_n),
        .ddr2b_we_n      (ddr2b_we_n),  .ddr2b_ba    (ddr2b_ba),
        .ddr2b_a         (ddr2b_a),     .ddr2b_dm    (ddr2b_dm),
        .ddr2b_dq        (ddr2b_dq),    .ddr2b_dqs_p (ddr2b_dqs_p), .ddr2b_dqs_n (ddr2b_dqs_n)
    );

    ddr2_model #(
        .TREFI_MAX_CYCS (TREFI_MAX),
        .RD_DELAY_NS    (RD_DELAY_NS)
    ) u_ddr2a (
        .ck_p(ddr2a_ck_p), .ck_n(ddr2a_ck_n), .cke(ddr2a_cke), .odt(ddr2a_odt),
        .ras_n(ddr2a_ras_n), .cas_n(ddr2a_cas_n), .we_n(ddr2a_we_n),
        .ba(ddr2a_ba), .a(ddr2a_a), .dm(ddr2a_dm),
        .dq(ddr2a_dq), .dqs_p(ddr2a_dqs_p), .dqs_n(ddr2a_dqs_n)
    );

    ddr2_model #(
        .TREFI_MAX_CYCS (TREFI_MAX),
        .RD_DELAY_NS    (RD_DELAY_NS)
    ) u_ddr2b (
        .ck_p(ddr2b_ck_p), .ck_n(ddr2b_ck_n), .cke(ddr2b_cke), .odt(ddr2b_odt),
        .ras_n(ddr2b_ras_n), .cas_n(ddr2b_cas_n), .we_n(ddr2b_we_n),
        .ba(ddr2b_ba), .a(ddr2b_a), .dm(ddr2b_dm),
        .dq(ddr2b_dq), .dqs_p(ddr2b_dqs_p), .dqs_n(ddr2b_dqs_n)
    );

    task wait_accept;
        reg accepted;
        begin
            accepted = 1'b0;
            while (!accepted) begin
                @(negedge clk_50);
                if (mem_ready)
                    accepted = 1'b1;
                @(posedge clk_50);
            end
        end
    endtask

    task do_write;
        input [26:2] addr;
        input [31:0] data;
        input [3:0]  strb;
        begin
            mem_req    <= 1'b1;
            mem_we     <= 1'b1;
            mem_burst  <= 1'b0;
            mem_stream <= 2'd0;
            mem_addr   <= addr;
            mem_wdata  <= data;
            mem_wstrb  <= strb;
            wait_accept();
            mem_req    <= 1'b0;
            @(posedge clk_50);
            while (!mem_ready) @(posedge clk_50);
        end
    endtask

    task do_burst_write;
        input [26:2] addr;
        input [31:0] w0, w1, w2, w3;
        input [3:0]  s0, s1, s2, s3;
        begin
            mem_req    <= 1'b1;
            mem_we     <= 1'b1;
            mem_burst  <= 1'b1;
            mem_stream <= 2'd0;
            mem_addr   <= addr;
            mem_wdata  <= w0;
            mem_wdata1 <= w1;
            mem_wdata2 <= w2;
            mem_wdata3 <= w3;
            mem_wstrb  <= s0;
            mem_wstrb1 <= s1;
            mem_wstrb2 <= s2;
            mem_wstrb3 <= s3;
            wait_accept();
            mem_req    <= 1'b0;
            mem_burst  <= 1'b0;
            @(posedge clk_50);
            while (!mem_ready) @(posedge clk_50);
        end
    endtask

    task do_read;
        input  [26:2] addr;
        output [31:0] data;
        begin
            mem_req    <= 1'b1;
            mem_we     <= 1'b0;
            mem_burst  <= 1'b0;
            mem_stream <= 2'd0;
            mem_addr   <= addr;
            wait_accept();
            mem_req    <= 1'b0;
            while (!mem_rvalid) @(posedge clk_50);
            data = mem_rdata;
        end
    endtask

    task do_burst_read;
        input  [26:2] addr;
        output [31:0] w0, w1, w2, w3;
        begin
            mem_req    <= 1'b1;
            mem_we     <= 1'b0;
            mem_burst  <= 1'b1;
            mem_stream <= 2'd0;
            mem_addr   <= addr;
            wait_accept();
            mem_req    <= 1'b0;
            mem_burst  <= 1'b0;
            while (!mem_rvalid) @(posedge clk_50);
            w0 = mem_rdata;
            @(posedge clk_50); w1 = mem_rdata;
            @(posedge clk_50); w2 = mem_rdata;
            @(posedge clk_50); w3 = mem_rdata;
        end
    endtask

    reg [31:0] rd_v;
    reg [31:0] b0, b1, b2, b3;
    integer errs = 0;
    integer si, scnt;
    integer tap_i, best_tap, pass_mask;

    initial begin
        #100;
        rst_n = 1'b1;
        while (!mem_init_done) @(posedge clk_50);

        if (!u_ddr2a.init_mr || !u_ddr2a.init_emr1 || u_ddr2a.init_refs != 4'd2 ||
            !u_ddr2b.init_mr || !u_ddr2b.init_emr1 || u_ddr2b.init_refs != 4'd2) begin
            $display("FAIL: JEDEC DDR2 init incomplete");
            $fatal(1);
        end

        // Calibrate rd_tap dynamically for active DDR2_CLK_MHZ / RD_DELAY_NS
        pass_mask = 0;
        best_tap = -1;
        for (tap_i = 0; tap_i < 8; tap_i = tap_i + 1) begin
            rd_tap = tap_i[2:0];
            repeat (4) @(posedge clk_50);
            do_write(25'h000_0010, 32'hA55A_5AA5 ^ (tap_i * 32'h1111_1111), 4'b1111);
            do_write(25'h000_0011, 32'h1234_5678, 4'b1111);
            do_burst_read(25'h000_0010, b0, b1, b2, b3);
            if (b0 === (32'hA55A_5AA5 ^ (tap_i * 32'h1111_1111)) && b1 === 32'h1234_5678) begin
                pass_mask = pass_mask | (1 << tap_i);
                if (best_tap < 0)
                    best_tap = tap_i;
            end
        end
        if (pass_mask == 0) begin
            $display("FAIL: rd_tap calibration found no working tap (DDR2_CLK_MHZ=%0d, RD_DELAY_NS=%0f)",
                     DDR2_CLK_MHZ, RD_DELAY_NS);
            $fatal(1);
        end
        if ((pass_mask & (1 << RD_TAP_VAL)) != 0)
            rd_tap = RD_TAP_VAL[2:0];
        else
            rd_tap = best_tap[2:0];
        repeat (4) @(posedge clk_50);
        $display("Calibration (DDR2_CLK_MHZ=%0d, RD_DELAY_NS=%.1f): pass_mask=0x%02x selected tap=%0d",
                 DDR2_CLK_MHZ, RD_DELAY_NS, pass_mask, rd_tap);

        // Single writes + upper bank 3 + byte strobes + 4-word burst read
        do_write(25'h000_0040, 32'hCAFE_BABE, 4'b1111);
        do_write(25'h000_0041, 32'hDEAD_BEEF, 4'b1111);
        do_write(25'h000_0042, 32'h1234_5678, 4'b1111);
        do_write(25'h000_0043, 32'h9ABC_DEF0, 4'b1111);
        do_write(25'h1FF_FFC0, 32'h55AA_33CC, 4'b1111); // Top of 128 MB (Bank 3)
        do_write(25'h1FF_FFC0, 32'h00FF_0011, 4'b0101); // Partial byte write -> 55FF_3311

        do_read(25'h1FF_FFC0, rd_v);
        if (rd_v !== 32'h55FF_3311) begin
            $display("FAIL: upper bank byte-masked read got %08x expected 55ff3311", rd_v);
            errs = errs + 1;
        end

        do_burst_read(25'h000_0040, b0, b1, b2, b3);
        if (b0 !== 32'hCAFE_BABE || b1 !== 32'hDEAD_BEEF ||
            b2 !== 32'h1234_5678 || b3 !== 32'h9ABC_DEF0) begin
            $display("FAIL: burst read got %08x %08x %08x %08x", b0, b1, b2, b3);
            errs = errs + 1;
        end

        // BL=4 Burst Write with per-word partial byte strobes (for WCB & DMA)
        do_burst_write(
            25'h1FF_FFC4,
            32'h1122_3344, 32'h5566_7788, 32'h99AA_BBCC, 32'hDDEE_FF00,
            4'b1111,       4'b1111,       4'b1111,       4'b1111
        );
        do_burst_write(
            25'h1FF_FFC4,
            32'hAAAA_0000, 32'h00BB_CC00, 32'hDEAD_BEEF, 32'h0000_7766,
            4'b1100,       4'b0110,       4'b1001,       4'b0011
        );
        do_burst_read(25'h1FF_FFC4, b0, b1, b2, b3);
        if (b0 !== 32'hAAAA_3344 || b1 !== 32'h55BB_CC88 ||
            b2 !== 32'hDEAA_BBEF || b3 !== 32'hDDEE_7766) begin
            $display("FAIL: BL=4 burst write partial strobes got %08x %08x %08x %08x", b0, b1, b2, b3);
            errs = errs + 1;
        end

        // Wait past refresh interval (>8 us) and re-verify
        #9000;
        do_read(25'h1FF_FFC0, rd_v);
        if (rd_v !== 32'h55FF_3311) begin
            $display("FAIL: post-refresh read got %08x", rd_v);
            errs = errs + 1;
        end

        // Test open-page 64-bit streaming read (64 words and 128 words)
        for (si = 0; si < 128; si = si + 1)
            do_write(25'h000_0200 + si[24:0], 32'hA500_0000 ^ (si * 32'h0101_0001), 4'b1111);

        // 64-word stream (mem_stream = 2'd1)
        mem_req    <= 1'b1;
        mem_we     <= 1'b0;
        mem_burst  <= 1'b1;
        mem_stream <= 2'd1;
        mem_addr   <= 25'h000_0200;
        wait_accept();
        mem_req    <= 1'b0;
        mem_burst  <= 1'b0;
        mem_stream <= 2'd0;
        @(posedge clk_50);
        scnt = 0;
        while (!mem_ready) begin
            if (mem_rvalid) begin
                if (!mem_rvalid_wide) begin
                    $display("FAIL: stream=1 expected mem_rvalid_wide=1");
                    errs = errs + 1;
                end
                if (mem_rdata !== (32'hA500_0000 ^ ((scnt * 2) * 32'h0101_0001)) ||
                    mem_rdata_hi !== (32'hA500_0000 ^ ((scnt * 2 + 1) * 32'h0101_0001))) begin
                    $display("FAIL: stream=1 pair %0d got %08x/%08x", scnt, mem_rdata, mem_rdata_hi);
                    errs = errs + 1;
                end
                scnt = scnt + 1;
            end
            @(posedge clk_50);
        end
        if (scnt != 32) begin
            $display("FAIL: stream=1 beat count=%0d expected 32", scnt);
            errs = errs + 1;
        end

        // 128-word stream (mem_stream = 2'd2)
        mem_req    <= 1'b1;
        mem_we     <= 1'b0;
        mem_burst  <= 1'b1;
        mem_stream <= 2'd2;
        mem_addr   <= 25'h000_0200;
        wait_accept();
        mem_req    <= 1'b0;
        mem_burst  <= 1'b0;
        mem_stream <= 2'd0;
        @(posedge clk_50);
        scnt = 0;
        while (!mem_ready) begin
            if (mem_rvalid) begin
                if (!mem_rvalid_wide) begin
                    $display("FAIL: stream=2 expected mem_rvalid_wide=1");
                    errs = errs + 1;
                end
                if (mem_rdata !== (32'hA500_0000 ^ ((scnt * 2) * 32'h0101_0001)) ||
                    mem_rdata_hi !== (32'hA500_0000 ^ ((scnt * 2 + 1) * 32'h0101_0001))) begin
                    $display("FAIL: stream=2 pair %0d got %08x/%08x", scnt, mem_rdata, mem_rdata_hi);
                    errs = errs + 1;
                end
                scnt = scnt + 1;
            end
            @(posedge clk_50);
        end
        if (scnt != 64) begin
            $display("FAIL: stream=2 beat count=%0d expected 64", scnt);
            errs = errs + 1;
        end

        // Test open-page 64-bit streaming write fill (16w=2'd3, 64w=2'd1, 128w=2'd2)
        do_write(25'h000_03FF, 32'h1111_2222, 4'b1111);
        do_write(25'h000_0410, 32'h3333_4444, 4'b1111);
        do_write(25'h000_0440, 32'h5555_6666, 4'b1111);
        do_write(25'h000_0480, 32'h7777_8888, 4'b1111);

        mem_req    <= 1'b1; mem_we <= 1'b1; mem_burst <= 1'b1; mem_stream <= 2'd3;
        mem_addr   <= 25'h000_0400; mem_wdata <= 32'hBEEF_1616; mem_wstrb <= 4'b1111;
        wait_accept();
        mem_req <= 1'b0; mem_burst <= 1'b0; mem_stream <= 2'd0;
        @(posedge clk_50);
        while (!mem_ready) @(posedge clk_50);
        for (si = 0; si < 16; si = si + 1) begin
            do_read(25'h000_0400 + si[24:0], rd_v);
            if (rd_v !== 32'hBEEF_1616) begin $display("FAIL: stream_wr=3 idx %0d got %08x", si, rd_v); errs = errs + 1; end
        end
        do_read(25'h000_03FF, rd_v);
        if (rd_v !== 32'h1111_2222) begin $display("FAIL: 16w pre-guard %08x", rd_v); errs = errs + 1; end
        do_read(25'h000_0410, rd_v);
        if (rd_v !== 32'h3333_4444) begin $display("FAIL: 16w post-guard %08x", rd_v); errs = errs + 1; end

        mem_req    <= 1'b1; mem_we <= 1'b1; mem_burst <= 1'b1; mem_stream <= 2'd1;
        mem_addr   <= 25'h000_0400; mem_wdata <= 32'hCAFE_6464; mem_wstrb <= 4'b1111;
        wait_accept();
        mem_req <= 1'b0; mem_burst <= 1'b0; mem_stream <= 2'd0;
        @(posedge clk_50);
        while (!mem_ready) @(posedge clk_50);
        for (si = 0; si < 64; si = si + 1) begin
            do_read(25'h000_0400 + si[24:0], rd_v);
            if (rd_v !== 32'hCAFE_6464) begin $display("FAIL: stream_wr=1 idx %0d got %08x", si, rd_v); errs = errs + 1; end
        end
        do_read(25'h000_03FF, rd_v);
        if (rd_v !== 32'h1111_2222) begin $display("FAIL: 64w pre-guard %08x", rd_v); errs = errs + 1; end
        do_read(25'h000_0440, rd_v);
        if (rd_v !== 32'h5555_6666) begin $display("FAIL: 64w post-guard %08x", rd_v); errs = errs + 1; end

        mem_req    <= 1'b1; mem_we <= 1'b1; mem_burst <= 1'b1; mem_stream <= 2'd2;
        mem_addr   <= 25'h000_0400; mem_wdata <= 32'hDEAD_1280; mem_wstrb <= 4'b1111;
        wait_accept();
        mem_req <= 1'b0; mem_burst <= 1'b0; mem_stream <= 2'd0;
        @(posedge clk_50);
        while (!mem_ready) @(posedge clk_50);
        for (si = 0; si < 128; si = si + 1) begin
            do_read(25'h000_0400 + si[24:0], rd_v);
            if (rd_v !== 32'hDEAD_1280) begin $display("FAIL: stream_wr=2 idx %0d got %08x", si, rd_v); errs = errs + 1; end
        end
        do_read(25'h000_03FF, rd_v);
        if (rd_v !== 32'h1111_2222) begin $display("FAIL: 128w pre-guard %08x", rd_v); errs = errs + 1; end
        do_read(25'h000_0480, rd_v);
        if (rd_v !== 32'h7777_8888) begin $display("FAIL: 128w post-guard %08x", rd_v); errs = errs + 1; end

        if (errs == 0)
            $display("PASS: tb_ddr2_ctrl (DDR2_CLK_MHZ=%0d, RD_DELAY_NS=%.1f, 128MB, BL=4 R/W, stream)",
                     DDR2_CLK_MHZ, RD_DELAY_NS);
        else
            $fatal(1);
        $finish;
    end

endmodule
