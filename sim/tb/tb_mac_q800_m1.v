// SPDX-License-Identifier: GPL-3.0-or-later
// Icarus Verilog unit testbench for Quadra 800 MMU decoder, VIA2, and Q800 I/O stubs

`timescale 1ns / 1ps

module tb_mac_q800_m1;
    reg clk = 1'b0;
    always #10 clk = ~clk;

    reg rst_n = 1'b0;

    // MMU signals
    reg [31:0] cpu_addr = 32'd0;
    reg [2:0]  cpu_fc   = 3'b101;
    reg        boot_ovl = 1'b0;
    reg        rom_ovl  = 1'b0;
    reg        rom_wp   = 1'b1;
    reg        cache_en = 1'b1;
    reg        mmu_en   = 1'b0;
    reg        mmu_32bit = 1'b1;
    reg [5:0]  slot_en  = 6'b111001; // Slots $9, $C, $D, $E
    reg [11:0] rd_page  = 12'd0;
    reg        rd_active = 1'b1;

    wire sel_boot_rom, sel_boot_sram, sel_sys_ctrl, sel_gpio_uart, sel_spi, sel_clk_i2c;
    wire sel_ddr2, ddr2_cacheable, ddr2_is_wp;
    wire [26:0] ddr2_addr;
    wire sel_via1, sel_via2, sel_eth_prom, sel_sonic, sel_scc, sel_djmemc, sel_esp, sel_asc;
    wire sel_iosb, sel_swim2, sel_dafb, sel_board_ctrl, sel_mach_id, sel_openbus;
    wire sel_slotB_enet, sel_slotC_mmio, sel_slotD_fpu, sel_slotE_usb, sel_berr;

    mac_q800_mmu #(.MEM_ADDR_W(27), .DUAL_HEAD(0)) u_mmu (
        .cpu_addr(cpu_addr), .cpu_fc(cpu_fc),
        .boot_overlay(boot_ovl), .rom_overlay(rom_ovl), .rom_wp(rom_wp), .cache_en(cache_en),
        .mmu_en(mmu_en), .mmu_32bit(mmu_32bit),
        .slot_en(slot_en), .rd_page(rd_page), .rd_active(rd_active),
        .sel_boot_rom(sel_boot_rom), .sel_boot_sram(sel_boot_sram), .sel_sys_ctrl(sel_sys_ctrl),
        .sel_gpio_uart(sel_gpio_uart), .sel_spi(sel_spi), .sel_clk_i2c(sel_clk_i2c),
        .sel_ddr2(sel_ddr2), .ddr2_addr(ddr2_addr), .ddr2_cacheable(ddr2_cacheable), .ddr2_is_wp(ddr2_is_wp),
        .sel_via1(sel_via1), .sel_via2(sel_via2), .sel_eth_prom(sel_eth_prom), .sel_sonic(sel_sonic),
        .sel_scc(sel_scc), .sel_djmemc(sel_djmemc), .sel_esp(sel_esp), .sel_asc(sel_asc),
        .sel_iosb(sel_iosb), .sel_swim2(sel_swim2), .sel_dafb(sel_dafb),
        .sel_board_ctrl(sel_board_ctrl), .sel_mach_id(sel_mach_id), .sel_openbus(sel_openbus),
        .sel_slotB_enet(sel_slotB_enet), .sel_slotC_mmio(sel_slotC_mmio),
        .sel_slotD_fpu(sel_slotD_fpu), .sel_slotE_usb(sel_slotE_usb), .sel_berr(sel_berr)
    );

    // VIA2 signals
    reg        v2_valid = 1'b0, v2_write = 1'b0;
    reg [12:0] v2_addr  = 13'd0;
    reg        v2_wh    = 1'b0, v2_wl = 1'b0;
    reg [15:0] v2_wdata = 16'd0;
    wire       v2_ack;
    wire [15:0] v2_rdata;
    reg [6:0]  slot_irq_n = 7'b1111111;
    reg        asc_irq = 1'b0, esp_irq = 1'b0, esp_drq = 1'b0;
    wire       power_off, via2_irq;

    mac_via2 #(.CPU_CLK_MHZ(50)) u_via2 (
        .clk(clk), .rst_n(rst_n),
        .req_valid(v2_valid), .req_write(v2_write), .addr(v2_addr),
        .we_hi(v2_wh), .we_lo(v2_wl), .wdata(v2_wdata),
        .req_ack(v2_ack), .rdata(v2_rdata),
        .slot_irq_n(slot_irq_n), .asc_irq(asc_irq), .esp_irq(esp_irq), .esp_drq(esp_drq),
        .power_off(power_off), .via2_irq(via2_irq)
    );

    // Q800 I/O stubs
    reg        io_valid = 1'b0, io_write = 1'b0;
    reg [23:0] io_addr  = 24'd0;
    reg        io_wh = 1'b0, io_wl = 1'b0;
    reg [15:0] io_wdata = 16'd0;
    wire       io_ack;
    wire [15:0] io_rdata;

    mac_q800_io_stubs #(.SIM_FAST_TICK(1), .CPU_CLK_MHZ(50)) u_stubs (
        .clk(clk), .rst_n(rst_n),
        .req_valid(io_valid), .req_write(io_write),
        .sel_djmemc(sel_djmemc), .sel_iosb(sel_iosb), .sel_eth_prom(sel_eth_prom),
        .sel_sonic(sel_sonic), .sel_scc(sel_scc), .sel_esp(sel_esp),
        .sel_swim2(sel_swim2),
        .addr(io_addr), .we_hi(io_wh), .we_lo(io_wl), .wdata(io_wdata),
        .req_ack(io_ack), .rdata(io_rdata),
        .mac_addr(48'h02504D000002)
    );

    integer errs = 0;

    task via2_wr;
        input [12:0] a;
        input [7:0]  v;
        begin
            @(negedge clk);
            v2_valid = 1'b1; v2_write = 1'b1; v2_addr = a;
            v2_wh = 1'b1; v2_wl = 1'b0; v2_wdata = {v, v};
            @(posedge clk); while (!v2_ack) @(posedge clk);
            @(negedge clk); v2_valid = 1'b0;
        end
    endtask

    task via2_rd;
        input  [12:0] a;
        output [7:0]  v;
        begin
            @(negedge clk);
            v2_valid = 1'b1; v2_write = 1'b0; v2_addr = a; v2_wh = 1'b0; v2_wl = 1'b0;
            @(posedge clk); while (!v2_ack) @(posedge clk);
            v = v2_rdata[15:8];
            @(negedge clk); v2_valid = 1'b0;
        end
    endtask

    task io_wr16;
        input [31:0] full_a;
        input [15:0] v;
        begin
            @(negedge clk);
            cpu_addr = full_a; io_addr = full_a[23:0];
            io_valid = 1'b1; io_write = 1'b1; io_wh = 1'b1; io_wl = 1'b1; io_wdata = v;
            @(posedge clk); while (!io_ack) @(posedge clk);
            @(negedge clk); io_valid = 1'b0;
        end
    endtask

    task io_rd16;
        input  [31:0] full_a;
        output [15:0] v;
        begin
            @(negedge clk);
            cpu_addr = full_a; io_addr = full_a[23:0];
            io_valid = 1'b1; io_write = 1'b0; io_wh = 1'b0; io_wl = 1'b0;
            @(posedge clk); while (!io_ack) @(posedge clk);
            v = io_rdata;
            @(negedge clk); io_valid = 1'b0;
        end
    endtask

    reg [7:0]  bv;
    reg [15:0] hv;

    initial begin
        repeat (4) @(posedge clk);
        rst_n = 1'b1;

        // 1. MMU checks
        cpu_addr = 32'h03FF_FFF0; #1;
        if (!sel_ddr2 || ddr2_addr !== 27'h3FF_FFF0 || !ddr2_cacheable) begin
            $display("FAIL RAM top decode"); errs = errs + 1;
        end
        cpu_addr = 32'h0400_0000; #1;
        if (!sel_openbus || sel_berr || sel_ddr2) begin
            $display("FAIL >64MB openbus decode"); errs = errs + 1;
        end
        cpu_addr = 32'h4080_002A; #1;
        if (!sel_ddr2 || ddr2_addr !== 27'h400_002A || !ddr2_is_wp) begin
            $display("FAIL Q800 ROM decode"); errs = errs + 1;
        end
        cpu_addr = 32'h5FFF_FFFC; #1;
        if (!sel_mach_id) begin $display("FAIL MachID decode"); errs = errs + 1; end
        cpu_addr = 32'h50F0_0000; #1;
        if (!sel_via1) begin $display("FAIL VIA1 decode"); errs = errs + 1; end
        cpu_addr = 32'h50F0_2000; #1;
        if (!sel_via2) begin $display("FAIL VIA2 decode"); errs = errs + 1; end
        cpu_addr = 32'h50F0_C020; #1;
        if (!sel_scc) begin $display("FAIL SCC decode"); errs = errs + 1; end
        cpu_addr = 32'h50F0_E030; #1;
        if (!sel_djmemc) begin $display("FAIL djMEMC decode"); errs = errs + 1; end
        cpu_addr = 32'h50F1_0000; #1;
        if (!sel_esp) begin $display("FAIL ESP decode"); errs = errs + 1; end
        cpu_addr = 32'h50F1_4000; #1;
        if (!sel_asc) begin $display("FAIL ASC decode"); errs = errs + 1; end
        cpu_addr = 32'h50F1_8600; #1;
        if (!sel_iosb) begin $display("FAIL IOSB decode"); errs = errs + 1; end
        cpu_addr = 32'h50F1_E000; #1;
        if (!sel_swim2) begin $display("FAIL SWIM2 decode"); errs = errs + 1; end
        cpu_addr = 32'hF900_0100; #1;
        if (!sel_ddr2 || ddr2_addr !== 27'h4A0_0100) begin $display("FAIL DAFB VRAM decode"); errs = errs + 1; end
        cpu_addr = 32'hF980_001C; #1;
        if (!sel_dafb) begin $display("FAIL DAFB regs decode"); errs = errs + 1; end
        cpu_addr = 32'hFAFF_0000; #1;
        if (!sel_berr) begin $display("FAIL disabled Slot A BERR"); errs = errs + 1; end
        cpu_addr = 32'hFEFF_0000; #1;
        if (!sel_ddr2 || ddr2_addr !== 27'h418_0000) begin $display("FAIL Slot E DeclROM"); errs = errs + 1; end
        cpu_addr = 32'hE000_0010; #1;
        if (!sel_ddr2 || ddr2_addr !== 27'h520_0010) begin $display("FAIL SuperSlot E RAMDisk"); errs = errs + 1; end

        // 1b. 24-bit logical mode checks (mmu_en=1, mmu_32bit=0)
        mmu_en = 1'b1; mmu_32bit = 1'b0;
        cpu_addr = 32'h0086_C3E0; #1;
        if (!sel_ddr2 || ddr2_addr !== 27'h406_C3E0 || !ddr2_is_wp) begin
            $display("FAIL 24b ROM decode: ddr2=%b addr=%07x wp=%b", sel_ddr2, ddr2_addr, ddr2_is_wp); errs = errs + 1;
        end
        cpu_addr = 32'h00C0_0000; #1;
        if (!sel_slotC_mmio) begin $display("FAIL 24b Slot C MMIO"); errs = errs + 1; end
        cpu_addr = 32'h00CF_FFEC; #1;
        if (!sel_ddr2 || ddr2_addr !== 27'h414_FFEC || !ddr2_is_wp) begin
            $display("FAIL 24b Slot C DeclROM: %07x", ddr2_addr); errs = errs + 1;
        end
        cpu_addr = 32'h00F0_0000; #1;
        if (!sel_via1) begin $display("FAIL 24b VIA1"); errs = errs + 1; end
        cpu_addr = 32'h00FF_000C; #1;
        if (!sel_sys_ctrl) begin $display("FAIL 24b sys_ctrl"); errs = errs + 1; end
        cpu_addr = 32'h00FF_1010; #1;
        if (!sel_gpio_uart) begin $display("FAIL 24b gpio_uart"); errs = errs + 1; end
        cpu_addr = 32'h00FF_2000; #1;
        if (!sel_spi) begin $display("FAIL 24b spi"); errs = errs + 1; end
        cpu_addr = 32'h00FF_3000; #1;
        if (!sel_clk_i2c) begin $display("FAIL 24b clk_i2c"); errs = errs + 1; end
        cpu_addr = 32'h00FF_8000; #1;
        if (!sel_ddr2 || ddr2_addr !== 27'h520_0000) begin $display("FAIL 24b paged RAMDisk"); errs = errs + 1; end
        mmu_en = 1'b0; mmu_32bit = 1'b1;

        // 2. VIA2 slot IRQ routing (bit 6 = Slot $0/DAFB) & _PowerOff
        via2_wr(13'h1C00, 8'h82); // IER: enable CA1/slot IRQ (bit 1)
        slot_irq_n = 7'b0111111;  // Slot $0/DAFB asserts IRQ (bit 6)
        repeat (3) @(posedge clk);
        if (!via2_irq) begin $display("FAIL VIA2 slot IRQ not asserted"); errs = errs + 1; end
        via2_rd(13'h0200, bv);    // BufA
        if (bv !== 8'hBF) begin $display("FAIL VIA2 BufA=%02x expected BF", bv); errs = errs + 1; end
        slot_irq_n = 7'b1111111;
        via2_wr(13'h1A00, 8'h02); // Clear IFR bit 1
        repeat (2) @(posedge clk);
        if (via2_irq) begin $display("FAIL VIA2 slot IRQ did not clear"); errs = errs + 1; end

        // 3. Q800 I/O stubs
        io_wr16(32'h50F0_E030, 16'h1234);
        io_rd16(32'h50F0_E030, hv);
        if (hv !== 16'h1234) begin $display("FAIL djMEMC rw: %04x", hv); errs = errs + 1; end
        io_rd16(32'h50F0_A0A0, hv); // SONIC rev reg 0x28 * 4 = 0xA0
        if (hv !== 16'h0004) begin $display("FAIL SONIC rev: %04x", hv); errs = errs + 1; end
        io_rd16(32'h50F0_8000, hv); // bitrev(0x02) = 0x40
        if (hv[15:8] !== 8'h40) begin $display("FAIL SONIC PROM[0]: %02x", hv[15:8]); errs = errs + 1; end

        if (errs == 0)
            $display("PASS: tb_mac_q800_m1 (MMU 128MB/Q800/DAFB/SuperSlot, VIA2, Q800 I/O stubs)");
        else
            $fatal(1);
        $finish;
    end
endmodule
