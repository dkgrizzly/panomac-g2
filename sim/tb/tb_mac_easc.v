// SPDX-License-Identifier: GPL-3.0-or-later
// Unit testbench for mac_asc in Quadra 800 EASC_MODE=1 @ 50 MHz.
// Verifies version 0xB0, +0x80A, +0xF00..+0xF3F non-aliasing, stereo FIFO,
// EASC volume regs, IRQ assertion/clear, wavetable synth, and Philips I2S TX.

`timescale 1ns / 1ps

module tb_mac_easc;
    reg clk_50 = 1'b0;
    reg clk_24 = 1'b0;
    reg rst_n  = 1'b0;

    always #10 clk_50 = ~clk_50;
    always #20.83 clk_24 = ~clk_24;

    reg        req_valid = 1'b0;
    reg        req_write = 1'b0;
    reg [11:0] addr = 12'd0;
    reg        we_hi = 1'b0;
    reg        we_lo = 1'b0;
    reg [15:0] wdata = 16'd0;
    wire       req_ack;
    wire [15:0] rdata;
    wire       asc_irq;

    wire audio_bclk, audio_daclrc, audio_dacdat, audio_adclrc;
    wire signed [15:0] dbg_pcm_l, dbg_pcm_r;
    wire dbg_sample_tick;

    mac_asc #(
        .CPU_CLK_MHZ   (50),
        .SIM_FAST_TICK (1),
        .EASC_MODE     (1)
    ) dut (
        .clk_25          (clk_50),
        .rst_n_25        (rst_n),
        .clk_24          (clk_24),
        .rst_n_24        (rst_n),
        .req_valid       (req_valid),
        .req_write       (req_write),
        .addr            (addr),
        .we_hi           (we_hi),
        .we_lo           (we_lo),
        .wdata           (wdata),
        .req_ack         (req_ack),
        .rdata           (rdata),
        .asc_irq         (asc_irq),
        .audio_bclk      (audio_bclk),
        .audio_daclrc    (audio_daclrc),
        .audio_dacdat    (audio_dacdat),
        .audio_adclrc    (audio_adclrc),
        .dbg_pcm_l       (dbg_pcm_l),
        .dbg_pcm_r       (dbg_pcm_r),
        .dbg_sample_tick (dbg_sample_tick)
    );

    integer errors = 0;

    task bus_wr;
        input [11:0] a;
        input [15:0] d;
        input        wh;
        input        wl;
        begin
            @(posedge clk_50);
            req_valid <= 1'b1;
            req_write <= 1'b1;
            addr      <= a;
            wdata     <= d;
            we_hi     <= wh;
            we_lo     <= wl;
            while (!req_ack) @(posedge clk_50);
            req_valid <= 1'b0;
            req_write <= 1'b0;
            we_hi     <= 1'b0;
            we_lo     <= 1'b0;
            @(posedge clk_50);
        end
    endtask

    task bus_rd;
        input  [11:0] a;
        output [15:0] d;
        begin
            @(posedge clk_50);
            req_valid <= 1'b1;
            req_write <= 1'b0;
            addr      <= a;
            we_hi     <= 1'b0;
            we_lo     <= 1'b0;
            while (!req_ack) @(posedge clk_50);
            d = rdata;
            req_valid <= 1'b0;
            @(posedge clk_50);
        end
    endtask

    // Live Philips I2S decoder
    reg prev_bclk = 1'b0;
    reg prev_lr = 1'b0;
    reg [4:0] bit_cnt = 5'd16;
    reg [15:0] shift = 16'd0;
    reg signed [15:0] i2s_l = 16'sd0, i2s_r = 16'sd0;
    integer i2s_nonzero = 0;

    always @(posedge clk_24) begin
        if (!prev_bclk && audio_bclk) begin
            if (audio_daclrc != prev_lr) begin
                bit_cnt <= 5'd0;
                prev_lr <= audio_daclrc;
            end else if (bit_cnt < 5'd16) begin
                shift <= {shift[14:0], audio_dacdat};
                bit_cnt <= bit_cnt + 5'd1;
                if (bit_cnt == 5'd15) begin
                    if (audio_daclrc == 1'b0)
                        i2s_l <= $signed({shift[14:0], audio_dacdat});
                    else begin
                        i2s_r <= $signed({shift[14:0], audio_dacdat});
                        if (i2s_l != 16'sd0 || $signed({shift[14:0], audio_dacdat}) != 16'sd0)
                            i2s_nonzero <= i2s_nonzero + 1;
                    end
                end
            end
        end
        prev_bclk <= audio_bclk;
    end

    reg [15:0] v;
    integer i, irq_seen;
    reg signed [15:0] max_l, max_r, min_l, min_r;

    initial begin
        repeat (10) @(posedge clk_50);
        rst_n = 1'b1;
        repeat (10) @(posedge clk_50);

        // 1. EASC version at +0x800 == 0xB0
        bus_rd(12'h800, v);
        if (v[15:8] !== 8'hB0) begin
            $display("FAIL: EASC version=%02h expected B0", v[15:8]);
            errors = errors + 1;
        end

        // 2. +0x80A R/W
        bus_wr(12'h80A, 16'h0200, 1'b1, 1'b0);
        bus_rd(12'h80A, v);
        if (v[15:8] !== 8'h02) begin
            $display("FAIL: EASC 0x80A=%02h expected 02", v[15:8]);
            errors = errors + 1;
        end

        // 3. +0xF00..+0xF3F non-aliasing against +0x800..+0x83F
        bus_wr(12'h801, 16'h0000, 1'b0, 1'b1); // classic mode=0
        bus_wr(12'hF01, 16'h0003, 1'b0, 1'b1); // extended reg 0x01 = 3
        bus_wr(12'hF06, 16'h7F00, 1'b1, 1'b1); // ChA L vol = 0x7F, R = 0x00
        bus_wr(12'hF26, 16'h007F, 1'b1, 1'b1); // ChB L = 0x00, R vol = 0x7F
        bus_wr(12'hF04, 16'h812F, 1'b1, 1'b1); // should NOT clear classic FIFO status

        bus_rd(12'h800, v);
        if (v[15:8] !== 8'hB0 || v[7:0] !== 8'h00) begin
            $display("FAIL: classic 0x800/0x801 aliased with 0xF01: %04h", v);
            errors = errors + 1;
        end
        bus_rd(12'hF04, v);
        if (v !== 16'h812F) begin
            $display("FAIL: EASC 0xF04=%04h expected 812F", v);
            errors = errors + 1;
        end
        bus_rd(12'hF06, v);
        if (v !== 16'h7F00) begin
            $display("FAIL: EASC 0xF06=%04h expected 7F00", v);
            errors = errors + 1;
        end

        // 4. Stereo FIFO mode using EASC volumes (classic asc_vol=0, asc_ctrl=0)
        bus_wr(12'h802, 16'h8080, 1'b1, 1'b1); // asc_fifo_mode[7]=clear
        bus_wr(12'h802, 16'h0000, 1'b1, 1'b1);
        bus_wr(12'h800, 16'h0001, 1'b0, 1'b1); // mode=1 FIFO
        for (i = 0; i < 12; i = i + 1) begin
            bus_wr(12'h000 + i * 2, 16'hE020, 1'b1, 1'b1); // ChA loud positive/negative
            bus_wr(12'h400 + i * 2, 16'h20E0, 1'b1, 1'b1); // ChB opposite polarity
        end

        max_l = 0; min_l = 0; max_r = 0; min_r = 0; irq_seen = 0;
        for (i = 0; i < 4000; i = i + 1) begin
            @(posedge clk_50);
            if (asc_irq) irq_seen = irq_seen + 1;
            if (dbg_pcm_l > max_l) max_l = dbg_pcm_l;
            if (dbg_pcm_l < min_l) min_l = dbg_pcm_l;
            if (dbg_pcm_r > max_r) max_r = dbg_pcm_r;
            if (dbg_pcm_r < min_r) min_r = dbg_pcm_r;
        end

        if (max_l <= 0 || min_l >= 0 || max_r <= 0 || min_r >= 0) begin
            $display("FAIL: EASC stereo PCM silent L=[%0d..%0d] R=[%0d..%0d]", min_l, max_l, min_r, max_r);
            errors = errors + 1;
        end
        if (irq_seen == 0) begin
            $display("FAIL: EASC FIFO IRQ never asserted");
            errors = errors + 1;
        end
        if (i2s_nonzero == 0) begin
            $display("FAIL: Philips I2S TX produced zero non-zero frames");
            errors = errors + 1;
        end

        // Clear IRQ via read of +0x804
        bus_rd(12'h804, v);
        repeat (5) @(posedge clk_50);
        if (asc_irq) begin
            $display("FAIL: EASC IRQ did not clear after reading 0x804");
            errors = errors + 1;
        end

        // 5. Wavetable mode check (mode=2)
        bus_wr(12'h800, 16'h0002, 1'b0, 1'b1);
        for (i = 0; i < 256; i = i + 1)
            bus_wr(i * 2, ((i & 1) ? 16'hF0F0 : 16'hF0F0), 1'b1, 1'b1);
        bus_wr(12'h814, 16'h0001, 1'b1, 1'b1);
        repeat (1000) @(posedge clk_50);
        if (dbg_pcm_l == 16'sd0) begin
            $display("FAIL: EASC wavetable produced silence");
            errors = errors + 1;
        end

        if (errors == 0) begin
            $display("PASS: tb_mac_easc (L=[%0d..%0d] R=[%0d..%0d] irq_seen=%0d i2s_nz=%0d)",
                     min_l, max_l, min_r, max_r, irq_seen, i2s_nonzero);
            $finish;
        end else begin
            $fatal(1, "FAIL: tb_mac_easc errors=%0d", errors);
        end
    end
endmodule
