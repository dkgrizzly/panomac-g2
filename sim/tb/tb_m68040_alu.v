// SPDX-License-Identifier: GPL-3.0-or-later
// Icarus Verilog unit testbench for m68040_alu

`timescale 1ns / 1ps

module tb_m68040_alu;
    reg  [4:0]  op = 5'd0;
    reg  [1:0]  size = 2'b10;
    reg  [1:0]  sub_op = 2'd0;
    reg  [31:0] dst = 32'd0;
    reg  [31:0] src = 32'd0;
    reg  [4:0]  ccr_in = 5'd0;
    reg  [3:0]  cond_code = 4'd0;
    wire [31:0] result;
    wire [4:0]  ccr_out;
    wire        cond_true;

    m68040_alu dut (
        .op(op), .size(size), .sub_op(sub_op),
        .dst(dst), .src(src), .ccr_in(ccr_in),
        .cond_code(cond_code),
        .result(result), .ccr_out(ccr_out), .cond_true(cond_true)
    );

    integer pass_cnt = 0;

    task chk;
        input [4:0]   t_op;
        input [1:0]   t_sz;
        input [1:0]   t_sub;
        input [31:0]  t_dst;
        input [31:0]  t_src;
        input [4:0]   t_ccr;
        input [31:0]  exp_r;
        input [4:0]   exp_c;
        input [191:0] name;
        begin
            op = t_op; size = t_sz; sub_op = t_sub;
            dst = t_dst; src = t_src; ccr_in = t_ccr;
            #1;
            if (result !== exp_r || ccr_out !== exp_c) begin
                $display("FAIL [%0s]: res=%08x (exp %08x) ccr=%05b (exp %05b)",
                         name, result, exp_r, ccr_out, exp_c);
                $fatal(1);
            end
            pass_cnt = pass_cnt + 1;
        end
    endtask

    initial begin
        // ADD / ADDX / SUB / SUBX / CMP / NEG / NEGX
        chk(5'd1, 2'b00, 2'd0, 32'hAABB_CC7F, 32'h0000_0001, 5'b00000, 32'hAABB_CC80, 5'b01010, "add_b_ovf");
        chk(5'd1, 2'b01, 2'd0, 32'h1234_FFFF, 32'h0000_0001, 5'b00000, 32'h1234_0000, 5'b10101, "add_w_carry");
        chk(5'd2, 2'b10, 2'd0, 32'hFFFF_FFFF, 32'h0000_0000, 5'b10100, 32'h0000_0000, 5'b10101, "addx_l_sticky_z");
        chk(5'd2, 2'b10, 2'd0, 32'hFFFF_FFFF, 32'h0000_0000, 5'b10000, 32'h0000_0000, 5'b10001, "addx_l_keep_z0");
        chk(5'd3, 2'b00, 2'd0, 32'h0000_0000, 32'h0000_0001, 5'b00000, 32'h0000_00FF, 5'b11001, "sub_b_borrow");
        chk(5'd4, 2'b01, 2'd0, 32'h0000_0001, 32'h0000_0000, 5'b10100, 32'h0000_0000, 5'b00100, "subx_w_z");
        chk(5'd5, 2'b10, 2'd0, 32'h8000_0000, 32'h0000_0001, 5'b10000, 32'h8000_0000, 5'b10010, "cmp_l_ovf_keep_x");
        chk(5'd6, 2'b00, 2'd0, 32'h0000_0080, 32'h0000_0000, 5'b00000, 32'h0000_0080, 5'b11011, "neg_b_80");
        chk(5'd7, 2'b00, 2'd0, 32'h0000_0000, 32'h0000_0000, 5'b10100, 32'h0000_00FF, 5'b11001, "negx_b_borrow");

        // Logic / EXT / SWAP / TAS
        chk(5'd8,  2'b00, 2'd0, 32'h1234_56FF, 32'd0, 5'b10011, 32'h1234_5600, 5'b10100, "not_b");
        chk(5'd9,  2'b01, 2'd0, 32'hFFFF_F0F0, 32'h0000_0FF0, 5'b10000, 32'hFFFF_00F0, 5'b10000, "and_w");
        chk(5'd10, 2'b10, 2'd0, 32'h8000_0001, 32'h0000_0002, 5'b00000, 32'h8000_0003, 5'b01000, "or_l");
        chk(5'd11, 2'b10, 2'd0, 32'h1234_5678, 32'h1234_5678, 5'b10000, 32'h0000_0000, 5'b10100, "eor_l");
        chk(5'd12, 2'b01, 2'd0, 32'hAAAA_0080, 32'd0, 5'b00000, 32'hAAAA_FF80, 5'b01000, "ext_w");
        chk(5'd13, 2'b10, 2'd0, 32'h0000_8001, 32'd0, 5'b00000, 32'hFFFF_8001, 5'b01000, "ext_l");
        chk(5'd14, 2'b10, 2'd0, 32'h1234_5680, 32'd0, 5'b00000, 32'hFFFF_FF80, 5'b01000, "extb_l");
        chk(5'd15, 2'b10, 2'd0, 32'h1234_ABCD, 32'd0, 5'b00000, 32'hABCD_1234, 5'b01000, "swap");
        chk(5'd30, 2'b00, 2'd0, 32'h0000_0000, 32'd0, 5'b10000, 32'h0000_0080, 5'b10100, "tas_0");

        // Shifts & Rotates
        chk(5'd16, 2'b00, 2'd0, 32'h0000_0040, 32'd1, 5'b00000, 32'h0000_0080, 5'b01010, "asl_b_v");
        chk(5'd16, 2'b00, 2'd0, 32'h0000_0001, 32'd0, 5'b10001, 32'h0000_0001, 5'b10000, "asl_b_cnt0");
        chk(5'd16, 2'b00, 2'd0, 32'h0000_0001, 32'd8, 5'b00000, 32'h0000_0000, 5'b10111, "asl_b_cnt8");
        chk(5'd17, 2'b00, 2'd0, 32'h0000_0081, 32'd1, 5'b00000, 32'h0000_00C0, 5'b11001, "asr_b_1");
        chk(5'd18, 2'b10, 2'd0, 32'h8000_0001, 32'd1, 5'b00000, 32'h0000_0002, 5'b10001, "lsl_l_1");
        chk(5'd19, 2'b01, 2'd0, 32'h0000_8001, 32'd16, 5'b00000, 32'h0000_0000, 5'b10101, "lsr_w_16");
        chk(5'd20, 2'b00, 2'd0, 32'h0000_0081, 32'd1, 5'b10000, 32'h0000_0003, 5'b10001, "rol_b_1");
        chk(5'd21, 2'b00, 2'd0, 32'h0000_0001, 32'd1, 5'b10000, 32'h0000_0080, 5'b11001, "ror_b_1");
        chk(5'd22, 2'b00, 2'd0, 32'h0000_0080, 32'd1, 5'b10000, 32'h0000_0001, 5'b10001, "roxl_b_1");
        chk(5'd23, 2'b00, 2'd0, 32'h0000_0001, 32'd1, 5'b00000, 32'h0000_0000, 5'b10101, "roxr_b_1");
        chk(5'd22, 2'b00, 2'd0, 32'h0000_0055, 32'd0, 5'b10000, 32'h0000_0055, 5'b10001, "roxl_b_cnt0_c_eq_x");

        // BCD / PACK / UNPK / Bit ops
        chk(5'd24, 2'b00, 2'd0, 32'h0000_0099, 32'h0000_0001, 5'b00100, 32'h0000_0000, 5'b10101, "abcd_99_1");
        chk(5'd24, 2'b00, 2'd0, 32'h0000_0045, 32'h0000_0037, 5'b00000, 32'h0000_0082, 5'b01000, "abcd_45_37");
        chk(5'd25, 2'b00, 2'd0, 32'h0000_0000, 32'h0000_0001, 5'b00100, 32'h0000_0099, 5'b11001, "sbcd_0_1");
        chk(5'd26, 2'b00, 2'd0, 32'h0000_0001, 32'd0, 5'b00100, 32'h0000_0099, 5'b11001, "nbcd_1");
        chk(5'd27, 2'b00, 2'd0, 32'h0000_3435, 32'h0000_0000, 5'b00000, 32'h0000_3445, 5'b00000, "pack_ascii");
        chk(5'd28, 2'b01, 2'd0, 32'h0000_0045, 32'h0000_3030, 5'b00000, 32'h0000_3435, 5'b00000, "unpk_ascii");
        chk(5'd29, 2'b10, 2'd0, 32'h0000_0008, 32'd3, 5'b00100, 32'h0000_0008, 5'b00000, "btst_set");
        chk(5'd29, 2'b10, 2'd1, 32'h0000_0008, 32'd3, 5'b00000, 32'h0000_0000, 5'b00000, "bchg_clr");
        chk(5'd29, 2'b10, 2'd2, 32'h0000_000F, 32'd2, 5'b00000, 32'h0000_000B, 5'b00000, "bclr");
        chk(5'd29, 2'b10, 2'd3, 32'h0000_0000, 32'd31, 5'b00000, 32'h8000_0000, 5'b00100, "bset_31");

        // Condition code checks
        ccr_in = 5'b01010; // N=1, V=1 -> GE=1, GT=1, LT=0, LE=0
        cond_code = 4'hC; #1; if (!cond_true) $fatal(1);
        cond_code = 4'hE; #1; if (!cond_true) $fatal(1);
        cond_code = 4'hD; #1; if (cond_true)  $fatal(1);
        cond_code = 4'hF; #1; if (cond_true)  $fatal(1);

        $display("PASS: tb_m68040_alu (%0d vectors)", pass_cnt);
        $finish;
    end
endmodule
