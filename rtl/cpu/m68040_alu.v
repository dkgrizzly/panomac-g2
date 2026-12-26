// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Clean-Room MC68040 Integer ALU, Barrel Shifter, BCD, and Bit Unit
// Single-cycle combinational datapath sized for 50 MHz (20 ns) on Spartan-6.

`timescale 1ns / 1ps

module m68040_alu (
    input  wire [4:0]  op,
    input  wire [1:0]  size,      // 00=.B, 01=.W, 10=.L
    input  wire [1:0]  sub_op,    // bit ops: 0=BTST, 1=BCHG, 2=BCLR, 3=BSET
    input  wire [31:0] dst,       // destination / operand A
    input  wire [31:0] src,       // source / operand B / shift count / bit index
    input  wire [4:0]  ccr_in,    // {X, N, Z, V, C}
    input  wire [3:0]  cond_code, // Bcc/DBcc/Scc/TRAPcc condition
    output reg  [31:0] result,
    output reg  [4:0]  ccr_out,   // {X, N, Z, V, C}
    output wire        cond_true
);

    localparam [4:0]
        OP_PASS  = 5'd0,
        OP_ADD   = 5'd1,
        OP_ADDX  = 5'd2,
        OP_SUB   = 5'd3,
        OP_SUBX  = 5'd4,
        OP_CMP   = 5'd5,
        OP_NEG   = 5'd6,
        OP_NEGX  = 5'd7,
        OP_NOT   = 5'd8,
        OP_AND   = 5'd9,
        OP_OR    = 5'd10,
        OP_EOR   = 5'd11,
        OP_EXT_W = 5'd12,
        OP_EXT_L = 5'd13,
        OP_EXTB  = 5'd14,
        OP_SWAP  = 5'd15,
        OP_ASL   = 5'd16,
        OP_ASR   = 5'd17,
        OP_LSL   = 5'd18,
        OP_LSR   = 5'd19,
        OP_ROL   = 5'd20,
        OP_ROR   = 5'd21,
        OP_ROXL  = 5'd22,
        OP_ROXR  = 5'd23,
        OP_ABCD  = 5'd24,
        OP_SBCD  = 5'd25,
        OP_NBCD  = 5'd26,
        OP_PACK  = 5'd27,
        OP_UNPK  = 5'd28,
        OP_BIT   = 5'd29,
        OP_TAS   = 5'd30;

    wire x_in = ccr_in[4];
    wire n_in = ccr_in[3];
    wire z_in = ccr_in[2];
    wire v_in = ccr_in[1];
    wire c_in = ccr_in[0];

    // Condition code evaluator (MC68000/040 standard table)
    reg cond_r;
    always @(*) begin
        case (cond_code)
            4'h0: cond_r = 1'b1;                                   // T
            4'h1: cond_r = 1'b0;                                   // F
            4'h2: cond_r = !c_in && !z_in;                         // HI
            4'h3: cond_r =  c_in ||  z_in;                         // LS
            4'h4: cond_r = !c_in;                                  // CC / HS
            4'h5: cond_r =  c_in;                                  // CS / LO
            4'h6: cond_r = !z_in;                                  // NE
            4'h7: cond_r =  z_in;                                  // EQ
            4'h8: cond_r = !v_in;                                  // VC
            4'h9: cond_r =  v_in;                                  // VS
            4'hA: cond_r = !n_in;                                  // PL
            4'hB: cond_r =  n_in;                                  // MI
            4'hC: cond_r = (n_in == v_in);                         // GE
            4'hD: cond_r = (n_in != v_in);                         // LT
            4'hE: cond_r = !z_in && (n_in == v_in);                // GT
            4'hF: cond_r =  z_in || (n_in != v_in);                // LE
        endcase
    end
    assign cond_true = cond_r;

    // Sized operand extraction
    wire [31:0] dst_m = (size == 2'b00) ? {24'd0, dst[7:0]}  :
                        (size == 2'b01) ? {16'd0, dst[15:0]} : dst;
    wire [31:0] src_m = (size == 2'b00) ? {24'd0, src[7:0]}  :
                        (size == 2'b01) ? {16'd0, src[15:0]} : src;

    wire dst_msb = (size == 2'b00) ? dst[7]  :
                   (size == 2'b01) ? dst[15] : dst[31];
    wire src_msb = (size == 2'b00) ? src[7]  :
                   (size == 2'b01) ? src[15] : src[31];

    // Add / Sub datapath (33-bit carry)
    wire is_neg_op = (op == OP_NEG) || (op == OP_NEGX);
    wire is_sub_op = (op == OP_SUB) || (op == OP_SUBX) || (op == OP_CMP) || is_neg_op;
    wire use_x     = (op == OP_ADDX) || (op == OP_SUBX) || (op == OP_NEGX);
    wire [31:0] add_a = is_neg_op ? 32'd0 : dst_m;
    wire [31:0] add_b = is_neg_op ? dst_m : src_m;
    wire [32:0] add_sum = {1'b0, add_a} + {1'b0, add_b} + {32'd0, (use_x ? x_in : 1'b0)};
    wire [32:0] sub_dif = {1'b0, add_a} - {1'b0, add_b} - {32'd0, (use_x ? x_in : 1'b0)};
    wire [32:0] as_raw  = is_sub_op ? sub_dif : add_sum;
    wire [31:0] as_res  = (size == 2'b00) ? {dst[31:8],  as_raw[7:0]}  :
                          (size == 2'b01) ? {dst[31:16], as_raw[15:0]} : as_raw[31:0];
    wire as_n = (size == 2'b00) ? as_raw[7]  :
                (size == 2'b01) ? as_raw[15] : as_raw[31];
    wire as_z = (size == 2'b00) ? (as_raw[7:0]  == 8'd0)  :
                (size == 2'b01) ? (as_raw[15:0] == 16'd0) : (as_raw[31:0] == 32'd0);
    wire as_c = (size == 2'b00) ? as_raw[8]  :
                (size == 2'b01) ? as_raw[16] : as_raw[32];
    wire add_a_msb = is_neg_op ? 1'b0 : dst_msb;
    wire add_b_msb = is_neg_op ? dst_msb : src_msb;
    wire as_v = is_sub_op ? ((add_a_msb != add_b_msb) && (as_n != add_a_msb)) :
                            ((add_a_msb == add_b_msb) && (as_n != add_a_msb));

    // Shift / Rotate unit (count 0..63)
    wire [5:0] sh_cnt = src[5:0];
    wire [5:0] width  = (size == 2'b00) ? 6'd8 : (size == 2'b01) ? 6'd16 : 6'd32;
    wire       sh_nz  = (sh_cnt != 6'd0);

    // Modulo helpers for ROL/ROR (mod 8/16/32) and ROXL/ROXR (mod 9/17/33)
    wire [5:0] rot_eff = (size == 2'b00) ? {3'b0, sh_cnt[2:0]} :
                         (size == 2'b01) ? {2'b0, sh_cnt[3:0]} : {1'b0, sh_cnt[4:0]};

    function [5:0] mod_wp1;
        input [5:0] cnt;
        input [1:0] sz;
        reg   [5:0] t;
        begin
            t = cnt;
            if (sz == 2'b00) begin
                if (t >= 6'd54) t = t - 6'd54;
                else if (t >= 6'd45) t = t - 6'd45;
                else if (t >= 6'd36) t = t - 6'd36;
                else if (t >= 6'd27) t = t - 6'd27;
                else if (t >= 6'd18) t = t - 6'd18;
                else if (t >= 6'd9)  t = t - 6'd9;
            end else if (sz == 2'b01) begin
                if (t >= 6'd51) t = t - 6'd51;
                else if (t >= 6'd34) t = t - 6'd34;
                else if (t >= 6'd17) t = t - 6'd17;
            end else begin
                if (t >= 6'd33) t = t - 6'd33;
            end
            mod_wp1 = t;
        end
    endfunction

    wire [5:0] rox_eff = mod_wp1(sh_cnt, size);

    // Single shared 65-bit right funnel shifter (collapses 29 shifters -> 1)
    reg [64:0] funnel_in;
    reg [5:0]  funnel_amt;
    reg [5:0]  rot_eff_ext;
    reg [5:0]  width_p1;
    reg [31:0] sh_mask_top;
    reg        sh_x, sh_c, sh_v;
    reg [31:0] sh_res_m;

    always @(*) begin
        rot_eff_ext = (size == 2'b00) ? {3'd0, rot_eff[2:0]} :
                      (size == 2'b01) ? {2'd0, rot_eff[3:0]} : {1'b0, rot_eff[4:0]};
        width_p1    = width + 6'd1;
        funnel_in   = 65'd0;
        funnel_amt  = 6'd0;

        case (op)
            OP_LSL, OP_ASL: begin
                funnel_in  = {1'b0, dst_m, 32'd0};
                funnel_amt = (sh_cnt >= 6'd32) ? 6'd0 : (6'd32 - sh_cnt);
            end
            OP_LSR: begin
                funnel_in  = {33'd0, dst_m};
                funnel_amt = (sh_cnt >= width) ? 6'd32 : sh_cnt;
            end
            OP_ASR: begin
                funnel_in  = (size == 2'b00) ? {{57{dst_msb}}, dst[7:0]} :
                             (size == 2'b01) ? {{49{dst_msb}}, dst[15:0]} :
                                               {{33{dst_msb}}, dst[31:0]};
                funnel_amt = (sh_cnt >= width) ? width : sh_cnt;
            end
            OP_ROL: begin
                funnel_in  = (size == 2'b00) ? {1'b0, {8{dst[7:0]}}} :
                             (size == 2'b01) ? {1'b0, {4{dst[15:0]}}} :
                                               {1'b0, dst, dst};
                funnel_amt = (rot_eff_ext == 6'd0) ? 6'd0 : (width - rot_eff_ext);
            end
            OP_ROR: begin
                funnel_in  = (size == 2'b00) ? {1'b0, {8{dst[7:0]}}} :
                             (size == 2'b01) ? {1'b0, {4{dst[15:0]}}} :
                                               {1'b0, dst, dst};
                funnel_amt = rot_eff_ext;
            end
            OP_ROXL: begin
                funnel_in  = (size == 2'b00) ? {48'd0, dst[7:0],  x_in, dst[7:0]} :
                             (size == 2'b01) ? {32'd0, dst[15:0], x_in, dst[15:0]} :
                                               {dst[31:0], x_in, dst[31:0]};
                funnel_amt = (rox_eff == 6'd0) ? 6'd0 : (width_p1 - rox_eff);
            end
            OP_ROXR: begin
                funnel_in  = (size == 2'b00) ? {48'd0, dst[7:0],  x_in, dst[7:0]} :
                             (size == 2'b01) ? {32'd0, dst[15:0], x_in, dst[15:0]} :
                                               {dst[31:0], x_in, dst[31:0]};
                funnel_amt = rox_eff;
            end
            default: begin
                funnel_in  = 65'd0;
                funnel_amt = 6'd0;
            end
        endcase
    end

    wire [64:0] funnel_out = funnel_in >> funnel_amt;

    // Thermometer mask for ASL overflow check (0 barrel shifters needed)
    reg [31:0] asl_ovf_mask;
    always @(*) begin
        case (width - sh_cnt)
            6'd1:  asl_ovf_mask = 32'hFFFF_FFFF;
            6'd2:  asl_ovf_mask = 32'hFFFF_FFFE;
            6'd3:  asl_ovf_mask = 32'hFFFF_FFFC;
            6'd4:  asl_ovf_mask = 32'hFFFF_FFF8;
            6'd5:  asl_ovf_mask = 32'hFFFF_FFF0;
            6'd6:  asl_ovf_mask = 32'hFFFF_FFE0;
            6'd7:  asl_ovf_mask = 32'hFFFF_FFC0;
            6'd8:  asl_ovf_mask = 32'hFFFF_FF80;
            6'd9:  asl_ovf_mask = 32'hFFFF_FF00;
            6'd10: asl_ovf_mask = 32'hFFFF_FE00;
            6'd11: asl_ovf_mask = 32'hFFFF_FC00;
            6'd12: asl_ovf_mask = 32'hFFFF_F800;
            6'd13: asl_ovf_mask = 32'hFFFF_F000;
            6'd14: asl_ovf_mask = 32'hFFFF_E000;
            6'd15: asl_ovf_mask = 32'hFFFF_C000;
            6'd16: asl_ovf_mask = 32'hFFFF_8000;
            6'd17: asl_ovf_mask = 32'hFFFF_0000;
            6'd18: asl_ovf_mask = 32'hFFFE_0000;
            6'd19: asl_ovf_mask = 32'hFFFC_0000;
            6'd20: asl_ovf_mask = 32'hFFF8_0000;
            6'd21: asl_ovf_mask = 32'hFFF0_0000;
            6'd22: asl_ovf_mask = 32'hFFE0_0000;
            6'd23: asl_ovf_mask = 32'hFFC0_0000;
            6'd24: asl_ovf_mask = 32'hFF80_0000;
            6'd25: asl_ovf_mask = 32'hFF00_0000;
            6'd26: asl_ovf_mask = 32'hFE00_0000;
            6'd27: asl_ovf_mask = 32'hFC00_0000;
            6'd28: asl_ovf_mask = 32'hF800_0000;
            6'd29: asl_ovf_mask = 32'hF000_0000;
            6'd30: asl_ovf_mask = 32'hE000_0000;
            6'd31: asl_ovf_mask = 32'hC000_0000;
            default: asl_ovf_mask = 32'h8000_0000;
        endcase
    end

    always @(*) begin
        sh_res_m    = dst_m;
        sh_x        = x_in;
        sh_c        = 1'b0;
        sh_v        = 1'b0;
        sh_mask_top = 32'd0;

        case (op)
            OP_LSL, OP_ASL: begin
                if (sh_nz) begin
                    if (sh_cnt < width) begin
                        sh_res_m = (size == 2'b00) ? {24'd0, funnel_out[7:0]} :
                                   (size == 2'b01) ? {16'd0, funnel_out[15:0]} : funnel_out[31:0];
                        sh_c     = dst_m[width - sh_cnt];
                        if (op == OP_ASL) begin
                            sh_mask_top = (size == 2'b00) ? (asl_ovf_mask & 32'h0000_00FF) :
                                          (size == 2'b01) ? (asl_ovf_mask & 32'h0000_FFFF) : asl_ovf_mask;
                            sh_v = ((dst_m & sh_mask_top) != 32'd0) && ((dst_m & sh_mask_top) != sh_mask_top);
                        end
                    end else if (sh_cnt == width) begin
                        sh_res_m = 32'd0;
                        sh_c     = dst_m[0];
                        if (op == OP_ASL) sh_v = (dst_m != 32'd0);
                    end else begin
                        sh_res_m = 32'd0;
                        sh_c     = 1'b0;
                        if (op == OP_ASL) sh_v = (dst_m != 32'd0);
                    end
                    sh_x = sh_c;
                end
            end

            OP_LSR: begin
                if (sh_nz) begin
                    if (sh_cnt < width) begin
                        sh_res_m = funnel_out[31:0];
                        sh_c     = dst_m[sh_cnt - 6'd1];
                    end else if (sh_cnt == width) begin
                        sh_res_m = 32'd0;
                        sh_c     = dst_msb;
                    end else begin
                        sh_res_m = 32'd0;
                        sh_c     = 1'b0;
                    end
                    sh_x = sh_c;
                end
            end

            OP_ASR: begin
                if (sh_nz) begin
                    if (sh_cnt < width) begin
                        sh_res_m = (size == 2'b00) ? {24'd0, funnel_out[7:0]} :
                                   (size == 2'b01) ? {16'd0, funnel_out[15:0]} : funnel_out[31:0];
                        sh_c     = dst_m[sh_cnt - 6'd1];
                    end else begin
                        sh_res_m = dst_msb ? 32'hFFFF_FFFF : 32'd0;
                        sh_c     = dst_msb;
                    end
                    sh_x = sh_c;
                end
            end

            OP_ROL: begin
                if (sh_nz) begin
                    sh_res_m = (size == 2'b00) ? {24'd0, funnel_out[7:0]} :
                               (size == 2'b01) ? {16'd0, funnel_out[15:0]} : funnel_out[31:0];
                    sh_c = sh_res_m[0];
                end
            end

            OP_ROR: begin
                if (sh_nz) begin
                    sh_res_m = (size == 2'b00) ? {24'd0, funnel_out[7:0]} :
                               (size == 2'b01) ? {16'd0, funnel_out[15:0]} : funnel_out[31:0];
                    sh_c = (size == 2'b00) ? sh_res_m[7] : (size == 2'b01) ? sh_res_m[15] : sh_res_m[31];
                end
            end

            OP_ROXL, OP_ROXR: begin
                if (!sh_nz || rox_eff == 6'd0) begin
                    sh_res_m = dst_m;
                    sh_c     = x_in;
                    sh_x     = x_in;
                end else if (size == 2'b00) begin
                    sh_res_m = {24'd0, funnel_out[7:0]};
                    sh_x     = funnel_out[8];
                    sh_c     = funnel_out[8];
                end else if (size == 2'b01) begin
                    sh_res_m = {16'd0, funnel_out[15:0]};
                    sh_x     = funnel_out[16];
                    sh_c     = funnel_out[16];
                end else begin
                    sh_res_m = funnel_out[31:0];
                    sh_x     = funnel_out[32];
                    sh_c     = funnel_out[32];
                end
            end

            default: ;
        endcase
    end

    wire [31:0] sh_res_full = (size == 2'b00) ? {dst[31:8],  sh_res_m[7:0]}  :
                              (size == 2'b01) ? {dst[31:16], sh_res_m[15:0]} : sh_res_m;
    wire sh_n = (size == 2'b00) ? sh_res_m[7]  :
                (size == 2'b01) ? sh_res_m[15] : sh_res_m[31];
    wire sh_z = (size == 2'b00) ? (sh_res_m[7:0]  == 8'd0)  :
                (size == 2'b01) ? (sh_res_m[15:0] == 16'd0) : (sh_res_m[31:0] == 32'd0);

    // BCD unit (ABCD, SBCD, NBCD)
    wire [7:0] bcd_a = (op == OP_NBCD) ? 8'd0 : dst[7:0];
    wire [7:0] bcd_b = (op == OP_NBCD) ? dst[7:0] : src[7:0];
    reg  [4:0] bcd_lo;
    reg  [4:0] bcd_hi;
    reg  [7:0] bcd_res;
    reg        bcd_c;
    reg  [8:0] bcd_bin;
    reg        bcd_half;
    always @(*) begin
        bcd_lo   = 5'd0;
        bcd_hi   = 5'd0;
        bcd_res  = 8'd0;
        bcd_c    = 1'b0;
        bcd_bin  = 9'd0;
        bcd_half = 1'b0;
        if (op == OP_ABCD) begin
            bcd_lo = {1'b0, bcd_a[3:0]} + {1'b0, bcd_b[3:0]} + {4'd0, x_in};
            if (bcd_lo > 5'd9) begin
                bcd_lo   = bcd_lo + 5'd6;
            end
            bcd_hi = {1'b0, bcd_a[7:4]} + {1'b0, bcd_b[7:4]} + {4'd0, bcd_lo[4]};
            if (bcd_hi > 5'd9) begin
                bcd_hi = bcd_hi + 5'd6;
                bcd_c  = 1'b1;
            end
            bcd_res = {bcd_hi[3:0], bcd_lo[3:0]};
        end else begin
            // SBCD / NBCD (MC68000/040 exact)
            bcd_bin = {1'b0, bcd_a} - {1'b0, bcd_b} - {8'd0, x_in};
            bcd_lo  = {1'b0, bcd_a[3:0]} - {1'b0, bcd_b[3:0]} - {4'd0, x_in};
            bcd_half = bcd_lo[4];
            if (bcd_half) bcd_bin = bcd_bin - 9'd6;
            bcd_c = bcd_bin[8];
            if (bcd_c) bcd_bin = bcd_bin - 9'd96;
            bcd_res = bcd_bin[7:0];
        end
    end

    // PACK / UNPK
    wire [15:0] pack_sum = dst[15:0] + src[15:0];
    wire [7:0]  pack_res = {pack_sum[11:8], pack_sum[3:0]};
    wire [15:0] unpk_res = {4'd0, dst[7:4], 4'd0, dst[3:0]} + src[15:0];

    // Bit ops (BTST/BCHG/BCLR/BSET)
    wire [4:0]  bit_idx  = src[4:0];
    wire [31:0] bit_mask = (32'd1 << bit_idx);
    wire        bit_old  = dst[bit_idx];
    wire [31:0] bit_res  = (sub_op == 2'd1) ? (dst ^ bit_mask) :
                           (sub_op == 2'd2) ? (dst & ~bit_mask) :
                           (sub_op == 2'd3) ? (dst | bit_mask) : dst;

    // Logic ops
    reg [31:0] log_res_m;
    always @(*) begin
        case (op)
            OP_NOT:  log_res_m = ~dst_m;
            OP_AND:  log_res_m = dst_m & src_m;
            OP_OR:   log_res_m = dst_m | src_m;
            OP_EOR:  log_res_m = dst_m ^ src_m;
            default: log_res_m = dst_m;
        endcase
    end
    wire [31:0] log_res = (size == 2'b00) ? {dst[31:8],  log_res_m[7:0]}  :
                          (size == 2'b01) ? {dst[31:16], log_res_m[15:0]} : log_res_m;
    wire log_n = (size == 2'b00) ? log_res_m[7]  :
                 (size == 2'b01) ? log_res_m[15] : log_res_m[31];
    wire log_z = (size == 2'b00) ? (log_res_m[7:0]  == 8'd0)  :
                 (size == 2'b01) ? (log_res_m[15:0] == 16'd0) : (log_res_m[31:0] == 32'd0);

    // Output Mux
    always @(*) begin
        result  = dst;
        ccr_out = ccr_in;
        case (op)
            OP_PASS: begin
                result  = (size == 2'b00) ? {dst[31:8],  src[7:0]}  :
                          (size == 2'b01) ? {dst[31:16], src[15:0]} : src;
                ccr_out = {x_in,
                           (size == 2'b00) ? src[7] : (size == 2'b01) ? src[15] : src[31],
                           (size == 2'b00) ? (src[7:0] == 8'd0) : (size == 2'b01) ? (src[15:0] == 16'd0) : (src == 32'd0),
                           1'b0, 1'b0};
            end
            OP_ADD, OP_SUB, OP_NEG: begin
                result  = as_res;
                ccr_out = {as_c, as_n, as_z, as_v, as_c};
            end
            OP_ADDX, OP_SUBX, OP_NEGX: begin
                result  = as_res;
                ccr_out = {as_c, as_n, z_in && as_z, as_v, as_c};
            end
            OP_CMP: begin
                result  = dst;
                ccr_out = {x_in, as_n, as_z, as_v, as_c};
            end
            OP_NOT, OP_AND, OP_OR, OP_EOR: begin
                result  = log_res;
                ccr_out = {x_in, log_n, log_z, 1'b0, 1'b0};
            end
            OP_EXT_W: begin
                result  = {dst[31:16], {8{dst[7]}}, dst[7:0]};
                ccr_out = {x_in, result[15], (result[15:0] == 16'd0), 1'b0, 1'b0};
            end
            OP_EXT_L: begin
                result  = {{16{dst[15]}}, dst[15:0]};
                ccr_out = {x_in, result[31], (result == 32'd0), 1'b0, 1'b0};
            end
            OP_EXTB: begin
                result  = {{24{dst[7]}}, dst[7:0]};
                ccr_out = {x_in, result[31], (result == 32'd0), 1'b0, 1'b0};
            end
            OP_SWAP: begin
                result  = {dst[15:0], dst[31:16]};
                ccr_out = {x_in, result[31], (result == 32'd0), 1'b0, 1'b0};
            end
            OP_ASL, OP_ASR, OP_LSL, OP_LSR, OP_ROL, OP_ROR, OP_ROXL, OP_ROXR: begin
                result  = sh_res_full;
                ccr_out = {sh_x, sh_n, sh_z, sh_v, sh_c};
            end
            OP_ABCD, OP_SBCD, OP_NBCD: begin
                result  = {dst[31:8], bcd_res};
                ccr_out = {bcd_c, bcd_res[7], z_in && (bcd_res == 8'd0), 1'b0, bcd_c};
            end
            OP_PACK: begin
                result  = {dst[31:8], pack_res};
                ccr_out = ccr_in;
            end
            OP_UNPK: begin
                result  = {dst[31:16], unpk_res};
                ccr_out = ccr_in;
            end
            OP_BIT: begin
                result  = bit_res;
                ccr_out = {x_in, n_in, ~bit_old, v_in, c_in};
            end
            OP_TAS: begin
                result  = {dst[31:8], 1'b1, dst[6:0]};
                ccr_out = {x_in, dst[7], (dst[7:0] == 8'd0), 1'b0, 1'b0};
            end
            default: ;
        endcase
    end

endmodule
