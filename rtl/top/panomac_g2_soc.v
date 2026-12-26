// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Quadra 800 SoC Core (M3)
// Integrates 68040-extended TG68KdotC_Kernel, m68k_bus16_to_32, 64 KB 2-way L1 cache,
// Quadra 800 MMU (128 MB DDR2), VIA1 (porta_strap=0xCF), VIA2, RTC/PRAM, EASC/ASC,
// Q800 I/O stubs (djMEMC, IOSB, SONIC PROM/stub, SCC, ESP, SWIM2),
// Quadra 800 DAFB video + mirrored dual-head CH7301C DVI transmitters,
// Slot $C .PanoQD 2D blitter (27-bit DDR2 + 11-bit L1 snoop coherence),
// Slot $E .PanoUSB ULPI USB 2.0 HS/FS/LS host (27-bit DDR2 BL=4 DMA + L1 coherence),
// 4-master DDR2 arbiter (VID > USB > BLT > CPU), 4 KB Boot ROM, 2 KB Boot SRAM,
// SYS_CTRL ($F001_0000 & $50FF_0000), GPIO/UART, SPI Flash master, and WM8750 I2C.

`timescale 1ns / 1ps

module panomac_g2_soc #(
    parameter BOOT_INIT_HEX         = "build/boot_g2.hex",
    parameter integer SIM_FAST_TICK = 0,
    parameter integer CPU_CLK_MHZ   = 50,
    parameter integer MEM_ADDR_W    = 27,
    parameter integer DUAL_HEAD     = 0,
    parameter integer ETH_MODE      = 0, // 0=SONIC stub, 1=NuBus .ENET
    parameter integer HW_MMU        = 1, // 1=Hardware MC68040 table-walking MMU
    parameter integer HW_FPU        = 1, // 1=Hardware MC68040 extended-precision FPU
    parameter integer CPU_CORE      = 1  // 0=TG68KdotC_Kernel (25 MHz), 1=Clean-room m68040_core (50 MHz)
) (
    input  wire                  clk_50,
    input  wire                  rst_n,
    input  wire                  clk_24,
    input  wire                  rst_n_24,
    input  wire                  pix_clk,
    input  wire                  pix_clk_90,

    // DDR2 Controller Memory Interface (clk_50 domain)
    input  wire                  ddr2_init_done,
    output wire [2:0]            ddr2_rd_tap,
    output wire                  mem_req,
    output wire                  mem_we,
    output wire                  mem_burst,
    output wire [MEM_ADDR_W-1:2] mem_addr,
    output wire [31:0]           mem_wdata,
    output wire [31:0]           mem_wdata1,
    output wire [31:0]           mem_wdata2,
    output wire [31:0]           mem_wdata3,
    output wire [3:0]            mem_wstrb,
    output wire [3:0]            mem_wstrb1,
    output wire [3:0]            mem_wstrb2,
    output wire [3:0]            mem_wstrb3,
    input  wire [31:0]           mem_rdata,
    input  wire                  mem_rvalid,
    input  wire                  mem_ready,

    // Board GPIO, UART, LEDs & Resets
    input  wire                  button,
    output wire                  led_red,
    output wire                  led_green,
    output wire                  led_blue,
    output wire                  usb_rst_n,
    output wire                  uhub_rst_n,
    output wire                  eth_rst_n,
    output wire                  uart_txd,
    input  wire                  uart_rxd,

    // SPI Flash Master
    output wire                  spi_cs_n,
    output wire                  spi_clk,
    output wire                  spi_mosi,
    input  wire                  spi_miso,

    // Audio I2S & I2C (WM8750BL)
    input  wire                  audio_mclk_in,
    output wire                  mclk_sel_44k1,
    inout  wire                  audio_scl,
    inout  wire                  audio_sda,
    output wire                  audio_bclk,
    output wire                  audio_daclrc,
    output wire                  audio_dacdat,
    output wire                  audio_adclrc,

    // Display Encoder & DDC I2C (CH7301C 0x76/0x75 & VGA DDC)
    inout  wire                  enc_scl,
    inout  wire                  enc_sda,
    inout  wire                  vga_scl,
    inout  wire                  vga_sda,

    // Gigabit GMII/MII Ethernet PHY (Marvell 88E1119R; eth_rst_n held HIGH)
    inout  wire                  eth_mdio,
    output wire                  eth_mdc,
    input  wire [7:0]            eth_rxd,
    input  wire                  eth_rxdv,
    input  wire                  eth_rxc,
    input  wire                  eth_rxer,
    output wire                  eth_txer,
    input  wire                  eth_txc,
    output wire                  eth_txen,
    output wire [7:0]            eth_txd,
    input  wire                  eth_gtx_clk_in,
    output wire                  eth_gtx_clk_out,
    input  wire                  eth_col,
    input  wire                  eth_crs,
    input  wire                  eth_int_n,

    // External ULPI USB 2.0 Host PHY (SMSC USB3300 @ 60 MHz, Slot $E)
    input  wire                  ulpi_clk,
    input  wire                  ulpi_dir,
    input  wire                  ulpi_nxt,
    output wire                  ulpi_stp,
    inout  wire [7:0]            ulpi_data,
    output wire                  ulpi_rst_n,
`ifdef VERILATOR
    input  wire [7:0]            sim_ulpi_data_i,
    output wire [7:0]            sim_ulpi_data_o,
    output wire                  sim_ulpi_data_oe,
    input  wire                  sim_audio_scl_i,
    output wire                  sim_audio_scl_oe_n,
    input  wire                  sim_audio_sda_i,
    output wire                  sim_audio_sda_oe_n,
    input  wire                  sim_mdio_i,
    output wire                  sim_mdio_o,
    output wire                  sim_mdio_oe,
    input  wire                  sim_enc_scl_i,
    output wire                  sim_enc_scl_oe_n,
    input  wire                  sim_enc_sda_i,
    output wire                  sim_enc_sda_oe_n,
    input  wire                  sim_vga_scl_i,
    output wire                  sim_vga_scl_oe_n,
    input  wire                  sim_vga_sda_i,
    output wire                  sim_vga_sda_oe_n,
`endif

    // Dual Chrontel CH7301C DVI/HDMI Outputs (mirrored when DUAL_HEAD=0)
    output wire                  dvi0_hsync,
    output wire                  dvi0_vsync,
    output wire                  dvi0_de,
    output wire                  dvi0_clk_p,
    output wire                  dvi0_clk_n,
    output wire [11:0]           dvi0_data,
    output wire                  dvi0_reset_n,

    output wire                  dvi1_hsync,
    output wire                  dvi1_vsync,
    output wire                  dvi1_de,
    output wire                  dvi1_clk_p,
    output wire                  dvi1_clk_n,
    output wire [11:0]           dvi1_data,
    output wire                  dvi1_reset_n,

    // Station MAC address (factory flash or fallback)
    input  wire [47:0]           mac_addr,
    // Monitor sense mode (0=640x480, 1=512x384 2x, 2=800x600, 3=1024x768)
    input  wire [2:0]            mon_sense_mode,

    // Debug / Verilator Observability
    output wire [31:0]           dbg_pc,
    output wire [31:0]           dbg_addr,
    output wire [1:0]            dbg_busstate,
    output wire                  dbg_berr,
    output wire [2:0]            dbg_ipl,
    output wire                  dbg_via1_irq,
    output wire                  dbg_via2_irq,
    output wire                  dbg_boot_done,
    output wire                  dbg_slot_probe,
    output wire [31:0]           dbg_sys_scratch,
    output wire [15:0]           dbg_tc_040,
    output wire [2:0]            dbg_c040_cache_op,
    output wire [15:0]           dbg_cpu_wdata,
    output wire                  dbg_cpu_nwr,
    output wire [7:0]            dbg_vid_r,
    output wire [7:0]            dbg_vid_g,
    output wire [7:0]            dbg_vid_b,
    output wire                  dbg_vid_hsync,
    output wire                  dbg_vid_vsync,
    output wire                  dbg_vid_de,
    output wire [2:0]            dbg_dafb_depth,
    output wire [7:0]            dbg_vid1_r,
    output wire [7:0]            dbg_vid1_g,
    output wire [7:0]            dbg_vid1_b,
    output wire                  dbg_vid1_hsync,
    output wire                  dbg_vid1_vsync,
    output wire                  dbg_vid1_de,
    output wire [2:0]            dbg_sc_depth,
    output wire                  dbg_sc_vbl_irq,
    output wire signed [15:0]    dbg_asc_pcm_l,
    output wire signed [15:0]    dbg_asc_pcm_r,
    output wire                  dbg_asc_sample_tick,
    output wire                  dbg_usb_dma_busy,
    output wire                  dbg_sonic_irq,
    output wire                  dbg_eth_irq,
    output wire                  dbg_fpu_busy,
    output wire [31:0]           dbg_fpu_ops,
    output wire [31:0]           dbg_fpu_traps,
    output wire [31:0]           dbg_fpu_fsave,
    output wire [31:0]           dbg_urp_040,
    output wire [31:0]           dbg_srp_040,
    output wire [31:0]           dbg_itt0_040,
    output wire [31:0]           dbg_itt1_040,
    output wire [31:0]           dbg_dtt0_040,
    output wire [31:0]           dbg_dtt1_040,
    output wire [31:0]           dbg_mmu_walks,
    output wire [31:0]           dbg_mmu_atc_hits,
    output wire [31:0]           dbg_mmu_faults,
    output wire [31:0]           dbg_mmu_pflush,
    output wire [31:0]           dbg_mmu_ptest
);

    // G2 Rev B/C: Marvell 88E1119R CLK125 feeds Y13; NEVER assert eth_rst_n low.
    assign eth_rst_n = 1'b1;

    // -------------------------------------------------------------------------
    // System Control State ($F001_0000 & $50FF_0000)
    // -------------------------------------------------------------------------
    reg        reg_boot_overlay = 1'b1;
    reg        reg_rom_overlay  = 1'b0;
    reg        reg_rom_wp       = 1'b0;
    reg        reg_mmu_32bit    = 1'b1;
    reg        reg_cache_en     = 1'b0;
    reg        reg_flush_pulse  = 1'b0;
    reg [2:0]  reg_rd_tap       = 3'd4;
    reg [5:0]  reg_slot_en      = 6'b000001; // Slot $9 DAFB always active
    reg        reg_pmmu_stub_en = 1'b1;
    reg [31:0] reg_sys_scratch  = 32'd0;
    reg [7:0]  reg_pram_addr      = 8'd0;
    reg [31:0] reg_romdisk_blocks = 32'd0;
    reg [11:0] reg_rd_page        = 12'd0;
    wire       reg_rd_active      = reg_romdisk_blocks[31];
    reg        reg_cold_on_reset  = 1'b0;
    reg        reg_adb_pwr_trig   = 1'b0;
    reg        pram_mmio_we       = 1'b0;
    reg [7:0]  pram_mmio_wdata    = 8'd0;
    reg        pram_clear_dirty   = 1'b0;
    wire [7:0] pram_mmio_rdata;
    wire       pram_dirty;

    // Factory MAC override written by boot_main.c (+0x30/+0x34)
    reg        reg_mac_set        = 1'b0;
    reg [47:0] reg_mac_addr       = 48'h02504D000002;
    wire [47:0] eff_mac_addr      = reg_mac_set ? reg_mac_addr : mac_addr;

    // Open-drain bit-bang I2C for CH7301C (enc_scl/sda) and VGA DDC (vga_scl/sda)
    reg        vga_scl_oe_n       = 1'b1;
    reg        vga_sda_oe_n       = 1'b1;
    reg        enc_scl_oe_n       = 1'b1;
    reg        enc_sda_oe_n       = 1'b1;
    wire       vga_scl_i, vga_sda_i, enc_scl_i, enc_sda_i;
`ifdef VERILATOR
    assign vga_scl          = 1'b0;
    assign vga_sda          = 1'b0;
    assign enc_scl          = 1'b0;
    assign enc_sda          = 1'b0;
    assign vga_scl_i        = sim_vga_scl_i;
    assign vga_sda_i        = sim_vga_sda_i;
    assign enc_scl_i        = sim_enc_scl_i;
    assign enc_sda_i        = sim_enc_sda_i;
    assign sim_vga_scl_oe_n = vga_scl_oe_n;
    assign sim_vga_sda_oe_n = vga_sda_oe_n;
    assign sim_enc_scl_oe_n = enc_scl_oe_n;
    assign sim_enc_sda_oe_n = enc_sda_oe_n;
`elsif SIMULATION
    assign vga_scl   = vga_scl_oe_n ? 1'bz : 1'b0;
    assign vga_sda   = vga_sda_oe_n ? 1'bz : 1'b0;
    assign enc_scl   = enc_scl_oe_n ? 1'bz : 1'b0;
    assign enc_sda   = enc_sda_oe_n ? 1'bz : 1'b0;
    assign vga_scl_i = vga_scl;
    assign vga_sda_i = vga_sda;
    assign enc_scl_i = enc_scl;
    assign enc_sda_i = enc_sda;
`else
    IOBUF u_iobuf_vga_scl (.I(1'b0), .O(vga_scl_i), .T(vga_scl_oe_n), .IO(vga_scl));
    IOBUF u_iobuf_vga_sda (.I(1'b0), .O(vga_sda_i), .T(vga_sda_oe_n), .IO(vga_sda));
    IOBUF u_iobuf_enc_scl (.I(1'b0), .O(enc_scl_i), .T(enc_scl_oe_n), .IO(enc_scl));
    IOBUF u_iobuf_enc_sda (.I(1'b0), .O(enc_sda_i), .T(enc_sda_oe_n), .IO(enc_sda));
`endif
    (* ASYNC_REG = "TRUE" *) reg [1:0] vga_scl_sync = 2'b11, vga_sda_sync = 2'b11;
    (* ASYNC_REG = "TRUE" *) reg [1:0] enc_scl_sync = 2'b11, enc_sda_sync = 2'b11;
    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            vga_scl_sync <= 2'b11; vga_sda_sync <= 2'b11;
            enc_scl_sync <= 2'b11; enc_sda_sync <= 2'b11;
        end else begin
            vga_scl_sync <= {vga_scl_sync[0], vga_scl_i};
            vga_sda_sync <= {vga_sda_sync[0], vga_sda_i};
            enc_scl_sync <= {enc_scl_sync[0], enc_scl_i};
            enc_sda_sync <= {enc_sda_sync[0], enc_sda_i};
        end
    end

    // 1 us free-running timer for USB/RAMDisk polling
    localparam integer US_DIV = (SIM_FAST_TICK != 0) ? 5 : CPU_CLK_MHZ;
    reg [7:0]  us_cnt      = 8'd0;
    reg [31:0] reg_time_us = 32'd0;
    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            us_cnt      <= 8'd0;
            reg_time_us <= 32'd0;
        end else if (us_cnt >= (US_DIV - 1)) begin
            us_cnt      <= 8'd0;
            reg_time_us <= reg_time_us + 32'd1;
        end else begin
            us_cnt <= us_cnt + 8'd1;
        end
    end

    assign ddr2_rd_tap     = reg_rd_tap;
    assign dbg_boot_done   = reg_rom_wp && !reg_boot_overlay;
    assign dbg_sys_scratch = reg_sys_scratch;

    // -------------------------------------------------------------------------
    // CPU Core Selection: 0=TG68KdotC_Kernel (legacy), 1=Clean-room m68040_core
    // -------------------------------------------------------------------------
    wire [31:0] cpu_addr;
    wire [15:0] cpu_wdata;
    wire        cpu_nwr;
    wire        cpu_nuds;
    wire        cpu_nlds;
    wire [1:0]  cpu_busstate;
    wire        cpu_longword;
    wire        cpu_nreset_out;
    wire [2:0]  cpu_fc;
    wire        cpu_clr_berr;
    wire        cpu_skip_fetch;
    wire [31:0] cpu_regin;
    wire [3:0]  cpu_cacr;
    wire [31:0] cpu_vbr;
    wire        cpu_pmmu_op;
    wire [2:0]  c040_cache_op;
    wire [1:0]  c040_cache_scope;
    wire [31:0] c040_cache_addr;
    wire [15:0] tc_040_out;
    wire [31:0] urp_040_out;
    wire [31:0] srp_040_out;
    wire [31:0] itt0_040_out;
    wire [31:0] itt1_040_out;
    wire [31:0] dtt0_040_out;
    wire [31:0] dtt1_040_out;
    wire [2:0]  dfc_out;
    wire [2:0]  c040_mmu_op;
    wire        mmusr_040_we;
    wire [31:0] mmusr_040_in;

    // 68040 Native 32-bit Core Bus (CPU_CORE != 0)
    wire        cpu32_req;
    wire        cpu32_write;
    wire [31:0] cpu32_addr;
    wire [1:0]  cpu32_size;
    wire [3:0]  cpu32_strb;
    wire [31:0] cpu32_wdata;
    wire [2:0]  cpu32_fc;
    wire        cpu32_ack;
    wire [31:0] cpu32_rdata;
    wire        cpu32_berr;
    wire [31:0] cpu32_dbg_pc;

    // 68040 Hardware FPU Coprocessor wires (M5c)
    wire        hw_fpu_active;
    wire        hw_fpu_start;
    wire [15:0] hw_fpu_opcode;
    wire [31:0] hw_fpu_inst_pc;
    wire        hw_fpu_svmode;
    wire [31:0] hw_fpu_reg_rdata;
    wire        hw_fpu_clkena_in;
    wire [15:0] hw_fpu_data_in;
    wire        hw_fpu_berr_in;
    wire        hw_fpu_done;
    wire [31:0] hw_fpu_next_pc;
    wire        hw_fpu_trap_en;
    wire        hw_fpu_trap_fmt2;
    wire [7:0]  hw_fpu_trap_vec;
    wire [31:0] hw_fpu_trap_ea;
    wire [1:0]  hw_fpu_busstate;
    wire [31:0] hw_fpu_bus_addr;
    wire [15:0] hw_fpu_bus_wdata;
    wire        hw_fpu_bus_nuds;
    wire        hw_fpu_bus_nlds;
    wire [3:0]  hw_fpu_reg_ridx;
    wire        hw_fpu_reg_we;
    wire [3:0]  hw_fpu_reg_widx;
    wire [31:0] hw_fpu_reg_wdata;
    wire        hw_fpu_busy;

    wire        cpu_clkena;
    wire [15:0] cpu_rdata_raw;
    wire        cpu_berr;

    // Peripheral 16-bit side (direct for TG68K, via m68k_bus32_to_16 for m68040_core)
    wire        periph_valid;
    wire        periph_write;
    wire [31:0] periph_addr;
    wire        periph_we_hi;
    wire        periph_we_lo;
    wire [15:0] periph_wdata;
    wire        periph_longword;
    wire        periph_ack;
    wire [15:0] periph_rdata;

    wire        via1_irq;
    wire        via2_irq;
    wire        asc_irq;
    wire        usb_irq;
    wire        eth_irq;
    wire        sonic_irq;
    wire        dafb_vbl_irq;
    wire        vid_vblank_50;
    wire [2:0]  dafb_depth;
    wire        power_off;

    // Quadra 800 IPL priority: SONIC = Level 3, VIA2 = Level 2, VIA1 = Level 1
    wire [2:0] cpu_ipl = sonic_irq ? 3'b100 :
                         via2_irq  ? 3'b101 :
                         via1_irq  ? 3'b110 :
                                     3'b111;

    assign dbg_sonic_irq = sonic_irq;
    assign dbg_eth_irq   = eth_irq;

    assign dbg_pc            = (CPU_CORE != 0) ? cpu32_dbg_pc : cpu_addr;
    assign dbg_addr          = cpu_addr;
    assign dbg_busstate      = cpu_busstate;
    assign dbg_berr          = cpu_berr;
    assign dbg_ipl           = cpu_ipl;
    assign dbg_via1_irq      = via1_irq;
    assign dbg_via2_irq      = via2_irq;
    assign dbg_tc_040        = tc_040_out;
    assign dbg_urp_040       = urp_040_out;
    assign dbg_srp_040       = srp_040_out;
    assign dbg_itt0_040      = itt0_040_out;
    assign dbg_itt1_040      = itt1_040_out;
    assign dbg_dtt0_040      = dtt0_040_out;
    assign dbg_dtt1_040      = dtt1_040_out;
    assign dbg_c040_cache_op = c040_cache_op;
    assign dbg_cpu_wdata     = cpu_wdata;
    assign dbg_cpu_nwr       = cpu_nwr;
    assign dbg_dafb_depth    = dafb_depth;

    generate
    if (CPU_CORE == 0) begin : gen_cpu_tg68k
`ifdef SIMULATION
        TG68KdotC_Kernel u_tg68k (
`else
        TG68KdotC_Kernel #(
            .SR_Read       (1),
            .VBR_Stackframe(1),
            .extAddr_Mode  (1),
            .MUL_Mode      (1),
            .DIV_Mode      (1),
            .BitField      (1),
            .BarrelShifter (1),
            .MUL_Hardware  (1)
        ) u_tg68k (
`endif
            .clk              (clk_50),
            .nReset           (rst_n),
            .clkena_in        (cpu_clkena),
            .data_in          (cpu_rdata_raw),
            .IPL              (cpu_ipl),
            .IPL_autovector   (1'b1),
            .berr             (cpu_berr),
            .CPU              (2'b11),
            .pmmu_stub_en     (reg_pmmu_stub_en),
            .cpu_040_en       (1'b1),
            .hw_mmu_en        (HW_MMU != 0),
            .mmusr_040_we     (mmusr_040_we),
            .mmusr_040_in     (mmusr_040_in),
            .hw_fpu_en        (HW_FPU != 0),
            .fpu_done         (hw_fpu_done),
            .fpu_next_pc      (hw_fpu_next_pc),
            .fpu_trap_en      (hw_fpu_trap_en),
            .fpu_trap_fmt2    (hw_fpu_trap_fmt2),
            .fpu_trap_vec     (hw_fpu_trap_vec),
            .fpu_trap_ea      (hw_fpu_trap_ea),
            .fpu_busstate     (hw_fpu_busstate),
            .fpu_bus_addr     (hw_fpu_bus_addr),
            .fpu_bus_wdata    (hw_fpu_bus_wdata),
            .fpu_bus_nuds     (hw_fpu_bus_nuds),
            .fpu_bus_nlds     (hw_fpu_bus_nlds),
            .fpu_reg_ridx     (hw_fpu_reg_ridx),
            .fpu_reg_we       (hw_fpu_reg_we),
            .fpu_reg_widx     (hw_fpu_reg_widx),
            .fpu_reg_wdata    (hw_fpu_reg_wdata),
            .addr_out         (cpu_addr),
            .data_write       (cpu_wdata),
            .nWr              (cpu_nwr),
            .nUDS             (cpu_nuds),
            .nLDS             (cpu_nlds),
            .busstate         (cpu_busstate),
            .longword         (cpu_longword),
            .nResetOut        (cpu_nreset_out),
            .FC               (cpu_fc),
            .clr_berr         (cpu_clr_berr),
            .skipFetch        (cpu_skip_fetch),
            .regin_out        (cpu_regin),
            .CACR_out         (cpu_cacr),
            .VBR_out          (cpu_vbr),
            .pmmu_op          (cpu_pmmu_op),
            .c040_cache_op    (c040_cache_op),
            .c040_cache_scope (c040_cache_scope),
            .c040_cache_addr  (c040_cache_addr),
            .tc_040_out       (tc_040_out),
            .urp_040_out      (urp_040_out),
            .srp_040_out      (srp_040_out),
            .itt0_040_out     (itt0_040_out),
            .itt1_040_out     (itt1_040_out),
            .dtt0_040_out     (dtt0_040_out),
            .dtt1_040_out     (dtt1_040_out),
            .dfc_out          (dfc_out),
            .c040_mmu_op      (c040_mmu_op),
            .fpu_active       (hw_fpu_active),
            .fpu_start        (hw_fpu_start),
            .fpu_opcode       (hw_fpu_opcode),
            .fpu_inst_pc      (hw_fpu_inst_pc),
            .fpu_svmode       (hw_fpu_svmode),
            .fpu_reg_rdata    (hw_fpu_reg_rdata)
        );
        assign hw_fpu_clkena_in = cpu_clkena;
        assign hw_fpu_data_in   = cpu_rdata_raw;
        assign hw_fpu_berr_in   = cpu_berr;
        assign cpu32_req        = 1'b0;
        assign cpu32_write      = 1'b0;
        assign cpu32_addr       = 32'd0;
        assign cpu32_size       = 2'd0;
        assign cpu32_strb       = 4'd0;
        assign cpu32_wdata      = 32'd0;
        assign cpu32_fc         = 3'd0;
        assign cpu32_dbg_pc     = 32'd0;
    end else begin : gen_cpu_m68040
        m68040_core u_cpu (
            .clk              (clk_50),
            .nReset           (rst_n),
            .bus_req          (cpu32_req),
            .bus_write        (cpu32_write),
            .bus_addr         (cpu32_addr),
            .bus_size         (cpu32_size),
            .bus_strb         (cpu32_strb),
            .bus_wdata        (cpu32_wdata),
            .bus_fc           (cpu32_fc),
            .bus_ack          (cpu32_ack),
            .bus_rdata        (cpu32_rdata),
            .bus_berr         (cpu32_berr),
            .IPL              (cpu_ipl),
            .nResetOut        (cpu_nreset_out),
            .pmmu_stub_en     (reg_pmmu_stub_en),
            .pmmu_op          (cpu_pmmu_op),
            .CACR_out         (cpu_cacr),
            .VBR_out          (cpu_vbr),
            .dbg_pc           (cpu32_dbg_pc),
            .c040_cache_op    (c040_cache_op),
            .c040_cache_scope (c040_cache_scope),
            .c040_cache_addr  (c040_cache_addr),
            .hw_mmu_en        (HW_MMU != 0),
            .tc_040_out       (tc_040_out),
            .urp_040_out      (urp_040_out),
            .srp_040_out      (srp_040_out),
            .itt0_040_out     (itt0_040_out),
            .itt1_040_out     (itt1_040_out),
            .dtt0_040_out     (dtt0_040_out),
            .dtt1_040_out     (dtt1_040_out),
            .dfc_out          (dfc_out),
            .c040_mmu_op      (c040_mmu_op),
            .mmusr_040_we     (mmusr_040_we),
            .mmusr_040_in     (mmusr_040_in),
            .hw_fpu_en        (HW_FPU != 0),
            .fpu_active       (hw_fpu_active),
            .fpu_start        (hw_fpu_start),
            .fpu_opcode       (hw_fpu_opcode),
            .fpu_inst_pc      (hw_fpu_inst_pc),
            .fpu_svmode       (hw_fpu_svmode),
            .fpu_clkena_out   (hw_fpu_clkena_in),
            .fpu_data_out     (hw_fpu_data_in),
            .fpu_berr_out     (hw_fpu_berr_in),
            .fpu_done         (hw_fpu_done),
            .fpu_next_pc      (hw_fpu_next_pc),
            .fpu_trap_en      (hw_fpu_trap_en),
            .fpu_trap_fmt2    (hw_fpu_trap_fmt2),
            .fpu_trap_vec     (hw_fpu_trap_vec),
            .fpu_trap_ea      (hw_fpu_trap_ea),
            .fpu_busstate     (hw_fpu_busstate),
            .fpu_bus_addr     (hw_fpu_bus_addr),
            .fpu_bus_wdata    (hw_fpu_bus_wdata),
            .fpu_bus_nuds     (hw_fpu_bus_nuds),
            .fpu_bus_nlds     (hw_fpu_bus_nlds),
            .fpu_reg_ridx     (hw_fpu_reg_ridx),
            .fpu_reg_rdata    (hw_fpu_reg_rdata),
            .fpu_reg_we       (hw_fpu_reg_we),
            .fpu_reg_widx     (hw_fpu_reg_widx),
            .fpu_reg_wdata    (hw_fpu_reg_wdata)
        );
        assign cpu_addr       = cpu32_addr;
        assign cpu_wdata      = (cpu32_strb[3:2] != 2'b00) ? cpu32_wdata[31:16] : cpu32_wdata[15:0];
        assign cpu_nwr        = ~cpu32_write;
        assign cpu_nuds       = (cpu32_strb[3:2] != 2'b00) ? ~cpu32_strb[3] : ~cpu32_strb[1];
        assign cpu_nlds       = (cpu32_strb[3:2] != 2'b00) ? ~cpu32_strb[2] : ~cpu32_strb[0];
        assign cpu_busstate   = cpu32_req ? (cpu32_write ? 2'b11 : ((cpu32_fc == 3'b010 || cpu32_fc == 3'b110) ? 2'b00 : 2'b10)) : 2'b01;
        assign cpu_longword   = (cpu32_size == 2'b10);
        assign cpu_fc         = cpu32_fc;
        assign cpu_clr_berr   = 1'b0;
        assign cpu_skip_fetch = 1'b0;
        assign cpu_regin      = 32'd0;
    end
    endgenerate

    // -------------------------------------------------------------------------
    // Hardware MC68040 IEEE-754 Extended-Precision FPU (M5c)
    // -------------------------------------------------------------------------
    mac_fpu68040 u_hw_fpu (
        .clk           (clk_50),
        .rst_n         (rst_n),
        .hw_fpu_en     (HW_FPU != 0),
        .fpu_active    (hw_fpu_active),
        .fpu_start     (hw_fpu_start),
        .fpu_opcode    (hw_fpu_opcode),
        .fpu_inst_pc   (hw_fpu_inst_pc),
        .fpu_svmode    (hw_fpu_svmode),
        .fpu_done      (hw_fpu_done),
        .fpu_next_pc   (hw_fpu_next_pc),
        .fpu_trap_en   (hw_fpu_trap_en),
        .fpu_trap_fmt2 (hw_fpu_trap_fmt2),
        .fpu_trap_vec  (hw_fpu_trap_vec),
        .fpu_trap_ea   (hw_fpu_trap_ea),
        .clkena_in     (hw_fpu_clkena_in),
        .data_in       (hw_fpu_data_in),
        .berr          (hw_fpu_berr_in),
        .fpu_busstate  (hw_fpu_busstate),
        .fpu_bus_addr  (hw_fpu_bus_addr),
        .fpu_bus_wdata (hw_fpu_bus_wdata),
        .fpu_bus_nuds  (hw_fpu_bus_nuds),
        .fpu_bus_nlds  (hw_fpu_bus_nlds),
        .fpu_reg_ridx  (hw_fpu_reg_ridx),
        .fpu_reg_rdata (hw_fpu_reg_rdata),
        .fpu_reg_we    (hw_fpu_reg_we),
        .fpu_reg_widx  (hw_fpu_reg_widx),
        .fpu_reg_wdata (hw_fpu_reg_wdata),
        .dbg_fpu_busy  (hw_fpu_busy),
        .dbg_fpu_ops   (dbg_fpu_ops),
        .dbg_fpu_traps (dbg_fpu_traps),
        .dbg_fpu_fsave (dbg_fpu_fsave)
    );

    wire is_iack    = (cpu_fc == 3'b111);
    wire bus_idle   = (cpu_busstate == 2'b01) || ((cpu_busstate == 2'b00) && cpu_skip_fetch) || is_iack;
    wire bus_active = !bus_idle;
    wire is_write   = (cpu_busstate == 2'b11);
    wire we_hi      = is_write && !cpu_nuds;
    wire we_lo      = is_write && !cpu_nlds;

    // PanoMac custom board-control & 32 KB paged-RAMDisk window ($50FF_xxxx in 32-bit,
    // $00FF_xxxx in 24-bit) lies outside Apple's unpatched Quadra 800 ROM MMU tables,
    // so bypass hardware MMU translation (translating $00FF_xxxx -> $50FF_xxxx, CI).
    wire pano_mmio_32     = (cpu_addr[31:16] == 16'h50FF);
    wire pano_mmio_24     = !reg_boot_overlay && !reg_mmu_32bit && (cpu_addr[31:16] == 16'h00FF);
    wire pano_mmio_bypass = (HW_MMU != 0) && tc_040_out[15] && (pano_mmio_32 || pano_mmio_24);

    // -------------------------------------------------------------------------
    // Hardware MC68040 Table-Walking MMU (M5b)
    // -------------------------------------------------------------------------
    wire [31:0] mmu_phys_addr;
    wire        mmu_ready_raw;
    wire        mmu_busy;
    wire        mmu_fault_raw;
    wire        mmu_ci_raw;
    wire        mmu_walk_req;
    wire        mmu_walk_we;
    wire [31:2] mmu_walk_addr;
    wire [31:0] mmu_walk_wdata;
    wire        mmu_walk_berr = mmu_walk_req && (mmu_walk_addr[31:26] != 6'd0);
    wire        mmu_walk_ack;
    wire [31:0] l1_rdata;

    mac_mmu68040 u_hw_mmu (
        .clk              (clk_50),
        .rst_n            (rst_n),
        .hw_mmu_en        (HW_MMU != 0),
        .tc               (tc_040_out),
        .urp              (urp_040_out),
        .srp              (srp_040_out),
        .itt0             (itt0_040_out),
        .itt1             (itt1_040_out),
        .dtt0             (dtt0_040_out),
        .dtt1             (dtt1_040_out),
        .dfc              (dfc_out),
        .mmu_op           (c040_mmu_op),
        .mmu_op_addr      (c040_cache_addr),
        .req_valid        (bus_active && !pano_mmio_bypass),
        .req_write        (is_write),
        .req_addr         (cpu_addr),
        .req_fc           (cpu_fc),
        .cpu_clkena       ((CPU_CORE != 0) ? (cpu32_ack || cpu32_berr) : cpu_clkena),
        .phys_addr        (mmu_phys_addr),
        .mmu_ready        (mmu_ready_raw),
        .mmu_busy         (mmu_busy),
        .mmu_fault        (mmu_fault_raw),
        .mmu_ci           (mmu_ci_raw),
        .mmusr_we         (mmusr_040_we),
        .mmusr_out        (mmusr_040_in),
        .walk_req         (mmu_walk_req),
        .walk_we          (mmu_walk_we),
        .walk_addr        (mmu_walk_addr),
        .walk_wdata       (mmu_walk_wdata),
        .walk_ack         (mmu_walk_ack),
        .walk_rdata       (l1_rdata),
        .walk_berr        (mmu_walk_berr),
        .dbg_mmu_walks    (dbg_mmu_walks),
        .dbg_mmu_atc_hits (dbg_mmu_atc_hits),
        .dbg_mmu_faults   (dbg_mmu_faults),
        .dbg_mmu_pflush   (dbg_mmu_pflush),
        .dbg_mmu_ptest    (dbg_mmu_ptest)
    );

    wire [31:0] phys_addr = pano_mmio_bypass ? {16'h50FF, cpu_addr[15:0]} : mmu_phys_addr;
    wire        mmu_ready = pano_mmio_bypass ? 1'b1 : mmu_ready_raw;
    wire        mmu_fault = pano_mmio_bypass ? 1'b0 : mmu_fault_raw;
    wire        mmu_ci    = pano_mmio_bypass ? 1'b1 : mmu_ci_raw;

    wire bus_active_phys = bus_active && mmu_ready && !mmu_fault;

    // -------------------------------------------------------------------------
    // Quadra 800 MMU Decoder (128 MB DDR2)
    // -------------------------------------------------------------------------
    wire                  sel_boot_rom;
    wire                  sel_boot_sram;
    wire                  sel_sys_ctrl;
    wire                  sel_gpio_uart;
    wire                  sel_spi;
    wire                  sel_clk_i2c;
    wire                  sel_ddr2;
    wire [MEM_ADDR_W-1:0] ddr2_addr;
    wire                  ddr2_cacheable;
    wire                  ddr2_is_wp;
    wire                  sel_via1;
    wire                  sel_via2;
    wire                  sel_eth_prom;
    wire                  sel_sonic;
    wire                  sel_scc;
    wire                  sel_djmemc;
    wire                  sel_esp;
    wire                  sel_asc;
    wire                  sel_iosb;
    wire                  sel_swim2;
    wire                  sel_dafb;
    wire                  sel_board_ctrl;
    wire                  sel_mach_id;
    wire                  sel_openbus;
    wire                  sel_slotB_enet;
    wire                  sel_slotC_mmio;
    wire                  sel_slotD_fpu;
    wire                  sel_slotE_usb;
    wire                  sel_berr;

    assign dbg_slot_probe = bus_active_phys && (
        ((HW_MMU != 0) || reg_mmu_32bit || reg_boot_overlay || !tc_040_out[15])
            ? ((phys_addr[31:24] >= 8'hF9) && (phys_addr[31:24] <= 8'hFE))
            : ((phys_addr[23:20] >= 4'h9) && (phys_addr[23:20] <= 4'hE))
    );

    mac_q800_mmu #(
        .MEM_ADDR_W (MEM_ADDR_W),
        .DUAL_HEAD  (DUAL_HEAD)
    ) u_mmu (
        .cpu_addr       (phys_addr),
        .cpu_fc         (cpu_fc),
        .boot_overlay   (reg_boot_overlay),
        .rom_overlay    (reg_rom_overlay),
        .rom_wp         (reg_rom_wp),
        .cache_en       (reg_cache_en),
        .mmu_en         ((HW_MMU != 0) ? 1'b0 : tc_040_out[15]),
        .mmu_32bit      (reg_mmu_32bit),
        .slot_en        (reg_slot_en),
        .rd_page        (reg_rd_page),
        .rd_active      (reg_rd_active),
        .sel_boot_rom   (sel_boot_rom),
        .sel_boot_sram  (sel_boot_sram),
        .sel_sys_ctrl   (sel_sys_ctrl),
        .sel_gpio_uart  (sel_gpio_uart),
        .sel_spi        (sel_spi),
        .sel_clk_i2c    (sel_clk_i2c),
        .sel_ddr2       (sel_ddr2),
        .ddr2_addr      (ddr2_addr),
        .ddr2_cacheable (ddr2_cacheable),
        .ddr2_is_wp     (ddr2_is_wp),
        .sel_via1       (sel_via1),
        .sel_via2       (sel_via2),
        .sel_eth_prom   (sel_eth_prom),
        .sel_sonic      (sel_sonic),
        .sel_scc        (sel_scc),
        .sel_djmemc     (sel_djmemc),
        .sel_esp        (sel_esp),
        .sel_asc        (sel_asc),
        .sel_iosb       (sel_iosb),
        .sel_swim2      (sel_swim2),
        .sel_dafb       (sel_dafb),
        .sel_board_ctrl (sel_board_ctrl),
        .sel_mach_id    (sel_mach_id),
        .sel_openbus    (sel_openbus),
        .sel_slotB_enet (sel_slotB_enet),
        .sel_slotC_mmio (sel_slotC_mmio),
        .sel_slotD_fpu  (sel_slotD_fpu),
        .sel_slotE_usb  (sel_slotE_usb),
        .sel_berr       (sel_berr)
    );

    // -------------------------------------------------------------------------
    // 4 KB Internal Boot ROM BRAM ($F000_0000 - $F000_0FFF)
    // -------------------------------------------------------------------------
    (* ram_style = "block" *) reg [31:0] boot_rom [0:1023];
    initial begin
        $readmemh(BOOT_INIT_HEX, boot_rom);
    end

    reg [31:0] boot_rom_word    = 32'd0;
    reg        boot_rom_half    = 1'b0;
    reg        boot_rom_pending = 1'b0;

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            boot_rom_pending <= 1'b0;
            boot_rom_half    <= 1'b0;
            boot_rom_word    <= 32'd0;
        end else if (boot_rom_pending) begin
            boot_rom_pending <= 1'b0;
        end else if (periph_valid && sel_boot_rom) begin
            boot_rom_word    <= boot_rom[periph_addr[11:2]];
            boot_rom_half    <= periph_addr[1];
            boot_rom_pending <= 1'b1;
        end
    end

    wire        boot_rom_ack   = boot_rom_pending;
    wire [15:0] boot_rom_rdata = boot_rom_half ? boot_rom_word[15:0] : boot_rom_word[31:16];

    // -------------------------------------------------------------------------
    // 2 KB Internal Boot Scratchpad SRAM ($F000_2000 - $F000_27FF)
    // -------------------------------------------------------------------------
    (* ram_style = "block" *) reg [7:0] boot_sram_hi [0:1023];
    (* ram_style = "block" *) reg [7:0] boot_sram_lo [0:1023];
    reg [7:0] boot_sram_rdata_hi = 8'd0;
    reg [7:0] boot_sram_rdata_lo = 8'd0;
    reg       boot_sram_pending  = 1'b0;

    wire boot_sram_go = periph_valid && sel_boot_sram && !boot_sram_pending;

    always @(posedge clk_50) begin
        if (boot_sram_go) begin
            if (periph_we_hi)
                boot_sram_hi[periph_addr[10:1]] <= periph_wdata[15:8];
            boot_sram_rdata_hi <= boot_sram_hi[periph_addr[10:1]];
        end
    end

    always @(posedge clk_50) begin
        if (boot_sram_go) begin
            if (periph_we_lo)
                boot_sram_lo[periph_addr[10:1]] <= periph_wdata[7:0];
            boot_sram_rdata_lo <= boot_sram_lo[periph_addr[10:1]];
        end
    end

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n)
            boot_sram_pending <= 1'b0;
        else if (boot_sram_pending)
            boot_sram_pending <= 1'b0;
        else if (boot_sram_go)
            boot_sram_pending <= 1'b1;
    end

    wire        boot_sram_ack   = boot_sram_pending;
    wire [15:0] boot_sram_rdata = {boot_sram_rdata_hi, boot_sram_rdata_lo};

    // -------------------------------------------------------------------------
    // Native 32-bit 64 KB 2-Way L1 Cache + 16->32 Adapter + 3-Master DDR2 Arbiter
    // -------------------------------------------------------------------------
    wire                  l1_valid;
    wire                  l1_write;
    wire [MEM_ADDR_W-1:2] l1_addr;
    wire [3:0]            l1_wstrb;
    wire [31:0]           l1_wdata;
    wire                  l1_is_wp;
    wire                  l1_ack;
    wire                  ddr2_cpu_ack;
    wire [15:0]           ddr2_cpu_rdata;

    wire                  cpu_mem_req, cpu_mem_we, cpu_mem_burst;
    wire [MEM_ADDR_W-1:2] cpu_mem_addr;
    wire [31:0]           cpu_mem_wdata, cpu_mem_wdata1, cpu_mem_wdata2, cpu_mem_wdata3;
    wire [3:0]            cpu_mem_wstrb, cpu_mem_wstrb1, cpu_mem_wstrb2, cpu_mem_wstrb3;
    wire                  cpu_mem_rvalid, cpu_mem_ready;

    wire                  vid_dma_req, vid_dma_we, vid_dma_burst;
    wire [MEM_ADDR_W-1:2] vid_dma_addr;
    wire                  vid_dma_rvalid, vid_dma_ready;

    wire                  vid1_dma_req, vid1_dma_we, vid1_dma_burst;
    wire [MEM_ADDR_W-1:2] vid1_dma_addr;
    wire                  vid1_dma_rvalid, vid1_dma_ready;

    wire                  blt_dma_req, blt_dma_we, blt_dma_burst;
    wire [MEM_ADDR_W-1:2] blt_dma_addr;
    wire [31:0]           blt_dma_wdata0, blt_dma_wdata1, blt_dma_wdata2, blt_dma_wdata3;
    wire [3:0]            blt_dma_wstrb0, blt_dma_wstrb1, blt_dma_wstrb2, blt_dma_wstrb3;
    wire                  blt_dma_rvalid, blt_dma_ready;

    wire                  blt_wcb_drain_req;
    wire                  blt_inv_valid;
    wire [10:0]           blt_inv_index;

    wire                  usb_dma_req, usb_dma_we, usb_dma_burst;
    wire [MEM_ADDR_W-1:2] usb_dma_addr;
    wire [31:0]           usb_dma_wdata0, usb_dma_wdata1, usb_dma_wdata2, usb_dma_wdata3;
    wire [3:0]            usb_dma_wstrb0, usb_dma_wstrb1, usb_dma_wstrb2, usb_dma_wstrb3;
    wire                  usb_dma_rvalid, usb_dma_ready;

    wire                  usb_wcb_drain_req;
    wire                  usb_inv_valid;
    wire [10:0]           usb_inv_index;

    wire                  eth_dma_req, eth_dma_we, eth_dma_burst;
    wire [MEM_ADDR_W-1:2] eth_dma_addr;
    wire [31:0]           eth_dma_wdata0, eth_dma_wdata1, eth_dma_wdata2, eth_dma_wdata3;
    wire [3:0]            eth_dma_wstrb0, eth_dma_wstrb1, eth_dma_wstrb2, eth_dma_wstrb3;
    wire                  eth_dma_rvalid, eth_dma_ready, eth_dma_ack, eth_dma_done;
    wire                  eth_wcb_drain_req;
    wire                  eth_inv_valid;
    wire [10:0]           eth_inv_index;

    assign dbg_usb_dma_busy = usb_dma_req || usb_dma_rvalid;

    wire c040_cpush = c040_cache_op[2] && c040_cache_op[1];
    wire c040_cinvl = c040_cache_op[2] && !c040_cache_op[1] && (c040_cache_scope == 2'b01);
    wire c040_cinva = c040_cache_op[2] && !c040_cache_op[1] && c040_cache_scope[1];

    wire        l1_snoop_inv_valid = usb_inv_valid || eth_inv_valid || blt_inv_valid || c040_cinvl;
    wire [10:0] l1_snoop_inv_index = usb_inv_valid ? usb_inv_index :
                                     eth_inv_valid ? eth_inv_index :
                                     blt_inv_valid ? blt_inv_index : c040_cache_addr[14:4];

    wire cache_flushing;
    wire wcb_busy;
    wire snoop_inv_busy;

    wire                  l1_walk_sel     = mmu_walk_req && !mmu_walk_berr;
    wire                  l1_mux_valid    = l1_walk_sel ? 1'b1 : l1_valid;
    wire                  l1_mux_write    = l1_walk_sel ? mmu_walk_we : l1_write;
    wire [MEM_ADDR_W-1:2] l1_mux_addr     = l1_walk_sel ? mmu_walk_addr[MEM_ADDR_W-1:2] : l1_addr;
    wire [3:0]            l1_mux_wstrb    = l1_walk_sel ? (mmu_walk_we ? 4'hF : 4'h0) : l1_wstrb;
    wire [31:0]           l1_mux_wdata    = l1_walk_sel ? mmu_walk_wdata : l1_wdata;
    wire                  l1_mux_is_wp    = l1_walk_sel ? 1'b0 : l1_is_wp;
    wire                  l1_mux_cache_en = l1_walk_sel ? reg_cache_en : (ddr2_cacheable && !mmu_ci);
    assign mmu_walk_ack = l1_walk_sel && l1_ack;

    wire ddr2_cpu32_ack;
    wire p32_ack;
    wire [31:0] p32_rdata;

    generate
    if (CPU_CORE == 0) begin : gen_bus_tg68k
        m68k_bus16_to_32 #(
            .MEM_ADDR_W (MEM_ADDR_W)
        ) u_bus16_to_32 (
            .cpu_valid (bus_active_phys && sel_ddr2 && !mmu_walk_req),
            .cpu_write (is_write),
            .cpu_addr  (ddr2_addr[MEM_ADDR_W-1:1]),
            .cpu_uds_n (cpu_nuds),
            .cpu_lds_n (cpu_nlds),
            .cpu_wdata (cpu_wdata),
            .cpu_is_wp (ddr2_is_wp),
            .cpu_ack   (ddr2_cpu_ack),
            .cpu_rdata (ddr2_cpu_rdata),
            .l1_valid  (l1_valid),
            .l1_write  (l1_write),
            .l1_addr   (l1_addr),
            .l1_wstrb  (l1_wstrb),
            .l1_wdata  (l1_wdata),
            .l1_is_wp  (l1_is_wp),
            .l1_ack    (l1_ack && !l1_walk_sel),
            .l1_rdata  (l1_rdata)
        );
        assign periph_valid    = bus_active_phys;
        assign periph_write    = is_write;
        assign periph_addr     = phys_addr;
        assign periph_we_hi    = we_hi;
        assign periph_we_lo    = we_lo;
        assign periph_wdata    = cpu_wdata;
        assign periph_longword = cpu_longword;
        assign ddr2_cpu32_ack  = 1'b0;
        assign p32_ack         = 1'b0;
        assign p32_rdata       = 32'd0;
    end else begin : gen_bus_m68040
        // Direct native 32-bit L1 cache connection (bypasses m68k_bus16_to_32)
        assign l1_valid       = bus_active_phys && sel_ddr2 && !mmu_walk_req;
        assign l1_write       = cpu32_write;
        assign l1_addr        = ddr2_addr[MEM_ADDR_W-1:2];
        assign l1_wstrb       = cpu32_write ? cpu32_strb : 4'b0000;
        assign l1_wdata       = cpu32_wdata;
        assign l1_is_wp       = ddr2_is_wp;
        assign ddr2_cpu32_ack = l1_ack && !l1_walk_sel;
        assign ddr2_cpu_ack   = 1'b0;
        assign ddr2_cpu_rdata = 16'd0;

        wire p16_valid_w, p16_write_w, p16_nuds_w, p16_nlds_w;
        wire [31:0] p16_addr_w;
        wire [15:0] p16_wdata_w;
        m68k_bus32_to_16 u_bus32_to_16 (
            .clk       (clk_50),
            .rst_n     (rst_n),
            .req_valid (bus_active_phys && !sel_ddr2 && !sel_fault),
            .req_write (cpu32_write),
            .req_addr  (phys_addr),
            .req_strb  (cpu32_strb),
            .req_wdata (cpu32_wdata),
            .req_ack   (p32_ack),
            .req_rdata (p32_rdata),
            .p16_valid (p16_valid_w),
            .p16_write (p16_write_w),
            .p16_addr  (p16_addr_w),
            .p16_nuds  (p16_nuds_w),
            .p16_nlds  (p16_nlds_w),
            .p16_wdata (p16_wdata_w),
            .p16_ack   (periph_ack),
            .p16_rdata (periph_rdata)
        );
        assign periph_valid    = p16_valid_w;
        assign periph_write    = p16_write_w;
        assign periph_addr     = p16_addr_w;
        assign periph_we_hi    = p16_write_w && !p16_nuds_w;
        assign periph_we_lo    = p16_write_w && !p16_nlds_w;
        assign periph_wdata    = p16_wdata_w;
        assign periph_longword = 1'b0;
    end
    endgenerate

    mac_l1_cache #(
        .MEM_ADDR_W (MEM_ADDR_W)
    ) u_l1_cache (
        .clk             (clk_50),
        .rst_n           (rst_n),
        .cache_en        (l1_mux_cache_en),
        .flush_req       (reg_flush_pulse || c040_cinva),
        .flushing        (cache_flushing),
        .wcb_drain_req   (c040_cpush || usb_wcb_drain_req || eth_wcb_drain_req || blt_wcb_drain_req),
        .wcb_busy        (wcb_busy),
        .snoop_inv_valid (l1_snoop_inv_valid),
        .snoop_inv_index (l1_snoop_inv_index),
        .snoop_inv_busy  (snoop_inv_busy),
        .req_valid       (l1_mux_valid),
        .req_write       (l1_mux_write),
        .req_addr        (l1_mux_addr),
        .req_wstrb       (l1_mux_wstrb),
        .req_wdata       (l1_mux_wdata),
        .req_is_wp       (l1_mux_is_wp),
        .req_ack         (l1_ack),
        .req_rdata       (l1_rdata),
        .mem_req         (cpu_mem_req),
        .mem_we          (cpu_mem_we),
        .mem_burst       (cpu_mem_burst),
        .mem_addr        (cpu_mem_addr),
        .mem_wdata       (cpu_mem_wdata),
        .mem_wdata1      (cpu_mem_wdata1),
        .mem_wdata2      (cpu_mem_wdata2),
        .mem_wdata3      (cpu_mem_wdata3),
        .mem_wstrb       (cpu_mem_wstrb),
        .mem_wstrb1      (cpu_mem_wstrb1),
        .mem_wstrb2      (cpu_mem_wstrb2),
        .mem_wstrb3      (cpu_mem_wstrb3),
        .mem_rdata       (mem_rdata),
        .mem_rvalid      (cpu_mem_rvalid),
        .mem_ready       (cpu_mem_ready)
    );

    // 6-Master DDR2 Arbiter: OWN_VID > OWN_VID1 > OWN_USB > OWN_ETH > OWN_BLT > OWN_CPU
    localparam [1:0]
        ARB_IDLE = 2'd0,
        ARB_HOLD = 2'd1,
        ARB_WAIT = 2'd2;

    localparam [2:0]
        OWN_CPU  = 3'd0,
        OWN_BLT  = 3'd1,
        OWN_ETH  = 3'd2,
        OWN_USB  = 3'd3,
        OWN_VID  = 3'd4,
        OWN_VID1 = 3'd5;

    reg [1:0] arb_state = ARB_IDLE;
    reg [2:0] arb_owner = OWN_CPU;

    wire arb_grant_vid  = (arb_state == ARB_IDLE) && vid_dma_req;
    wire arb_grant_vid1 = (arb_state == ARB_IDLE) && !vid_dma_req && vid1_dma_req;
    wire arb_grant_usb  = (arb_state == ARB_IDLE) && !vid_dma_req && !vid1_dma_req && usb_dma_req;
    wire arb_grant_eth  = (arb_state == ARB_IDLE) && !vid_dma_req && !vid1_dma_req && !usb_dma_req && eth_dma_req;
    wire arb_grant_blt  = (arb_state == ARB_IDLE) && !vid_dma_req && !vid1_dma_req && !usb_dma_req && !eth_dma_req && blt_dma_req;
    wire arb_grant_cpu  = (arb_state == ARB_IDLE) && !vid_dma_req && !vid1_dma_req && !usb_dma_req && !eth_dma_req && !blt_dma_req && cpu_mem_req;

    assign mem_req    = arb_grant_vid || arb_grant_vid1 || arb_grant_usb || arb_grant_eth || arb_grant_blt || arb_grant_cpu;
    assign mem_we     = arb_grant_vid  ? vid_dma_we     :
                        arb_grant_vid1 ? vid1_dma_we    :
                        arb_grant_usb  ? usb_dma_we     :
                        arb_grant_eth  ? eth_dma_we     :
                        arb_grant_blt  ? blt_dma_we     : cpu_mem_we;
    assign mem_burst  = arb_grant_vid  ? vid_dma_burst  :
                        arb_grant_vid1 ? vid1_dma_burst :
                        arb_grant_usb  ? usb_dma_burst  :
                        arb_grant_eth  ? eth_dma_burst  :
                        arb_grant_blt  ? blt_dma_burst  : cpu_mem_burst;
    assign mem_addr   = arb_grant_vid  ? vid_dma_addr   :
                        arb_grant_vid1 ? vid1_dma_addr  :
                        arb_grant_usb  ? usb_dma_addr   :
                        arb_grant_eth  ? eth_dma_addr   :
                        arb_grant_blt  ? blt_dma_addr   : cpu_mem_addr;
    assign mem_wdata  = arb_grant_usb ? usb_dma_wdata0 :
                        arb_grant_eth ? eth_dma_wdata0 :
                        arb_grant_blt ? blt_dma_wdata0 : cpu_mem_wdata;
    assign mem_wdata1 = arb_grant_usb ? usb_dma_wdata1 :
                        arb_grant_eth ? eth_dma_wdata1 :
                        arb_grant_blt ? blt_dma_wdata1 : cpu_mem_wdata1;
    assign mem_wdata2 = arb_grant_usb ? usb_dma_wdata2 :
                        arb_grant_eth ? eth_dma_wdata2 :
                        arb_grant_blt ? blt_dma_wdata2 : cpu_mem_wdata2;
    assign mem_wdata3 = arb_grant_usb ? usb_dma_wdata3 :
                        arb_grant_eth ? eth_dma_wdata3 :
                        arb_grant_blt ? blt_dma_wdata3 : cpu_mem_wdata3;
    assign mem_wstrb  = arb_grant_usb ? usb_dma_wstrb0 :
                        arb_grant_eth ? eth_dma_wstrb0 :
                        arb_grant_blt ? blt_dma_wstrb0 : cpu_mem_wstrb;
    assign mem_wstrb1 = arb_grant_usb ? usb_dma_wstrb1 :
                        arb_grant_eth ? eth_dma_wstrb1 :
                        arb_grant_blt ? blt_dma_wstrb1 : cpu_mem_wstrb1;
    assign mem_wstrb2 = arb_grant_usb ? usb_dma_wstrb2 :
                        arb_grant_eth ? eth_dma_wstrb2 :
                        arb_grant_blt ? blt_dma_wstrb2 : cpu_mem_wstrb2;
    assign mem_wstrb3 = arb_grant_usb ? usb_dma_wstrb3 :
                        arb_grant_eth ? eth_dma_wstrb3 :
                        arb_grant_blt ? blt_dma_wstrb3 : cpu_mem_wstrb3;

    assign vid_dma_ready   = (arb_state == ARB_IDLE) && mem_ready;
    assign vid1_dma_ready  = (arb_state == ARB_IDLE) && mem_ready && !vid_dma_req;
    assign usb_dma_ready   = ((arb_state == ARB_IDLE) && mem_ready && !vid_dma_req && !vid1_dma_req) ||
                             ((arb_state == ARB_WAIT) && (arb_owner == OWN_USB) && mem_ready);
    assign eth_dma_ready   = ((arb_state == ARB_IDLE) && mem_ready && !vid_dma_req && !vid1_dma_req && !usb_dma_req) ||
                             ((arb_state == ARB_WAIT) && (arb_owner == OWN_ETH) && mem_ready);
    assign eth_dma_ack     = arb_grant_eth && mem_ready;
    assign eth_dma_done    = (arb_state != ARB_IDLE) && (arb_owner == OWN_ETH) && mem_ready;
    assign blt_dma_ready   = ((arb_state == ARB_IDLE) && mem_ready && !vid_dma_req && !vid1_dma_req && !usb_dma_req && !eth_dma_req) ||
                             ((arb_state == ARB_WAIT) && (arb_owner == OWN_BLT) && mem_ready);
    assign cpu_mem_ready   = ((arb_state == ARB_IDLE) && mem_ready && !vid_dma_req && !vid1_dma_req && !usb_dma_req && !eth_dma_req && !blt_dma_req) ||
                             ((arb_state == ARB_WAIT) && (arb_owner == OWN_CPU) && mem_ready);
    assign vid_dma_rvalid  = (arb_state != ARB_IDLE) && (arb_owner == OWN_VID)  && mem_rvalid;
    assign vid1_dma_rvalid = (arb_state != ARB_IDLE) && (arb_owner == OWN_VID1) && mem_rvalid;
    assign usb_dma_rvalid  = (arb_state != ARB_IDLE) && (arb_owner == OWN_USB)  && mem_rvalid;
    assign eth_dma_rvalid  = (arb_state != ARB_IDLE) && (arb_owner == OWN_ETH)  && mem_rvalid;
    assign blt_dma_rvalid  = (arb_state != ARB_IDLE) && (arb_owner == OWN_BLT)  && mem_rvalid;
    assign cpu_mem_rvalid  = (arb_state != ARB_IDLE) && (arb_owner == OWN_CPU)  && mem_rvalid;

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            arb_state <= ARB_IDLE;
            arb_owner <= OWN_CPU;
        end else begin
            case (arb_state)
                ARB_IDLE: begin
                    if (arb_grant_vid && mem_ready) begin
                        arb_owner <= OWN_VID;
                        arb_state <= ARB_HOLD;
                    end else if (arb_grant_vid1 && mem_ready) begin
                        arb_owner <= OWN_VID1;
                        arb_state <= ARB_HOLD;
                    end else if (arb_grant_usb && mem_ready) begin
                        arb_owner <= OWN_USB;
                        arb_state <= ARB_HOLD;
                    end else if (arb_grant_eth && mem_ready) begin
                        arb_owner <= OWN_ETH;
                        arb_state <= ARB_HOLD;
                    end else if (arb_grant_blt && mem_ready) begin
                        arb_owner <= OWN_BLT;
                        arb_state <= ARB_HOLD;
                    end else if (arb_grant_cpu && mem_ready) begin
                        arb_owner <= OWN_CPU;
                        arb_state <= ARB_HOLD;
                    end
                end
                ARB_HOLD: begin
                    if (!mem_ready)
                        arb_state <= ARB_WAIT;
                    else
                        arb_state <= ARB_IDLE;
                end
                ARB_WAIT: begin
                    if (mem_ready)
                        arb_state <= ARB_IDLE;
                end
                default: arb_state <= ARB_IDLE;
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // System Control Registers ($F001_0000 & $50FF_0000 alias)
    // -------------------------------------------------------------------------
    wire sel_sys_any = sel_sys_ctrl || (sel_board_ctrl && phys_addr[14:6] == 9'd0);

    wire [31:0] sys_ctrl_word = {
        reg_pmmu_stub_en,
        13'd0,
        cache_flushing,
        ddr2_init_done,
        reg_slot_en[5:1],
        reg_rd_tap,
        3'd0,
        reg_cache_en,
        1'b0,
        reg_rom_wp,
        reg_rom_overlay,
        reg_boot_overlay
    };

    wire sc_vid_en_cfg   = (DUAL_HEAD != 0);
    wire sc_mode_800_cfg = (DUAL_HEAD != 0) && (mon_sense_mode == 3'd2);
    wire sc_mode_512_cfg = (DUAL_HEAD != 0) && ((mon_sense_mode == 3'd1) || (mon_sense_mode == 3'd3));
    wire [31:0] sys_video_word = {20'd0, sc_mode_512_cfg, 1'b0, sc_mode_800_cfg, sc_vid_en_cfg,
                                  vid_vblank_50, 1'b0, dafb_depth[1:0], 1'b1, mon_sense_mode};

    wire [31:0] sys_pwr_word = {15'd0, 1'b0, 14'd0, reg_cold_on_reset, 1'b0};

    reg [31:0] sys_rd_word;
    always @(*) begin
        case (phys_addr[5:2])
            4'd0:    sys_rd_word = sys_ctrl_word;
            4'd1:    sys_rd_word = 32'h504D_0205 |
                                   ((ETH_MODE  != 0) ? 32'h0100_0000 : 32'd0) |
                                   ((DUAL_HEAD != 0) ? 32'h0200_0000 : 32'd0) |
                                   ((HW_MMU    != 0) ? 32'h0400_0000 : 32'd0) |
                                   ((HW_FPU    != 0) ? 32'h0800_0000 : 32'd0) |
                                   ((CPU_CORE  != 0) ? 32'h1000_0000 : 32'd0); // PanoMac G2 M5d ID
            4'd3:    sys_rd_word = reg_sys_scratch;
            4'd4:    sys_rd_word = {15'd0, pram_dirty, 8'd0, reg_pram_addr};
            4'd5:    sys_rd_word = {24'd0, pram_mmio_rdata};
            4'd6:    sys_rd_word = sys_video_word;
            4'd7:    sys_rd_word = reg_time_us;
            4'd8:    sys_rd_word = reg_romdisk_blocks;
            4'd9:    sys_rd_word = {20'd0, reg_rd_page};
            4'd10:   sys_rd_word = sys_pwr_word;
            4'd11:   sys_rd_word = {20'd0, enc_sda_sync[1], enc_scl_sync[1], vga_sda_sync[1], vga_scl_sync[1],
                                    4'd0, enc_sda_oe_n, enc_scl_oe_n, vga_sda_oe_n, vga_scl_oe_n};
            4'd12:   sys_rd_word = {16'd0, eff_mac_addr[47:32]};
            4'd13:   sys_rd_word = eff_mac_addr[31:0];
            default: sys_rd_word = 32'd0;
        endcase
    end

    reg        sys_ack   = 1'b0;
    reg [15:0] sys_rdata = 16'd0;

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            reg_boot_overlay   <= 1'b1;
            reg_rom_overlay    <= 1'b0;
            reg_rom_wp         <= 1'b0;
            reg_mmu_32bit      <= 1'b1;
            reg_cache_en       <= 1'b0;
            reg_flush_pulse    <= 1'b0;
            reg_rd_tap         <= 3'd4;
            reg_slot_en        <= 6'b000001;
            reg_pmmu_stub_en   <= 1'b1;
            reg_sys_scratch    <= 32'd0;
            reg_pram_addr      <= 8'd0;
            reg_romdisk_blocks <= 32'd0;
            reg_rd_page        <= 12'd0;
            reg_cold_on_reset  <= 1'b0;
            reg_adb_pwr_trig   <= 1'b0;
            pram_mmio_we       <= 1'b0;
            pram_mmio_wdata    <= 8'd0;
            pram_clear_dirty   <= 1'b0;
            reg_mac_set        <= 1'b0;
            reg_mac_addr       <= 48'h02504D000002;
            vga_scl_oe_n       <= 1'b1;
            vga_sda_oe_n       <= 1'b1;
            enc_scl_oe_n       <= 1'b1;
            enc_sda_oe_n       <= 1'b1;
            sys_ack            <= 1'b0;
            sys_rdata          <= 16'd0;
        end else begin
            reg_flush_pulse  <= 1'b0;
            reg_adb_pwr_trig <= 1'b0;
            pram_mmio_we     <= 1'b0;
            pram_clear_dirty <= 1'b0;
            sys_ack          <= 1'b0;
            if (CPU_CORE != 0) begin
                if (!reg_boot_overlay && bus_active_phys && sel_ddr2 && ddr2_cpu32_ack && cpu32_write &&
                    (phys_addr[23:2] == 22'h00032C) && cpu32_strb[1] &&
                    (!reg_mmu_32bit || (phys_addr[31:24] == 8'h00))) begin
                    reg_mmu_32bit <= (cpu32_wdata[15:8] != 8'h00);
                end
            end else begin
                if (!reg_boot_overlay && bus_active_phys && sel_ddr2 && ddr2_cpu_ack && is_write &&
                    !cpu_nuds && (phys_addr[23:1] == 23'h000659) &&
                    (!reg_mmu_32bit || (phys_addr[31:24] == 8'h00))) begin
                    reg_mmu_32bit <= (cpu_wdata[15:8] != 8'h00);
                end
            end
            if (periph_valid && sel_sys_any && !sys_ack) begin
                sys_ack   <= 1'b1;
                sys_rdata <= periph_addr[1] ? sys_rd_word[15:0] : sys_rd_word[31:16];
                if (periph_write) begin
                    case (periph_addr[5:2])
                        4'd0: begin
                            if (periph_addr[1]) begin
                                if (periph_we_lo) begin
                                    reg_boot_overlay <= periph_wdata[0];
                                    reg_rom_overlay  <= periph_wdata[1];
                                    reg_rom_wp       <= periph_wdata[2];
                                    reg_cache_en     <= periph_wdata[4];
                                    reg_flush_pulse  <= periph_wdata[5];
                                end
                                if (periph_we_hi) begin
                                    reg_rd_tap       <= periph_wdata[10:8];
                                    reg_slot_en[5:1] <= periph_wdata[15:11];
                                end
                            end else if (periph_we_hi) begin
                                reg_pmmu_stub_en <= periph_wdata[15];
                            end
                        end
                        4'd3: begin
                            if (periph_addr[1]) begin
                                if (periph_we_hi) reg_sys_scratch[15:8]  <= periph_wdata[15:8];
                                if (periph_we_lo) reg_sys_scratch[7:0]   <= periph_wdata[7:0];
                            end else begin
                                if (periph_we_hi) reg_sys_scratch[31:24] <= periph_wdata[15:8];
                                if (periph_we_lo) reg_sys_scratch[23:16] <= periph_wdata[7:0];
                            end
                        end
                        4'd4: begin
                            if (periph_addr[1] && periph_we_lo)
                                reg_pram_addr <= periph_wdata[7:0];
                            if (!periph_addr[1] && periph_we_lo && periph_wdata[0])
                                pram_clear_dirty <= 1'b1;
                        end
                        4'd5: begin
                            if (periph_addr[1] && periph_we_lo) begin
                                pram_mmio_wdata <= periph_wdata[7:0];
                                pram_mmio_we    <= 1'b1;
                            end
                        end
                        4'd8: begin
                            if (periph_addr[1]) begin
                                if (periph_we_hi) reg_romdisk_blocks[15:8]  <= periph_wdata[15:8];
                                if (periph_we_lo) reg_romdisk_blocks[7:0]   <= periph_wdata[7:0];
                            end else begin
                                if (periph_we_hi) reg_romdisk_blocks[31:24] <= periph_wdata[15:8];
                                if (periph_we_lo) reg_romdisk_blocks[23:16] <= periph_wdata[7:0];
                            end
                        end
                        4'd9: begin
                            if (periph_addr[1]) begin
                                if (periph_we_hi) reg_rd_page[11:8] <= periph_wdata[11:8];
                                if (periph_we_lo) reg_rd_page[7:0]  <= periph_wdata[7:0];
                            end
                        end
                        4'd10: begin
                            if (periph_addr[1] && periph_we_lo) begin
                                reg_cold_on_reset <= periph_wdata[1];
                                if (periph_wdata[2])
                                    reg_adb_pwr_trig <= 1'b1;
                            end
                        end
                        4'd11: begin
                            if (periph_addr[1] && periph_we_lo) begin
                                vga_scl_oe_n <= periph_wdata[0];
                                vga_sda_oe_n <= periph_wdata[1];
                                enc_scl_oe_n <= periph_wdata[2];
                                enc_sda_oe_n <= periph_wdata[3];
                            end
                        end
                        4'd12: begin
                            if (periph_addr[1]) begin
                                if (periph_we_hi) reg_mac_addr[47:40] <= periph_wdata[15:8];
                                if (periph_we_lo) reg_mac_addr[39:32] <= periph_wdata[7:0];
                                reg_mac_set <= 1'b1;
                            end
                        end
                        4'd13: begin
                            if (periph_addr[1]) begin
                                if (periph_we_hi) reg_mac_addr[15:8]  <= periph_wdata[15:8];
                                if (periph_we_lo) reg_mac_addr[7:0]   <= periph_wdata[7:0];
                            end else begin
                                if (periph_we_hi) reg_mac_addr[31:24] <= periph_wdata[15:8];
                                if (periph_we_lo) reg_mac_addr[23:16] <= periph_wdata[7:0];
                            end
                            reg_mac_set <= 1'b1;
                        end
                        default: ;
                    endcase
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // AHB-Lite Bridge for GPIO/UART ($F001_1000/$50FF_1000), SPI ($F001_2000/$50FF_2000),
    // I2C ($F001_3000/$50FF_3000), Slot $B .ENET ($FB00_0000, ETH_MODE=1),
    // Slot $C .PanoQD ($FC00_0000/$FC00_0100), Slot $D .PanoFPU ($FD00_0000),
    // and Slot $E .PanoUSB ULPI ($FE00_0000)
    // -------------------------------------------------------------------------
    wire        sel_ahb = sel_gpio_uart || sel_spi || sel_clk_i2c ||
                          ((ETH_MODE != 0) && sel_slotB_enet) ||
                          sel_slotC_mmio || sel_slotD_fpu || sel_slotE_usb;
    wire        ahb_ack;
    wire [15:0] ahb_rdata;
    wire        ahb_hsel;
    wire [1:0]  ahb_htrans;
    wire        ahb_hwrite;
    wire [31:0] ahb_haddr;
    wire [31:0] ahb_hwdata;
    wire        ahb_hready;
    wire [31:0] gpio_hrdata, spi_hrdata, i2c_hrdata, blt_hrdata, sc_vid_hrdata, usb_hrdata, fpu_hrdata, enet_hrdata;
    wire        gpio_hreadyout, spi_hreadyout, i2c_hreadyout, blt_hreadyout, sc_vid_hreadyout, usb_hreadyout, fpu_hreadyout, enet_hreadyout;
    wire        gpio_hresp, spi_hresp, i2c_hresp, blt_hresp, sc_vid_hresp, usb_hresp, fpu_hresp, enet_hresp;
    wire [31:0] dafb_sc_hrdata, vid1_hrdata;
    wire        dafb_sc_hreadyout, vid1_hreadyout;
    wire        dafb_sc_hresp, vid1_hresp;

    wire        ahb_mode_32   = (HW_MMU != 0) ? 1'b1 : (reg_mmu_32bit || reg_boot_overlay || !tc_040_out[15]);
    wire        ahb_is_slotB  = ahb_mode_32 ? (ahb_haddr[31:24] == 8'hFB) : (ahb_haddr[23:20] == 4'hB);
    wire        ahb_is_slotC  = ahb_mode_32 ? (ahb_haddr[31:24] == 8'hFC) : (ahb_haddr[23:20] == 4'hC);
    wire        ahb_is_slotD  = ahb_mode_32 ? (ahb_haddr[31:24] == 8'hFD) : (ahb_haddr[23:20] == 4'hD);
    wire        ahb_is_slotE  = ahb_mode_32 ? (ahb_haddr[31:24] == 8'hFE) : (ahb_haddr[23:20] == 4'hE);
    wire        ahb_is_slot   = ahb_is_slotB || ahb_is_slotC || ahb_is_slotD || ahb_is_slotE;
    wire        ahb_sel_gpio  = ahb_hsel && !ahb_is_slot && (ahb_haddr[15:12] == 4'h1);
    wire        ahb_sel_spi   = ahb_hsel && !ahb_is_slot && (ahb_haddr[15:12] == 4'h2);
    wire        ahb_sel_i2c   = ahb_hsel && !ahb_is_slot && (ahb_haddr[15:12] == 4'h3);
    wire        ahb_sel_enet  = ahb_hsel && ahb_is_slotB && (ETH_MODE != 0);
    wire        ahb_sel_blt   = ahb_hsel && ahb_is_slotC && (ahb_haddr[8] == 1'b0);
    wire        ahb_sel_scvid = ahb_hsel && ahb_is_slotC && (ahb_haddr[8] == 1'b1);
    wire        ahb_sel_scvid_vid1 = (DUAL_HEAD != 0) && ahb_sel_scvid && (ahb_haddr[7:4] == 4'h0);
    wire        ahb_sel_scvid_dafb = (DUAL_HEAD != 0) ? (ahb_sel_scvid && (ahb_haddr[7:4] != 4'h0)) : ahb_sel_scvid;
    wire        ahb_sel_fpu   = ahb_hsel && ahb_is_slotD;
    wire        ahb_sel_usb   = ahb_hsel && ahb_is_slotE;

    reg [2:0] ahb_dph_sel = 3'd0; // 0=gpio, 1=spi, 2=blt, 3=scvid, 4=usb, 5=i2c, 6=fpu, 7=enet
    reg       scvid_dph_is_vid1 = 1'b0;
    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            ahb_dph_sel       <= 3'd0;
            scvid_dph_is_vid1 <= 1'b0;
        end else if (ahb_hready && ahb_hsel && ahb_htrans[1]) begin
            ahb_dph_sel <= ahb_sel_enet  ? 3'd7 :
                           ahb_sel_fpu   ? 3'd6 :
                           ahb_sel_usb   ? 3'd4 :
                           ahb_sel_scvid ? 3'd3 :
                           ahb_sel_blt   ? 3'd2 :
                           ahb_sel_i2c   ? 3'd5 :
                           ahb_sel_spi   ? 3'd1 : 3'd0;
            scvid_dph_is_vid1 <= ahb_sel_scvid_vid1;
        end
    end

    assign sc_vid_hrdata    = ((DUAL_HEAD != 0) && scvid_dph_is_vid1) ? vid1_hrdata    : dafb_sc_hrdata;
    assign sc_vid_hreadyout = ((DUAL_HEAD != 0) && scvid_dph_is_vid1) ? vid1_hreadyout : dafb_sc_hreadyout;
    assign sc_vid_hresp     = ((DUAL_HEAD != 0) && scvid_dph_is_vid1) ? vid1_hresp     : dafb_sc_hresp;

    wire [31:0] ahb_hrdata = (ahb_dph_sel == 3'd7) ? enet_hrdata   :
                             (ahb_dph_sel == 3'd6) ? fpu_hrdata    :
                             (ahb_dph_sel == 3'd5) ? i2c_hrdata    :
                             (ahb_dph_sel == 3'd4) ? usb_hrdata    :
                             (ahb_dph_sel == 3'd3) ? sc_vid_hrdata :
                             (ahb_dph_sel == 3'd2) ? blt_hrdata    :
                             (ahb_dph_sel == 3'd1) ? spi_hrdata    : gpio_hrdata;
    wire        ahb_hready_in = (ahb_dph_sel == 3'd7) ? enet_hreadyout   :
                                (ahb_dph_sel == 3'd6) ? fpu_hreadyout    :
                                (ahb_dph_sel == 3'd5) ? i2c_hreadyout    :
                                (ahb_dph_sel == 3'd4) ? usb_hreadyout    :
                                (ahb_dph_sel == 3'd3) ? sc_vid_hreadyout :
                                (ahb_dph_sel == 3'd2) ? blt_hreadyout    :
                                (ahb_dph_sel == 3'd1) ? spi_hreadyout    : gpio_hreadyout;

    m68k_ahb_bridge u_ahb_bridge (
        .clk       (clk_50),
        .rst_n     (rst_n),
        .req_valid (periph_valid && sel_ahb),
        .req_write (periph_write),
        .req_addr  (periph_addr),
        .req_wdata (periph_wdata),
        .req_ack   (ahb_ack),
        .req_rdata (ahb_rdata),
        .hsel      (ahb_hsel),
        .htrans    (ahb_htrans),
        .hwrite    (ahb_hwrite),
        .haddr     (ahb_haddr),
        .hwdata    (ahb_hwdata),
        .hready    (ahb_hready),
        .hrdata    (ahb_hrdata),
        .hready_in (ahb_hready_in)
    );

    gpio_ctrl #(
        .CLK_MHZ        (CPU_CLK_MHZ),
        .BTN_ACTIVE_LOW (0),
        .LED_ACTIVE_LOW (1)
    ) u_gpio (
        .clk           (clk_50),
        .rst_n         (rst_n),
        .hsel          (ahb_sel_gpio),
        .htrans        (ahb_htrans),
        .hwrite        (ahb_hwrite),
        .haddr         (ahb_haddr),
        .hwdata        (ahb_hwdata),
        .hready_in     (ahb_hready),
        .hrdata        (gpio_hrdata),
        .hreadyout     (gpio_hreadyout),
        .hresp         (gpio_hresp),
        .button        (button),
        .led_red       (led_red),
        .led_green     (led_green),
        .led_blue      (led_blue),
        .usb_rst_n     (usb_rst_n),
        .uhub_rst_n    (uhub_rst_n),
        .eth_rst_n     (), // Unconnected: Marvell 88E1119R must stay out of reset
        .gpio_btn_irq  (),
        .uart_rx_irq   (),
        .uart_txd      (uart_txd),
        .uart_rxd      (uart_rxd)
    );

    spi_master u_spi (
        .clk       (clk_50),
        .rst_n     (rst_n),
        .hsel      (ahb_sel_spi),
        .htrans    (ahb_htrans),
        .hwrite    (ahb_hwrite),
        .haddr     (ahb_haddr),
        .hwdata    (ahb_hwdata),
        .hready_in (ahb_hready),
        .hrdata    (spi_hrdata),
        .hreadyout (spi_hreadyout),
        .hresp     (spi_hresp),
        .spi_cs_n  (spi_cs_n),
        .spi_clk   (spi_clk),
        .spi_mosi  (spi_mosi),
        .spi_miso  (spi_miso)
    );

    idt_i2c_ctrl #(
        .CLK_MHZ           (CPU_CLK_MHZ),
        .INTERNAL_MCLK_SEL (1)
    ) u_i2c (
        .clk           (clk_50),
        .rst_n         (rst_n),
        .hsel          (ahb_sel_i2c),
        .htrans        (ahb_htrans),
        .hwrite        (ahb_hwrite),
        .haddr         (ahb_haddr),
        .hwdata        (ahb_hwdata),
        .hready_in     (ahb_hready),
        .hrdata        (i2c_hrdata),
        .hreadyout     (i2c_hreadyout),
        .hresp         (i2c_hresp),
        .audio_mclk_in (audio_mclk_in),
        .idt_sclk      (),
        .idt_data      (),
        .idt_strobe    (),
        .mclk_sel_44k1 (mclk_sel_44k1),
        .audio_scl     (audio_scl),
        .audio_sda     (audio_sda)
`ifdef VERILATOR
        ,
        .sim_audio_scl_i    (sim_audio_scl_i),
        .sim_audio_scl_oe_n (sim_audio_scl_oe_n),
        .sim_audio_sda_i    (sim_audio_sda_i),
        .sim_audio_sda_oe_n (sim_audio_sda_oe_n)
`endif
    );

    ulpi_usb_host #(
        .SIM_FAST_CHIRP (SIM_FAST_TICK),
        .MEM_ADDR_W     (MEM_ADDR_W)
    ) u_ulpi_usb (
        .clk           (clk_50),
        .rst_n         (rst_n),
        .hsel          (ahb_sel_usb),
        .htrans        (ahb_htrans),
        .hwrite        (ahb_hwrite),
        .haddr         (ahb_haddr),
        .hwdata        (ahb_hwdata),
        .hready_in     (ahb_hready),
        .hrdata        (usb_hrdata),
        .hreadyout     (usb_hreadyout),
        .hresp         (usb_hresp),
        .usb_irq       (usb_irq),
        .wcb_drain_req (usb_wcb_drain_req),
        .wcb_busy      (wcb_busy),
        .inv_valid     (usb_inv_valid),
        .inv_index     (usb_inv_index),
        .inv_busy      (snoop_inv_busy),
        .dma_req       (usb_dma_req),
        .dma_we        (usb_dma_we),
        .dma_burst     (usb_dma_burst),
        .dma_addr      (usb_dma_addr),
        .dma_wdata0    (usb_dma_wdata0),
        .dma_wdata1    (usb_dma_wdata1),
        .dma_wdata2    (usb_dma_wdata2),
        .dma_wdata3    (usb_dma_wdata3),
        .dma_wstrb0    (usb_dma_wstrb0),
        .dma_wstrb1    (usb_dma_wstrb1),
        .dma_wstrb2    (usb_dma_wstrb2),
        .dma_wstrb3    (usb_dma_wstrb3),
        .dma_rdata     (mem_rdata),
        .dma_rvalid    (usb_dma_rvalid),
        .dma_ready     (usb_dma_ready),
        .ulpi_clk      (ulpi_clk),
        .ulpi_dir      (ulpi_dir),
        .ulpi_nxt      (ulpi_nxt),
        .ulpi_stp      (ulpi_stp),
        .ulpi_data     (ulpi_data),
        .usb_rst_n     (ulpi_rst_n)
`ifdef VERILATOR
        ,
        .sim_ulpi_data_i  (sim_ulpi_data_i),
        .sim_ulpi_data_o  (sim_ulpi_data_o),
        .sim_ulpi_data_oe (sim_ulpi_data_oe)
`endif
    );

    mac_blitter #(
        .MEM_ADDR_W (MEM_ADDR_W),
        .L1_IDX_W   (11)
    ) u_blitter (
        .clk           (clk_50),
        .rst_n         (rst_n),
        .hsel          (ahb_sel_blt),
        .htrans        (ahb_htrans),
        .hwrite        (ahb_hwrite),
        .haddr         (ahb_haddr),
        .hwdata        (ahb_hwdata),
        .hready_in     (ahb_hready),
        .hrdata        (blt_hrdata),
        .hreadyout     (blt_hreadyout),
        .hresp         (blt_hresp),
        .vram_32k      (5'd0),
        .mmu_active    (tc_040_out[15]),
        .mmu_32bit     (reg_mmu_32bit),
        .rbv_depth     (dafb_depth[1:0]),
        .wcb_drain_req (blt_wcb_drain_req),
        .wcb_busy      (wcb_busy),
        .inv_valid     (blt_inv_valid),
        .inv_index     (blt_inv_index),
        .inv_busy      (snoop_inv_busy || usb_inv_valid || eth_inv_valid),
        .dma_req       (blt_dma_req),
        .dma_we        (blt_dma_we),
        .dma_burst     (blt_dma_burst),
        .dma_addr      (blt_dma_addr),
        .dma_wdata0    (blt_dma_wdata0),
        .dma_wdata1    (blt_dma_wdata1),
        .dma_wdata2    (blt_dma_wdata2),
        .dma_wdata3    (blt_dma_wdata3),
        .dma_wstrb0    (blt_dma_wstrb0),
        .dma_wstrb1    (blt_dma_wstrb1),
        .dma_wstrb2    (blt_dma_wstrb2),
        .dma_wstrb3    (blt_dma_wstrb3),
        .dma_rdata     (mem_rdata),
        .dma_rvalid    (blt_dma_rvalid),
        .dma_ready     (blt_dma_ready)
    );

    // -------------------------------------------------------------------------
    // Slot $D .PanoFPU Hardware Mantissa Math Unit ($FD00_0000 / $00D0_0000)
    // -------------------------------------------------------------------------
    mac_fpu_math u_fpu_math (
        .clk       (clk_50),
        .rst_n     (rst_n),
        .hsel      (ahb_sel_fpu),
        .htrans    (ahb_htrans),
        .hwrite    (ahb_hwrite),
        .haddr     (ahb_haddr),
        .hwdata    (ahb_hwdata),
        .hready_in (ahb_hready),
        .hrdata    (fpu_hrdata),
        .hreadyout (fpu_hreadyout),
        .hresp     (fpu_hresp)
    );
    assign dbg_fpu_busy = (HW_FPU != 0) ? hw_fpu_busy : u_fpu_math.busy;

    // -------------------------------------------------------------------------
    // Ethernet Subsystem: ETH_MODE=0 (SONIC @ $50F0_A000) / ETH_MODE=1 (Slot $B .ENET)
    // u_eth_mac is always instantiated so UCF BUFG/BUFGMUX paths match both modes.
    // -------------------------------------------------------------------------
    wire        em_hsel, em_hwrite, em_hreadyout, em_hresp;
    wire [1:0]  em_htrans;
    wire [31:0] em_haddr, em_hwdata, em_hrdata;
    wire        em_wcb_drain_req, em_inv_req, em_dma_req, em_dma_we, em_dma_burst;
    wire [10:0] em_inv_index;
    wire [MEM_ADDR_W-1:2] em_dma_addr;
    wire [31:0] em_wdata0, em_wdata1, em_wdata2, em_wdata3;
    wire        sonic_ack;
    wire [15:0] sonic_rdata;

    eth_mac #(
        .CLK_MHZ      (CPU_CLK_MHZ),
        .SUPPORT_GMII (1),
        .RX_RING_BITS (2),
        .TX_RING_BITS (0),
        .MEM_ADDR_W   (MEM_ADDR_W),
        .L1_IDX_W     (11)
    ) u_eth_mac (
        .clk             (clk_50),
        .rst_n           (rst_n),
        .hsel            (em_hsel),
        .htrans          (em_htrans),
        .hwrite          (em_hwrite),
        .haddr           (em_haddr),
        .hwdata          (em_hwdata),
        .hready_in       (em_hreadyout),
        .hrdata          (em_hrdata),
        .hreadyout       (em_hreadyout),
        .hresp           (em_hresp),
        .eth_irq         (eth_irq),
        .eth_mdio        (eth_mdio),
        .eth_mdc         (eth_mdc),
        .eth_rxd         (eth_rxd[3:0]),
        .eth_rxd_hi      (eth_rxd[7:4]),
        .eth_rxdv        (eth_rxdv),
        .eth_rxc         (eth_rxc),
        .eth_rxer        (eth_rxer),
        .eth_txer        (eth_txer),
        .eth_txc         (eth_txc),
        .eth_txen        (eth_txen),
        .eth_txd         (eth_txd[3:0]),
        .eth_txd_hi      (eth_txd[7:4]),
        .eth_gtx_clk_in  (eth_gtx_clk_in),
        .eth_gtx_clk_out (eth_gtx_clk_out),
        .eth_col         (eth_col),
        .eth_crs         (eth_crs),
        .eth_int_n       (eth_int_n),
        .eth_link        (1'b1),
        .vram_32k        (5'd0),
        .mmu_active      (tc_040_out[15]),
        .mmu_32bit       (reg_mmu_32bit),
        .wcb_drain_req   (em_wcb_drain_req),
        .wcb_busy        (wcb_busy),
        .inv_req         (em_inv_req),
        .inv_index       (em_inv_index),
        .inv_ack         ((ETH_MODE != 0) && !usb_inv_valid && !snoop_inv_busy),
        .inv_busy        (snoop_inv_busy || usb_inv_valid),
        .dma_req         (em_dma_req),
        .dma_we          (em_dma_we),
        .dma_burst       (em_dma_burst),
        .dma_addr        (em_dma_addr),
        .dma_wdata0      (em_wdata0),
        .dma_wdata1      (em_wdata1),
        .dma_wdata2      (em_wdata2),
        .dma_wdata3      (em_wdata3),
        .dma_rdata       (mem_rdata),
        .dma_rvalid      (eth_dma_rvalid),
        .dma_ack         (eth_dma_ack),
        .dma_done        (eth_dma_done)
`ifdef VERILATOR
        ,
        .sim_mdio_i      (sim_mdio_i),
        .sim_mdio_o      (sim_mdio_o),
        .sim_mdio_oe     (sim_mdio_oe)
`endif
    );

    generate
        if (ETH_MODE == 0) begin : gen_eth_sonic
            wire [31:0] sonic_dma_wdata;
            wire [3:0]  sonic_dma_wstrb;
            mac_sonic #(
                .MEM_ADDR_W    (MEM_ADDR_W),
                .L1_IDX_W      (11),
                .SIM_FAST_TICK (SIM_FAST_TICK),
                .CPU_CLK_MHZ   (CPU_CLK_MHZ),
                .PHY_ADDR      (5'd0)
            ) u_sonic (
                .clk           (clk_50),
                .rst_n         (rst_n),
                .req_valid     (periph_valid && sel_sonic),
                .req_write     (periph_write),
                .addr          (periph_addr[7:0]),
                .cpu_longword  (periph_longword),
                .we_hi         (periph_we_hi),
                .we_lo         (periph_we_lo),
                .wdata         (periph_wdata),
                .req_ack       (sonic_ack),
                .rdata         (sonic_rdata),
                .sonic_irq     (sonic_irq),
                .ahb_hsel      (em_hsel),
                .ahb_htrans    (em_htrans),
                .ahb_hwrite    (em_hwrite),
                .ahb_haddr     (em_haddr),
                .ahb_hwdata    (em_hwdata),
                .ahb_hrdata    (em_hrdata),
                .ahb_hreadyout (em_hreadyout),
                .wcb_drain_req (eth_wcb_drain_req),
                .wcb_busy      (wcb_busy),
                .inv_valid     (eth_inv_valid),
                .inv_index     (eth_inv_index),
                .inv_busy      (snoop_inv_busy || usb_inv_valid),
                .dma_req       (eth_dma_req),
                .dma_we        (eth_dma_we),
                .dma_burst     (eth_dma_burst),
                .dma_addr      (eth_dma_addr),
                .dma_wdata     (sonic_dma_wdata),
                .dma_wstrb     (sonic_dma_wstrb),
                .dma_rdata     (mem_rdata),
                .dma_rvalid    (eth_dma_rvalid),
                .dma_ready     (eth_dma_ready)
            );
            assign eth_dma_wdata0 = sonic_dma_wdata;
            assign eth_dma_wdata1 = 32'd0;
            assign eth_dma_wdata2 = 32'd0;
            assign eth_dma_wdata3 = 32'd0;
            assign eth_dma_wstrb0 = sonic_dma_wstrb;
            assign eth_dma_wstrb1 = 4'd0;
            assign eth_dma_wstrb2 = 4'd0;
            assign eth_dma_wstrb3 = 4'd0;
            assign enet_hrdata    = 32'd0;
            assign enet_hreadyout = 1'b1;
            assign enet_hresp     = 1'b0;
        end else begin : gen_eth_nubus
            assign em_hsel           = ahb_sel_enet;
            assign em_htrans         = ahb_htrans;
            assign em_hwrite         = ahb_hwrite;
            assign em_haddr          = ahb_haddr;
            assign em_hwdata         = ahb_hwdata;
            assign enet_hrdata       = em_hrdata;
            assign enet_hreadyout    = em_hreadyout;
            assign enet_hresp        = em_hresp;
            assign eth_wcb_drain_req = em_wcb_drain_req;
            assign eth_inv_valid     = em_inv_req;
            assign eth_inv_index     = em_inv_index;
            assign eth_dma_req       = em_dma_req;
            assign eth_dma_we        = em_dma_we;
            assign eth_dma_burst     = em_dma_burst;
            assign eth_dma_addr      = em_dma_addr;
            assign eth_dma_wdata0    = em_wdata0;
            assign eth_dma_wdata1    = em_wdata1;
            assign eth_dma_wdata2    = em_wdata2;
            assign eth_dma_wdata3    = em_wdata3;
            assign eth_dma_wstrb0    = 4'hF;
            assign eth_dma_wstrb1    = 4'hF;
            assign eth_dma_wstrb2    = 4'hF;
            assign eth_dma_wstrb3    = 4'hF;
            assign sonic_irq         = 1'b0;
            assign sonic_ack         = 1'b0;
            assign sonic_rdata       = 16'd0;
        end
    endgenerate

    // -------------------------------------------------------------------------
    // Quadra 800 DAFB Video + Dual Mirrored CH7301C DVI Transmitters
    // -------------------------------------------------------------------------
    wire        dafb_ack;
    wire [15:0] dafb_rdata;
    wire [7:0]  vid_r, vid_g, vid_b;
    wire        vid_hsync, vid_vsync, vid_de;

    wire [7:0]  vid1_r, vid1_g, vid1_b;
    wire        vid1_hsync, vid1_vsync, vid1_de;
    wire [2:0]  sc_depth_out;
    wire        sc_vbl_irq;

    assign dbg_vid_r      = vid_r;
    assign dbg_vid_g      = vid_g;
    assign dbg_vid_b      = vid_b;
    assign dbg_vid_hsync  = vid_hsync;
    assign dbg_vid_vsync  = vid_vsync;
    assign dbg_vid_de     = vid_de;
    assign dbg_vid1_r     = vid1_r;
    assign dbg_vid1_g     = vid1_g;
    assign dbg_vid1_b     = vid1_b;
    assign dbg_vid1_hsync = vid1_hsync;
    assign dbg_vid1_vsync = vid1_vsync;
    assign dbg_vid1_de    = vid1_de;
    assign dbg_sc_depth   = sc_depth_out;
    assign dbg_sc_vbl_irq = sc_vbl_irq;

    mac_dafb_video #(
        .MEM_ADDR_W (MEM_ADDR_W)
    ) u_dafb (
        .clk_50         (clk_50),
        .rst_n          (rst_n),
        .pix_clk        (pix_clk),
        .req_valid      (periph_valid && sel_dafb),
        .req_write      (periph_write),
        .addr           (periph_addr[11:0]),
        .we_hi          (periph_we_hi),
        .we_lo          (periph_we_lo),
        .wdata          (periph_wdata),
        .req_ack        (dafb_ack),
        .rdata          (dafb_rdata),
        .sc_hsel        (ahb_sel_scvid_dafb),
        .sc_htrans      (ahb_htrans),
        .sc_hwrite      (ahb_hwrite),
        .sc_haddr       (ahb_haddr[7:2]),
        .sc_hwdata      (ahb_hwdata),
        .sc_hready_in   (ahb_hready),
        .sc_hrdata      (dafb_sc_hrdata),
        .sc_hreadyout   (dafb_sc_hreadyout),
        .sc_hresp       (dafb_sc_hresp),
        .mon_sense_mode (mon_sense_mode),
        .dafb_depth_out (dafb_depth),
        .dafb_vbl_irq   (dafb_vbl_irq),
        .vid_vblank_50  (vid_vblank_50),
        .dma_req        (vid_dma_req),
        .dma_we         (vid_dma_we),
        .dma_burst      (vid_dma_burst),
        .dma_addr       (vid_dma_addr),
        .dma_rdata      (mem_rdata),
        .dma_rvalid     (vid_dma_rvalid),
        .dma_ready      (vid_dma_ready),
        .vid_r          (vid_r),
        .vid_g          (vid_g),
        .vid_b          (vid_b),
        .vid_hsync      (vid_hsync),
        .vid_vsync      (vid_vsync),
        .vid_de         (vid_de)
    );

    generate
        if (DUAL_HEAD != 0) begin : gen_dual_head
            mac_slotc_video #(
                .MEM_ADDR_W (MEM_ADDR_W),
                .VRAM_BASE  (27'h4E0_0000)
            ) u_sc_vid (
                .clk_50         (clk_50),
                .rst_n          (rst_n),
                .pix_clk        (pix_clk),
                .sc_hsel        (ahb_sel_scvid_vid1),
                .sc_htrans      (ahb_htrans),
                .sc_hwrite      (ahb_hwrite),
                .sc_haddr       (ahb_haddr[3:2]),
                .sc_hwdata      (ahb_hwdata),
                .sc_hready_in   (ahb_hready),
                .sc_hrdata      (vid1_hrdata),
                .sc_hreadyout   (vid1_hreadyout),
                .sc_hresp       (vid1_hresp),
                .mon_sense_mode (mon_sense_mode),
                .sc_depth_out   (sc_depth_out),
                .sc_vbl_irq     (sc_vbl_irq),
                .dma_req        (vid1_dma_req),
                .dma_we         (vid1_dma_we),
                .dma_burst      (vid1_dma_burst),
                .dma_addr       (vid1_dma_addr),
                .dma_rdata      (mem_rdata),
                .dma_rvalid     (vid1_dma_rvalid),
                .dma_ready      (vid1_dma_ready),
                .vid_r          (vid1_r),
                .vid_g          (vid1_g),
                .vid_b          (vid1_b),
                .vid_hsync      (vid1_hsync),
                .vid_vsync      (vid1_vsync),
                .vid_de         (vid1_de)
            );
        end else begin : gen_mirror_head
            assign vid1_hrdata    = 32'd0;
            assign vid1_hreadyout = 1'b1;
            assign vid1_hresp     = 1'b0;
            assign sc_depth_out   = 3'd0;
            assign sc_vbl_irq     = 1'b0;
            assign vid1_dma_req   = 1'b0;
            assign vid1_dma_we    = 1'b0;
            assign vid1_dma_burst = 1'b0;
            assign vid1_dma_addr  = {(MEM_ADDR_W-2){1'b0}};
            assign vid1_r         = vid_r;
            assign vid1_g         = vid_g;
            assign vid1_b         = vid_b;
            assign vid1_hsync     = vid_hsync;
            assign vid1_vsync     = vid_vsync;
            assign vid1_de        = vid_de;
        end
    endgenerate

    dvi_ch7301_tx #(.HAS_CLK_N(1)) u_dvi0 (
        .pix_clk     (pix_clk),
        .pix_clk_90  (pix_clk_90),
        .rst_n       (rst_n),
        .hsync_in    (vid_hsync),
        .vsync_in    (vid_vsync),
        .de_in       (vid_de),
        .r_in        (vid_r),
        .g_in        (vid_g),
        .b_in        (vid_b),
        .dvi_hsync   (dvi0_hsync),
        .dvi_vsync   (dvi0_vsync),
        .dvi_de      (dvi0_de),
        .dvi_clk_p   (dvi0_clk_p),
        .dvi_clk_n   (dvi0_clk_n),
        .dvi_data    (dvi0_data),
        .dvi_reset_n (dvi0_reset_n)
    );

    // DUAL_HEAD=0 mirrors DAFB output identically onto DVI1; DUAL_HEAD=1 drives Slot $C video
    wire dvi1_clk_n_unused;
    assign dvi1_clk_n = 1'b0;
    dvi_ch7301_tx #(.HAS_CLK_N(0)) u_dvi1 (
        .pix_clk     (pix_clk),
        .pix_clk_90  (pix_clk_90),
        .rst_n       (rst_n),
        .hsync_in    (vid1_hsync),
        .vsync_in    (vid1_vsync),
        .de_in       (vid1_de),
        .r_in        (vid1_r),
        .g_in        (vid1_g),
        .b_in        (vid1_b),
        .dvi_hsync   (dvi1_hsync),
        .dvi_vsync   (dvi1_vsync),
        .dvi_de      (dvi1_de),
        .dvi_clk_p   (dvi1_clk_p),
        .dvi_clk_n   (dvi1_clk_n_unused),
        .dvi_data    (dvi1_data),
        .dvi_reset_n (dvi1_reset_n)
    );

    // -------------------------------------------------------------------------
    // Quadra 800 VIA1 ($50F0_0000), RTC/PRAM, VIA2 ($50F0_2000), ASC ($50F1_4000)
    // -------------------------------------------------------------------------
    wire        rtc_enb_n, rtc_clk, rtc_data_out, rtc_data_in, tick_1hz;
    wire        via1_ack, via2_ack, asc_ack, stubs_ack;
    wire [15:0] via1_rdata, via2_rdata, asc_rdata, stubs_rdata;

    mac_via1 #(
        .SIM_FAST_TICK (SIM_FAST_TICK),
        .CPU_CLK_MHZ   (CPU_CLK_MHZ)
    ) u_via1 (
        .clk          (clk_50),
        .rst_n        (rst_n),
        .req_valid    (periph_valid && sel_via1),
        .req_write    (periph_write),
        .addr         (periph_addr[12:0]),
        .we_hi        (periph_we_hi),
        .we_lo        (periph_we_lo),
        .wdata        (periph_wdata),
        .req_ack      (via1_ack),
        .rdata        (via1_rdata),
        .rtc_enb_n    (rtc_enb_n),
        .rtc_clk      (rtc_clk),
        .rtc_data_out (rtc_data_out),
        .rtc_data_in  (rtc_data_in),
        .tick_1hz     (tick_1hz),
        .porta_strap  (8'hCF), // Quadra 800: (0xCF & 0x56) == 0x46
        .adb_pwr_trig (reg_adb_pwr_trig),
        .via1_irq     (via1_irq)
    );

    mac_rtc_pram u_rtc_pram (
        .clk              (clk_50),
        .rst_n            (rst_n),
        .tick_1hz         (tick_1hz),
        .rtc_enb_n        (rtc_enb_n),
        .rtc_clk          (rtc_clk),
        .rtc_data_in      (rtc_data_out),
        .rtc_data_out     (rtc_data_in),
        .mmio_addr        (reg_pram_addr),
        .mmio_wdata       (pram_mmio_wdata),
        .mmio_we          (pram_mmio_we),
        .mmio_clear_dirty (pram_clear_dirty),
        .mmio_rdata       (pram_mmio_rdata),
        .pram_dirty       (pram_dirty)
    );

    mac_via2 #(
        .CPU_CLK_MHZ (CPU_CLK_MHZ)
    ) u_via2 (
        .clk        (clk_50),
        .rst_n      (rst_n),
        .req_valid  (periph_valid && sel_via2),
        .req_write  (periph_write),
        .addr       (periph_addr[12:0]),
        .we_hi      (periph_we_hi),
        .we_lo      (periph_we_lo),
        .wdata      (periph_wdata),
        .req_ack    (via2_ack),
        .rdata      (via2_rdata),
        .slot_irq_n ({~dafb_vbl_irq, ~usb_irq, 1'b1, ~((DUAL_HEAD != 0) && sc_vbl_irq), ~((ETH_MODE != 0) && eth_irq), 1'b1, 1'b1}),
        .asc_irq    (asc_irq),
        .esp_irq    (1'b0),
        .esp_drq    (1'b0),
        .power_off  (power_off),
        .via2_irq   (via2_irq)
    );

    mac_asc #(
        .CPU_CLK_MHZ   (CPU_CLK_MHZ),
        .SIM_FAST_TICK (SIM_FAST_TICK),
        .EASC_MODE     (1)
    ) u_asc (
        .clk_25          (clk_50),
        .rst_n_25        (rst_n),
        .clk_24          (clk_24),
        .rst_n_24        (rst_n_24),
        .req_valid       (periph_valid && sel_asc),
        .req_write       (periph_write),
        .addr            (periph_addr[11:0]),
        .we_hi           (periph_we_hi),
        .we_lo           (periph_we_lo),
        .wdata           (periph_wdata),
        .req_ack         (asc_ack),
        .rdata           (asc_rdata),
        .asc_irq         (asc_irq),
        .audio_bclk      (audio_bclk),
        .audio_daclrc    (audio_daclrc),
        .audio_dacdat    (audio_dacdat),
        .audio_adclrc    (audio_adclrc),
        .dbg_pcm_l       (dbg_asc_pcm_l),
        .dbg_pcm_r       (dbg_asc_pcm_r),
        .dbg_sample_tick (dbg_asc_sample_tick)
    );

    wire sel_any_stub = sel_djmemc || sel_iosb || sel_eth_prom || ((ETH_MODE != 0) && sel_sonic) ||
                        sel_scc || sel_esp || sel_swim2;

    mac_q800_io_stubs #(
        .SIM_FAST_TICK (SIM_FAST_TICK),
        .CPU_CLK_MHZ   (CPU_CLK_MHZ),
        .ETH_MODE      (ETH_MODE)
    ) u_io_stubs (
        .clk          (clk_50),
        .rst_n        (rst_n),
        .req_valid    (periph_valid && sel_any_stub),
        .req_write    (periph_write),
        .sel_djmemc   (sel_djmemc),
        .sel_iosb     (sel_iosb),
        .sel_eth_prom (sel_eth_prom),
        .sel_sonic    (sel_sonic),
        .sel_scc      (sel_scc),
        .sel_esp      (sel_esp),
        .sel_swim2    (sel_swim2),
        .addr         (periph_addr[23:0]),
        .we_hi        (periph_we_hi),
        .we_lo        (periph_we_lo),
        .wdata        (periph_wdata),
        .req_ack      (stubs_ack),
        .rdata        (stubs_rdata),
        .mac_addr     (eff_mac_addr)
    );

    // -------------------------------------------------------------------------
    // Misc / Machine ID ($5FFF_FFFC = 0xA55A_2BAD) / Openbus / BERR Ack
    // -------------------------------------------------------------------------
    wire sel_misc  = (sel_board_ctrl && phys_addr[14:6] != 9'd0) || sel_mach_id || sel_openbus;
    wire sel_fault = sel_berr || ((ETH_MODE == 0) && sel_slotB_enet) || mmu_fault;

    reg        misc_ack   = 1'b0;
    reg [15:0] misc_rdata = 16'd0;
    reg        berr_ack   = 1'b0;

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            misc_ack   <= 1'b0;
            misc_rdata <= 16'd0;
            berr_ack   <= 1'b0;
        end else begin
            misc_ack <= 1'b0;
            berr_ack <= 1'b0;
            if (periph_valid && sel_misc && !misc_ack) begin
                misc_ack <= 1'b1;
                if (sel_mach_id)
                    misc_rdata <= periph_addr[1] ? 16'h2BAD : 16'hA55A;
                else
                    misc_rdata <= 16'h0000;
            end
            if (bus_active && mmu_ready && sel_fault && !berr_ack) begin
                berr_ack <= 1'b1;
            end
        end
    end

    assign periph_ack = sel_boot_rom  ? boot_rom_ack  :
                        sel_boot_sram ? boot_sram_ack :
                        sel_sys_any   ? sys_ack       :
                        sel_ahb       ? ahb_ack       :
                        sel_via1      ? via1_ack      :
                        sel_via2      ? via2_ack      :
                        sel_asc       ? asc_ack       :
                        sel_dafb      ? dafb_ack      :
                        ((ETH_MODE == 0) && sel_sonic) ? sonic_ack :
                        sel_any_stub  ? stubs_ack     :
                        sel_misc      ? misc_ack      : 1'b1;

    assign periph_rdata = sel_boot_rom  ? boot_rom_rdata :
                          sel_boot_sram ? boot_sram_rdata :
                          sel_sys_any   ? sys_rdata       :
                          sel_ahb       ? ahb_rdata       :
                          sel_via1      ? via1_rdata      :
                          sel_via2      ? via2_rdata      :
                          sel_asc       ? asc_rdata       :
                          sel_dafb      ? dafb_rdata      :
                          ((ETH_MODE == 0) && sel_sonic) ? sonic_rdata :
                          sel_any_stub  ? stubs_rdata     :
                          sel_misc      ? misc_rdata      : 16'h0000;

    assign cpu32_ack   = (bus_active_phys && sel_ddr2) ? ddr2_cpu32_ack : p32_ack;
    assign cpu32_rdata = (bus_active_phys && sel_ddr2) ? l1_rdata       : p32_rdata;
    assign cpu32_berr  = berr_ack;

    assign cpu_berr   = bus_active && mmu_ready && sel_fault;
    assign cpu_clkena = mmu_busy ? 1'b0 :
                        bus_idle ? 1'b1 :
                        mmu_fault ? berr_ack :
                        sel_ddr2  ? ddr2_cpu_ack :
                        sel_fault ? berr_ack :
                                    periph_ack;

    assign cpu_rdata_raw = sel_ddr2 ? ddr2_cpu_rdata : periph_rdata;

endmodule
