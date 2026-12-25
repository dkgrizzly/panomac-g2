// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Quadra 800 Motherboard I/O Stubs (M1)
// Covers djMEMC ($50F0_E000), IOSB ($50F1_8000), SONIC PROM ($50F0_8000) & stub ($50F0_A000),
// Z8530 SCC ($50F0_C000, $50F0_C020 stride), NCR 53C96 ESP ($50F1_0000), and SWIM2 ($50F1_E000).
// DAFB ($F980_0000) is implemented in rtl/video/mac_dafb_video.v.

`timescale 1ns / 1ps

module mac_q800_io_stubs #(
    parameter integer SIM_FAST_TICK = 0,
    parameter integer CPU_CLK_MHZ   = 50,
    parameter integer ETH_MODE      = 0  // 0=SONIC, 1=NuBus .ENET (hide onboard SONIC)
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
    input  wire [23:0] addr,
    input  wire        we_hi,
    input  wire        we_lo,
    input  wire [15:0] wdata,
    output reg         req_ack,
    output reg  [15:0] rdata,

    // Station MAC address (from G2 factory flash / fallback 02:50:4D:00:00:02)
    input  wire [47:0] mac_addr
);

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

    integer k;
    initial begin
        for (k = 0; k < 16; k = k + 1) begin
            djmemc_regs[k] = 32'd0;
            esp_regs[k]    = 8'd0;
        end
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
        reg [7:0] b0, b1, b2, b3, b4, b5;
        begin
            b0 = bitrev8(mac_addr[47:40]);
            b1 = bitrev8(mac_addr[39:32]);
            b2 = bitrev8(mac_addr[31:24]);
            b3 = bitrev8(mac_addr[23:16]);
            b4 = bitrev8(mac_addr[15:8]);
            b5 = bitrev8(mac_addr[7:0]);
            if (ETH_MODE != 0) begin
                prom_byte = 8'hFF; // Fail ROM CheckPROM so onboard SONIC stays disabled
            end else begin
                case (idx)
                    3'd0:    prom_byte = b0;
                    3'd1:    prom_byte = b1;
                    3'd2:    prom_byte = b2;
                    3'd3:    prom_byte = b3;
                    3'd4:    prom_byte = b4;
                    3'd5:    prom_byte = b5;
                    3'd6:    prom_byte = 8'h00;
                    default: prom_byte = 8'hFF ^ (b0 ^ b1 ^ b2 ^ b3 ^ b4 ^ b5);
                endcase
            end
        end
    endfunction

    wire [7:0]  wr_byte       = we_hi ? wdata[15:8] : wdata[7:0];
    wire [3:0]  esp_reg       = addr[7:4]; // 16-byte stride on Quadra 800 ESP
    wire [5:0]  sonic_reg     = addr[7:2];
    wire [31:0] djmemc_rd_cur = djmemc_regs[addr[5:2]];
    wire [7:0]  esp_rd_cur    = esp_regs[esp_reg];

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
            if (ETH_MODE != 0) begin
                rd_word = 16'h0000;
            end else begin
                case (sonic_reg)
                    6'h00:   rd_word = sonic_cr;
                    6'h28:   rd_word = 16'h0004; // DP83932 silicon revision
                    default: rd_word = 16'h0000;
                endcase
            end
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
            req_ack    <= 1'b0;
            rdata      <= 16'd0;
        end else begin
            req_ack <= 1'b0;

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
                                8'h41, 8'h42, 8'h43, 8'hC1, 8'hC2, 8'hC3: begin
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
                    end
                end
            end
        end
    end

endmodule
