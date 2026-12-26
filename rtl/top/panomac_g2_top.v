// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Spartan-6 Board Top-Level (Rev B XC6SLX150-2 / Rev C XC6SLX100-3)
// Dual-Bank 128 MB DDR2, Marvell 88E1119R GMII/MII (eth_rst_n held HIGH!),
// USB3300 ULPI + USB2514 Hub, WM8750BL I2S/I2C, and Dual CH7301C DVI/HDMI.

`timescale 1ns / 1ps

module panomac_g2_top #(
    parameter BOOT_INIT_HEX         = "build/boot_g2.hex",
    parameter integer ETH_MODE      = 0,   // 0=DP83932 SONIC, 1=NuBus Slot $B .ENET
    parameter integer DUAL_HEAD     = 0,
    parameter integer DDR2_CLK_MHZ  = 100, // 100 or 50
    parameter integer HW_MMU        = 1,   // 1=Hardware MC68040 table-walking MMU
    parameter integer HW_FPU        = 1,   // 1=Hardware MC68040 extended-precision FPU
    parameter integer CPU_CORE      = 1    // 0=TG68KdotC_Kernel (25 MHz), 1=Clean-room m68040_core (50 MHz)
) (
    input  wire        osc_clk,     // 125 MHz from Marvell 88E1119R CLK125 (Y13)
    input  wire        button,      // Active-low Pano button
    output wire        led_red,     // Active-high RGB LEDs
    output wire        led_green,
    output wire        led_blue,
    output wire        eth_rst_n,   // Permanently HIGH so Y13 keeps 125 MHz

    output wire        spi_cs_n,
    output wire        spi_clk,
    output wire        spi_mosi,
    input  wire        spi_miso,

    output wire        uart_txd,
    input  wire        uart_rxd,

    // Dual-Bank DDR2 Interface A (64 MB, Bank 3)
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

    // Dual-Bank DDR2 Interface B (64 MB, Bank 1)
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
    inout  wire [1:0]  ddr2b_dqs_n,

    // Display Output (Chrontel CH7301C Common I2C & Primary DVI0 / Micro-HDMI DVI1)
    inout  wire        enc_scl,
    inout  wire        enc_sda,
    inout  wire        vga_scl,
    inout  wire        vga_sda,
    inout  wire        audio_scl,
    inout  wire        audio_sda,
    output wire        audio_bclk,
    output wire        audio_adclrc,
    input  wire        audio_adcdat,
    output wire        audio_daclrc,
    output wire        audio_dacdat,
    output wire        audio_mclk,

    output wire        dvi0_hsync,
    output wire        dvi0_vsync,
    output wire        dvi0_de,
    output wire        dvi0_clk_p,
    output wire        dvi0_clk_n,
    output wire [11:0] dvi0_data,
    output wire        dvi0_reset_n,

    output wire        dvi1_hsync,
    output wire        dvi1_vsync,
    output wire        dvi1_de,
    output wire        dvi1_clk_p,
    output wire [11:0] dvi1_data,
    output wire        dvi1_reset_n,

    // USB Host PHY (SMSC USB3300 ULPI) & 4-Port Hub (SMSC USB2514)
    input  wire        ulpi_clk,
    input  wire        ulpi_dir,
    input  wire        ulpi_nxt,
    output wire        ulpi_stp,
    inout  wire [7:0]  ulpi_data,
    output wire        usb_reset,
    output wire        uhub_reset_n,
    output wire        uhub_clkin,

    // Gigabit GMII/MII Ethernet PHY (Marvell 88E1119R; eth_rst_n held HIGH)
    input  wire        eth_int_n,
    output wire        eth_mdc,
    inout  wire        eth_mdio,
    output wire        eth_gtx_clk,
    input  wire        eth_txc,
    output wire        eth_txen,
    output wire        eth_txer,
    output wire [7:0]  eth_txd,
    input  wire        eth_rxc,
    input  wire        eth_rxdv,
    input  wire        eth_rxer,
    input  wire [7:0]  eth_rxd,
    input  wire        eth_col,
    input  wire        eth_crs
);

    // CRITICAL ERRATA: Hold Marvell 88E1119R hardware reset HIGH so Y13 keeps 125 MHz
    assign eth_rst_n = 1'b1;

    // Keep SMSC USB3300 active-HIGH Pin 9 RESET deasserted so 60 MHz ulpi_clk runs
    assign usb_reset = 1'b0;

    wire clk_125, clk_100, clk_100_90, clk_50, clk_25, clk_25_90, clk_24;
    wire pll_locked, usb_pll_locked, rst_n;

    g2_clock_reset u_g2_clk (
        .osc_125_in     (osc_clk),
        .ext_rst_n      (1'b1),
        .clk_125        (clk_125),
        .clk_100        (clk_100),
        .clk_100_90     (clk_100_90),
        .clk_50         (clk_50),
        .clk_25         (clk_25),
        .clk_25_90      (clk_25_90),
        .clk_24         (clk_24),
        .pll_locked     (pll_locked),
        .usb_pll_locked (usb_pll_locked),
        .rst_n          (rst_n)
    );

    wire [2:0] ddr2_rd_tap;
    wire       mclk_sel_44k1;
    wire       audio_mclk_bufg;
    wire       aud_clk_locked_unused;
    wire       pix_clk, pix_clk_90;
    wire       vid0_prog_busy_unused, vid0_locked_unused;
    wire       dvi1_clk_n_unused;
    wire       usb_rst_n_unused, ulpi_rst_n_unused, soc_eth_rst_n_unused;

    // Exact 24.000 MHz USB2514 hub clock + 60 MHz ULPI PHY clock PLL
`ifdef SIMULATION
    assign uhub_clkin   = clk_24;
    wire   ulpi_clk_60g = ulpi_clk;
    wire   clk_100_rd   = ddr2_rd_tap[2] ? clk_100_90 : clk_100;
`else
    ODDR2 #(.DDR_ALIGNMENT("NONE"), .INIT(1'b0), .SRTYPE("SYNC")) u_oddr_uhub (
        .Q(uhub_clkin), .C0(clk_24), .C1(~clk_24), .CE(1'b1), .D0(1'b1), .D1(1'b0), .R(1'b0), .S(1'b0)
    );

    reg [16:0] ulpi_pll_hold = 17'd0;
    always @(posedge clk_50) begin
        if (!usb_pll_locked)
            ulpi_pll_hold <= 17'd0;
        else if (ulpi_pll_hold != 17'd100000)
            ulpi_pll_hold <= ulpi_pll_hold + 17'd1;
    end
    wire ulpi_pll_rst = (ulpi_pll_hold != 17'd100000);

    wire ulpi_clk_ibuf, ulpi_clk0_raw, ulpi_clk_60g, ulpi_dcm_locked_unused;
    IBUFG u_ibufg_ulpi (.I(ulpi_clk), .O(ulpi_clk_ibuf));
    DCM_SP #(
        .CLKIN_DIVIDE_BY_2     ("FALSE"),
        .CLKIN_PERIOD          (16.666),
        .CLK_FEEDBACK          ("1X"),
        .CLKOUT_PHASE_SHIFT    ("FIXED"),
        .DESKEW_ADJUST         ("SYSTEM_SYNCHRONOUS"),
        .DLL_FREQUENCY_MODE    ("LOW"),
        .DUTY_CYCLE_CORRECTION ("TRUE"),
        .PHASE_SHIFT           (8),
        .STARTUP_WAIT          ("FALSE")
    ) u_dcm_ulpi (
        .CLKIN    (ulpi_clk_ibuf),
        .CLKFB    (ulpi_clk_60g),
        .RST      (ulpi_pll_rst),
        .PSCLK    (1'b0),
        .PSEN     (1'b0),
        .PSINCDEC (1'b0),
        .DSSEN    (1'b0),
        .CLK0     (ulpi_clk0_raw),
        .CLK90    (), .CLK180 (), .CLK270 (),
        .CLK2X    (), .CLK2X180 (), .CLKDV (),
        .CLKFX    (), .CLKFX180 (),
        .LOCKED   (ulpi_dcm_locked_unused),
        .STATUS   (), .PSDONE ()
    );
    BUFG u_bufg_ulpi (.I(ulpi_clk0_raw), .O(ulpi_clk_60g));

    // Spartan-6 IOB PINFEED requires IDDR2 and ODDR2 on shared DQ pads to use the same clock pair.
    wire clk_100_rd = clk_100_90;
`endif

    // Video pixel clock (fixed 25 MHz 640x480 default)
    g2_video_clkgen u_g2_vid0_clk (
        .clk_50     (clk_50),
        .rst_n      (rst_n),
        .clk_25     (clk_25),
        .clk_25_90  (clk_25_90),
        .sel_dyn    (1'b0),
        .prog_req   (1'b0),
        .prog_m     (8'd0),
        .prog_d     (8'd0),
        .prog_busy  (vid0_prog_busy_unused),
        .locked     (vid0_locked_unused),
        .pix_clk    (pix_clk),
        .pix_clk_90 (pix_clk_90)
    );

    // WM8750BL Audio MCLK (12.288 MHz / 11.290 MHz)
    g2_audio_clkgen u_g2_aud_clk (
        .clk_25          (clk_25),
        .rst_n           (rst_n),
        .mclk_sel_44k1   (mclk_sel_44k1),
        .audio_mclk_bufg (audio_mclk_bufg),
        .locked          (aud_clk_locked_unused)
    );

`ifdef SIMULATION
    assign audio_mclk = audio_mclk_bufg;
`else
    ODDR2 #(.DDR_ALIGNMENT("NONE"), .INIT(1'b0), .SRTYPE("SYNC")) u_oddr_mclk (
        .Q(audio_mclk), .C0(audio_mclk_bufg), .C1(~audio_mclk_bufg), .CE(1'b1), .D0(1'b1), .D1(1'b0), .R(1'b0), .S(1'b0)
    );
`endif

    // SoC clock domain: 50 MHz synchronous (1:2 w/ DDR2) for CPU_CORE=1 or DDR2_CLK_MHZ=50
    wire clk_soc = ((DDR2_CLK_MHZ == 50) || (CPU_CORE != 0)) ? clk_50 : clk_25;
    localparam integer SOC_CPU_MHZ = ((DDR2_CLK_MHZ == 50) || (CPU_CORE != 0)) ? 50 : 25;

    // Local 2-FF reset synchronizer on clk_soc to reduce cross-domain fanout at 50 MHz
    (* MAX_FANOUT = 32 *) reg [1:0] rst_soc_sync = 2'b00;
    always @(posedge clk_soc or negedge rst_n) begin
        if (!rst_n)
            rst_soc_sync <= 2'b00;
        else
            rst_soc_sync <= {rst_soc_sync[0], 1'b1};
    end
    wire rst_soc_n = rst_soc_sync[1];

    // Dual-Bank 128 MB DDR2 Controller
    wire        mem_init_done, mem_req, mem_we, mem_burst, mem_rvalid, mem_ready;
    wire [26:2] mem_addr;
    wire [31:0] mem_wdata, mem_wdata1, mem_wdata2, mem_wdata3, mem_rdata, mem_rdata_hi_unused;
    wire [3:0]  mem_wstrb, mem_wstrb1, mem_wstrb2, mem_wstrb3;
    wire        mem_rvalid_wide_unused;

    ddr2_ctrl #(
        .SIM_FAST_INIT (0),
        .MEM_ADDR_W    (27),
        .DDR2_CLK_MHZ  (DDR2_CLK_MHZ)
    ) u_ddr2 (
        .clk_50          (clk_soc),
        .clk_100         (clk_100),
        .clk_100_90      (clk_100_90),
        .clk_100_rd      (clk_100_rd),
        .rst_n           (rst_n),
        .rd_tap          (ddr2_rd_tap),
        .mem_init_done   (mem_init_done),
        .mem_req         (mem_req),
        .mem_we          (mem_we),
        .mem_burst       (mem_burst),
        .mem_stream      (2'b00),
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
        .mem_rdata_hi    (mem_rdata_hi_unused),
        .mem_rvalid      (mem_rvalid),
        .mem_rvalid_wide (mem_rvalid_wide_unused),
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

    // Unused debug outputs
    wire [31:0] dbg_pc_u, dbg_addr_u, dbg_sc_u;
    wire [31:0] dbg_urp_u, dbg_srp_u, dbg_itt0_u, dbg_itt1_u, dbg_dtt0_u, dbg_dtt1_u;
    wire [31:0] dbg_mw_u, dbg_mh_u, dbg_mf_u, dbg_mpf_u, dbg_mpt_u;
    wire [31:0] dbg_fpu_ops_u, dbg_fpu_traps_u, dbg_fpu_fsave_u;
    wire [15:0] dbg_tc_u, dbg_wd_u;
    wire [7:0]  dbg_vr_u, dbg_vg_u, dbg_vb_u, dbg_v1r_u, dbg_v1g_u, dbg_v1b_u;
    wire [2:0]  dbg_ipl_u, dbg_cop_u, dbg_dd_u, dbg_sd_u;
    wire [1:0]  dbg_bs_u;
    wire signed [15:0] dbg_pl_u, dbg_pr_u;
    wire dbg_be_u, dbg_v1_u, dbg_v2_u, dbg_bd_u, dbg_sp_u, dbg_nw_u;
    wire dbg_hs_u, dbg_vs_u, dbg_de_u, dbg_h1_u, dbg_v1s_u, dbg_d1_u, dbg_sv_u;
    wire dbg_st_u, dbg_ud_u, dbg_si_u, dbg_ei_u, dbg_fb_u;

    panomac_g2_soc #(
        .BOOT_INIT_HEX (BOOT_INIT_HEX),
        .SIM_FAST_TICK (0),
        .CPU_CLK_MHZ   (SOC_CPU_MHZ),
        .MEM_ADDR_W    (27),
        .DUAL_HEAD     (DUAL_HEAD),
        .ETH_MODE      (ETH_MODE),
        .HW_MMU        (HW_MMU),
        .HW_FPU        (HW_FPU),
        .CPU_CORE      (CPU_CORE)
    ) u_soc (
        .clk_50              (clk_soc),
        .rst_n               (rst_soc_n),
        .clk_24              (clk_24),
        .rst_n_24            (rst_n),
        .pix_clk             (pix_clk),
        .pix_clk_90          (pix_clk_90),
        .ddr2_init_done      (mem_init_done),
        .ddr2_rd_tap         (ddr2_rd_tap),
        .mem_req             (mem_req),
        .mem_we              (mem_we),
        .mem_burst           (mem_burst),
        .mem_addr            (mem_addr),
        .mem_wdata           (mem_wdata),
        .mem_wdata1          (mem_wdata1),
        .mem_wdata2          (mem_wdata2),
        .mem_wdata3          (mem_wdata3),
        .mem_wstrb           (mem_wstrb),
        .mem_wstrb1          (mem_wstrb1),
        .mem_wstrb2          (mem_wstrb2),
        .mem_wstrb3          (mem_wstrb3),
        .mem_rdata           (mem_rdata),
        .mem_rvalid          (mem_rvalid),
        .mem_ready           (mem_ready),
        .button              (button),
        .led_red             (led_red),
        .led_green           (led_green),
        .led_blue            (led_blue),
        .usb_rst_n           (usb_rst_n_unused),
        .uhub_rst_n          (uhub_reset_n),
        .eth_rst_n           (soc_eth_rst_n_unused),
        .uart_txd            (uart_txd),
        .uart_rxd            (uart_rxd),
        .spi_cs_n            (spi_cs_n),
        .spi_clk             (spi_clk),
        .spi_mosi            (spi_mosi),
        .spi_miso            (spi_miso),
        .audio_mclk_in       (audio_mclk_bufg),
        .mclk_sel_44k1       (mclk_sel_44k1),
        .audio_scl           (audio_scl),
        .audio_sda           (audio_sda),
        .audio_bclk          (audio_bclk),
        .audio_daclrc        (audio_daclrc),
        .audio_dacdat        (audio_dacdat),
        .audio_adclrc        (audio_adclrc),
        .enc_scl             (enc_scl),
        .enc_sda             (enc_sda),
        .vga_scl             (vga_scl),
        .vga_sda             (vga_sda),
        .eth_mdio            (eth_mdio),
        .eth_mdc             (eth_mdc),
        .eth_rxd             (eth_rxd),
        .eth_rxdv            (eth_rxdv),
        .eth_rxc             (eth_rxc),
        .eth_rxer            (eth_rxer),
        .eth_txer            (eth_txer),
        .eth_txc             (eth_txc),
        .eth_txen            (eth_txen),
        .eth_txd             (eth_txd),
        .eth_gtx_clk_in      (clk_125),
        .eth_gtx_clk_out     (eth_gtx_clk),
        .eth_col             (eth_col),
        .eth_crs             (eth_crs),
        .eth_int_n           (eth_int_n),
        .ulpi_clk            (ulpi_clk_60g),
        .ulpi_dir            (ulpi_dir),
        .ulpi_nxt            (ulpi_nxt),
        .ulpi_stp            (ulpi_stp),
        .ulpi_data           (ulpi_data),
        .ulpi_rst_n          (ulpi_rst_n_unused),
        .dvi0_hsync          (dvi0_hsync),
        .dvi0_vsync          (dvi0_vsync),
        .dvi0_de             (dvi0_de),
        .dvi0_clk_p          (dvi0_clk_p),
        .dvi0_clk_n          (dvi0_clk_n),
        .dvi0_data           (dvi0_data),
        .dvi0_reset_n        (dvi0_reset_n),
        .dvi1_hsync          (dvi1_hsync),
        .dvi1_vsync          (dvi1_vsync),
        .dvi1_de             (dvi1_de),
        .dvi1_clk_p          (dvi1_clk_p),
        .dvi1_clk_n          (dvi1_clk_n_unused),
        .dvi1_data           (dvi1_data),
        .dvi1_reset_n        (dvi1_reset_n),
        .mac_addr            (48'h02504D000002),
        .mon_sense_mode      (3'd0),
        .dbg_pc              (dbg_pc_u),
        .dbg_addr            (dbg_addr_u),
        .dbg_busstate        (dbg_bs_u),
        .dbg_berr            (dbg_be_u),
        .dbg_ipl             (dbg_ipl_u),
        .dbg_via1_irq        (dbg_v1_u),
        .dbg_via2_irq        (dbg_v2_u),
        .dbg_boot_done       (dbg_bd_u),
        .dbg_slot_probe      (dbg_sp_u),
        .dbg_sys_scratch     (dbg_sc_u),
        .dbg_tc_040          (dbg_tc_u),
        .dbg_c040_cache_op   (dbg_cop_u),
        .dbg_cpu_wdata       (dbg_wd_u),
        .dbg_cpu_nwr         (dbg_nw_u),
        .dbg_vid_r           (dbg_vr_u),
        .dbg_vid_g           (dbg_vg_u),
        .dbg_vid_b           (dbg_vb_u),
        .dbg_vid_hsync       (dbg_hs_u),
        .dbg_vid_vsync       (dbg_vs_u),
        .dbg_vid_de          (dbg_de_u),
        .dbg_dafb_depth      (dbg_dd_u),
        .dbg_vid1_r          (dbg_v1r_u),
        .dbg_vid1_g          (dbg_v1g_u),
        .dbg_vid1_b          (dbg_v1b_u),
        .dbg_vid1_hsync      (dbg_h1_u),
        .dbg_vid1_vsync      (dbg_v1s_u),
        .dbg_vid1_de         (dbg_d1_u),
        .dbg_sc_depth        (dbg_sd_u),
        .dbg_sc_vbl_irq      (dbg_sv_u),
        .dbg_asc_pcm_l       (dbg_pl_u),
        .dbg_asc_pcm_r       (dbg_pr_u),
        .dbg_asc_sample_tick (dbg_st_u),
        .dbg_usb_dma_busy    (dbg_ud_u),
        .dbg_sonic_irq       (dbg_si_u),
        .dbg_eth_irq         (dbg_ei_u),
        .dbg_fpu_busy        (dbg_fb_u),
        .dbg_fpu_ops         (dbg_fpu_ops_u),
        .dbg_fpu_traps       (dbg_fpu_traps_u),
        .dbg_fpu_fsave       (dbg_fpu_fsave_u),
        .dbg_urp_040         (dbg_urp_u),
        .dbg_srp_040         (dbg_srp_u),
        .dbg_itt0_040        (dbg_itt0_u),
        .dbg_itt1_040        (dbg_itt1_u),
        .dbg_dtt0_040        (dbg_dtt0_u),
        .dbg_dtt1_040        (dbg_dtt1_u),
        .dbg_mmu_walks       (dbg_mw_u),
        .dbg_mmu_atc_hits    (dbg_mh_u),
        .dbg_mmu_faults      (dbg_mf_u),
        .dbg_mmu_pflush      (dbg_mpf_u),
        .dbg_mmu_ptest       (dbg_mpt_u)
    );

endmodule
