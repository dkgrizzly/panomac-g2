// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Quadra 800 SoC Core (M1)
// Integrates 68040-extended TG68KdotC_Kernel, m68k_bus16_to_32, 64 KB 2-way L1 cache,
// Quadra 800 MMU (128 MB DDR2), VIA1 (porta_strap=0xCF), VIA2, RTC/PRAM, ASC/EASC,
// Q800 I/O stubs (djMEMC, IOSB, SONIC PROM/stub, SCC, ESP, SWIM2, DAFB M1 stub),
// 4 KB Boot ROM BRAM, 2 KB Boot SRAM, SYS_CTRL, GPIO/UART, and SPI Flash master.

`timescale 1ns / 1ps

module panomac_g2_soc #(
    parameter BOOT_INIT_HEX         = "build/boot_g2.hex",
    parameter integer SIM_FAST_TICK = 0,
    parameter integer CPU_CLK_MHZ   = 50,
    parameter integer MEM_ADDR_W    = 27,
    parameter integer DUAL_HEAD     = 0,
    parameter integer ETH_MODE      = 0  // 0=SONIC stub, 1=NuBus .ENET
) (
    input  wire                  clk_50,
    input  wire                  rst_n,
    input  wire                  clk_24,
    input  wire                  rst_n_24,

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

    // Audio I2S (WM8750BL)
    output wire                  audio_bclk,
    output wire                  audio_daclrc,
    output wire                  audio_dacdat,
    output wire                  audio_adclrc,

    // Station MAC address (factory flash or fallback)
    input  wire [47:0]           mac_addr,
    // Monitor sense (3'b110 = Apple 13" 640x480)
    input  wire [2:0]            mon_sense,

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
    output wire                  dbg_cpu_nwr
);

    // G2 Rev B/C: Marvell 88E1119R CLK125 feeds Y13; NEVER assert eth_rst_n low.
    assign eth_rst_n = 1'b1;

    // -------------------------------------------------------------------------
    // System Control State ($F001_0000)
    // -------------------------------------------------------------------------
    reg        reg_boot_overlay = 1'b1;
    reg        reg_rom_overlay  = 1'b0;
    reg        reg_rom_wp       = 1'b0;
    reg        reg_cache_en     = 1'b0;
    reg        reg_flush_pulse  = 1'b0;
    reg [2:0]  reg_rd_tap       = 3'd4;
    reg [5:0]  reg_slot_en      = 6'b000001; // Slot $9 DAFB always active
    reg        reg_pmmu_stub_en = 1'b1;
    reg [31:0] reg_sys_scratch  = 32'd0;
    reg [7:0]  reg_pram_addr    = 8'd0;
    reg [11:0] reg_rd_page      = 12'd0;
    reg        reg_rd_active    = 1'b0;

    assign ddr2_rd_tap     = reg_rd_tap;
    assign dbg_boot_done   = reg_rom_wp && !reg_boot_overlay;
    assign dbg_sys_scratch = reg_sys_scratch;

    // -------------------------------------------------------------------------
    // 68040-Extended TG68KdotC_Kernel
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

    wire        cpu_clkena;
    wire [15:0] cpu_rdata_raw;
    wire        cpu_berr;

    wire        via1_irq;
    wire        via2_irq;
    wire        asc_irq;
    wire        dafb_vbl_irq;
    wire        power_off;

    // Quadra 800 IPL priority: VIA2 = Level 2, VIA1 = Level 1
    wire [2:0] cpu_ipl = via2_irq ? 3'b101 :
                         via1_irq ? 3'b110 :
                                    3'b111;

    assign dbg_pc            = cpu_addr;
    assign dbg_addr          = cpu_addr;
    assign dbg_busstate      = cpu_busstate;
    assign dbg_berr          = cpu_berr;
    assign dbg_ipl           = cpu_ipl;
    assign dbg_via1_irq      = via1_irq;
    assign dbg_via2_irq      = via2_irq;
    assign dbg_tc_040        = tc_040_out;
    assign dbg_c040_cache_op = c040_cache_op;
    assign dbg_cpu_wdata     = cpu_wdata;
    assign dbg_cpu_nwr       = cpu_nwr;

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
        .tc_040_out       (tc_040_out)
    );

    wire is_iack    = (cpu_fc == 3'b111);
    wire bus_idle   = (cpu_busstate == 2'b01) || ((cpu_busstate == 2'b00) && cpu_skip_fetch) || is_iack;
    wire bus_active = !bus_idle;
    wire is_write   = (cpu_busstate == 2'b11);
    wire we_hi      = is_write && !cpu_nuds;
    wire we_lo      = is_write && !cpu_nlds;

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

    assign dbg_slot_probe = bus_active && (cpu_addr[31:24] >= 8'hF9) && (cpu_addr[31:24] <= 8'hFE);

    mac_q800_mmu #(
        .MEM_ADDR_W (MEM_ADDR_W),
        .DUAL_HEAD  (DUAL_HEAD)
    ) u_mmu (
        .cpu_addr       (cpu_addr),
        .cpu_fc         (cpu_fc),
        .boot_overlay   (reg_boot_overlay),
        .rom_overlay    (reg_rom_overlay),
        .rom_wp         (reg_rom_wp),
        .cache_en       (reg_cache_en),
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
        end else if (bus_active && sel_boot_rom) begin
            boot_rom_word    <= boot_rom[cpu_addr[11:2]];
            boot_rom_half    <= cpu_addr[1];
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

    wire boot_sram_go = bus_active && sel_boot_sram && !boot_sram_pending;

    always @(posedge clk_50) begin
        if (boot_sram_go) begin
            if (we_hi)
                boot_sram_hi[cpu_addr[10:1]] <= cpu_wdata[15:8];
            boot_sram_rdata_hi <= boot_sram_hi[cpu_addr[10:1]];
        end
    end

    always @(posedge clk_50) begin
        if (boot_sram_go) begin
            if (we_lo)
                boot_sram_lo[cpu_addr[10:1]] <= cpu_wdata[7:0];
            boot_sram_rdata_lo <= boot_sram_lo[cpu_addr[10:1]];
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
    // Native 32-bit 64 KB 2-Way L1 Cache + 16->32 Adapter
    // -------------------------------------------------------------------------
    wire                  l1_valid;
    wire                  l1_write;
    wire [MEM_ADDR_W-1:2] l1_addr;
    wire [3:0]            l1_wstrb;
    wire [31:0]           l1_wdata;
    wire                  l1_is_wp;
    wire                  l1_ack;
    wire [31:0]           l1_rdata;
    wire                  ddr2_cpu_ack;
    wire [15:0]           ddr2_cpu_rdata;

    wire c040_cpush = c040_cache_op[2] && c040_cache_op[1];
    wire c040_cinvl = c040_cache_op[2] && !c040_cache_op[1] && (c040_cache_scope == 2'b01);
    wire c040_cinva = c040_cache_op[2] && !c040_cache_op[1] && c040_cache_scope[1];

    wire cache_flushing;
    wire wcb_busy;
    wire snoop_inv_busy;

    m68k_bus16_to_32 #(
        .MEM_ADDR_W (MEM_ADDR_W)
    ) u_bus16_to_32 (
        .cpu_valid (bus_active && sel_ddr2),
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
        .l1_ack    (l1_ack),
        .l1_rdata  (l1_rdata)
    );

    mac_l1_cache #(
        .MEM_ADDR_W (MEM_ADDR_W)
    ) u_l1_cache (
        .clk             (clk_50),
        .rst_n           (rst_n),
        .cache_en        (ddr2_cacheable),
        .flush_req       (reg_flush_pulse || c040_cinva),
        .flushing        (cache_flushing),
        .wcb_drain_req   (c040_cpush),
        .wcb_busy        (wcb_busy),
        .snoop_inv_valid (c040_cinvl),
        .snoop_inv_index (c040_cache_addr[14:4]),
        .snoop_inv_busy  (snoop_inv_busy),
        .req_valid       (l1_valid),
        .req_write       (l1_write),
        .req_addr        (l1_addr),
        .req_wstrb       (l1_wstrb),
        .req_wdata       (l1_wdata),
        .req_is_wp       (l1_is_wp),
        .req_ack         (l1_ack),
        .req_rdata       (l1_rdata),
        .mem_req         (mem_req),
        .mem_we          (mem_we),
        .mem_burst       (mem_burst),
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
        .mem_rvalid      (mem_rvalid),
        .mem_ready       (mem_ready)
    );

    // -------------------------------------------------------------------------
    // System Control Registers ($F001_0000)
    // -------------------------------------------------------------------------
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

    reg [31:0] sys_rd_word;
    always @(*) begin
        case (cpu_addr[5:2])
            4'd0:    sys_rd_word = sys_ctrl_word;
            4'd1:    sys_rd_word = 32'h504D_0201; // PanoMac G2 M1 ID
            4'd3:    sys_rd_word = reg_sys_scratch;
            4'd4:    sys_rd_word = {24'd0, reg_pram_addr};
            default: sys_rd_word = 32'd0;
        endcase
    end

    reg        sys_ack   = 1'b0;
    reg [15:0] sys_rdata = 16'd0;

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            reg_boot_overlay <= 1'b1;
            reg_rom_overlay  <= 1'b0;
            reg_rom_wp       <= 1'b0;
            reg_cache_en     <= 1'b0;
            reg_flush_pulse  <= 1'b0;
            reg_rd_tap       <= 3'd4;
            reg_slot_en      <= 6'b000001;
            reg_pmmu_stub_en <= 1'b1;
            reg_sys_scratch  <= 32'd0;
            reg_pram_addr    <= 8'd0;
            sys_ack          <= 1'b0;
            sys_rdata        <= 16'd0;
        end else begin
            reg_flush_pulse <= 1'b0;
            sys_ack         <= 1'b0;
            if (bus_active && sel_sys_ctrl && !sys_ack) begin
                sys_ack   <= 1'b1;
                sys_rdata <= cpu_addr[1] ? sys_rd_word[15:0] : sys_rd_word[31:16];
                if (is_write) begin
                    case (cpu_addr[5:2])
                        4'd0: begin
                            if (cpu_addr[1]) begin
                                if (we_lo) begin
                                    reg_boot_overlay <= cpu_wdata[0];
                                    reg_rom_overlay  <= cpu_wdata[1];
                                    reg_rom_wp       <= cpu_wdata[2];
                                    reg_cache_en     <= cpu_wdata[4];
                                    reg_flush_pulse  <= cpu_wdata[5];
                                end
                                if (we_hi) begin
                                    reg_rd_tap       <= cpu_wdata[10:8];
                                    reg_slot_en[5:1] <= cpu_wdata[15:11];
                                end
                            end else if (we_hi) begin
                                reg_pmmu_stub_en <= cpu_wdata[15];
                            end
                        end
                        4'd3: begin
                            if (cpu_addr[1]) begin
                                if (we_hi) reg_sys_scratch[15:8]  <= cpu_wdata[15:8];
                                if (we_lo) reg_sys_scratch[7:0]   <= cpu_wdata[7:0];
                            end else begin
                                if (we_hi) reg_sys_scratch[31:24] <= cpu_wdata[15:8];
                                if (we_lo) reg_sys_scratch[23:16] <= cpu_wdata[7:0];
                            end
                        end
                        4'd4: begin
                            if (cpu_addr[1] && we_lo)
                                reg_pram_addr <= cpu_wdata[7:0];
                        end
                        default: ;
                    endcase
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // AHB-Lite Bridge for GPIO/UART ($F001_1000) & SPI Master ($F001_2000)
    // -------------------------------------------------------------------------
    wire        sel_ahb = sel_gpio_uart || sel_spi;
    wire        ahb_ack;
    wire [15:0] ahb_rdata;
    wire        ahb_hsel;
    wire [1:0]  ahb_htrans;
    wire        ahb_hwrite;
    wire [31:0] ahb_haddr;
    wire [31:0] ahb_hwdata;
    wire        ahb_hready;
    wire [31:0] gpio_hrdata, spi_hrdata;
    wire        gpio_hreadyout, spi_hreadyout;
    wire        gpio_hresp, spi_hresp;
    wire        ahb_sel_gpio = ahb_hsel && (ahb_haddr[15:12] == 4'h1);
    wire        ahb_sel_spi  = ahb_hsel && (ahb_haddr[15:12] == 4'h2);
    reg         ahb_dph_spi  = 1'b0;

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n)
            ahb_dph_spi <= 1'b0;
        else if (ahb_hready && ahb_hsel && ahb_htrans[1])
            ahb_dph_spi <= ahb_sel_spi;
    end

    wire [31:0] ahb_hrdata = ahb_dph_spi ? spi_hrdata : gpio_hrdata;
    wire        ahb_hready_in = ahb_dph_spi ? spi_hreadyout : gpio_hreadyout;

    m68k_ahb_bridge u_ahb_bridge (
        .clk       (clk_50),
        .rst_n     (rst_n),
        .req_valid (bus_active && sel_ahb),
        .req_write (is_write),
        .req_addr  (cpu_addr),
        .req_wdata (cpu_wdata),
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
        .req_valid    (bus_active && sel_via1),
        .req_write    (is_write),
        .addr         (cpu_addr[12:0]),
        .we_hi        (we_hi),
        .we_lo        (we_lo),
        .wdata        (cpu_wdata),
        .req_ack      (via1_ack),
        .rdata        (via1_rdata),
        .rtc_enb_n    (rtc_enb_n),
        .rtc_clk      (rtc_clk),
        .rtc_data_out (rtc_data_out),
        .rtc_data_in  (rtc_data_in),
        .tick_1hz     (tick_1hz),
        .porta_strap  (8'hCF), // Quadra 800: (0xCF & 0x56) == 0x46
        .adb_pwr_trig (1'b0),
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
        .mmio_wdata       (8'd0),
        .mmio_we          (1'b0),
        .mmio_clear_dirty (1'b0),
        .mmio_rdata       (),
        .pram_dirty       ()
    );

    mac_via2 #(
        .CPU_CLK_MHZ (CPU_CLK_MHZ)
    ) u_via2 (
        .clk        (clk_50),
        .rst_n      (rst_n),
        .req_valid  (bus_active && sel_via2),
        .req_write  (is_write),
        .addr       (cpu_addr[12:0]),
        .we_hi      (we_hi),
        .we_lo      (we_lo),
        .wdata      (cpu_wdata),
        .req_ack    (via2_ack),
        .rdata      (via2_rdata),
        .slot_irq_n ({5'b11111, ~dafb_vbl_irq}),
        .asc_irq    (asc_irq),
        .esp_irq    (1'b0),
        .esp_drq    (1'b0),
        .power_off  (power_off),
        .via2_irq   (via2_irq)
    );

    mac_asc #(
        .CPU_CLK_MHZ   (CPU_CLK_MHZ),
        .SIM_FAST_TICK (SIM_FAST_TICK)
    ) u_asc (
        .clk_25          (clk_50),
        .rst_n_25        (rst_n),
        .clk_24          (clk_24),
        .rst_n_24        (rst_n_24),
        .req_valid       (bus_active && sel_asc),
        .req_write       (is_write),
        .addr            (cpu_addr[11:0]),
        .we_hi           (we_hi),
        .we_lo           (we_lo),
        .wdata           (cpu_wdata),
        .req_ack         (asc_ack),
        .rdata           (asc_rdata),
        .asc_irq         (asc_irq),
        .audio_bclk      (audio_bclk),
        .audio_daclrc    (audio_daclrc),
        .audio_dacdat    (audio_dacdat),
        .audio_adclrc    (audio_adclrc),
        .dbg_pcm_l       (),
        .dbg_pcm_r       (),
        .dbg_sample_tick ()
    );

    wire sel_any_stub = sel_djmemc || sel_iosb || sel_eth_prom || sel_sonic ||
                        sel_scc || sel_esp || sel_swim2 || sel_dafb;

    mac_q800_io_stubs #(
        .SIM_FAST_TICK (SIM_FAST_TICK),
        .CPU_CLK_MHZ   (CPU_CLK_MHZ)
    ) u_io_stubs (
        .clk          (clk_50),
        .rst_n        (rst_n),
        .req_valid    (bus_active && sel_any_stub),
        .req_write    (is_write),
        .sel_djmemc   (sel_djmemc),
        .sel_iosb     (sel_iosb),
        .sel_eth_prom (sel_eth_prom),
        .sel_sonic    (sel_sonic),
        .sel_scc      (sel_scc),
        .sel_esp      (sel_esp),
        .sel_swim2    (sel_swim2),
        .sel_dafb     (sel_dafb),
        .addr         (cpu_addr[23:0]),
        .we_hi        (we_hi),
        .we_lo        (we_lo),
        .wdata        (cpu_wdata),
        .req_ack      (stubs_ack),
        .rdata        (stubs_rdata),
        .mac_addr     (mac_addr),
        .mon_sense    (mon_sense),
        .dafb_vbl_irq (dafb_vbl_irq)
    );

    // -------------------------------------------------------------------------
    // Misc / Machine ID ($5FFF_FFFC = 0xA55A_2BAD) / Openbus / BERR Ack
    // -------------------------------------------------------------------------
    wire sel_misc = sel_clk_i2c || sel_board_ctrl || sel_mach_id || sel_openbus;
    wire sel_fault = sel_berr || sel_slotB_enet || sel_slotC_mmio || sel_slotD_fpu || sel_slotE_usb;

    reg        misc_ack  = 1'b0;
    reg [15:0] misc_rdata = 16'd0;
    reg        berr_ack  = 1'b0;

    always @(posedge clk_50 or negedge rst_n) begin
        if (!rst_n) begin
            misc_ack   <= 1'b0;
            misc_rdata <= 16'd0;
            berr_ack   <= 1'b0;
        end else begin
            misc_ack <= 1'b0;
            berr_ack <= 1'b0;
            if (bus_active && sel_misc && !misc_ack) begin
                misc_ack <= 1'b1;
                if (sel_mach_id)
                    misc_rdata <= cpu_addr[1] ? 16'h2BAD : 16'hA55A;
                else
                    misc_rdata <= 16'h0000;
            end
            if (bus_active && sel_fault && !berr_ack) begin
                berr_ack <= 1'b1;
            end
        end
    end

    assign cpu_berr   = bus_active && sel_fault;
    assign cpu_clkena = bus_idle ? 1'b1 :
                        sel_boot_rom  ? boot_rom_ack  :
                        sel_boot_sram ? boot_sram_ack :
                        sel_sys_ctrl  ? sys_ack       :
                        sel_ahb       ? ahb_ack       :
                        sel_ddr2      ? ddr2_cpu_ack  :
                        sel_via1      ? via1_ack      :
                        sel_via2      ? via2_ack      :
                        sel_asc       ? asc_ack       :
                        sel_any_stub  ? stubs_ack     :
                        sel_misc      ? misc_ack      :
                        sel_fault     ? berr_ack      : 1'b1;

    assign cpu_rdata_raw = sel_boot_rom  ? boot_rom_rdata :
                           sel_boot_sram ? boot_sram_rdata :
                           sel_sys_ctrl  ? sys_rdata       :
                           sel_ahb       ? ahb_rdata       :
                           sel_ddr2      ? ddr2_cpu_rdata  :
                           sel_via1      ? via1_rdata      :
                           sel_via2      ? via2_rdata      :
                           sel_asc       ? asc_rdata       :
                           sel_any_stub  ? stubs_rdata     :
                           sel_misc      ? misc_rdata      : 16'h0000;

endmodule
