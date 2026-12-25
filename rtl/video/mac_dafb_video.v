// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Quadra 800 DAFB Video Controller ($F980_0000 regs / $F900_0000 VRAM)
// Supports 640x480@60Hz (13"), 512x384 doubled to 1024x768@60Hz (12"),
// 800x600@60Hz (SVGA), and 1024x768@60Hz (19") in 1/2/4/8bpp CLUT,
// 16bpp RGB555, and 24/32bpp xRGB8888, plus AC842 256x24 CLUT,
// active-low + extended monitor sense, VBL IRQ on bit 2, 27-bit DDR2 BL=4 DMA,
// and optional Slot $C 16x16 hardware cursor overlay.

`timescale 1ns / 1ps

module mac_dafb_video #(
    parameter integer MEM_ADDR_W = 27
) (
    input  wire                  clk_50,
    input  wire                  rst_n,
    input  wire                  pix_clk,

    // 16-bit Big-Endian 68k CPU Bus ($F980_0000 - $F9FF_FFFF)
    input  wire                  req_valid,
    input  wire                  req_write,
    input  wire [11:0]           addr,
    input  wire                  we_hi,
    input  wire                  we_lo,
    input  wire [15:0]           wdata,
    output reg                   req_ack,
    output reg  [15:0]           rdata,

    // Slot $C Video Status & Hardware Cursor AHB-Lite Slave (offsets 0x100..0x17F)
    input  wire                  sc_hsel,
    input  wire [1:0]            sc_htrans,
    input  wire                  sc_hwrite,
    input  wire [7:2]            sc_haddr,
    input  wire [31:0]           sc_hwdata,
    input  wire                  sc_hready_in,
    output reg  [31:0]           sc_hrdata,
    output wire                  sc_hreadyout,
    output wire                  sc_hresp,

    // Monitor Mode Selection (0=640x480, 1=512x384 2x, 2=800x600, 3=1024x768)
    input  wire [2:0]            mon_sense_mode,
    output wire [2:0]            dafb_depth_out,
    output wire                  dafb_vbl_irq,
    output wire                  vid_vblank_50,

    // 27-bit DDR2 Read-Only BL=4 Burst DMA Master (clk_50)
    output reg                   dma_req,
    output wire                  dma_we,
    output wire                  dma_burst,
    output reg  [MEM_ADDR_W-1:2] dma_addr,
    input  wire [31:0]           dma_rdata,
    input  wire                  dma_rvalid,
    input  wire                  dma_ready,

    // Pixel Outputs (pix_clk domain -> dvi_ch7301_tx)
    output reg  [7:0]            vid_r,
    output reg  [7:0]            vid_g,
    output reg  [7:0]            vid_b,
    output reg                   vid_hsync,
    output reg                   vid_vsync,
    output reg                   vid_de
);

    // DAFB VRAM base inside 128 MB DDR2 = 0x04A0_0000 (word addr = 0x0128_0000)
    localparam [MEM_ADDR_W-1:2] DAFB_VRAM_WORD_BASE = 25'h128_0000;

    assign dma_we       = 1'b0;
    assign dma_burst    = 1'b1;
    assign sc_hreadyout = 1'b1;
    assign sc_hresp     = 1'b0;

    // -------------------------------------------------------------------------
    // 1. DAFB & AC842 Registers (clk_50 domain)
    // -------------------------------------------------------------------------
    reg [11:0] dafb_base_hi  = 12'd8;      // Default 0x1000 byte offset
    reg [3:0]  dafb_base_lo  = 4'd0;
    reg [11:0] dafb_rowbytes = 12'h200;    // Default 512 longwords = 2048 B
    reg [15:0] dafb_config   = 16'h061E;
    reg [15:0] dafb_ctrl     = 16'h0074;
    reg [3:0]  dafb_csync    = 4'd0;
    reg [2:0]  sense_drive   = 3'b111;
    reg [3:0]  dafb_reset    = 4'd0;
    reg [15:0] dafb_lut_ctrl = 16'h0000;
    reg [3:0]  dafb_irq_en   = 4'd0;       // bit 2 = VBL IRQ enable
    reg        vbl_pend      = 1'b0;
    reg [11:0] dafb_vbl_line = 12'd0;
    reg [15:0] dafb_misc     = 16'd0;

    reg [31:0] swatch_regs [0:17];         // +0x124 .. +0x16B
    integer si;
    initial begin
        for (si = 0; si < 18; si = si + 1)
            swatch_regs[si] = 32'd0;
    end

    // AC842 CLUT / Mode registers
    reg [7:0]  clut_idx    = 8'd0;
    reg [1:0]  clut_comp   = 2'd0;
    reg [7:0]  clut_r_hold = 8'd0;
    reg [7:0]  clut_g_hold = 8'd0;
    reg [7:0]  ac842_mode  = 8'h00;        // Default 1bpp
    reg [7:0]  ac842_ctrl1 = 8'h00;

    // 256 x 24 CLUT BRAM (entry 0 = white, entries 1..255 = black for 1bpp boot)
    (* ram_style = "block" *) reg [23:0] clut_ram [0:255];
    reg [23:0] clut_cpu_q = 24'hFFFFFF;
    reg [23:0] clut_pix_q = 24'hFFFFFF;
    integer cli;
    initial begin
        clut_ram[0] = 24'hFFFFFF;
        for (cli = 1; cli < 256; cli = cli + 1)
            clut_ram[cli] = 24'h000000;
    end

    // Slot $C optional blank & 16x16 hardware cursor
    reg        sc_dph_act  = 1'b0;
    reg        sc_dph_wr   = 1'b0;
    reg [5:0]  sc_dph_addr = 6'd0;
    reg        sc_blank    = 1'b0;
    reg        cur_en      = 1'b0;
    reg signed [10:0] cur_x = 11'sd0;
    reg signed [10:0] cur_y = 11'sd0;
    reg [15:0] cur_data [0:15];
    reg [15:0] cur_mask [0:15];
    integer ci;
    initial begin
        for (ci = 0; ci < 16; ci = ci + 1) begin
            cur_data[ci] = 16'd0;
            cur_mask[ci] = 16'd0;
        end
    end

    // Decode AC842 depth mode
    wire [2:0] dafb_depth =
        (ac842_mode[4:0] == 5'h00) ? 3'd0 : // 1 bpp
        (ac842_mode[4:0] == 5'h08) ? 3'd1 : // 2 bpp
        (ac842_mode[4:0] == 5'h10) ? 3'd2 : // 4 bpp
        (ac842_mode[4:0] == 5'h18) ? 3'd3 : // 8 bpp
        (ac842_mode[4:0] == 5'h1E) ? 3'd4 : // 16 bpp RGB555
        (ac842_mode[4:0] == 5'h1C) ? 3'd5 : // 24/32 bpp xRGB8888
                                     3'd0;
    assign dafb_depth_out = dafb_depth;
    assign dafb_vbl_irq   = dafb_irq_en[2] && vbl_pend;

    // Active-low & extended monitor sense (matches Q800 ROM 0x408f9242 & 0x408f998c)
    wire [2:0] sense_rd =
        (mon_sense_mode == 3'd0) ? 3'b001 : // Apple 13" 640x480 (~6)
        (mon_sense_mode == 3'd1) ? 3'b101 : // Apple 12" 512x384 (~2)
        (mon_sense_mode == 3'd2) ? (        // SVGA 800x600 (ext 6'h3A)
            (sense_drive == 3'd3) ? 3'b000 :
            (sense_drive == 3'd5) ? 3'b001 :
            (sense_drive == 3'd6) ? 3'b010 : 3'b000
        ) :
        (mon_sense_mode == 3'd3) ? (        // Apple 19" 1024x768 (ext 6'h2D)
            (sense_drive == 3'd3) ? 3'b001 :
            (sense_drive == 3'd5) ? 3'b000 :
            (sense_drive == 3'd6) ? 3'b100 : 3'b000
        ) : 3'b001;

    // VBLANK synchronizer into clk_50
    reg vblank_pix = 1'b1;
    (* ASYNC_REG = "TRUE" *) reg vbl_s0 = 1'b1, vbl_s1 = 1'b1;
    reg vbl_s2 = 1'b1;
    assign vid_vblank_50 = vbl_s1;

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            vbl_s0 <= 1'b1;
            vbl_s1 <= 1'b1;
            vbl_s2 <= 1'b1;
        end else begin
            vbl_s0 <= vblank_pix;
            vbl_s1 <= vbl_s0;
            vbl_s2 <= vbl_s1;
        end
    end

    wire vbl_rise = vbl_s1 && !vbl_s2;

    // Swatch continuous wire read to avoid Icarus @* array warnings
    wire [11:0] sw_off = addr - 12'h124;
    wire [4:0]  sw_idx = sw_off[6:2];
    wire [31:0] sw_cur = (addr >= 12'h124 && addr < 12'h16C && sw_idx < 5'd18)
                         ? swatch_regs[sw_idx] : 32'd0;

    wire [7:0] clut_comp_byte = (clut_comp == 2'd0) ? clut_cpu_q[23:16] :
                                (clut_comp == 2'd1) ? clut_cpu_q[15:8]  :
                                                      clut_cpu_q[7:0];

    wire [11:2] reg_word = addr[11:2];
    wire [7:0]  wr_byte  = we_lo ? wdata[7:0] : wdata[15:8];

    reg [15:0] rd_word;
    always @(*) begin
        rd_word = 16'd0;
        if (addr >= 12'h124 && addr < 12'h16C) begin
            rd_word = addr[1] ? sw_cur[15:0] : sw_cur[31:16];
        end else begin
            case (reg_word)
                10'h000: rd_word = addr[1] ? {4'd0, dafb_base_hi} : 16'd0;     // +0x000
                10'h001: rd_word = addr[1] ? {12'd0, dafb_base_lo} : 16'd0;    // +0x004
                10'h002: rd_word = addr[1] ? {4'd0, dafb_rowbytes} : 16'd0;    // +0x008
                10'h003: rd_word = addr[1] ? dafb_config : 16'd0;              // +0x00C
                10'h004: rd_word = addr[1] ? dafb_ctrl : 16'd0;                // +0x010
                10'h006: rd_word = addr[1] ? {12'd0, dafb_csync} : 16'd0;      // +0x018
                10'h007: rd_word = addr[1] ? {13'd0, sense_rd} : 16'd0;        // +0x01C
                10'h008: rd_word = addr[1] ? {12'd0, dafb_reset} : 16'd0;      // +0x020
                10'h040: rd_word = addr[1] ? dafb_lut_ctrl : 16'd0;            // +0x100
                10'h041: rd_word = addr[1] ? {12'd0, dafb_irq_en} : 16'd0;     // +0x104
                10'h042: rd_word = addr[1] ? {13'd0, vbl_pend, 2'b00} : 16'd0; // +0x108
                10'h046: rd_word = addr[1] ? {4'd0, dafb_vbl_line} : 16'd0;    // +0x118
                10'h048: rd_word = addr[1] ? dafb_misc : 16'd0;                // +0x120
                10'h080: rd_word = addr[1] ? {8'd0, clut_idx} : 16'd0;         // +0x200
                10'h084: rd_word = addr[1] ? {8'd0, clut_comp_byte} : 16'd0;   // +0x210
                10'h088: rd_word = addr[1] ? {8'd0, (clut_idx == 8'd0) ? ac842_mode : ac842_ctrl1} : 16'd0; // +0x220
                default: rd_word = 16'd0;
            endcase
        end
    end

    // Slot $C AHB readback (offsets 0x100..0x17F)
    always @(*) begin
        case (sc_haddr[7:2])
            6'h00:   sc_hrdata = {23'd0, 1'b1, 3'd0, dafb_irq_en[2], sc_blank, dafb_depth};
            6'h01:   sc_hrdata = {30'd0, vbl_s1, vbl_pend};
            6'h02:   sc_hrdata = {24'd0, clut_idx};
            6'h04:   sc_hrdata = {31'd0, cur_en};
            6'h05:   sc_hrdata = {5'd0, cur_y, 5'd0, cur_x};
            default: sc_hrdata = 32'd0;
        endcase
    end

    wire clut_cpu_we = req_valid && !req_ack && req_write && (reg_word == 10'h084) &&
                       addr[1] && (clut_comp == 2'd2);

    always @(posedge clk_50) begin
        if (clut_cpu_we)
            clut_ram[clut_idx] <= {clut_r_hold, clut_g_hold, wr_byte};
        clut_cpu_q <= clut_ram[clut_idx];
    end

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            dafb_base_hi  <= 12'd8;
            dafb_base_lo  <= 4'd0;
            dafb_rowbytes <= 12'h200;
            dafb_config   <= 16'h061E;
            dafb_ctrl     <= 16'h0074;
            dafb_csync    <= 4'd0;
            sense_drive   <= 3'b111;
            dafb_reset    <= 4'd0;
            dafb_lut_ctrl <= 16'h0000;
            dafb_irq_en   <= 4'd0;
            vbl_pend      <= 1'b0;
            dafb_vbl_line <= 12'd0;
            dafb_misc     <= 16'd0;
            clut_idx      <= 8'd0;
            clut_comp     <= 2'd0;
            clut_r_hold   <= 8'd0;
            clut_g_hold   <= 8'd0;
            ac842_mode    <= 8'h00;
            ac842_ctrl1   <= 8'h00;
            req_ack       <= 1'b0;
            rdata         <= 16'd0;
            sc_dph_act    <= 1'b0;
            sc_dph_wr     <= 1'b0;
            sc_dph_addr   <= 6'd0;
            sc_blank      <= 1'b0;
            cur_en        <= 1'b0;
            cur_x         <= 11'sd0;
            cur_y         <= 11'sd0;
        end else begin
            req_ack <= 1'b0;

            if (vbl_rise)
                vbl_pend <= 1'b1;

            if (req_valid && !req_ack) begin
                req_ack <= 1'b1;
                rdata   <= rd_word;
                if (req_write) begin
                    if (addr >= 12'h124 && addr < 12'h16C && sw_idx < 5'd18) begin
                        if (addr[1]) begin
                            if (we_hi) swatch_regs[sw_idx][15:8] <= wdata[15:8];
                            if (we_lo) swatch_regs[sw_idx][7:0]  <= wdata[7:0];
                        end else begin
                            if (we_hi) swatch_regs[sw_idx][31:24] <= wdata[15:8];
                            if (we_lo) swatch_regs[sw_idx][23:16] <= wdata[7:0];
                        end
                    end else begin
                        case (reg_word)
                            10'h000: if (addr[1]) dafb_base_hi  <= wdata[11:0];
                            10'h001: if (addr[1]) dafb_base_lo  <= wdata[3:0];
                            10'h002: if (addr[1]) dafb_rowbytes <= wdata[11:0];
                            10'h003: if (addr[1]) dafb_config   <= wdata;
                            10'h004: if (addr[1]) dafb_ctrl     <= wdata;
                            10'h006: if (addr[1]) dafb_csync    <= wdata[3:0];
                            10'h007: if (addr[1]) sense_drive   <= wdata[2:0];
                            10'h008: if (addr[1]) dafb_reset    <= wdata[3:0];
                            10'h040: if (addr[1]) dafb_lut_ctrl <= wdata;
                            10'h041: if (addr[1]) dafb_irq_en   <= wdata[3:0];
                            10'h043: vbl_pend <= 1'b0; // +0x10C IRQ clear
                            10'h046: if (addr[1]) dafb_vbl_line <= wdata[11:0];
                            10'h048: if (addr[1]) dafb_misc     <= wdata;
                            10'h080: if (addr[1]) begin
                                clut_idx  <= wr_byte;
                                clut_comp <= 2'd0;
                            end
                            10'h084: if (addr[1]) begin
                                if (clut_comp == 2'd0) begin
                                    clut_r_hold <= wr_byte;
                                    clut_comp   <= 2'd1;
                                end else if (clut_comp == 2'd1) begin
                                    clut_g_hold <= wr_byte;
                                    clut_comp   <= 2'd2;
                                end else begin
                                    clut_idx    <= clut_idx + 8'd1;
                                    clut_comp   <= 2'd0;
                                end
                            end
                            10'h088: if (addr[1]) begin
                                if (clut_idx == 8'd0)
                                    ac842_mode  <= wr_byte;
                                else if (clut_idx == 8'd1)
                                    ac842_ctrl1 <= wr_byte;
                            end
                            default: ;
                        endcase
                    end
                end else if (reg_word == 10'h084 && addr[1]) begin
                    // Advance CLUT read component on low-halfword read
                    if (clut_comp == 2'd2) begin
                        clut_comp <= 2'd0;
                        clut_idx  <= clut_idx + 8'd1;
                    end else begin
                        clut_comp <= clut_comp + 2'd1;
                    end
                end
            end

            // Slot $C AHB slave (cursor + blank control)
            if (sc_hready_in) begin
                sc_dph_act  <= sc_hsel && sc_htrans[1];
                sc_dph_wr   <= sc_hwrite;
                sc_dph_addr <= sc_haddr;
            end
            if (sc_dph_act && sc_dph_wr) begin
                if (sc_dph_addr == 6'h00)
                    sc_blank <= sc_hwdata[3];
                else if (sc_dph_addr == 6'h04)
                    cur_en <= sc_hwdata[0];
                else if (sc_dph_addr == 6'h05) begin
                    cur_x <= sc_hwdata[10:0];
                    cur_y <= sc_hwdata[26:16];
                end else if (sc_dph_addr >= 6'h08 && sc_dph_addr < 6'h10) begin
                    cur_data[{sc_dph_addr[2:0], 1'b0}] <= sc_hwdata[31:16];
                    cur_data[{sc_dph_addr[2:0], 1'b1}] <= sc_hwdata[15:0];
                end else if (sc_dph_addr >= 6'h10 && sc_dph_addr < 6'h18) begin
                    cur_mask[{sc_dph_addr[2:0], 1'b0}] <= sc_hwdata[31:16];
                    cur_mask[{sc_dph_addr[2:0], 1'b1}] <= sc_hwdata[15:0];
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // 2. Scanline Ping-Pong Buffer (2 x 1024x32 = 4x RAMB16)
    // -------------------------------------------------------------------------
    (* ram_style = "block" *) reg [31:0] line_buf0 [0:1023];
    (* ram_style = "block" *) reg [31:0] line_buf1 [0:1023];
    reg [31:0] line_q0 = 32'd0, line_q1 = 32'd0;

    // -------------------------------------------------------------------------
    // 3. Video Timing Generator (pix_clk domain)
    // -------------------------------------------------------------------------
    wire [10:0] h_act = (mon_sense_mode == 3'd1 || mon_sense_mode == 3'd3) ? 11'd1024 :
                        (mon_sense_mode == 3'd2) ? 11'd800 : 11'd640;
    wire [10:0] h_fp  = (mon_sense_mode == 3'd1 || mon_sense_mode == 3'd3) ? 11'd24 :
                        (mon_sense_mode == 3'd2) ? 11'd40 : 11'd16;
    wire [10:0] h_sync_w = (mon_sense_mode == 3'd1 || mon_sense_mode == 3'd3) ? 11'd136 :
                           (mon_sense_mode == 3'd2) ? 11'd128 : 11'd96;
    wire [10:0] h_tot = (mon_sense_mode == 3'd1 || mon_sense_mode == 3'd3) ? 11'd1344 :
                        (mon_sense_mode == 3'd2) ? 11'd1056 : 11'd800;
    wire [10:0] v_act = (mon_sense_mode == 3'd1 || mon_sense_mode == 3'd3) ? 11'd768 :
                        (mon_sense_mode == 3'd2) ? 11'd600 : 11'd480;
    wire [10:0] v_fp  = (mon_sense_mode == 3'd1 || mon_sense_mode == 3'd3) ? 11'd3 :
                        (mon_sense_mode == 3'd2) ? 11'd1 : 11'd10;
    wire [10:0] v_sync_w = (mon_sense_mode == 3'd1 || mon_sense_mode == 3'd3) ? 11'd6 :
                           (mon_sense_mode == 3'd2) ? 11'd4 : 11'd2;
    wire [10:0] v_tot = (mon_sense_mode == 3'd1 || mon_sense_mode == 3'd3) ? 11'd806 :
                        (mon_sense_mode == 3'd2) ? 11'd628 : 11'd525;
    wire hs_pos   = (mon_sense_mode == 3'd2);
    wire vs_pos   = (mon_sense_mode == 3'd2);
    wire dbl_mode = (mon_sense_mode == 3'd1);

    reg [10:0] h_cnt = 11'd0;
    reg [10:0] v_cnt = 11'd0;
    reg        fetch_req_tog = 1'b0;
    reg [9:0]  fetch_y_lat   = 10'd0;

    always @(posedge pix_clk or negedge rst_n) begin
        if (!rst_n) begin
            h_cnt         <= 11'd0;
            v_cnt         <= 11'd0;
            vblank_pix    <= 1'b1;
            fetch_req_tog <= 1'b0;
            fetch_y_lat   <= 10'd0;
        end else begin
            if (h_cnt + 11'd1 >= h_tot) begin
                h_cnt <= 11'd0;
                if (v_cnt + 11'd1 >= v_tot)
                    v_cnt <= 11'd0;
                else
                    v_cnt <= v_cnt + 11'd1;
            end else begin
                h_cnt <= h_cnt + 11'd1;
            end

            vblank_pix <= (v_cnt >= v_act);

            // Request next active source line at start of H-blank (including prefetch of line 0 on last V-blank line)
            if (h_cnt == h_act) begin
                if (v_cnt == v_tot - 11'd1) begin
                    fetch_y_lat   <= 10'd0;
                    fetch_req_tog <= ~fetch_req_tog;
                end else if (v_cnt + 11'd1 < v_act) begin
                    if (!dbl_mode || !v_cnt[0]) begin
                        fetch_y_lat   <= dbl_mode ? (v_cnt[10:1] + 10'd1) : (v_cnt[9:0] + 10'd1);
                        fetch_req_tog <= ~fetch_req_tog;
                    end
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // 4. 27-bit DDR2 BL=4 Scanline DMA Engine (clk_50 domain)
    // -------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg ftog_s0 = 1'b0, ftog_s1 = 1'b0;
    reg ftog_s2 = 1'b0;
    (* ASYNC_REG = "TRUE" *) reg [9:0] fy_s0 = 10'd0, fy_s1 = 10'd0;

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            ftog_s0 <= 1'b0; ftog_s1 <= 1'b0; ftog_s2 <= 1'b0;
            fy_s0   <= 10'd0; fy_s1 <= 10'd0;
        end else begin
            ftog_s0 <= fetch_req_tog;
            ftog_s1 <= ftog_s0;
            ftog_s2 <= ftog_s1;
            fy_s0   <= fetch_y_lat;
            fy_s1   <= fy_s0;
        end
    end

    wire fetch_start = (ftog_s1 != ftog_s2);

    // Active pixel count per source line
    wire [10:0] src_pix_w = dbl_mode ? 11'd512 : h_act;
    wire [10:0] line_words_raw =
        (dafb_depth == 3'd0) ? {5'd0, src_pix_w[10:5]} : // 1 bpp (/32)
        (dafb_depth == 3'd1) ? {4'd0, src_pix_w[10:4]} : // 2 bpp (/16)
        (dafb_depth == 3'd2) ? {3'd0, src_pix_w[10:3]} : // 4 bpp (/8)
        (dafb_depth == 3'd3) ? {2'd0, src_pix_w[10:2]} : // 8 bpp (/4)
        (dafb_depth == 3'd4) ? {1'b0, src_pix_w[10:1]} : // 16 bpp (/2)
                               src_pix_w;                // 24/32 bpp (1 word/px)
    wire [10:0] line_words_bl4 = (line_words_raw + 11'd3) & 11'h7FC;

    // 16-bit byte offset >> 2 = word offset inside DAFB VRAM; rowbytes is in 32-bit longwords
    wire [MEM_ADDR_W-1:2] vram_base_word = {{(MEM_ADDR_W-21){1'b0}}, dafb_base_hi, dafb_base_lo, 3'b000};
    wire [11:0]           row_stride_w   = dafb_rowbytes;

    localparam [1:0]
        DMA_IDLE = 2'd0,
        DMA_CALC = 2'd1,
        DMA_REQ  = 2'd2,
        DMA_FILL = 2'd3;

    reg [1:0]  dma_st      = DMA_IDLE;
    reg [9:0]  dma_y_lat   = 10'd0;
    reg        dma_buf_sel = 1'b0;
    reg [10:0] dma_w_rem   = 11'd0;
    reg [9:0]  dma_w_idx   = 10'd0;
    reg [1:0]  dma_beat    = 2'd0;
    reg        dma_pend    = 1'b0;
    reg [9:0]  dma_pend_y  = 10'd0;

    wire [21:0] line_off_w = dma_y_lat * row_stride_w;

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            dma_st      <= DMA_IDLE;
            dma_req     <= 1'b0;
            dma_addr    <= {(MEM_ADDR_W-2){1'b0}};
            dma_y_lat   <= 10'd0;
            dma_buf_sel <= 1'b0;
            dma_w_rem   <= 11'd0;
            dma_w_idx   <= 10'd0;
            dma_beat    <= 2'd0;
            dma_pend    <= 1'b0;
            dma_pend_y  <= 10'd0;
        end else begin
            if (fetch_start && dma_st != DMA_IDLE) begin
                dma_pend   <= 1'b1;
                dma_pend_y <= fy_s1;
            end

            case (dma_st)
                DMA_IDLE: begin
                    dma_req <= 1'b0;
                    if (fetch_start || dma_pend) begin
                        dma_y_lat   <= fetch_start ? fy_s1 : dma_pend_y;
                        dma_buf_sel <= fetch_start ? fy_s1[0] : dma_pend_y[0];
                        dma_pend    <= 1'b0;
                        dma_st      <= DMA_CALC;
                    end
                end

                DMA_CALC: begin
                    dma_addr  <= DAFB_VRAM_WORD_BASE + vram_base_word + {{(MEM_ADDR_W-24){1'b0}}, line_off_w};
                    dma_w_rem <= line_words_bl4;
                    dma_w_idx <= 10'd0;
                    dma_beat  <= 2'd0;
                    dma_req   <= 1'b1;
                    dma_st    <= DMA_REQ;
                end

                DMA_REQ: begin
                    if (dma_ready) begin
                        dma_req  <= 1'b0;
                        dma_beat <= 2'd0;
                        dma_st   <= DMA_FILL;
                    end
                end

                DMA_FILL: begin
                    if (dma_rvalid) begin
                        dma_w_idx <= dma_w_idx + 10'd1;
                        if (dma_beat == 2'd3) begin
                            if (dma_w_rem <= 11'd4) begin
                                dma_st <= DMA_IDLE;
                            end else begin
                                dma_w_rem <= dma_w_rem - 11'd4;
                                dma_addr  <= dma_addr + 25'd4;
                                dma_req   <= 1'b1;
                                dma_st    <= DMA_REQ;
                            end
                        end else begin
                            dma_beat <= dma_beat + 2'd1;
                        end
                    end
                end

                default: dma_st <= DMA_IDLE;
            endcase
        end
    end

    // Ping-pong BRAM write port (clk_50)
    always @(posedge clk_50) begin
        if (dma_st == DMA_FILL && dma_rvalid) begin
            if (!dma_buf_sel)
                line_buf0[dma_w_idx] <= dma_rdata;
            else
                line_buf1[dma_w_idx] <= dma_rdata;
        end
    end

    // -------------------------------------------------------------------------
    // 5. Pixel Unpacker, CLUT Lookup & Hardware Cursor Overlay (pix_clk domain)
    // -------------------------------------------------------------------------
    wire       de_raw = (h_cnt < h_act) && (v_cnt < v_act);
    wire       hs_raw = (h_cnt >= h_act + h_fp) && (h_cnt < h_act + h_fp + h_sync_w);
    wire       vs_raw = (v_cnt >= v_act + v_fp) && (v_cnt < v_act + v_fp + v_sync_w);
    wire       hs_pol = hs_pos ? hs_raw : ~hs_raw;
    wire       vs_pol = vs_pos ? vs_raw : ~vs_raw;

    wire [9:0] src_x  = dbl_mode ? h_cnt[10:1] : h_cnt[9:0];
    wire [9:0] src_y  = dbl_mode ? v_cnt[10:1] : v_cnt[9:0];

    wire [9:0] word_addr_pix =
        (dafb_depth == 3'd0) ? {5'd0, src_x[9:5]} :
        (dafb_depth == 3'd1) ? {4'd0, src_x[9:4]} :
        (dafb_depth == 3'd2) ? {3'd0, src_x[9:3]} :
        (dafb_depth == 3'd3) ? {2'd0, src_x[9:2]} :
        (dafb_depth == 3'd4) ? {1'b0, src_x[9:1]} :
                               src_x;

    // Pipeline stage 0 -> 1: read scanline BRAM
    reg        de_d1 = 1'b0, hs_d1 = 1'b1, vs_d1 = 1'b1, buf_sel_d1 = 1'b0;
    reg [9:0]  src_x_d1 = 10'd0, src_y_d1 = 10'd0;
    reg [2:0]  depth_d1 = 3'd0;

    always @(posedge pix_clk) begin
        line_q0    <= line_buf0[word_addr_pix];
        line_q1    <= line_buf1[word_addr_pix];
        de_d1      <= de_raw;
        hs_d1      <= hs_pol;
        vs_d1      <= vs_pol;
        buf_sel_d1 <= src_y[0];
        src_x_d1   <= src_x;
        src_y_d1   <= src_y;
        depth_d1   <= dafb_depth;
    end

    wire [31:0] pix_word = buf_sel_d1 ? line_q1 : line_q0;

    reg [7:0] clut_rd_idx;
    always @(*) begin
        case (depth_d1)
            3'd0:    clut_rd_idx = {7'd0, pix_word[5'd31 - src_x_d1[4:0]]};
            3'd1:    clut_rd_idx = {6'd0, pix_word[{src_x_d1[3:0] ^ 4'hF, 1'b0} +: 2]};
            3'd2:    clut_rd_idx = {4'd0, pix_word[{src_x_d1[2:0] ^ 3'h7, 2'b00} +: 4]};
            default: clut_rd_idx = pix_word[{src_x_d1[1:0] ^ 2'h3, 3'b000} +: 8];
        endcase
    end

    wire [15:0] rgb555 = src_x_d1[0] ? pix_word[15:0] : pix_word[31:16];
    wire [7:0]  d16_r  = {rgb555[14:10], rgb555[14:12]};
    wire [7:0]  d16_g  = {rgb555[9:5],   rgb555[9:7]};
    wire [7:0]  d16_b  = {rgb555[4:0],   rgb555[4:2]};

    // Pipeline stage 1 -> 2: CLUT BRAM read + cursor hit test
    reg        de_d2 = 1'b0, hs_d2 = 1'b1, vs_d2 = 1'b1;
    reg [2:0]  depth_d2 = 3'd0;
    reg [7:0]  dir_r_d2 = 8'd0, dir_g_d2 = 8'd0, dir_b_d2 = 8'd0;
    reg        cur_hit_d2 = 1'b0, cur_pix_d2 = 1'b0;

    wire signed [11:0] dx_cur = $signed({2'b00, src_x_d1}) - $signed({cur_x[10], cur_x});
    wire signed [11:0] dy_cur = $signed({2'b00, src_y_d1}) - $signed({cur_y[10], cur_y});
    wire               cur_in = cur_en && de_d1 && (dx_cur >= 12'sd0) && (dx_cur < 12'sd16) &&
                                (dy_cur >= 12'sd0) && (dy_cur < 12'sd16);
    wire [15:0]        cur_m_row = cur_mask[dy_cur[3:0]];
    wire [15:0]        cur_d_row = cur_data[dy_cur[3:0]];
    wire [3:0]         cur_bit   = 4'd15 - dx_cur[3:0];

    always @(posedge pix_clk) begin
        clut_pix_q <= clut_ram[clut_rd_idx];
        de_d2      <= de_d1;
        hs_d2      <= hs_d1;
        vs_d2      <= vs_d1;
        depth_d2   <= depth_d1;
        dir_r_d2   <= (depth_d1 == 3'd4) ? d16_r : pix_word[23:16];
        dir_g_d2   <= (depth_d1 == 3'd4) ? d16_g : pix_word[15:8];
        dir_b_d2   <= (depth_d1 == 3'd4) ? d16_b : pix_word[7:0];
        cur_hit_d2 <= cur_in && cur_m_row[cur_bit];
        cur_pix_d2 <= cur_d_row[cur_bit];
    end

    // Pipeline stage 2 -> output (strictly solid black outside active area / blanked)
    wire [7:0] base_r = (depth_d2 >= 3'd4) ? dir_r_d2 : clut_pix_q[23:16];
    wire [7:0] base_g = (depth_d2 >= 3'd4) ? dir_g_d2 : clut_pix_q[15:8];
    wire [7:0] base_b = (depth_d2 >= 3'd4) ? dir_b_d2 : clut_pix_q[7:0];

    always @(posedge pix_clk or negedge rst_n) begin
        if (!rst_n) begin
            vid_r     <= 8'd0;
            vid_g     <= 8'd0;
            vid_b     <= 8'd0;
            vid_hsync <= 1'b1;
            vid_vsync <= 1'b1;
            vid_de    <= 1'b0;
        end else begin
            vid_hsync <= hs_d2;
            vid_vsync <= vs_d2;
            vid_de    <= de_d2;
            if (!de_d2 || sc_blank) begin
                vid_r <= 8'd0;
                vid_g <= 8'd0;
                vid_b <= 8'd0;
            end else if (cur_hit_d2) begin
                vid_r <= cur_pix_d2 ? 8'h00 : 8'hFF;
                vid_g <= cur_pix_d2 ? 8'h00 : 8'hFF;
                vid_b <= cur_pix_d2 ? 8'h00 : 8'hFF;
            end else begin
                vid_r <= base_r;
                vid_g <= base_g;
                vid_b <= base_b;
            end
        end
    end

endmodule
