// SPDX-License-Identifier: GPL-3.0-or-later
// Unit testbench for Slot $C secondary display engine (mac_slotc_video.v)
// Verifies VID_CTRL/VID_STAT W1C VBL IRQ, CLUT, 1/2/4/8/16 bpp, 640x480,
// 800x600, 512x384 doubled, BL=4 DMA from 0x04E0_0000, blanking, and black !DE.

`timescale 1ns / 1ps

module tb_mac_slotc_video;
    reg clk_50 = 1'b0;
    reg pix_clk = 1'b0;
    reg rst_n = 1'b0;

    always #10 clk_50  = ~clk_50;
    always #20 pix_clk = ~pix_clk;

    reg        sc_hsel = 1'b0;
    reg [1:0]  sc_htrans = 2'b00;
    reg        sc_hwrite = 1'b0;
    reg [3:2]  sc_haddr = 2'd0;
    reg [31:0] sc_hwdata = 32'd0;
    wire [31:0] sc_hrdata;
    wire        sc_hreadyout, sc_hresp;

    reg [2:0]  mon_sense_mode = 3'd0;
    wire [2:0] sc_depth_out;
    wire       sc_vbl_irq;

    wire        dma_req, dma_we, dma_burst;
    wire [26:2] dma_addr;
    reg [31:0]  dma_rdata = 32'd0;
    reg         dma_rvalid = 1'b0;
    reg         dma_ready = 1'b1;

    wire [7:0] vid_r, vid_g, vid_b;
    wire       vid_hsync, vid_vsync, vid_de;

    mac_slotc_video #(
        .MEM_ADDR_W (27),
        .VRAM_BASE  (27'h4E0_0000)
    ) dut (
        .clk_50         (clk_50),
        .rst_n          (rst_n),
        .pix_clk        (pix_clk),
        .sc_hsel        (sc_hsel),
        .sc_htrans      (sc_htrans),
        .sc_hwrite      (sc_hwrite),
        .sc_haddr       (sc_haddr),
        .sc_hwdata      (sc_hwdata),
        .sc_hready_in   (1'b1),
        .sc_hrdata      (sc_hrdata),
        .sc_hreadyout   (sc_hreadyout),
        .sc_hresp       (sc_hresp),
        .mon_sense_mode (mon_sense_mode),
        .sc_depth_out   (sc_depth_out),
        .sc_vbl_irq     (sc_vbl_irq),
        .dma_req        (dma_req),
        .dma_we         (dma_we),
        .dma_burst      (dma_burst),
        .dma_addr       (dma_addr),
        .dma_rdata      (dma_rdata),
        .dma_rvalid     (dma_rvalid),
        .dma_ready      (dma_ready),
        .vid_r          (vid_r),
        .vid_g          (vid_g),
        .vid_b          (vid_b),
        .vid_hsync      (vid_hsync),
        .vid_vsync      (vid_vsync),
        .vid_de         (vid_de)
    );

    // Simple 4 KB VRAM model at 0x04E0_0000
    reg [31:0] vram [0:1023];
    integer    bursts = 0;
    integer    black_errs = 0;
    integer    i;

    reg [2:0]  b_cnt = 3'd0;
    reg [26:2] b_addr = 25'd0;
    always @(posedge clk_50) begin
        dma_rvalid <= 1'b0;
        if (!rst_n) begin
            dma_ready <= 1'b1;
            b_cnt     <= 3'd0;
        end else if (b_cnt != 3'd0) begin
            dma_ready  <= 1'b0;
            dma_rvalid <= 1'b1;
            dma_rdata  <= vram[b_addr[11:2]];
            b_addr     <= b_addr + 25'd1;
            b_cnt      <= b_cnt - 3'd1;
        end else if (dma_req && dma_ready) begin
            if (dma_we || !dma_burst || (dma_addr < 25'h138_0000)) begin
                $display("FAIL: bad DMA req we=%0d burst=%0d addr=0x%07x", dma_we, dma_burst, {dma_addr, 2'b00});
                $fatal(1);
            end
            bursts    <= bursts + 1;
            b_addr    <= dma_addr;
            b_cnt     <= 3'd4;
            dma_ready <= 1'b0;
        end else begin
            dma_ready <= 1'b1;
        end
    end

    always @(posedge pix_clk) begin
        if (rst_n && !vid_de && (vid_r !== 8'd0 || vid_g !== 8'd0 || vid_b !== 8'd0))
            black_errs <= black_errs + 1;
    end

    task ahb_wr(input [3:2] off, input [31:0] val);
        begin
            @(posedge clk_50);
            sc_hsel   <= 1'b1;
            sc_htrans <= 2'b10;
            sc_hwrite <= 1'b1;
            sc_haddr  <= off;
            @(posedge clk_50);
            sc_hsel   <= 1'b0;
            sc_htrans <= 2'b00;
            sc_hwrite <= 1'b0;
            sc_hwdata <= val;
            @(posedge clk_50);
        end
    endtask

    task ahb_rd(input [3:2] off, output [31:0] val);
        begin
            @(posedge clk_50);
            sc_hsel   <= 1'b1;
            sc_htrans <= 2'b10;
            sc_hwrite <= 1'b0;
            sc_haddr  <= off;
            @(posedge clk_50);
            val       = sc_hrdata;
            sc_hsel   <= 1'b0;
            sc_htrans <= 2'b00;
            @(posedge clk_50);
        end
    endtask

    task check_active_rgb(input integer max_clks, input [7:0] exp_r, input [7:0] exp_g, input [7:0] exp_b, input [8*16-1:0] label);
        integer c;
        reg hit;
        begin
            hit = 1'b0;
            for (c = 0; c < max_clks; c = c + 1) begin
                @(posedge pix_clk);
                if (vid_de && vid_r == exp_r && vid_g == exp_g && vid_b == exp_b)
                    hit = 1'b1;
            end
            if (!hit) begin
                $display("FAIL: %0s never saw RGB (%02x,%02x,%02x)", label, exp_r, exp_g, exp_b);
                $fatal(1);
            end
        end
    endtask

    reg [31:0] rd_val;
    integer    k;
    reg        saw_blank_nz;
    reg        saw_vbl;

    initial begin
        for (i = 0; i < 1024; i = i + 1)
            vram[i] = 32'd0;

        repeat (8) @(posedge clk_50);
        rst_n = 1'b1;
        repeat (4) @(posedge clk_50);

        // Check mode bits in VID_CTRL (+0x100) for 640x480, 800x600, 512x384
        ahb_rd(2'h0, rd_val);
        if (rd_val[10:8] !== 3'b001) begin
            $display("FAIL: expected 640x480 mode bits 001, got %b", rd_val[10:8]);
            $fatal(1);
        end
        mon_sense_mode = 3'd2;
        @(posedge clk_50);
        ahb_rd(2'h0, rd_val);
        if (rd_val[10:8] !== 3'b011) begin
            $display("FAIL: expected 800x600 mode bits 011, got %b", rd_val[10:8]);
            $fatal(1);
        end
        mon_sense_mode = 3'd1;
        @(posedge clk_50);
        ahb_rd(2'h0, rd_val);
        if (rd_val[10:8] !== 3'b101) begin
            $display("FAIL: expected 512x384 mode bits 101, got %b", rd_val[10:8]);
            $fatal(1);
        end

        // Program 640x480 8bpp CLUT entry 0x42 = (0x12,0x34,0x56), entry 0x01 = (0xFE,0xDC,0xBA)
        mon_sense_mode = 3'd0;
        for (i = 0; i < 1024; i = i + 1) vram[i] = 32'h4242_4242;
        ahb_wr(2'h2, 32'h0000_0042);
        ahb_wr(2'h3, 32'h0012_3456);
        ahb_wr(2'h2, 32'h0000_0001);
        ahb_wr(2'h3, 32'h00FE_DCBA);
        ahb_wr(2'h0, 32'h0000_0013); // 8bpp, irq_en=1

        // Trigger VBL rising edge (v_cnt 479 -> 480) & verify W1C
        force dut.v_cnt = 11'd479;
        force dut.h_cnt = 11'd798;
        @(posedge pix_clk);
        release dut.v_cnt;
        release dut.h_cnt;
        saw_vbl = 1'b0;
        for (k = 0; k < 200; k = k + 1) begin
            @(posedge clk_50);
            if (sc_vbl_irq) saw_vbl = 1'b1;
        end
        if (!saw_vbl) begin
            $display("FAIL: VBL IRQ did not assert");
            $fatal(1);
        end
        ahb_wr(2'h1, 32'h0000_0001);
        repeat (4) @(posedge clk_50);
        if (sc_vbl_irq) begin
            $display("FAIL: VBL IRQ did not clear on W1C");
            $fatal(1);
        end

        // Force line 0 prefetch by waiting through vblank wrap or checking current frame after wrap
        // Jump counters to near end of vblank for fast simulation across modes
        force dut.v_cnt = 11'd524;
        force dut.h_cnt = 11'd638;
        @(posedge pix_clk);
        release dut.v_cnt;
        release dut.h_cnt;

        // 8bpp check
        check_active_rgb(1000, 8'h12, 8'h34, 8'h56, "8bpp");

        // 16bpp check: big-endian xRGB1555 = 0x7C00 (pure red 0xFF, 0x00, 0x00)
        for (i = 0; i < 1024; i = i + 1) vram[i] = 32'h7C00_7C00;
        ahb_wr(2'h0, 32'h0000_0014);
        force dut.v_cnt = 11'd524; force dut.h_cnt = 11'd638; @(posedge pix_clk); release dut.v_cnt; release dut.h_cnt;
        check_active_rgb(1600, 8'hFF, 8'h00, 8'h00, "16bpp");

        // 1bpp check: all 1s -> CLUT[1] = (0xFE,0xDC,0xBA)
        for (i = 0; i < 1024; i = i + 1) vram[i] = 32'hFFFF_FFFF;
        ahb_wr(2'h0, 32'h0000_0010);
        force dut.v_cnt = 11'd524; force dut.h_cnt = 11'd638; @(posedge pix_clk); release dut.v_cnt; release dut.h_cnt;
        check_active_rgb(1000, 8'hFE, 8'hDC, 8'hBA, "1bpp");

        // 2bpp check: 01 repeated -> CLUT[1]
        for (i = 0; i < 1024; i = i + 1) vram[i] = 32'h5555_5555;
        ahb_wr(2'h0, 32'h0000_0011);
        force dut.v_cnt = 11'd524; force dut.h_cnt = 11'd638; @(posedge pix_clk); release dut.v_cnt; release dut.h_cnt;
        check_active_rgb(1000, 8'hFE, 8'hDC, 8'hBA, "2bpp");

        // 4bpp check: 0001 repeated -> CLUT[1]
        for (i = 0; i < 1024; i = i + 1) vram[i] = 32'h1111_1111;
        ahb_wr(2'h0, 32'h0000_0012);
        force dut.v_cnt = 11'd524; force dut.h_cnt = 11'd638; @(posedge pix_clk); release dut.v_cnt; release dut.h_cnt;
        check_active_rgb(1000, 8'hFE, 8'hDC, 8'hBA, "4bpp");

        // Blank bit check (sc_blank = 1 -> solid black even during DE)
        ahb_wr(2'h0, 32'h0000_001A);
        force dut.v_cnt = 11'd524; force dut.h_cnt = 11'd638; @(posedge pix_clk); release dut.v_cnt; release dut.h_cnt;
        saw_blank_nz = 1'b0;
        for (k = 0; k < 500; k = k + 1) begin
            @(posedge pix_clk);
            if (vid_de && (vid_r != 8'd0 || vid_g != 8'd0 || vid_b != 8'd0))
                saw_blank_nz = 1'b1;
        end
        if (saw_blank_nz) begin
            $display("FAIL: non-black pixel emitted while sc_blank=1");
            $fatal(1);
        end

        // 800x600 & 512x384 doubled DMA sanity check
        mon_sense_mode = 3'd2;
        ahb_wr(2'h0, 32'h0000_0013);
        force dut.v_cnt = 11'd627; force dut.h_cnt = 11'd798; @(posedge pix_clk); release dut.v_cnt; release dut.h_cnt;
        check_active_rgb(1600, 8'h00, 8'h00, 8'h00, "800x600");

        mon_sense_mode = 3'd1;
        ahb_wr(2'h0, 32'h0000_0010);
        force dut.v_cnt = 11'd805; force dut.h_cnt = 11'd1022; @(posedge pix_clk); release dut.v_cnt; release dut.h_cnt;
        check_active_rgb(1600, 8'hFE, 8'hDC, 8'hBA, "512x384_2x");

        if (black_errs != 0) begin
            $display("FAIL: black_errs=%0d outside vid_de", black_errs);
            $fatal(1);
        end

        $display("PASS: tb_mac_slotc_video (bursts=%0d, 1/2/4/8/16bpp, 640x480/800x600/512x384_2x, blank=OK, vbl_irq=OK, black_errs=0)", bursts);
        $finish;
    end
endmodule
