// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Quadra 800 Address Decoder & Memory Map (128 MB DDR2, MEM_ADDR_W = 27)
//
// DDR2 Physical Layout:
//   0x0000_0000 - 0x03FF_FFFF (64 MB): Mac System RAM
//   0x0400_0000 - 0x040F_FFFF ( 1 MB): Quadra 800 ROM shadow ($4080_0000, rom_wp)
//   0x0410_0000 - 0x041F_FFFF ( 1 MB): NuBus Decl ROM shadows (rom_wp)
//   0x0420_0000 - 0x049F_FFFF ( 8 MB): USB (4 MB) & ENET/SONIC (4 MB) buffers
//   0x04A0_0000 - 0x051F_FFFF ( 8 MB): VRAM (4 MB DAFB @ $F900_0000 + 4 MB Slot $C)
//   0x0520_0000 - 0x07FF_FFFF (46 MB): PanoRAM / ROMDisk (SuperSlot + paged window)

`timescale 1ns / 1ps

module mac_q800_mmu #(
    parameter integer MEM_ADDR_W = 27,
    parameter integer DUAL_HEAD  = 0
) (
    input  wire [31:0]           cpu_addr,
    input  wire [2:0]            cpu_fc,
    input  wire                  boot_overlay,
    input  wire                  rom_overlay,
    input  wire                  rom_wp,
    input  wire                  cache_en,
    input  wire                  mmu_en,
    input  wire                  mmu_32bit,
    input  wire [5:0]            slot_en,       // [0]=$9, [1]=$A, [2]=$B, [3]=$C, [4]=$D, [5]=$E
    input  wire [11:0]           rd_page,       // 32 KB page index across 46 MB RAMDisk (0..1471)
    input  wire                  rd_active,     // PanoRAM/ROMDisk active flag

    output reg                   sel_boot_rom,
    output reg                   sel_boot_sram,
    output reg                   sel_sys_ctrl,
    output reg                   sel_gpio_uart,
    output reg                   sel_spi,
    output reg                   sel_clk_i2c,

    output reg                   sel_ddr2,
    output reg  [MEM_ADDR_W-1:0] ddr2_addr,
    output reg                   ddr2_cacheable,
    output reg                   ddr2_is_wp,

    output reg                   sel_via1,
    output reg                   sel_via2,
    output reg                   sel_eth_prom,
    output reg                   sel_sonic,
    output reg                   sel_scc,
    output reg                   sel_djmemc,
    output reg                   sel_esp,
    output reg                   sel_asc,
    output reg                   sel_iosb,
    output reg                   sel_swim2,
    output reg                   sel_dafb,
    output reg                   sel_board_ctrl,
    output reg                   sel_mach_id,
    output reg                   sel_openbus,

    output reg                   sel_slotB_enet,
    output reg                   sel_slotC_mmio,
    output reg                   sel_slotD_fpu,
    output reg                   sel_slotE_usb,
    output reg                   sel_berr
);

    wire [3:0] top4   = cpu_addr[31:28];
    wire [7:0] top8   = cpu_addr[31:24];
    wire       is_f0  = (top8 == 8'hF0);
    wire [3:0] nubus_slot = cpu_addr[27:24]; // $9..$E in $F9..$FE or $90..$E0

    // Decl ROM shadow offset inside 1 MB block at DDR2 0x0410_0000 (64 KB..128 KB per slot)
    //   Slot $A: +0x00000, $B: +0x20000, $C: +0x40000, $D: +0x60000, $E: +0x80000
    wire [19:0] decl_off_A = {4'h0, cpu_addr[15:0]};
    wire [19:0] decl_off_B = {4'h2, cpu_addr[15:0]};
    wire [19:0] decl_off_C = {4'h4, cpu_addr[15:0]};
    wire [19:0] decl_off_D = {4'h6, cpu_addr[15:0]};
    wire [19:0] decl_off_E = {4'h8, cpu_addr[15:0]};

    wire is_slot_decl = (cpu_addr[23:16] == 8'hFF);
    wire mode_24bit   = mmu_en && !mmu_32bit && !boot_overlay;
    wire [23:0] a24   = cpu_addr[23:0];

    always @(*) begin
        sel_boot_rom   = 1'b0;
        sel_boot_sram  = 1'b0;
        sel_sys_ctrl   = 1'b0;
        sel_gpio_uart  = 1'b0;
        sel_spi        = 1'b0;
        sel_clk_i2c    = 1'b0;
        sel_ddr2       = 1'b0;
        ddr2_addr      = {MEM_ADDR_W{1'b0}};
        ddr2_cacheable = 1'b0;
        ddr2_is_wp     = 1'b0;
        sel_via1       = 1'b0;
        sel_via2       = 1'b0;
        sel_eth_prom   = 1'b0;
        sel_sonic      = 1'b0;
        sel_scc        = 1'b0;
        sel_djmemc     = 1'b0;
        sel_esp        = 1'b0;
        sel_asc        = 1'b0;
        sel_iosb       = 1'b0;
        sel_swim2      = 1'b0;
        sel_dafb       = 1'b0;
        sel_board_ctrl = 1'b0;
        sel_mach_id    = 1'b0;
        sel_openbus    = 1'b0;
        sel_slotB_enet = 1'b0;
        sel_slotC_mmio = 1'b0;
        sel_slotD_fpu  = 1'b0;
        sel_slotE_usb  = 1'b0;
        sel_berr       = 1'b0;

        // 1. CPU Interrupt Acknowledge ($FFFF_Fxxx) handled externally by CPU
        if (cpu_fc == 3'b111) begin
            sel_openbus = 1'b1;
        // 2. Boot ROM / SRAM / Board Control Region ($F000_0000 - $F001_FFFF)
        end else if (is_f0 && !mode_24bit && cpu_addr[23:16] == 8'h00) begin
            if (cpu_addr[15:12] == 4'h0)
                sel_boot_rom = 1'b1;
            else if (cpu_addr[15:11] == 5'b0010_0)
                sel_boot_sram = 1'b1; // $F000_2000 - $F000_27FF (2 KB)
            else
                sel_openbus = 1'b1;
        end else if (is_f0 && !mode_24bit && cpu_addr[23:16] == 8'h01) begin
            case (cpu_addr[15:12])
                4'h0:    sel_sys_ctrl  = 1'b1;
                4'h1:    sel_gpio_uart = 1'b1;
                4'h2:    sel_spi       = 1'b1;
                4'h3:    sel_clk_i2c   = 1'b1;
                default: sel_openbus   = 1'b1;
            endcase
        // 2b. 24-bit Logical Mode (Quadra 800 _SwapMMUMode(0), MMU32Bit=0)
        end else if (mode_24bit) begin
            if (!a24[23]) begin
                // $00_0000 - $7F_FFFF: 8 MB System RAM (or ROM overlay at $00_0000 - $0F_FFFF)
                if (rom_overlay && a24[22:20] == 3'd0) begin
                    sel_ddr2       = 1'b1;
                    ddr2_addr      = 27'h400_0000 + {7'd0, a24[19:0]};
                    ddr2_cacheable = cache_en;
                    ddr2_is_wp     = rom_wp;
                end else begin
                    sel_ddr2       = 1'b1;
                    ddr2_addr      = {4'd0, a24[22:0]};
                    ddr2_cacheable = cache_en;
                    ddr2_is_wp     = 1'b0;
                end
            end else if (a24[23:20] == 4'h8) begin
                // $80_0000 - $8F_FFFF: 1 MB Quadra 800 ROM
                sel_ddr2       = 1'b1;
                ddr2_addr      = 27'h400_0000 + {7'd0, a24[19:0]};
                ddr2_cacheable = cache_en;
                ddr2_is_wp     = rom_wp;
            end else if (a24[23:20] == 4'h9) begin
                // $90_0000 - $9F_FFFF: Slot $9 DAFB 1 MB VRAM window
                sel_ddr2       = 1'b1;
                ddr2_addr      = 27'h4A0_0000 + {7'd0, a24[19:0]};
                ddr2_cacheable = 1'b0;
                ddr2_is_wp     = 1'b0;
            end else if (a24[23:20] >= 4'hA && a24[23:20] <= 4'hE) begin
                case (a24[23:20])
                    4'hA: begin
                        if (slot_en[1]) begin
                            if (a24[19:16] == 4'hF) begin
                                sel_ddr2       = 1'b1;
                                ddr2_addr      = 27'h410_0000 + {7'd0, decl_off_A};
                                ddr2_cacheable = cache_en;
                                ddr2_is_wp     = rom_wp;
                            end else begin
                                sel_openbus = 1'b1;
                            end
                        end else begin
                            sel_berr = 1'b1;
                        end
                    end
                    4'hB: begin
                        if (slot_en[2]) begin
                            if (a24[19:16] == 4'hF) begin
                                sel_ddr2       = 1'b1;
                                ddr2_addr      = 27'h410_0000 + {7'd0, decl_off_B};
                                ddr2_cacheable = cache_en;
                                ddr2_is_wp     = rom_wp;
                            end else if (a24[19:16] == 4'h0) begin
                                sel_slotB_enet = 1'b1;
                            end else begin
                                sel_openbus = 1'b1;
                            end
                        end else begin
                            sel_berr = 1'b1;
                        end
                    end
                    4'hC: begin
                        if (slot_en[3]) begin
                            if (a24[19:16] == 4'hF) begin
                                sel_ddr2       = 1'b1;
                                ddr2_addr      = 27'h410_0000 + {7'd0, decl_off_C};
                                ddr2_cacheable = cache_en;
                                ddr2_is_wp     = rom_wp;
                            end else if (a24[19:15] == 5'h00) begin
                                sel_slotC_mmio = 1'b1;
                            end else if (DUAL_HEAD != 0 && (a24[19:15] >= 5'h01) && (a24[19:15] <= 5'h1D)) begin
                                sel_ddr2       = 1'b1;
                                ddr2_addr      = 27'h4E0_0000 + {7'd0, (a24[19:15] - 5'd1), a24[14:0]};
                                ddr2_cacheable = 1'b0;
                                ddr2_is_wp     = 1'b0;
                            end else begin
                                sel_openbus = 1'b1;
                            end
                        end else begin
                            sel_berr = 1'b1;
                        end
                    end
                    4'hD: begin
                        if (slot_en[4]) begin
                            if (a24[19:16] == 4'hF) begin
                                sel_ddr2       = 1'b1;
                                ddr2_addr      = 27'h410_0000 + {7'd0, decl_off_D};
                                ddr2_cacheable = cache_en;
                                ddr2_is_wp     = rom_wp;
                            end else if (a24[19:16] == 4'h0) begin
                                sel_slotD_fpu = 1'b1;
                            end else begin
                                sel_openbus = 1'b1;
                            end
                        end else begin
                            sel_berr = 1'b1;
                        end
                    end
                    4'hE: begin
                        if (slot_en[5]) begin
                            if (a24[19:16] == 4'hF) begin
                                sel_ddr2       = 1'b1;
                                ddr2_addr      = 27'h410_0000 + {7'd0, decl_off_E};
                                ddr2_cacheable = cache_en;
                                ddr2_is_wp     = rom_wp;
                            end else if (a24[19:16] == 4'h0) begin
                                sel_slotE_usb = 1'b1;
                            end else begin
                                sel_openbus = 1'b1;
                            end
                        end else begin
                            sel_berr = 1'b1;
                        end
                    end
                    default: sel_berr = 1'b1;
                endcase
            end else begin
                // $F0_0000 - $FF_FFFF: Quadra 800 Motherboard I/O + $FF_xxxx PanoMac control
                if (a24[19:16] == 4'hF) begin
                    if (a24[15] == 1'b1) begin
                        sel_ddr2       = 1'b1;
                        ddr2_addr      = 27'h520_0000 + {rd_page, a24[14:0]};
                        ddr2_cacheable = 1'b0;
                        ddr2_is_wp     = 1'b0;
                    end else begin
                        case (a24[14:12])
                            3'h0:    sel_sys_ctrl   = 1'b1;
                            3'h1:    sel_gpio_uart  = 1'b1;
                            3'h2:    sel_spi        = 1'b1;
                            3'h3:    sel_clk_i2c    = 1'b1;
                            default: sel_board_ctrl = 1'b1;
                        endcase
                    end
                end else begin
                    case (a24[16:12])
                        5'h00, 5'h01: sel_via1     = 1'b1;
                        5'h02, 5'h03: sel_via2     = 1'b1;
                        5'h08, 5'h09: sel_eth_prom = 1'b1;
                        5'h0A, 5'h0B: sel_sonic    = 1'b1;
                        5'h0C, 5'h0D: sel_scc      = 1'b1;
                        5'h0E:        sel_djmemc   = 1'b1;
                        5'h10, 5'h11: sel_esp      = 1'b1;
                        5'h14, 5'h15: sel_asc      = 1'b1;
                        5'h18, 5'h19: sel_iosb     = 1'b1;
                        5'h1E, 5'h1F: sel_swim2    = 1'b1;
                        default:      sel_openbus  = 1'b1;
                    endcase
                end
            end
        // 3. Boot Vector Overlay ($0000_0000 - $0000_0FFF)
        end else if (boot_overlay && cpu_addr[31:12] == 20'd0) begin
            sel_boot_rom = 1'b1;
        // 4. Quadra 800 ROM Overlay ($0000_0000 - $000F_FFFF -> DDR2 0x0400_0000)
        end else if (rom_overlay && cpu_addr[31:20] == 12'd0) begin
            sel_ddr2       = 1'b1;
            ddr2_addr      = 27'h400_0000 + {7'd0, cpu_addr[19:0]};
            ddr2_cacheable = cache_en;
            ddr2_is_wp     = rom_wp;
        // 5. Mac System RAM (64 MB contiguous: 0x0000_0000 - 0x03FF_FFFF)
        end else if (cpu_addr[31:26] == 6'd0) begin
            sel_ddr2       = 1'b1;
            ddr2_addr      = {1'b0, cpu_addr[25:0]};
            ddr2_cacheable = cache_en;
            ddr2_is_wp     = 1'b0;
        // 6. Unpopulated SIMM space (0x0400_0000 - 0x3FFF_FFFF) -> safe openbus (NO BERR)
        end else if (cpu_addr[31:30] == 2'b00) begin
            sel_openbus = 1'b1;
        // 7. Quadra 800 ROM Space ($4000_0000 - $4FFF_FFFF -> 1 MB mirrored @ DDR2 0x0400_0000)
        end else if (top4 == 4'h4) begin
            sel_ddr2       = 1'b1;
            ddr2_addr      = 27'h400_0000 + {7'd0, cpu_addr[19:0]};
            ddr2_cacheable = cache_en;
            ddr2_is_wp     = rom_wp;
        // 8. Quadra 800 Motherboard I/O ($5000_0000 - $5FFF_FFFF)
        end else if (top4 == 4'h5) begin
            if (cpu_addr >= 32'h5FFF_FFF0) begin
                sel_mach_id = 1'b1; // Returns 0xA55A_2BAD (djMEMC / Quadra 800 family)
            end else if (cpu_addr[27:24] == 4'h8) begin
                sel_openbus = 1'b1; // $5800_xxxx diagnostic mirror (no BERR)
            end else if (cpu_addr[19:16] == 4'hF) begin
                // $50FF_xxxx PanoMac board control & 32 KB paged RAMDisk window
                if (cpu_addr[15] == 1'b1) begin
                    sel_ddr2       = 1'b1;
                    ddr2_addr      = 27'h520_0000 + {rd_page, cpu_addr[14:0]};
                    ddr2_cacheable = 1'b0;
                    ddr2_is_wp     = 1'b0;
                end else begin
                    case (cpu_addr[14:12])
                        3'h0:    sel_sys_ctrl   = 1'b1;
                        3'h1:    sel_gpio_uart  = 1'b1;
                        3'h2:    sel_spi        = 1'b1;
                        3'h3:    sel_clk_i2c    = 1'b1;
                        default: sel_board_ctrl = 1'b1;
                    endcase
                end
            end else begin
                // Mirror $500x_xxxx / $50Fx_xxxx across $50xx_xxxx by decoding addr[16:12]
                case (cpu_addr[16:12])
                    5'h00, 5'h01: sel_via1     = 1'b1; // $50F0_0000 - $50F0_1FFF
                    5'h02, 5'h03: sel_via2     = 1'b1; // $50F0_2000 - $50F0_3FFF
                    5'h08, 5'h09: sel_eth_prom = 1'b1; // $50F0_8000 - $50F0_9FFF
                    5'h0A, 5'h0B: sel_sonic    = 1'b1; // $50F0_A000 - $50F0_BFFF
                    5'h0C, 5'h0D: sel_scc      = 1'b1; // $50F0_C000 - $50F0_DFFF
                    5'h0E:        sel_djmemc   = 1'b1; // $50F0_E000 - $50F0_EFFF
                    5'h10, 5'h11: sel_esp      = 1'b1; // $50F1_0000 - $50F1_1FFF
                    5'h14, 5'h15: sel_asc      = 1'b1; // $50F1_4000 - $50F1_5FFF
                    5'h18, 5'h19: sel_iosb     = 1'b1; // $50F1_8000 - $50F1_9FFF
                    5'h1E, 5'h1F: sel_swim2    = 1'b1; // $50F1_E000 - $50F1_FFFF
                    default:      sel_openbus  = 1'b1;
                endcase
            end
        // 9. Slot $9: Quadra 800 DAFB ($F900_0000 4 MB VRAM / $F980_0000 regs)
        end else if (top8 == 8'hF9) begin
            if (cpu_addr[23] == 1'b0) begin
                sel_ddr2       = 1'b1;
                ddr2_addr      = 27'h4A0_0000 + {5'd0, cpu_addr[21:0]};
                ddr2_cacheable = 1'b0;
                ddr2_is_wp     = 1'b0;
            end else begin
                sel_dafb = 1'b1;
            end
        // 10. NuBus Standard Slot Space ($FA00_0000 - $FEFF_FFFF)
        end else if (top8 >= 8'hFA && top8 <= 8'hFE) begin
            case (nubus_slot)
                4'hA: begin
                    if (slot_en[1]) begin
                        if (is_slot_decl) begin
                            sel_ddr2       = 1'b1;
                            ddr2_addr      = 27'h410_0000 + {7'd0, decl_off_A};
                            ddr2_cacheable = cache_en;
                            ddr2_is_wp     = rom_wp;
                        end else begin
                            sel_openbus = 1'b1;
                        end
                    end else begin
                        sel_berr = 1'b1;
                    end
                end
                4'hB: begin
                    if (slot_en[2]) begin
                        if (is_slot_decl) begin
                            sel_ddr2       = 1'b1;
                            ddr2_addr      = 27'h410_0000 + {7'd0, decl_off_B};
                            ddr2_cacheable = cache_en;
                            ddr2_is_wp     = rom_wp;
                        end else begin
                            sel_slotB_enet = 1'b1;
                        end
                    end else begin
                        sel_berr = 1'b1;
                    end
                end
                4'hC: begin
                    if (slot_en[3]) begin
                        if (is_slot_decl) begin
                            sel_ddr2       = 1'b1;
                            ddr2_addr      = 27'h410_0000 + {7'd0, decl_off_C};
                            ddr2_cacheable = cache_en;
                            ddr2_is_wp     = rom_wp;
                        end else if (cpu_addr[23:15] == 9'h000) begin
                            sel_slotC_mmio = 1'b1;
                        end else if (DUAL_HEAD != 0 && (cpu_addr[23:15] >= 9'h001) && (cpu_addr[23:15] <= 9'h080)) begin
                            sel_ddr2       = 1'b1;
                            ddr2_addr      = 27'h4E0_0000 + {4'd0, (cpu_addr[22:15] - 8'd1), cpu_addr[14:0]};
                            ddr2_cacheable = 1'b0;
                            ddr2_is_wp     = 1'b0;
                        end else begin
                            sel_openbus = 1'b1;
                        end
                    end else begin
                        sel_berr = 1'b1;
                    end
                end
                4'hD: begin
                    if (slot_en[4]) begin
                        if (is_slot_decl) begin
                            sel_ddr2       = 1'b1;
                            ddr2_addr      = 27'h410_0000 + {7'd0, decl_off_D};
                            ddr2_cacheable = cache_en;
                            ddr2_is_wp     = rom_wp;
                        end else begin
                            sel_slotD_fpu = 1'b1;
                        end
                    end else begin
                        sel_berr = 1'b1;
                    end
                end
                4'hE: begin
                    if (slot_en[5]) begin
                        if (is_slot_decl) begin
                            sel_ddr2       = 1'b1;
                            ddr2_addr      = 27'h410_0000 + {7'd0, decl_off_E};
                            ddr2_cacheable = cache_en;
                            ddr2_is_wp     = rom_wp;
                        end else begin
                            sel_slotE_usb = 1'b1;
                        end
                    end else begin
                        sel_berr = 1'b1;
                    end
                end
                default: sel_berr = 1'b1;
            endcase
        // 11. NuBus SuperSlot Space ($9000_0000 - $EFFF_FFFF)
        end else if (top4 >= 4'h9 && top4 <= 4'hE) begin
            if (top4 == 4'hE && slot_en[5] && rd_active && (cpu_addr[27:20] < 8'h2E)) begin
                // Direct 46 MB RAMDisk SuperSlot window ($E000_0000 - $E2DF_FFFF)
                sel_ddr2       = 1'b1;
                ddr2_addr      = 27'h520_0000 + {1'b0, cpu_addr[25:0]};
                ddr2_cacheable = 1'b0;
                ddr2_is_wp     = 1'b0;
            end else begin
                sel_berr = 1'b1;
            end
        // 12. Unmapped high space -> Bus Error
        end else begin
            sel_berr = 1'b1;
        end
    end

endmodule
