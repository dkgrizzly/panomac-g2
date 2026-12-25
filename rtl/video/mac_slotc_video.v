// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Slot $C NuBus Secondary Display Scanout Engine (DUAL_HEAD=1)
// Shares DAFB pix_clk/pix_clk_90 (0 extra BUFGs/DCMs) while maintaining an
// independent 4 MB framebuffer (@0x04E0_0000), CLUT, depth, blank, and VBL IRQ.
// Uses 3x RAMB16 total: 2x 512x32 ping-pong scanline buffers + 1x 256x24 CLUT.

`timescale 1ns / 1ps

module mac_slotc_video #(
    parameter integer MEM_ADDR_W = 27,
    parameter [MEM_ADDR_W-1:0] VRAM_BASE = 27'h4E0_0000
) (
    input  wire                  clk_50,
    input  wire                  rst_n,
    input  wire                  pix_clk,

    // AHB-Lite Slave (Slot $C offsets +0x100..+0x10F, 0 wait states)
    input  wire                  sc_hsel,
    input  wire [1:0]            sc_htrans,
    input  wire                  sc_hwrite,
    input  wire [3:2]            sc_haddr,
    input  wire [31:0]           sc_hwdata,
    input  wire                  sc_hready_in,
    output reg  [31:0]           sc_hrdata,
    output wire                  sc_hreadyout,
    output wire                  sc_hresp,

    // Shared monitor mode (0=640x480, 1/3=512x384 2x -> 1024x768, 2=800x600)
    input  wire [2:0]            mon_sense_mode,
    output wire [2:0]            sc_depth_out,
    output wire                  sc_vbl_irq,

    // 27-bit DDR2 Read-Only BL=4 Burst DMA Master (clk_50)
    output reg                   dma_req,
    output wire                  dma_we,
    output wire                  dma_burst,
    output reg  [MEM_ADDR_W-1:2] dma_addr,
    input  wire [31:0]           dma_rdata,
    input  wire                  dma_rvalid,
    input  wire                  dma_ready,

    // RGB Video Output (pix_clk domain -> DVI1 / CH7301C)
    output reg  [7:0]            vid_r,
    output reg  [7:0]            vid_g,
    output reg  [7:0]            vid_b,
    output reg                   vid_hsync,
    output reg                   vid_vsync,
    output reg                   vid_de
);

    localparam [MEM_ADDR_W-1:2] VRAM_WORD_BASE = VRAM_BASE[MEM_ADDR_W-1:2];

    assign sc_hreadyout = 1'b1;
    assign sc_hresp     = 1'b0;
    assign dma_we       = 1'b0;
    assign dma_burst    = 1'b1;

    wire sc_mode_512 = (mon_sense_mode == 3'd1) || (mon_sense_mode == 3'd3);
    wire sc_mode_800 = (mon_sense_mode == 3'd2);

    // -------------------------------------------------------------------------
    // 1. Slot $C Video Registers (+0x100..+0x10F) & 256x24 CLUT BRAM
    // -------------------------------------------------------------------------
    reg        sc_dph_act  = 1'b0;
    reg        sc_dph_wr   = 1'b0;
    reg [1:0]  sc_dph_addr = 2'd0;
    reg [2:0]  sc_depth    = 3'd0; // 0=1bpp, 1=2bpp, 2=4bpp, 3=8bpp, 4=16bpp
    reg        sc_blank    = 1'b0;
    reg        sc_irq_en   = 1'b0;
    reg        sc_vbl_pend = 1'b0;
    reg [7:0]  sc_clut_idx = 8'd0;

    assign sc_depth_out = sc_depth;
    assign sc_vbl_irq   = sc_irq_en && sc_vbl_pend;

    (* ram_style = "block" *) reg [23:0] clut_ram [0:255];
    reg [23:0] clut_pix_q = 24'hFFFFFF;
    integer cli;
    initial begin
        clut_ram[0] = 24'hFFFFFF;
        for (cli = 1; cli < 256; cli = cli + 1)
            clut_ram[cli] = 24'h000000;
    end

    reg        vblank_pix = 1'b1;
    (* ASYNC_REG = "TRUE" *) reg vbl_s0 = 1'b1, vbl_s1 = 1'b1;
    reg        vbl_s2 = 1'b1;

    always @(*) begin
        case (sc_haddr)
            2'h0:    sc_hrdata = {21'd0, sc_mode_512, sc_mode_800, 1'b1, 3'd0, sc_irq_en, sc_blank, sc_depth};
            2'h1:    sc_hrdata = {30'd0, vbl_s1, sc_vbl_pend};
            2'h2:    sc_hrdata = {24'd0, sc_clut_idx};
            default: sc_hrdata = 32'd0;
        endcase
    end

    wire sc_clut_wr = sc_dph_act && sc_dph_wr && (sc_dph_addr == 2'h3);

    always @(posedge clk_50) begin
        if (sc_clut_wr)
            clut_ram[sc_clut_idx] <= sc_hwdata[23:0];
    end

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            sc_dph_act  <= 1'b0;
            sc_dph_wr   <= 1'b0;
            sc_dph_addr <= 2'd0;
            sc_depth    <= 3'd0;
            sc_blank    <= 1'b0;
            sc_irq_en   <= 1'b0;
            sc_vbl_pend <= 1'b0;
            sc_clut_idx <= 8'd0;
            vbl_s0      <= 1'b1;
            vbl_s1      <= 1'b1;
            vbl_s2      <= 1'b1;
        end else begin
            vbl_s0 <= vblank_pix;
            vbl_s1 <= vbl_s0;
            vbl_s2 <= vbl_s1;
            if (vbl_s1 && !vbl_s2)
                sc_vbl_pend <= 1'b1;

            if (sc_hready_in) begin
                sc_dph_act  <= sc_hsel && sc_htrans[1];
                sc_dph_wr   <= sc_hwrite;
                sc_dph_addr <= sc_haddr;
            end

            if (sc_dph_act && sc_dph_wr) begin
                case (sc_dph_addr)
                    2'h0: begin
                        sc_depth  <= sc_hwdata[2:0];
                        sc_blank  <= sc_hwdata[3];
                        sc_irq_en <= sc_hwdata[4];
                    end
                    2'h1: begin
                        if (sc_hwdata[0])
                            sc_vbl_pend <= 1'b0;
                    end
                    2'h2: sc_clut_idx <= sc_hwdata[7:0];
                    2'h3: sc_clut_idx <= sc_clut_idx + 8'd1;
                    default: ;
                endcase
            end
        end
    end

    // -------------------------------------------------------------------------
    // 2. Ping-Pong Scanline BRAMs (2 x 512x32 = 2x RAMB16)
    // -------------------------------------------------------------------------
    (* ram_style = "block" *) reg [31:0] line_buf0 [0:511];
    (* ram_style = "block" *) reg [31:0] line_buf1 [0:511];
    reg [31:0] line_q0 = 32'd0, line_q1 = 32'd0;

    // -------------------------------------------------------------------------
    // 3. Video Timing Generator (pix_clk domain, matched to DAFB geometry)
    // -------------------------------------------------------------------------
    wire [10:0] h_act    = sc_mode_512 ? 11'd1024 : (sc_mode_800 ? 11'd800  : 11'd640);
    wire [10:0] h_fp     = sc_mode_512 ? 11'd24   : (sc_mode_800 ? 11'd40   : 11'd16);
    wire [10:0] h_sync_w = sc_mode_512 ? 11'd136  : (sc_mode_800 ? 11'd128  : 11'd96);
    wire [10:0] h_tot    = sc_mode_512 ? 11'd1344 : (sc_mode_800 ? 11'd1056 : 11'd800);
    wire [10:0] v_act    = sc_mode_512 ? 11'd768  : (sc_mode_800 ? 11'd600  : 11'd480);
    wire [10:0] v_fp     = sc_mode_512 ? 11'd3    : (sc_mode_800 ? 11'd1    : 11'd10);
    wire [10:0] v_sync_w = sc_mode_512 ? 11'd6    : (sc_mode_800 ? 11'd4    : 11'd2);
    wire [10:0] v_tot    = sc_mode_512 ? 11'd806  : (sc_mode_800 ? 11'd628  : 11'd525);
    wire        hs_pos   = sc_mode_800;
    wire        vs_pos   = sc_mode_800;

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

            if (h_cnt == h_act) begin
                if (v_cnt == v_tot - 11'd1) begin
                    fetch_y_lat   <= 10'd0;
                    fetch_req_tog <= ~fetch_req_tog;
                end else if (v_cnt + 11'd1 < v_act) begin
                    if (!sc_mode_512 || !v_cnt[0]) begin
                        fetch_y_lat   <= sc_mode_512 ? (v_cnt[10:1] + 10'd1) : (v_cnt[9:0] + 10'd1);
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

    // Words per row matching vid_drvr.c & slotC_primary.S strides (multiples of 4 words = 16 B)
    reg [8:0] row_stride_w;
    always @(*) begin
        if (sc_mode_512) begin
            case (sc_depth)
                3'd0:    row_stride_w = 9'd16;  // 64 B
                3'd1:    row_stride_w = 9'd32;  // 128 B
                3'd2:    row_stride_w = 9'd64;  // 256 B
                3'd3:    row_stride_w = 9'd128; // 512 B
                default: row_stride_w = 9'd256; // 1024 B
            endcase
        end else if (sc_mode_800) begin
            case (sc_depth)
                3'd0:    row_stride_w = 9'd28;  // 112 B
                3'd1:    row_stride_w = 9'd52;  // 208 B
                3'd2:    row_stride_w = 9'd100; // 400 B
                3'd3:    row_stride_w = 9'd200; // 800 B
                default: row_stride_w = 9'd400; // 1600 B
            endcase
        end else begin
            case (sc_depth)
                3'd0:    row_stride_w = 9'd20;  // 80 B
                3'd1:    row_stride_w = 9'd40;  // 160 B
                3'd2:    row_stride_w = 9'd80;  // 320 B
                3'd3:    row_stride_w = 9'd160; // 640 B
                default: row_stride_w = 9'd320; // 1280 B
            endcase
        end
    end

    localparam [1:0]
        DMA_IDLE = 2'd0,
        DMA_CALC = 2'd1,
        DMA_REQ  = 2'd2,
        DMA_FILL = 2'd3;

    reg [1:0] dma_st      = DMA_IDLE;
    reg [9:0] dma_y_lat   = 10'd0;
    reg       dma_buf_sel = 1'b0;
    reg [8:0] dma_w_rem   = 9'd0;
    reg [8:0] dma_w_idx   = 9'd0;
    reg [1:0] dma_beat    = 2'd0;
    reg       dma_pend    = 1'b0;
    reg [9:0] dma_pend_y  = 10'd0;

    wire [18:0] line_off_w = dma_y_lat * row_stride_w;

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            dma_st      <= DMA_IDLE;
            dma_req     <= 1'b0;
            dma_addr    <= {(MEM_ADDR_W-2){1'b0}};
            dma_y_lat   <= 10'd0;
            dma_buf_sel <= 1'b0;
            dma_w_rem   <= 9'd0;
            dma_w_idx   <= 9'd0;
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
                    dma_addr  <= VRAM_WORD_BASE + {{(MEM_ADDR_W-21){1'b0}}, line_off_w};
                    dma_w_rem <= row_stride_w;
                    dma_w_idx <= 9'd0;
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
                        dma_w_idx <= dma_w_idx + 9'd1;
                        if (dma_beat == 2'd3) begin
                            if (dma_w_rem <= 9'd4) begin
                                dma_st <= DMA_IDLE;
                            end else begin
                                dma_w_rem <= dma_w_rem - 9'd4;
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

    always @(posedge clk_50) begin
        if (dma_st == DMA_FILL && dma_rvalid) begin
            if (!dma_buf_sel)
                line_buf0[dma_w_idx] <= dma_rdata;
            else
                line_buf1[dma_w_idx] <= dma_rdata;
        end
    end

    // -------------------------------------------------------------------------
    // 5. Pixel Unpacker & CLUT Lookup (pix_clk domain, solid black outside DE)
    // -------------------------------------------------------------------------
    wire       de_raw = (h_cnt < h_act) && (v_cnt < v_act);
    wire       hs_raw = (h_cnt >= h_act + h_fp) && (h_cnt < h_act + h_fp + h_sync_w);
    wire       vs_raw = (v_cnt >= v_act + v_fp) && (v_cnt < v_act + v_fp + v_sync_w);
    wire       hs_pol = hs_pos ? hs_raw : ~hs_raw;
    wire       vs_pol = vs_pos ? vs_raw : ~vs_raw;

    wire [9:0] src_x  = sc_mode_512 ? h_cnt[10:1] : h_cnt[9:0];
    wire [9:0] src_y  = sc_mode_512 ? v_cnt[10:1] : v_cnt[9:0];

    wire [8:0] word_addr_pix =
        (sc_depth == 3'd0) ? {4'd0, src_x[9:5]} :
        (sc_depth == 3'd1) ? {3'd0, src_x[9:4]} :
        (sc_depth == 3'd2) ? {2'd0, src_x[9:3]} :
        (sc_depth == 3'd3) ? {1'd0, src_x[9:2]} :
                             src_x[9:1];

    // Stage 0 -> 1: read scanline BRAM
    reg        de_d1 = 1'b0, hs_d1 = 1'b1, vs_d1 = 1'b1, buf_sel_d1 = 1'b0;
    reg [9:0]  src_x_d1 = 10'd0;
    reg [2:0]  depth_d1 = 3'd0;

    always @(posedge pix_clk) begin
        line_q0    <= line_buf0[word_addr_pix];
        line_q1    <= line_buf1[word_addr_pix];
        de_d1      <= de_raw;
        hs_d1      <= hs_pol;
        vs_d1      <= vs_pol;
        buf_sel_d1 <= src_y[0];
        src_x_d1   <= src_x;
        depth_d1   <= sc_depth;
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

    // Stage 1 -> 2: read CLUT BRAM
    reg        de_d2 = 1'b0, hs_d2 = 1'b1, vs_d2 = 1'b1;
    reg [2:0]  depth_d2 = 3'd0;
    reg [7:0]  d16_r_d2 = 8'd0, d16_g_d2 = 8'd0, d16_b_d2 = 8'd0;

    always @(posedge pix_clk) begin
        clut_pix_q <= clut_ram[clut_rd_idx];
        de_d2      <= de_d1;
        hs_d2      <= hs_d1;
        vs_d2      <= vs_d1;
        depth_d2   <= depth_d1;
        d16_r_d2   <= d16_r;
        d16_g_d2   <= d16_g;
        d16_b_d2   <= d16_b;
    end

    // Stage 2 -> 3: final output register (strictly black outside DE or when blanked)
    wire [7:0] out_r = (depth_d2 >= 3'd4) ? d16_r_d2 : clut_pix_q[23:16];
    wire [7:0] out_g = (depth_d2 >= 3'd4) ? d16_g_d2 : clut_pix_q[15:8];
    wire [7:0] out_b = (depth_d2 >= 3'd4) ? d16_b_d2 : clut_pix_q[7:0];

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
            end else begin
                vid_r <= out_r;
                vid_g <= out_g;
                vid_b <= out_b;
            end
        end
    end

endmodule
