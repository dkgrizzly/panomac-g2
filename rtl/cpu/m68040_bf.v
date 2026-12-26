// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Clean-Room MC68020/68040 Bitfield Unit (area-optimized)
// Supports BFTST, BFEXTU, BFCHG, BFEXTS, BFCLR, BFFFO, BFSET, BFINS.
// Uses thermometer mask tables + minimal shared 64-bit shifters.

`timescale 1ns / 1ps

module m68040_bf (
    input  wire [2:0]  bf_op,     // 0=TST 1=EXTU 2=CHG 3=EXTS 4=CLR 5=FFO 6=SET 7=INS
    input  wire        is_mem,    // 1=memory (64-bit big-endian window), 0=Dn (32-bit wrap)
    input  wire [4:0]  off_bit,   // bit offset within base word/byte (0..31 for Dn, 0..7 for mem)
    input  wire [5:0]  width,     // 1..32 (caller maps encoded 0 -> 32)
    input  wire [63:0] mem_in,    // big-endian memory bytes starting at base byte (bit 63 = offset 0)
    input  wire [31:0] reg_in,    // destination Dn (for reg mode) or source Dn (for BFINS)
    input  wire [31:0] ins_val,   // source value for BFINS (low 'width' bits)
    input  wire        x_in,      // X flag (always preserved by BF*)

    output reg  [63:0] mem_out,
    output reg  [31:0] reg_out,
    output reg  [31:0] dst_val,   // extracted / FFO value to write to Dn (EXTU/EXTS/FFO)
    output wire [4:0]  ccr_out    // {X, N, Z, V=0, C=0}
);

    // Thermometer masks (0 barrel shifters needed)
    reg [31:0] mask_hi32; // top 'width' bits = 1
    reg [31:0] mask_lo32; // bottom 'width' bits = 1
    always @(*) begin
        case (width)
            6'd1:  begin mask_hi32 = 32'h8000_0000; mask_lo32 = 32'h0000_0001; end
            6'd2:  begin mask_hi32 = 32'hC000_0000; mask_lo32 = 32'h0000_0003; end
            6'd3:  begin mask_hi32 = 32'hE000_0000; mask_lo32 = 32'h0000_0007; end
            6'd4:  begin mask_hi32 = 32'hF000_0000; mask_lo32 = 32'h0000_000F; end
            6'd5:  begin mask_hi32 = 32'hF800_0000; mask_lo32 = 32'h0000_001F; end
            6'd6:  begin mask_hi32 = 32'hFC00_0000; mask_lo32 = 32'h0000_003F; end
            6'd7:  begin mask_hi32 = 32'hFE00_0000; mask_lo32 = 32'h0000_007F; end
            6'd8:  begin mask_hi32 = 32'hFF00_0000; mask_lo32 = 32'h0000_00FF; end
            6'd9:  begin mask_hi32 = 32'hFF80_0000; mask_lo32 = 32'h0000_01FF; end
            6'd10: begin mask_hi32 = 32'hFFC0_0000; mask_lo32 = 32'h0000_03FF; end
            6'd11: begin mask_hi32 = 32'hFFE0_0000; mask_lo32 = 32'h0000_07FF; end
            6'd12: begin mask_hi32 = 32'hFFF0_0000; mask_lo32 = 32'h0000_0FFF; end
            6'd13: begin mask_hi32 = 32'hFFF8_0000; mask_lo32 = 32'h0000_1FFF; end
            6'd14: begin mask_hi32 = 32'hFFFC_0000; mask_lo32 = 32'h0000_3FFF; end
            6'd15: begin mask_hi32 = 32'hFFFE_0000; mask_lo32 = 32'h0000_7FFF; end
            6'd16: begin mask_hi32 = 32'hFFFF_0000; mask_lo32 = 32'h0000_FFFF; end
            6'd17: begin mask_hi32 = 32'hFFFF_8000; mask_lo32 = 32'h0001_FFFF; end
            6'd18: begin mask_hi32 = 32'hFFFF_C000; mask_lo32 = 32'h0003_FFFF; end
            6'd19: begin mask_hi32 = 32'hFFFF_E000; mask_lo32 = 32'h0007_FFFF; end
            6'd20: begin mask_hi32 = 32'hFFFF_F000; mask_lo32 = 32'h000F_FFFF; end
            6'd21: begin mask_hi32 = 32'hFFFF_F800; mask_lo32 = 32'h001F_FFFF; end
            6'd22: begin mask_hi32 = 32'hFFFF_FC00; mask_lo32 = 32'h003F_FFFF; end
            6'd23: begin mask_hi32 = 32'hFFFF_FE00; mask_lo32 = 32'h007F_FFFF; end
            6'd24: begin mask_hi32 = 32'hFFFF_FF00; mask_lo32 = 32'h00FF_FFFF; end
            6'd25: begin mask_hi32 = 32'hFFFF_FF80; mask_lo32 = 32'h01FF_FFFF; end
            6'd26: begin mask_hi32 = 32'hFFFF_FFC0; mask_lo32 = 32'h03FF_FFFF; end
            6'd27: begin mask_hi32 = 32'hFFFF_FFE0; mask_lo32 = 32'h07FF_FFFF; end
            6'd28: begin mask_hi32 = 32'hFFFF_FFF0; mask_lo32 = 32'h0FFF_FFFF; end
            6'd29: begin mask_hi32 = 32'hFFFF_FFF8; mask_lo32 = 32'h1FFF_FFFF; end
            6'd30: begin mask_hi32 = 32'hFFFF_FFFC; mask_lo32 = 32'h3FFF_FFFF; end
            6'd31: begin mask_hi32 = 32'hFFFF_FFFE; mask_lo32 = 32'h7FFF_FFFF; end
            default: begin mask_hi32 = 32'hFFFF_FFFF; mask_lo32 = 32'hFFFF_FFFF; end
        endcase
    end

    // Single 64-bit left-align shifter for input window
    wire [63:0] win_raw   = is_mem ? mem_in : {reg_in, reg_in};
    wire [63:0] win_shift = (win_raw << off_bit);

    // Single 32-bit right shifter for unsigned extracted field
    wire [5:0]  rshift_w  = 6'd32 - width;
    wire [31:0] field_u   = (win_shift[63:32] >> rshift_w);

    wire        field_msb = win_shift[63];
    wire [31:0] field_s   = field_msb ? (field_u | ~mask_lo32) : field_u;

    // CLZ32 on MSB-aligned field for BFFFO
    wire [31:0] ffo_bits = win_shift[63:32] & mask_hi32;
    function [5:0] calc_clz32;
        input [31:0] v;
        integer k;
        begin
            calc_clz32 = 6'd32;
            for (k = 0; k < 32; k = k + 1) begin
                if (v[k])
                    calc_clz32 = 6'd31 - k[5:0];
            end
        end
    endfunction
    wire [5:0] ffo_lz  = calc_clz32(ffo_bits);
    wire [5:0] ffo_pos = (ffo_bits == 32'd0) ? width : ffo_lz;

    // Shifted field mask & single combined left-shift for insert data (3 shifters total instead of 9!)
    wire [63:0] mask_in_place = ({mask_hi32, 32'd0} >> off_bit);
    wire [6:0]  ins_lshift    = 7'd64 - {1'b0, width} - {2'd0, off_bit};
    wire [63:0] ins_in_place  = ({32'd0, ins_val & mask_lo32} << ins_lshift[5:0]) & mask_in_place;

    wire [31:0] reg_mask_wrap = mask_in_place[63:32] | mask_in_place[31:0];
    wire [31:0] reg_ins_wrap  = ins_in_place[63:32]  | ins_in_place[31:0];

    always @(*) begin
        mem_out = mem_in;
        reg_out = reg_in;
        dst_val = field_u;
        case (bf_op)
            3'd0: ; // BFTST
            3'd1: dst_val = field_u; // BFEXTU
            3'd2: begin // BFCHG
                mem_out = mem_in ^ mask_in_place;
                reg_out = reg_in ^ reg_mask_wrap;
            end
            3'd3: dst_val = field_s; // BFEXTS
            3'd4: begin // BFCLR
                mem_out = mem_in & ~mask_in_place;
                reg_out = reg_in & ~reg_mask_wrap;
            end
            3'd5: dst_val = {26'd0, ffo_pos}; // BFFFO (caller adds raw offset)
            3'd6: begin // BFSET
                mem_out = mem_in | mask_in_place;
                reg_out = reg_in | reg_mask_wrap;
            end
            3'd7: begin // BFINS
                mem_out = (mem_in & ~mask_in_place) | ins_in_place;
                reg_out = (reg_in & ~reg_mask_wrap) | reg_ins_wrap;
            end
        endcase
    end

    wire        bf_n = (bf_op == 3'd7) ? (width == 6'd32 ? ins_val[31] : ins_val[width - 6'd1]) : field_msb;
    wire        bf_z = (bf_op == 3'd7) ? ((ins_val & mask_lo32) == 32'd0) : (field_u == 32'd0);

    assign ccr_out = {x_in, bf_n, bf_z, 1'b0, 1'b0};

endmodule
