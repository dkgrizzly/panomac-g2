// SPDX-License-Identifier: GPL-3.0-or-later
// Icarus Verilog unit testbench for mac_dafb_video + dual dvi_ch7301_tx mirror
// Verifies DAFB registers, active-low + extended monitor sense (modes 0..3),
// VBL IRQ enable/pending/clear, AC842 CLUT R/W, 27-bit DDR2 BL=4 scanline DMA
// across 1/4/8/16/24 bpp, solid black outside vid_de, and dvi0 == dvi1 mirroring.

`timescale 1ns / 1ps

module tb_mac_dafb_video;
    // 50 MHz system clock (20 ns period), 25 MHz pixel clock (40 ns period)
    reg clk_50     = 1'b0;
    reg pix_clk    = 1'b0;
    reg pix_clk_90 = 1'b0;
    always #10 clk_50  = ~clk_50;
    always #20 pix_clk = ~pix_clk;
    initial begin
        #10 pix_clk_90 = 1'b1;
        forever #20 pix_clk_90 = ~pix_clk_90;
    end

    reg         rst_n = 1'b0;
    reg         req_valid = 1'b0;
    reg         req_write = 1'b0;
    reg  [11:0] addr = 12'd0;
    reg         we_hi = 1'b0;
    reg         we_lo = 1'b0;
    reg  [15:0] wdata = 16'd0;
    wire        req_ack;
    wire [15:0] rdata;

    reg         sc_hsel = 1'b0;
    reg  [1:0]  sc_htrans = 2'b00;
    reg         sc_hwrite = 1'b0;
    reg  [7:2]  sc_haddr = 6'd0;
    reg  [31:0] sc_hwdata = 32'd0;
    wire [31:0] sc_hrdata;
    wire        sc_hreadyout;
    wire        sc_hresp;

    reg  [2:0]  mon_sense_mode = 3'd0;
    wire [2:0]  dafb_depth_out;
    wire        dafb_vbl_irq;
    wire        vid_vblank_50;

    wire        dma_req;
    wire        dma_we;
    wire        dma_burst;
    wire [24:0] dma_addr;
    reg  [31:0] dma_rdata = 32'd0;
    reg         dma_rvalid = 1'b0;
    reg         dma_ready = 1'b1;

    wire [7:0]  vid_r, vid_g, vid_b;
    wire        vid_hsync, vid_vsync, vid_de;

    wire        dvi0_hsync, dvi0_vsync, dvi0_de, dvi0_clk_p, dvi0_clk_n, dvi0_reset_n;
    wire [11:0] dvi0_data;
    wire        dvi1_hsync, dvi1_vsync, dvi1_de, dvi1_clk_p, dvi1_clk_n, dvi1_reset_n;
    wire [11:0] dvi1_data;

    mac_dafb_video #(
        .MEM_ADDR_W (27)
    ) dut (
        .clk_50         (clk_50),
        .rst_n          (rst_n),
        .pix_clk        (pix_clk),
        .req_valid      (req_valid),
        .req_write      (req_write),
        .addr           (addr),
        .we_hi          (we_hi),
        .we_lo          (we_lo),
        .wdata          (wdata),
        .req_ack        (req_ack),
        .rdata          (rdata),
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
        .dafb_depth_out (dafb_depth_out),
        .dafb_vbl_irq   (dafb_vbl_irq),
        .vid_vblank_50  (vid_vblank_50),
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

    dvi_ch7301_tx #(.HAS_CLK_N(1)) u_dvi0 (
        .pix_clk(pix_clk), .pix_clk_90(pix_clk_90), .rst_n(rst_n),
        .hsync_in(vid_hsync), .vsync_in(vid_vsync), .de_in(vid_de),
        .r_in(vid_r), .g_in(vid_g), .b_in(vid_b),
        .dvi_hsync(dvi0_hsync), .dvi_vsync(dvi0_vsync), .dvi_de(dvi0_de),
        .dvi_clk_p(dvi0_clk_p), .dvi_clk_n(dvi0_clk_n), .dvi_data(dvi0_data),
        .dvi_reset_n(dvi0_reset_n)
    );

    dvi_ch7301_tx #(.HAS_CLK_N(1)) u_dvi1 (
        .pix_clk(pix_clk), .pix_clk_90(pix_clk_90), .rst_n(rst_n),
        .hsync_in(vid_hsync), .vsync_in(vid_vsync), .de_in(vid_de),
        .r_in(vid_r), .g_in(vid_g), .b_in(vid_b),
        .dvi_hsync(dvi1_hsync), .dvi_vsync(dvi1_vsync), .dvi_de(dvi1_de),
        .dvi_clk_p(dvi1_clk_p), .dvi_clk_n(dvi1_clk_n), .dvi_data(dvi1_data),
        .dvi_reset_n(dvi1_reset_n)
    );

    // Track 27-bit VRAM reads (base word = 0x128_0000 -> byte 0x04A0_0000)
    localparam [24:0] DAFB_VRAM_BASE = 25'h128_0000;
    reg [31:0] vram [0:4095]; // First 16 KB of DAFB VRAM (offset from 0x04A0_0000)
    reg        m_busy = 1'b0;
    reg [24:0] m_addr = 25'd0;
    reg [1:0]  m_beat = 2'd0;
    integer    dma_bursts = 0;
    integer    bad_dma_addr = 0;

    always @(posedge clk_50) begin
        dma_rvalid <= 1'b0;
        if (!rst_n) begin
            m_busy    <= 1'b0;
            dma_ready <= 1'b1;
            m_beat    <= 2'd0;
        end else if (!m_busy) begin
            dma_ready <= 1'b1;
            if (dma_req && dma_ready) begin
                if (dma_we || !dma_burst || dma_addr < DAFB_VRAM_BASE ||
                    (dma_addr - DAFB_VRAM_BASE) >= 25'h10_0000) begin
                    bad_dma_addr <= bad_dma_addr + 1;
                end
                m_busy     <= 1'b1;
                m_addr     <= dma_addr - DAFB_VRAM_BASE;
                m_beat     <= 2'd0;
                dma_ready  <= 1'b0;
                dma_bursts <= dma_bursts + 1;
            end
        end else begin
            dma_rvalid <= 1'b1;
            dma_rdata  <= vram[(m_addr & 25'h0FFC) | {23'd0, m_beat}];
            if (m_beat == 2'd3) begin
                m_busy    <= 1'b0;
                dma_ready <= 1'b1;
            end else begin
                m_beat <= m_beat + 2'd1;
            end
        end
    end

    // Monitor black-outside-DE and mirror equality continuously once reset releases
    integer black_errs = 0;
    integer mirror_errs = 0;
    always @(posedge pix_clk) begin
        if (rst_n) begin
            if (!vid_de && (vid_r !== 8'd0 || vid_g !== 8'd0 || vid_b !== 8'd0))
                black_errs <= black_errs + 1;
            if (dvi0_hsync !== dvi1_hsync || dvi0_vsync !== dvi1_vsync ||
                dvi0_de !== dvi1_de || dvi0_data !== dvi1_data)
                mirror_errs <= mirror_errs + 1;
        end
    end
    always @(negedge pix_clk) begin
        if (rst_n) begin
            if (dvi0_data !== dvi1_data)
                mirror_errs <= mirror_errs + 1;
        end
    end

    task reg_wr16;
        input [11:0] a;
        input [15:0] v;
        begin
            @(negedge clk_50);
            req_valid = 1'b1;
            req_write = 1'b1;
            addr      = a;
            we_hi     = 1'b1;
            we_lo     = 1'b1;
            wdata     = v;
            @(posedge clk_50);
            while (!req_ack) @(posedge clk_50);
            @(negedge clk_50);
            req_valid = 1'b0;
            req_write = 1'b0;
            we_hi     = 1'b0;
            we_lo     = 1'b0;
        end
    endtask

    task reg_rd16;
        input  [11:0] a;
        output [15:0] v;
        begin
            @(negedge clk_50);
            req_valid = 1'b1;
            req_write = 1'b0;
            addr      = a;
            we_hi     = 1'b0;
            we_lo     = 1'b0;
            @(posedge clk_50);
            while (!req_ack) @(posedge clk_50);
            v = rdata;
            @(negedge clk_50);
            req_valid = 1'b0;
        end
    endtask

    task fail_msg;
        input [255:0] msg;
        begin
            $display("FAIL: %s", msg);
            $fatal(1);
        end
    endtask

    task wait_for_line0_de;
        integer timeout;
        begin
            // First wait until inside V-blank (after reset v_cnt starts at 0)
            timeout = 0;
            while (!vid_vblank_50 && timeout < 600000) begin
                @(posedge pix_clk);
                timeout = timeout + 1;
            end
            // Then wait for first active pixel of line 0
            timeout = 0;
            while (!vid_de && timeout < 100000) begin
                @(posedge pix_clk);
                timeout = timeout + 1;
            end
            if (!vid_de) fail_msg("timeout waiting for vid_de");
        end
    endtask

    task check_depth_pixel;
        input [7:0]   ac_mode;
        input [2:0]   exp_depth;
        input [31:0]  word0;
        input [7:0]   exp_r0;
        input [7:0]   exp_g0;
        input [7:0]   exp_b0;
        input [7:0]   exp_r1;
        input [7:0]   exp_g1;
        input [7:0]   exp_b1;
        reg [15:0]    rdv;
        integer       seen;
        begin
            // Configure line 0 at byte offset 0x0000 (base_hi=0, base_lo=0)
            vram[0] = word0;
            vram[1] = word0;
            reg_wr16(12'h002, 16'h0000); // base_hi
            reg_wr16(12'h006, 16'h0000); // base_lo
            reg_wr16(12'h00A, 16'h0200); // rowbytes=0x200 (1024 B)
            reg_wr16(12'h202, 16'h0000); // clut_idx = 0
            reg_wr16(12'h222, {8'd0, ac_mode});
            @(posedge clk_50);
            if (dafb_depth_out !== exp_depth) begin
                $display("FAIL depth: ac=0x%02x got=%0d exp=%0d", ac_mode, dafb_depth_out, exp_depth);
                $fatal(1);
            end

            // Wait for V-blank then sample first two active pixels of line 0
            wait_for_line0_de();
            if (vid_r !== exp_r0 || vid_g !== exp_g0 || vid_b !== exp_b0) begin
                $display("FAIL px0 ac=0x%02x: got=(%02x,%02x,%02x) exp=(%02x,%02x,%02x)",
                         ac_mode, vid_r, vid_g, vid_b, exp_r0, exp_g0, exp_b0);
                $fatal(1);
            end
            @(posedge pix_clk);
            if (vid_r !== exp_r1 || vid_g !== exp_g1 || vid_b !== exp_b1) begin
                $display("FAIL px1 ac=0x%02x: got=(%02x,%02x,%02x) exp=(%02x,%02x,%02x)",
                         ac_mode, vid_r, vid_g, vid_b, exp_r1, exp_g1, exp_b1);
                $fatal(1);
            end
            // Avoid unused warnings
            seen = 0;
            reg_rd16(12'h00A, rdv);
            if (rdv !== 16'h0200) fail_msg("rowbytes readback mismatch");
        end
    endtask

    integer i;
    reg [15:0] rv;

    initial begin
        for (i = 0; i < 4096; i = i + 1)
            vram[i] = 32'd0;

        repeat (8) @(posedge clk_50);
        rst_n = 1'b1;
        repeat (4) @(posedge clk_50);

        // 1. Basic register R/W
        reg_wr16(12'h002, 16'h0008); // base_hi = 8 (0x1000)
        reg_rd16(12'h002, rv);
        if (rv !== 16'h0008) fail_msg("base_hi mismatch");
        reg_wr16(12'h00A, 16'h0200);
        reg_rd16(12'h00A, rv);
        if (rv !== 16'h0200) fail_msg("rowbytes mismatch");

        // 2. Monitor sense modes 0..3 (active-low + extended sense)
        mon_sense_mode = 3'd0; #10;
        reg_rd16(12'h01E, rv);
        if (rv[2:0] !== 3'b001) fail_msg("sense mode 0 mismatch");

        mon_sense_mode = 3'd1; #10;
        reg_rd16(12'h01E, rv);
        if (rv[2:0] !== 3'b101) fail_msg("sense mode 1 mismatch");

        mon_sense_mode = 3'd2; #10;
        reg_wr16(12'h01E, 16'd3); reg_rd16(12'h01E, rv);
        if (rv[2:0] !== 3'b000) fail_msg("sense mode 2 d3 mismatch");
        reg_wr16(12'h01E, 16'd5); reg_rd16(12'h01E, rv);
        if (rv[2:0] !== 3'b001) fail_msg("sense mode 2 d5 mismatch");
        reg_wr16(12'h01E, 16'd6); reg_rd16(12'h01E, rv);
        if (rv[2:0] !== 3'b010) fail_msg("sense mode 2 d6 mismatch");

        mon_sense_mode = 3'd3; #10;
        reg_wr16(12'h01E, 16'd3); reg_rd16(12'h01E, rv);
        if (rv[2:0] !== 3'b001) fail_msg("sense mode 3 d3 mismatch");
        reg_wr16(12'h01E, 16'd5); reg_rd16(12'h01E, rv);
        if (rv[2:0] !== 3'b000) fail_msg("sense mode 3 d5 mismatch");
        reg_wr16(12'h01E, 16'd6); reg_rd16(12'h01E, rv);
        if (rv[2:0] !== 3'b100) fail_msg("sense mode 3 d6 mismatch");

        // Restore 640x480 mode
        mon_sense_mode = 3'd0;

        // 3. AC842 CLUT R/W (entry 0x05 = RGB 12,34,56; entry 0x0A = AA,BB,CC)
        reg_wr16(12'h202, 16'h0005);
        reg_wr16(12'h212, 16'h0012);
        reg_wr16(12'h212, 16'h0034);
        reg_wr16(12'h212, 16'h0056);
        // Auto-incremented to 6; reset to 5 and read back
        reg_rd16(12'h202, rv);
        if (rv[7:0] !== 8'h06) fail_msg("CLUT idx auto-inc mismatch");
        reg_wr16(12'h202, 16'h0005);
        reg_rd16(12'h212, rv); if (rv[7:0] !== 8'h12) fail_msg("CLUT R readback mismatch");
        reg_rd16(12'h212, rv); if (rv[7:0] !== 8'h34) fail_msg("CLUT G readback mismatch");
        reg_rd16(12'h212, rv); if (rv[7:0] !== 8'h56) fail_msg("CLUT B readback mismatch");

        // Entry 0 = white, entry 1 = black, entry 0x0A = (0xAA, 0xBB, 0xCC)
        reg_wr16(12'h202, 16'h000A);
        reg_wr16(12'h212, 16'h00AA);
        reg_wr16(12'h212, 16'h00BB);
        reg_wr16(12'h212, 16'h00CC);

        // 4. VBL IRQ enable/pending/clear
        reg_wr16(12'h10E, 16'h0000); // Clear pending
        reg_wr16(12'h106, 16'h0004); // Enable VBL IRQ bit 2
        // Wait until first active line then V-blank rising edge
        wait_for_line0_de();
        while (!vid_vblank_50) @(posedge clk_50);
        repeat (6) @(posedge clk_50);
        reg_rd16(12'h10A, rv);
        if (!rv[2] || !dafb_vbl_irq) fail_msg("VBL IRQ did not latch/assert");
        reg_wr16(12'h10E, 16'h0000); // Clear
        @(posedge clk_50);
        reg_rd16(12'h10A, rv);
        if (rv[2] || dafb_vbl_irq) fail_msg("VBL IRQ did not clear");

        // 5. Pixel unpacking across 1, 4, 8, 16, 24 bpp from 27-bit DDR2 DMA
        // 1bpp: bit31=0 (white), bit30=1 (black)
        check_depth_pixel(8'h00, 3'd0, 32'h4000_0000, 8'hFF, 8'hFF, 8'hFF, 8'h00, 8'h00, 8'h00);
        // 4bpp: nibble0=0x5 (12,34,56), nibble1=0xA (AA,BB,CC)
        check_depth_pixel(8'h10, 3'd2, 32'h5A00_0000, 8'h12, 8'h34, 8'h56, 8'hAA, 8'hBB, 8'hCC);
        // 8bpp: byte0=0x0A, byte1=0x05
        check_depth_pixel(8'h18, 3'd3, 32'h0A05_0000, 8'hAA, 8'hBB, 8'hCC, 8'h12, 8'h34, 8'h56);
        // 16bpp RGB555: px0=0x7C00 (red=FF,00,00), px1=0x03E0 (green=00,FF,00)
        check_depth_pixel(8'h1E, 3'd4, 32'h7C00_03E0, 8'hFF, 8'h00, 8'h00, 8'h00, 8'hFF, 8'h00);
        // 24/32bpp xRGB8888: word0=0x0011_2233, word1=0x0011_2233
        check_depth_pixel(8'h1C, 3'd5, 32'h0011_2233, 8'h11, 8'h22, 8'h33, 8'h11, 8'h22, 8'h33);

        // 5b. Multi-row 1bpp stride check (dafb_rowbytes=0x0200 longwords = 2048 B -> row 1 at word 512)
        vram[0]   = 32'hAAAA_AAAA; // row 0: black, white, ...
        vram[1]   = 32'hAAAA_AAAA;
        vram[512] = 32'h5555_5555; // row 1: white, black, ...
        vram[513] = 32'h5555_5555;
        reg_wr16(12'h002, 16'h0000);
        reg_wr16(12'h006, 16'h0000);
        reg_wr16(12'h00A, 16'h0200);
        reg_wr16(12'h202, 16'h0000);
        reg_wr16(12'h222, 16'h0000); // 1bpp
        wait_for_line0_de();
        if (vid_r !== 8'h00 || vid_g !== 8'h00 || vid_b !== 8'h00)
            fail_msg("row0 px0 expected black");
        @(posedge pix_clk);
        if (vid_r !== 8'hFF || vid_g !== 8'hFF || vid_b !== 8'hFF)
            fail_msg("row0 px1 expected white");
        // Advance through end of line 0 DE, then wait for line 1 DE rising edge
        while (vid_de) @(posedge pix_clk);
        while (!vid_de) @(posedge pix_clk);
        if (vid_r !== 8'hFF || vid_g !== 8'hFF || vid_b !== 8'hFF)
            fail_msg("row1 px0 expected white (line_buf1 / row_stride_w)");
        @(posedge pix_clk);
        if (vid_r !== 8'h00 || vid_g !== 8'h00 || vid_b !== 8'h00)
            fail_msg("row1 px1 expected black (line_buf1 / row_stride_w)");

        // 6. Verify Slot $C AHB status/blank readback
        @(negedge clk_50);
        sc_hsel = 1'b1; sc_htrans = 2'b10; sc_hwrite = 1'b0; sc_haddr = 6'h00;
        @(posedge clk_50);
        if (!sc_hrdata[8] || sc_hrdata[2:0] !== 3'd0) fail_msg("Slot C video status mismatch");
        @(negedge clk_50);
        sc_hsel = 1'b0; sc_htrans = 2'b00;

        if (dma_bursts == 0) fail_msg("no DDR2 DMA bursts observed");
        if (bad_dma_addr != 0) fail_msg("DMA burst outside DAFB VRAM range");
        if (black_errs != 0) fail_msg("non-black pixel outside vid_de");
        if (mirror_errs != 0) fail_msg("DVI0/DVI1 mirror mismatch");

        $display("PASS: tb_mac_dafb_video (bursts=%0d, sense 0..3, VBL IRQ, 1/4/8/16/24bpp, black_errs=0, mirror_errs=0)",
                 dma_bursts);
        $finish;
    end
endmodule
