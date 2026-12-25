// SPDX-License-Identifier: GPL-3.0-or-later
// Icarus Verilog unit testbench for mac_blitter parameterized for G2
// (MEM_ADDR_W=27, L1_IDX_W=11) targeting DAFB VRAM (0x04A0_1000) and
// System RAM (0x0200_0000) across OP_FILL, OP_BLIT, OP_EXPAND, OP_SCALE,
// OP_YUV2RGB, and 11-bit L1 snoop invalidation indices.

`timescale 1ns / 1ps

module tb_mac_blitter_g2;
    reg clk = 1'b0;
    always #10 clk = ~clk;

    reg         rst_n = 1'b0;
    reg         hsel = 1'b0;
    reg  [1:0]  htrans = 2'b00;
    reg         hwrite = 1'b0;
    reg  [31:0] haddr = 32'd0;
    reg  [31:0] hwdata = 32'd0;
    wire [31:0] hrdata;
    wire        hreadyout;
    wire        hresp;

    wire        wcb_drain_req;
    reg         wcb_busy = 1'b0;
    wire        inv_valid;
    wire [10:0] inv_index;
    reg         inv_busy = 1'b0;

    wire        dma_req;
    wire        dma_we;
    wire        dma_burst;
    wire [24:0] dma_addr;
    wire [31:0] dma_wdata0, dma_wdata1, dma_wdata2, dma_wdata3;
    wire [3:0]  dma_wstrb0, dma_wstrb1, dma_wstrb2, dma_wstrb3;
    reg  [31:0] dma_rdata = 32'd0;
    reg         dma_rvalid = 1'b0;
    reg         dma_ready = 1'b1;

    mac_blitter #(
        .MEM_ADDR_W (27),
        .L1_IDX_W   (11)
    ) dut (
        .clk           (clk),
        .rst_n         (rst_n),
        .hsel          (hsel),
        .htrans        (htrans),
        .hwrite        (hwrite),
        .haddr         (haddr),
        .hwdata        (hwdata),
        .hready_in     (1'b1),
        .hrdata        (hrdata),
        .hreadyout     (hreadyout),
        .hresp         (hresp),
        .vram_32k      (5'd0),
        .mmu_active    (1'b0),
        .mmu_32bit     (1'b1),
        .rbv_depth     (2'd3),
        .wcb_drain_req (wcb_drain_req),
        .wcb_busy      (wcb_busy),
        .inv_valid     (inv_valid),
        .inv_index     (inv_index),
        .inv_busy      (inv_busy),
        .dma_req       (dma_req),
        .dma_we        (dma_we),
        .dma_burst     (dma_burst),
        .dma_addr      (dma_addr),
        .dma_wdata0    (dma_wdata0),
        .dma_wdata1    (dma_wdata1),
        .dma_wdata2    (dma_wdata2),
        .dma_wdata3    (dma_wdata3),
        .dma_wstrb0    (dma_wstrb0),
        .dma_wstrb1    (dma_wstrb1),
        .dma_wstrb2    (dma_wstrb2),
        .dma_wstrb3    (dma_wstrb3),
        .dma_rdata     (dma_rdata),
        .dma_rvalid    (dma_rvalid),
        .dma_ready     (dma_ready)
    );

    // Sparse two-window memory model:
    //   Window A: 0x0200_0000 .. 0x0200_3FFF (System RAM, 16 KB = 4096 words)
    //   Window B: 0x04A0_1000 .. 0x04A0_4FFF (DAFB VRAM,  16 KB = 4096 words)
    localparam [24:0] WIN_A_WORD = 25'h080_0000; // 0x0200_0000 >> 2
    localparam [24:0] WIN_B_WORD = 25'h128_0400; // 0x04A0_1000 >> 2

    reg [31:0] mem_a [0:4095];
    reg [31:0] mem_b [0:4095];
    reg        addr_err = 1'b0;
    integer    inv_pulses = 0;
    reg        saw_inv_hi_bit = 1'b0;
    reg [10:0] last_inv_idx = 11'd0;

    function [31:0] rd_sparse;
        input [24:0] wa;
        begin
            if (wa >= WIN_A_WORD && wa < WIN_A_WORD + 25'd4096)
                rd_sparse = mem_a[wa - WIN_A_WORD];
            else if (wa >= WIN_B_WORD && wa < WIN_B_WORD + 25'd4096)
                rd_sparse = mem_b[wa - WIN_B_WORD];
            else begin
                addr_err = 1'b1;
                rd_sparse = 32'hDEAD_BEEF;
            end
        end
    endfunction

    task wr_sparse;
        input [24:0] wa;
        input [31:0] d;
        input [3:0]  s;
        integer idx;
        begin
            if (wa >= WIN_A_WORD && wa < WIN_A_WORD + 25'd4096) begin
                idx = wa - WIN_A_WORD;
                if (s[0]) mem_a[idx][7:0]   <= d[7:0];
                if (s[1]) mem_a[idx][15:8]  <= d[15:8];
                if (s[2]) mem_a[idx][23:16] <= d[23:16];
                if (s[3]) mem_a[idx][31:24] <= d[31:24];
            end else if (wa >= WIN_B_WORD && wa < WIN_B_WORD + 25'd4096) begin
                idx = wa - WIN_B_WORD;
                if (s[0]) mem_b[idx][7:0]   <= d[7:0];
                if (s[1]) mem_b[idx][15:8]  <= d[15:8];
                if (s[2]) mem_b[idx][23:16] <= d[23:16];
                if (s[3]) mem_b[idx][31:24] <= d[31:24];
            end else begin
                addr_err <= 1'b1;
            end
        end
    endtask

    reg        m_busy = 1'b0;
    reg        m_we = 1'b0;
    reg [24:0] m_addr = 25'd0;
    reg [31:0] m_w0, m_w1, m_w2, m_w3;
    reg [3:0]  m_s0, m_s1, m_s2, m_s3;
    reg [1:0]  m_wait = 2'd0;
    reg [1:0]  m_beat = 2'd0;

    always @(posedge clk) begin
        dma_rvalid <= 1'b0;
        if (inv_valid) begin
            inv_pulses   <= inv_pulses + 1;
            last_inv_idx <= inv_index;
            if (inv_index[10]) saw_inv_hi_bit <= 1'b1;
            inv_busy <= 1'b1;
        end else begin
            inv_busy <= 1'b0;
        end

        if (!m_busy) begin
            dma_ready <= 1'b1;
            if (dma_req && dma_ready) begin
                m_busy    <= 1'b1;
                m_we      <= dma_we;
                m_addr    <= dma_addr;
                m_w0      <= dma_wdata0; m_w1 <= dma_wdata1; m_w2 <= dma_wdata2; m_w3 <= dma_wdata3;
                m_s0      <= dma_wstrb0; m_s1 <= dma_wstrb1; m_s2 <= dma_wstrb2; m_s3 <= dma_wstrb3;
                m_wait    <= 2'd1;
                m_beat    <= 2'd0;
                dma_ready <= 1'b0;
            end
        end else if (m_wait != 2'd0) begin
            m_wait <= m_wait - 2'd1;
        end else if (m_we) begin
            wr_sparse({m_addr[24:2], 2'd0}, m_w0, m_s0);
            wr_sparse({m_addr[24:2], 2'd1}, m_w1, m_s1);
            wr_sparse({m_addr[24:2], 2'd2}, m_w2, m_s2);
            wr_sparse({m_addr[24:2], 2'd3}, m_w3, m_s3);
            m_busy    <= 1'b0;
            dma_ready <= 1'b1;
        end else begin
            dma_rvalid <= 1'b1;
            dma_rdata  <= rd_sparse({m_addr[24:2], m_beat});
            if (m_beat == 2'd3) begin
                m_busy    <= 1'b0;
                dma_ready <= 1'b1;
            end else begin
                m_beat <= m_beat + 2'd1;
            end
        end
    end

    task ahb_write;
        input [6:0]  off;
        input [31:0] val;
        begin
            @(negedge clk);
            hsel = 1'b1; htrans = 2'b10; hwrite = 1'b1;
            haddr = {25'd0, off}; hwdata = val;
            @(posedge clk);
            @(negedge clk);
            hsel = 1'b0; htrans = 2'b00; hwrite = 1'b0;
            @(posedge clk);
        end
    endtask

    task ahb_read;
        input  [6:0]  off;
        output [31:0] val;
        begin
            @(negedge clk);
            hsel = 1'b1; htrans = 2'b10; hwrite = 1'b0;
            haddr = {25'd0, off};
            @(posedge clk);
            val = hrdata;
            @(negedge clk);
            hsel = 1'b0; htrans = 2'b00;
        end
    endtask

    task wait_idle;
        reg [31:0] st;
        begin
            ahb_read(7'h04, st);
            while (st[0]) begin
                @(posedge clk);
                ahb_read(7'h04, st);
            end
        end
    endtask

    function [31:0] mk_cmd;
        input [2:0] op;
        input [1:0] rop;
        input [2:0] depth;
        input       solid;
        begin
            mk_cmd = {15'd0, depth[2], op[2], 5'd0, solid, 1'b0, depth[1:0], 2'b00, rop, op[1:0]};
        end
    endfunction

    integer i;
    reg [31:0] id_val, st_val;

    initial begin
        for (i = 0; i < 4096; i = i + 1) begin
            mem_a[i] = 32'd0;
            mem_b[i] = 32'd0;
        end

        repeat (6) @(posedge clk);
        rst_n = 1'b1;
        repeat (4) @(posedge clk);

        // Verify ID & G2 27-bit capability flag (status_word[24])
        ahb_read(7'h00, id_val);
        if (id_val !== 32'h504D_5144) begin
            $display("FAIL ID: %08x", id_val); $fatal(1);
        end
        ahb_read(7'h04, st_val);
        if (!st_val[24]) begin
            $display("FAIL: status_word[24] (is_g2) not set: %08x", st_val); $fatal(1);
        end

        // 1. OP_FILL into DAFB VRAM (0x04A0_1000) — 8bpp solid 0xA5A5_A5A5, 4 words x 2 rows
        ahb_write(7'h0C, 32'h04A0_1000);       // dst_addr
        ahb_write(7'h14, {16'd0, 16'd64});     // dst_stride=64 B
        ahb_write(7'h18, {5'd0, 11'd2, 6'd0, 10'd4}); // rows=2, dst_words=4
        ahb_write(7'h20, 32'hFFFF_FFFF);       // first_mask
        ahb_write(7'h24, 32'hFFFF_FFFF);       // last_mask
        ahb_write(7'h28, 32'hA5A5_A5A5);       // fg_color
        ahb_write(7'h2C, 32'h0000_0000);       // bg_color
        ahb_write(7'h08, mk_cmd(3'd0, 2'd0, 3'd3, 1'b1)); // OP_FILL solid 8bpp
        wait_idle();
        for (i = 0; i < 4; i = i + 1) begin
            if (mem_b[i] !== 32'hA5A5_A5A5 || mem_b[16 + i] !== 32'hA5A5_A5A5) begin
                $display("FAIL OP_FILL VRAM word %0d: r0=%08x r1=%08x", i, mem_b[i], mem_b[16 + i]);
                $fatal(1);
            end
        end

        // 2. OP_BLIT from System RAM (0x0200_0000) -> DAFB VRAM (0x04A0_4000, inv_index[10]=1)
        mem_a[0] = 32'h1122_3344;
        mem_a[1] = 32'h5566_7788;
        mem_a[2] = 32'h99AA_BBCC;
        mem_a[3] = 32'hDDEE_FF00;
        ahb_write(7'h0C, 32'h04A0_4000);       // dst_addr (word[14:4] has bit 10 = 1!)
        ahb_write(7'h10, 32'h0200_0000);       // src_addr (System RAM)
        ahb_write(7'h14, {16'd16, 16'd16});    // src/dst stride = 16 B
        ahb_write(7'h18, {5'd0, 11'd1, 6'd0, 10'd4}); // 1 row, 4 dst words
        ahb_write(7'h1C, {11'd0, 5'd0, 1'b0, 5'd0, 10'd4}); // 4 src words, sh=0
        ahb_write(7'h08, mk_cmd(3'd1, 2'd0, 3'd3, 1'b0)); // OP_BLIT 8bpp copy
        wait_idle();
        for (i = 0; i < 4; i = i + 1) begin
            if (mem_b[3072 + i] !== mem_a[i]) begin
                $display("FAIL OP_BLIT word %0d: got=%08x exp=%08x", i, mem_b[3072 + i], mem_a[i]);
                $fatal(1);
            end
        end
        if (!saw_inv_hi_bit) begin
            $display("FAIL: 11-bit inv_index[10] never observed (last=%03x)", last_inv_idx);
            $fatal(1);
        end

        // 3. OP_EXPAND 1bpp -> 8bpp from System RAM (0x0200_0100) to DAFB VRAM (0x04A0_1100)
        // Pattern 0xA0 -> pixels [1,0,1,0] -> [FG,BG,FG,BG]
        mem_a[64] = 32'hA000_0000;
        ahb_write(7'h0C, 32'h04A0_1100);
        ahb_write(7'h10, 32'h0200_0100);
        ahb_write(7'h14, {16'd4, 16'd4});
        ahb_write(7'h18, {5'd0, 11'd1, 6'd0, 10'd1});
        ahb_write(7'h1C, {11'd0, 5'd0, 1'b0, 5'd0, 10'd1});
        ahb_write(7'h28, 32'h1212_1212);       // fg
        ahb_write(7'h2C, 32'h3434_3434);       // bg
        ahb_write(7'h08, mk_cmd(3'd2, 2'd0, 3'd3, 1'b0)); // OP_EXPAND 8bpp
        wait_idle();
        if (mem_b[64] !== 32'h1234_1234) begin
            $display("FAIL OP_EXPAND: got=%08x exp=12341234", mem_b[64]);
            $fatal(1);
        end

        // 4. OP_SCALE 8bpp 2x horizontal from System RAM (0x0200_0200) -> DAFB VRAM (0x04A0_1200)
        mem_a[128] = 32'h0102_0304;
        ahb_write(7'h0C, 32'h04A0_1200);
        ahb_write(7'h10, 32'h0200_0200);
        ahb_write(7'h14, {16'd16, 16'd16});
        ahb_write(7'h18, {5'd0, 11'd1, 6'd0, 10'd2}); // 2 dst words = 8 px
        ahb_write(7'h1C, {11'd0, 5'd0, 1'b0, 5'd0, 10'd1});
        ahb_write(7'h3C, 32'h0000_8000);       // dx = 0.5 (Q10.16)
        ahb_write(7'h40, 32'h0001_0000);       // dy = 1.0
        ahb_write(7'h44, 32'd0);               // x0 = 0
        ahb_write(7'h48, 32'd0);               // y0 = 0
        ahb_write(7'h08, mk_cmd(3'd3, 2'd0, 3'd3, 1'b0)); // OP_SCALE 8bpp
        wait_idle();
        if (mem_b[128] !== 32'h0101_0202 || mem_b[129] !== 32'h0303_0404) begin
            $display("FAIL OP_SCALE: got=%08x %08x exp=01010202 03030404", mem_b[128], mem_b[129]);
            $fatal(1);
        end

        // 5. OP_YUV2RGB (BT.601 YUYV -> RGB555) from System RAM (0x0200_0300) -> DAFB VRAM (0x04A0_1300)
        // White Y=235, U=128, V=128 -> RGB555 = 0x7FFF
        // Black Y=16,  U=128, V=128 -> RGB555 = 0x0000
        mem_a[192] = 32'hEB80_EB80; // 2 white pixels
        mem_a[193] = 32'h1080_1080; // 2 black pixels
        ahb_write(7'h0C, 32'h04A0_1300);
        ahb_write(7'h10, 32'h0200_0300);
        ahb_write(7'h14, {16'd16, 16'd16});
        ahb_write(7'h18, {5'd0, 11'd1, 6'd0, 10'd2}); // 2 dst words = 4 px
        ahb_write(7'h1C, {11'd0, 5'd0, 1'b0, 5'd0, 10'd2});
        ahb_write(7'h08, mk_cmd(3'd4, 2'd0, 3'd4, 1'b0)); // OP_YUV2RGB 16bpp
        wait_idle();
        if (mem_b[192] !== 32'h7FFF_7FFF || mem_b[193] !== 32'h0000_0000) begin
            $display("FAIL OP_YUV2RGB: got=%08x %08x exp=7fff7fff 00000000", mem_b[192], mem_b[193]);
            $fatal(1);
        end

        if (addr_err) begin
            $display("FAIL: out-of-range 27-bit DMA address detected");
            $fatal(1);
        end

        $display("PASS: tb_mac_blitter_g2 (27-bit VRAM/RAM, FILL/BLIT/EXPAND/SCALE/YUV2RGB, inv_pulses=%0d, inv[10]=1)",
                 inv_pulses);
        $finish;
    end
endmodule
