// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Quadra 800 Motherboard I/O Stubs (M1)
// Covers djMEMC ($50F0_E000), IOSB ($50F1_8000), SONIC PROM ($50F0_8000) & stub ($50F0_A000),
// Z8530 SCC ($50F0_C000, $50F0_C020 stride), NCR 53C96 ESP ($50F1_0000), SWIM2 ($50F1_E000),
// and DAFB M1 register/sense/VBL stub ($F980_0000) prior to full M2 scanout.

`timescale 1ns / 1ps

module mac_q800_io_stubs #(
    parameter integer SIM_FAST_TICK = 0,
    parameter integer CPU_CLK_MHZ   = 50
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        req_valid,
    input  wire        req_write,
    input  wire        sel_djmemc,
    input  wire        sel_iosb,
    input  wire        sel_eth_prom,
    input  wire        sel_sonic,
    input  wire        sel_scc,
    input  wire        sel_esp,
    input  wire        sel_swim2,
    input  wire        sel_dafb,
    input  wire [23:0] addr,
    input  wire        we_hi,
    input  wire        we_lo,
    input  wire [15:0] wdata,
    output reg         req_ack,
    output reg  [15:0] rdata,

    // Station MAC address (from G2 factory flash / fallback 02:50:4D:00:00:02)
    input  wire [47:0] mac_addr,
    // Monitor sense for DAFB (3'b110 = Apple 13" 640x480)
    input  wire [2:0]  mon_sense,
    // Active-high VBL interrupt from DAFB stub (wired active-low to VIA2 slot $9)
    output wire        dafb_vbl_irq
);

    // 60.15 Hz VBL tick for DAFB
    localparam [19:0] VBL_CYCS = (SIM_FAST_TICK != 0) ? 20'd16000 :
                                 (CPU_CLK_MHZ >= 48)  ? 20'd831255 :
                                 (CPU_CLK_MHZ >= 38)  ? 20'd665004 : 20'd415627;

    // 1. djMEMC ($50F0_E000): 16 x 32-bit R/W registers
    reg [31:0] djmemc_regs [0:15];

    // 2. IOSB ($50F1_8000): minimal R/W config regs (+0x000, +0x600)
    reg [31:0] iosb_r0   = 32'd0;
    reg [31:0] iosb_r600 = 32'd0;

    // 3. Z8530 SCC (AppleTalk-safe dummy)
    reg [3:0] scc_ptr_a = 4'd0, scc_ptr_b = 4'd0;
    reg [7:0] scc_wr2   = 8'd0;
    reg [7:0] scc_wr12_a = 8'd0, scc_wr13_a = 8'd0, scc_wr14_a = 8'd0, scc_wr15_a = 8'hF8;
    reg [7:0] scc_wr12_b = 8'd0, scc_wr13_b = 8'd0, scc_wr14_b = 8'd0, scc_wr15_b = 8'hF8;

    // 4. NCR 53C96 ESP SCSI safe stub (disconnected / no target response)
    reg [7:0] esp_regs [0:15];
    reg [7:0] esp_stat = 8'h00;
    reg [7:0] esp_int  = 8'h00;

    // 5. SWIM2 safe stub
    reg [4:0] swim_mode = 5'd0;

    // 6. SONIC safe stub ($50F0_A000, 64 x 16-bit regs; silicon rev at reg 0x28 = 0x0004)
    reg [15:0] sonic_cr = 16'h0002; // RST=1 initially

    // 7. DAFB M1 stub ($F980_0000: control/LUT regs + sense + 60.15 Hz VBL)
    reg [31:0] dafb_regs [0:31];
    reg [19:0] vbl_cnt = 20'd0;
    reg        vbl_irq = 1'b0;
    assign dafb_vbl_irq = vbl_irq;

    integer k;
    initial begin
        for (k = 0; k < 16; k = k + 1) begin
            djmemc_regs[k] = 32'd0;
            esp_regs[k]    = 8'd0;
        end
        for (k = 0; k < 32; k = k + 1)
            dafb_regs[k] = 32'd0;
    end

    // Bit-reverse helper for Apple Ethernet PROM (MSB/LSB convention in SONIC PROM)
    function [7:0] bitrev8;
        input [7:0] v;
        begin
            bitrev8 = {v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7]};
        end
    endfunction

    function [7:0] prom_byte;
        input [2:0] idx;
        begin
            case (idx)
                3'd0:    prom_byte = bitrev8(mac_addr[47:40]);
                3'd1:    prom_byte = bitrev8(mac_addr[39:32]);
                3'd2:    prom_byte = bitrev8(mac_addr[31:24]);
                3'd3:    prom_byte = bitrev8(mac_addr[23:16]);
                3'd4:    prom_byte = bitrev8(mac_addr[15:8]);
                3'd5:    prom_byte = bitrev8(mac_addr[7:0]);
                3'd6:    prom_byte = 8'hFF;
                default: prom_byte = 8'hFF;
            endcase
        end
    endfunction

    wire [7:0]  wr_byte       = we_hi ? wdata[15:8] : wdata[7:0];
    wire [3:0]  esp_reg       = addr[7:4]; // 16-byte stride on Quadra 800 ESP
    wire [5:0]  sonic_reg     = addr[7:2];
    wire [4:0]  dafb_idx      = addr[6:2];
    wire [31:0] djmemc_rd_cur = djmemc_regs[addr[5:2]];
    wire [7:0]  esp_rd_cur    = esp_regs[esp_reg];
    wire [31:0] dafb_rd_cur   = dafb_regs[dafb_idx];

    reg [15:0] rd_word;
    reg [7:0]  rd_byte;
    always @(*) begin
        rd_word = 16'd0;
        rd_byte = 8'd0;
        if (sel_djmemc) begin
            rd_word = addr[1] ? djmemc_rd_cur[15:0] : djmemc_rd_cur[31:16];
        end else if (sel_iosb) begin
            if (addr[11:8] == 4'h6)
                rd_word = addr[1] ? iosb_r600[15:0] : iosb_r600[31:16];
            else
                rd_word = addr[1] ? iosb_r0[15:0] : iosb_r0[31:16];
        end else if (sel_eth_prom) begin
            rd_byte = prom_byte(addr[2:0]);
            rd_word = {rd_byte, rd_byte};
        end else if (sel_sonic) begin
            case (sonic_reg)
                6'h00:   rd_word = sonic_cr;
                6'h28:   rd_word = 16'h0004; // DP83932 silicon revision
                default: rd_word = 16'h0000;
            endcase
        end else if (sel_scc) begin
            if (addr[2]) begin
                rd_byte = 8'h00;
            end else if (addr[1]) begin
                case (scc_ptr_a)
                    4'd0:    rd_byte = 8'h7C;
                    4'd1:    rd_byte = 8'h01;
                    4'd2:    rd_byte = scc_wr2;
                    4'd12:   rd_byte = scc_wr12_a;
                    4'd13:   rd_byte = scc_wr13_a;
                    4'd14:   rd_byte = scc_wr14_a;
                    4'd15:   rd_byte = scc_wr15_a;
                    default: rd_byte = 8'h00;
                endcase
            end else begin
                case (scc_ptr_b)
                    4'd0:    rd_byte = 8'h7C;
                    4'd1:    rd_byte = 8'h01;
                    4'd2:    rd_byte = scc_wr2;
                    4'd12:   rd_byte = scc_wr12_b;
                    4'd13:   rd_byte = scc_wr13_b;
                    4'd14:   rd_byte = scc_wr14_b;
                    4'd15:   rd_byte = scc_wr15_b;
                    default: rd_byte = 8'h00;
                endcase
            end
            rd_word = {rd_byte, rd_byte};
        end else if (sel_esp) begin
            case (esp_reg)
                4'h4:    rd_byte = esp_stat; // Status
                4'h5:    rd_byte = esp_int;  // IntStatus
                4'h7:    rd_byte = 8'h00;    // FIFO flags: empty
                default: rd_byte = esp_rd_cur;
            endcase
            rd_word = {rd_byte, rd_byte};
        end else if (sel_swim2) begin
            rd_word = {3'b000, swim_mode, 3'b000, swim_mode};
        end else if (sel_dafb) begin
            if (addr[11:0] == 12'h01C || addr[11:0] == 12'h01E) begin
                // Monitor sense register (Q800 DAFB +0x1C)
                rd_word = addr[1] ? {13'd0, mon_sense} : 16'd0;
            end else if (addr[11:0] == 12'h104 || addr[11:0] == 12'h106) begin
                rd_word = addr[1] ? {15'd0, vbl_irq} : 16'd0;
            end else begin
                rd_word = addr[1] ? dafb_rd_cur[15:0] : dafb_rd_cur[31:16];
            end
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            iosb_r0    <= 32'd0;
            iosb_r600  <= 32'd0;
            scc_ptr_a  <= 4'd0;
            scc_ptr_b  <= 4'd0;
            scc_wr2    <= 8'd0;
            scc_wr12_a <= 8'd0; scc_wr13_a <= 8'd0; scc_wr14_a <= 8'd0; scc_wr15_a <= 8'hF8;
            scc_wr12_b <= 8'd0; scc_wr13_b <= 8'd0; scc_wr14_b <= 8'd0; scc_wr15_b <= 8'hF8;
            esp_stat   <= 8'h00;
            esp_int    <= 8'h00;
            swim_mode  <= 5'd0;
            sonic_cr   <= 16'h0002;
            vbl_cnt    <= 20'd0;
            vbl_irq    <= 1'b0;
            req_ack    <= 1'b0;
            rdata      <= 16'd0;
        end else begin
            req_ack <= 1'b0;

            if (vbl_cnt == (VBL_CYCS - 20'd1)) begin
                vbl_cnt <= 20'd0;
                vbl_irq <= 1'b1;
            end else begin
                vbl_cnt <= vbl_cnt + 20'd1;
            end

            if (req_valid && !req_ack) begin
                req_ack <= 1'b1;
                rdata   <= rd_word;
                if (!req_write && sel_esp && esp_reg == 4'h5) begin
                    esp_stat[7] <= 1'b0;
                    esp_int     <= 8'h00;
                end
                if (req_write) begin
                    if (sel_djmemc) begin
                        if (addr[1]) begin
                            if (we_hi) djmemc_regs[addr[5:2]][15:8] <= wdata[15:8];
                            if (we_lo) djmemc_regs[addr[5:2]][7:0]  <= wdata[7:0];
                        end else begin
                            if (we_hi) djmemc_regs[addr[5:2]][31:24] <= wdata[15:8];
                            if (we_lo) djmemc_regs[addr[5:2]][23:16] <= wdata[7:0];
                        end
                    end else if (sel_iosb) begin
                        if (addr[11:8] == 4'h6) begin
                            if (addr[1]) begin
                                if (we_hi) iosb_r600[15:8] <= wdata[15:8];
                                if (we_lo) iosb_r600[7:0]  <= wdata[7:0];
                            end else begin
                                if (we_hi) iosb_r600[31:24] <= wdata[15:8];
                                if (we_lo) iosb_r600[23:16] <= wdata[7:0];
                            end
                        end else begin
                            if (addr[1]) begin
                                if (we_hi) iosb_r0[15:8] <= wdata[15:8];
                                if (we_lo) iosb_r0[7:0]  <= wdata[7:0];
                            end else begin
                                if (we_hi) iosb_r0[31:24] <= wdata[15:8];
                                if (we_lo) iosb_r0[23:16] <= wdata[7:0];
                            end
                        end
                    end else if (sel_sonic) begin
                        if (sonic_reg == 6'h00)
                            sonic_cr <= wdata;
                    end else if (sel_scc && !addr[2]) begin
                        if (addr[1]) begin
                            if (scc_ptr_a == 4'd0) begin
                                scc_ptr_a <= wr_byte[3:0];
                            end else begin
                                case (scc_ptr_a)
                                    4'd2:    scc_wr2    <= wr_byte;
                                    4'd12:   scc_wr12_a <= wr_byte;
                                    4'd13:   scc_wr13_a <= wr_byte;
                                    4'd14:   scc_wr14_a <= wr_byte;
                                    4'd15:   scc_wr15_a <= wr_byte;
                                    default: ;
                                endcase
                                scc_ptr_a <= 4'd0;
                            end
                        end else begin
                            if (scc_ptr_b == 4'd0) begin
                                scc_ptr_b <= wr_byte[3:0];
                            end else begin
                                case (scc_ptr_b)
                                    4'd2:    scc_wr2    <= wr_byte;
                                    4'd12:   scc_wr12_b <= wr_byte;
                                    4'd13:   scc_wr13_b <= wr_byte;
                                    4'd14:   scc_wr14_b <= wr_byte;
                                    4'd15:   scc_wr15_b <= wr_byte;
                                    default: ;
                                endcase
                                scc_ptr_b <= 4'd0;
                            end
                        end
                    end else if (sel_esp) begin
                        esp_regs[esp_reg] <= wr_byte;
                        if (esp_reg == 4'h3) begin
                            case (wr_byte)
                                8'h41, 8'h42, 8'h43: begin
                                    esp_stat <= 8'h80; // IRQ
                                    esp_int  <= 8'h20; // Disconnect / selection timeout
                                end
                                8'h03: begin
                                    esp_stat <= 8'h80; // IRQ
                                    esp_int  <= 8'h80; // SCSI Bus Reset
                                end
                                8'h00, 8'h02: begin
                                    esp_stat <= 8'h00;
                                    esp_int  <= 8'h00;
                                end
                                default: ;
                            endcase
                        end
                    end else if (sel_swim2) begin
                        swim_mode <= wr_byte[4:0];
                    end else if (sel_dafb) begin
                        if (addr[11:0] == 12'h104 || addr[11:0] == 12'h106 ||
                            addr[11:0] == 12'h108 || addr[11:0] == 12'h10A) begin
                            vbl_irq <= 1'b0;
                        end else if (addr[1]) begin
                            if (we_hi) dafb_regs[dafb_idx][15:8] <= wdata[15:8];
                            if (we_lo) dafb_regs[dafb_idx][7:0]  <= wdata[7:0];
                        end else begin
                            if (we_hi) dafb_regs[dafb_idx][31:24] <= wdata[15:8];
                            if (we_lo) dafb_regs[dafb_idx][23:16] <= wdata[7:0];
                        end
                    end
                end
            end
        end
    end

endmodule
