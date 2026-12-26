// SPDX-License-Identifier: GPL-3.0-or-later
// Icarus Verilog unit testbench for m68040_muldiv

`timescale 1ns / 1ps

module tb_m68040_muldiv;
    reg clk = 1'b0;
    always #10 clk = ~clk;

    reg        rst_n = 1'b0;
    reg        start = 1'b0;
    reg [2:0]  op = 3'd0;
    reg        is_64 = 1'b0;
    reg [31:0] a_lo = 32'd0, a_hi = 32'd0, b = 32'd0;

    wire        busy, done, div_zero, flag_n, flag_z, flag_v, flag_c;
    wire [31:0] res_lo, res_hi;

    m68040_muldiv dut (
        .clk(clk), .rst_n(rst_n),
        .start(start), .op(op), .is_64(is_64),
        .a_lo(a_lo), .a_hi(a_hi), .b(b),
        .busy(busy), .done(done), .div_zero(div_zero),
        .res_lo(res_lo), .res_hi(res_hi),
        .flag_n(flag_n), .flag_z(flag_z), .flag_v(flag_v), .flag_c(flag_c)
    );

    integer pass_cnt = 0;

    task run_op;
        input [2:0]   t_op;
        input         t_64;
        input [31:0]  t_ahi;
        input [31:0]  t_alo;
        input [31:0]  t_b;
        input         exp_dz;
        input         exp_v;
        input [31:0]  exp_hi;
        input [31:0]  exp_lo;
        input [191:0] name;
        integer t;
        begin
            @(negedge clk);
            op = t_op; is_64 = t_64; a_hi = t_ahi; a_lo = t_alo; b = t_b;
            start = 1'b1;
            @(posedge clk);
            @(negedge clk);
            start = 1'b0;
            t = 0;
            while (!done && t < 50) begin
                @(posedge clk);
                #1;
                t = t + 1;
            end
            if (!done) begin
                $display("FAIL [%0s]: timeout", name);
                $fatal(1);
            end
            if (div_zero !== exp_dz || flag_v !== exp_v ||
                (!exp_dz && !exp_v && (res_hi !== exp_hi || res_lo !== exp_lo))) begin
                $display("FAIL [%0s]: dz=%b(exp %b) v=%b(exp %b) hi=%08x(exp %08x) lo=%08x(exp %08x)",
                         name, div_zero, exp_dz, flag_v, exp_v, res_hi, exp_hi, res_lo, exp_lo);
                $fatal(1);
            end
            pass_cnt = pass_cnt + 1;
            @(posedge clk);
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        rst_n = 1'b1;

        // MULU.W / MULS.W
        run_op(3'd0, 1'b0, 32'd0, 32'h0000_FFFF, 32'h0000_FFFF, 1'b0, 1'b0, 32'h0000_0000, 32'hFFFE_0001, "mulu_w");
        run_op(3'd1, 1'b0, 32'd0, 32'h0000_FFFE, 32'h0000_0005, 1'b0, 1'b0, 32'hFFFF_FFFF, 32'hFFFF_FFF6, "muls_w_neg");

        // MULU.L / MULS.L (32 and 64)
        run_op(3'd2, 1'b0, 32'd0, 32'h1234_5678, 32'h0000_0010, 1'b0, 1'b1, 32'h0000_0001, 32'h2345_6780, "mulu_l_32_ovf");
        run_op(3'd2, 1'b1, 32'd0, 32'hFFFF_FFFF, 32'hFFFF_FFFF, 1'b0, 1'b0, 32'hFFFF_FFFE, 32'h0000_0001, "mulu_l_64");
        run_op(3'd3, 1'b1, 32'd0, 32'hFFFF_FF9C, 32'h0000_000A, 1'b0, 1'b0, 32'hFFFF_FFFF, 32'hFFFF_FC18, "muls_l_64_neg");
        run_op(3'd3, 1'b0, 32'd0, 32'hFFFF_FF9C, 32'h0000_000A, 1'b0, 1'b0, 32'hFFFF_FFFF, 32'hFFFF_FC18, "muls_l_32_ok");
        run_op(3'd3, 1'b0, 32'd0, 32'h8000_0000, 32'h0000_0002, 1'b0, 1'b1, 32'hFFFF_FFFF, 32'h0000_0000, "muls_l_32_ovf");

        // DIVU.W / DIVS.W
        run_op(3'd4, 1'b0, 32'd0, 32'd1003, 32'd10, 1'b0, 1'b0, 32'd3, 32'd100, "divu_w");
        run_op(3'd4, 1'b0, 32'd0, 32'h0001_0000, 32'd1, 1'b0, 1'b1, 32'd0, 32'd0, "divu_w_ovf");
        run_op(3'd4, 1'b0, 32'd0, 32'd10, 32'd0, 1'b1, 1'b0, 32'd0, 32'd0, "divu_w_dz");
        run_op(3'd5, 1'b0, 32'd0, -32'sd1003, 32'd10, 1'b0, 1'b0, 32'h0000_FFFD, 32'h0000_FF9C, "divs_w_neg");

        // DIVU.L / DIVS.L (32 and 64)
        run_op(3'd6, 1'b0, 32'd0, 32'h1234_5678, 32'h0000_1000, 1'b0, 1'b0, 32'h0000_0678, 32'h0001_2345, "divu_l_32");
        run_op(3'd6, 1'b1, 32'h0000_0001, 32'h0000_0005, 32'h0000_0003, 1'b0, 1'b0, 32'h0000_0000, 32'h5555_5557, "divu_l_64");
        run_op(3'd7, 1'b0, 32'd0, -32'sd1000003, 32'd1000, 1'b0, 1'b0, -32'sd3, -32'sd1000, "divs_l_32_neg");
        run_op(3'd7, 1'b1, 32'hFFFF_FFFF, 32'h8000_0000, 32'hFFFF_FFFF, 1'b0, 1'b1, 32'd0, 32'd0, "divs_l_64_ovf");

        $display("PASS: tb_m68040_muldiv (%0d vectors)", pass_cnt);
        $finish;
    end
endmodule
