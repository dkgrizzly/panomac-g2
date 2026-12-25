// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Zero-Wait 16-bit Big-Endian 68k to Native 32-bit L1 Cache Adapter
// Used by Phase 1 TG68K.C so the 64 KB L1 cache exposes a native 32-bit CPU port
// ready for a clean-room pipelined 68040 replacement.

`timescale 1ns / 1ps

module m68k_bus16_to_32 #(
    parameter integer MEM_ADDR_W = 27
) (
    // 16-bit Big-Endian 68k Side (TG68K.C)
    input  wire                  cpu_valid,
    input  wire                  cpu_write,
    input  wire [MEM_ADDR_W-1:1] cpu_addr,
    input  wire                  cpu_uds_n,
    input  wire                  cpu_lds_n,
    input  wire [15:0]           cpu_wdata,
    input  wire                  cpu_is_wp,
    output wire                  cpu_ack,
    output wire [15:0]           cpu_rdata,

    // Native 32-bit L1 Cache Side
    output wire                  l1_valid,
    output wire                  l1_write,
    output wire [MEM_ADDR_W-1:2] l1_addr,
    output wire [3:0]            l1_wstrb,
    output wire [31:0]           l1_wdata,
    output wire                  l1_is_wp,
    input  wire                  l1_ack,
    input  wire [31:0]           l1_rdata
);

    wire upper_half = ~cpu_addr[1];

    assign l1_valid = cpu_valid;
    assign l1_write = cpu_write;
    assign l1_addr  = cpu_addr[MEM_ADDR_W-1:2];
    assign l1_wstrb = upper_half
                    ? {~cpu_uds_n, ~cpu_lds_n, 2'b00}
                    : {2'b00, ~cpu_uds_n, ~cpu_lds_n};
    assign l1_wdata = {cpu_wdata, cpu_wdata};
    assign l1_is_wp = cpu_is_wp;

    assign cpu_ack   = l1_ack;
    assign cpu_rdata = upper_half ? l1_rdata[31:16] : l1_rdata[15:0];

endmodule
