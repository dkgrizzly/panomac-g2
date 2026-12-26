// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Clean-Room MC68040 Multiply/Divide Unit
// 2-cycle pipelined 32x32->64 signed/unsigned multiply (4x DSP48A1) and
// 16/32-cycle restoring divider for MULU/MULS/DIVU/DIVS (.W and .L/.Q).

`timescale 1ns / 1ps

module m68040_muldiv (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        start,
    input  wire [2:0]  op,       // 0=MULU.W 1=MULS.W 2=MULU.L 3=MULS.L 4=DIVU.W 5=DIVS.W 6=DIVU.L 7=DIVS.L
    input  wire        is_64,    // MUL: 64-bit dst (V=0); DIV: 64-bit dividend {a_hi, a_lo}
    input  wire [31:0] a_lo,     // dividend lo / multiplicand
    input  wire [31:0] a_hi,     // dividend hi (for 64-bit DIV.L)
    input  wire [31:0] b,        // divisor / multiplier

    output reg         busy      = 1'b0,
    output reg         done      = 1'b0,
    output reg         div_zero  = 1'b0,
    output reg  [31:0] res_lo    = 32'd0, // product lo / quotient
    output reg  [31:0] res_hi    = 32'd0, // product hi / remainder
    output reg         flag_n    = 1'b0,
    output reg         flag_z    = 1'b0,
    output reg         flag_v    = 1'b0,
    output reg         flag_c    = 1'b0
);

    localparam [2:0]
        MD_MULU_W = 3'd0,
        MD_MULS_W = 3'd1,
        MD_MULU_L = 3'd2,
        MD_MULS_L = 3'd3,
        MD_DIVU_W = 3'd4,
        MD_DIVS_W = 3'd5,
        MD_DIVU_L = 3'd6,
        MD_DIVS_L = 3'd7;

    localparam [1:0]
        ST_IDLE = 2'd0,
        ST_MUL  = 2'd1,
        ST_DIV  = 2'd2;

    reg [1:0]  st          = ST_IDLE;
    reg [2:0]  op_r        = 3'd0;
    reg        is_64_r     = 1'b0;
    reg [5:0]  cnt         = 6'd0;

    // Multiply pipeline registers (4x 16x16 -> 32 unsigned multipliers = 4x DSP48A1)
    reg [31:0] p_ll = 32'd0, p_lh = 32'd0, p_hl = 32'd0, p_hh = 32'd0;
    reg        mul_a_neg = 1'b0, mul_b_neg = 1'b0;
    reg [31:0] mul_a_r = 32'd0, mul_b_r = 32'd0;

    wire [31:0] mul_in_a = (op == MD_MULU_W) ? {16'd0, a_lo[15:0]} :
                           (op == MD_MULS_W) ? {{16{a_lo[15]}}, a_lo[15:0]} : a_lo;
    wire [31:0] mul_in_b = (op == MD_MULU_W) ? {16'd0, b[15:0]} :
                           (op == MD_MULS_W) ? {{16{b[15]}}, b[15:0]} : b;

    wire [63:0] mul_u_sum = {32'd0, p_ll} +
                            {16'd0, p_lh, 16'd0} +
                            {16'd0, p_hl, 16'd0} +
                            {p_hh, 32'd0};
    wire [31:0] mul_s_corr_hi = mul_u_sum[63:32] -
                                (mul_a_neg ? mul_b_r : 32'd0) -
                                (mul_b_neg ? mul_a_r : 32'd0);
    wire [63:0] mul_final = {mul_s_corr_hi, mul_u_sum[31:0]};

    // Divider registers
    reg [32:0] rem_r    = 33'd0;
    reg [31:0] quot_r   = 32'd0;
    reg [31:0] div_r    = 32'd0;
    reg        q_neg_r  = 1'b0;
    reg        r_neg_r  = 1'b0;

    // Restoring division single step
    wire [32:0] div_shift_rem = {rem_r[31:0], quot_r[31]};
    wire        div_ge        = (div_shift_rem >= {1'b0, div_r});
    wire [32:0] div_next_rem  = div_ge ? (div_shift_rem - {1'b0, div_r}) : div_shift_rem;
    wire [31:0] div_next_quot = {quot_r[30:0], div_ge};

    // Combinational absolute-value helpers for division setup
    reg        is_div_signed;
    reg        is_div_word;
    reg [63:0] dvd_64;
    reg [63:0] dvd_abs;
    reg [31:0] dvs_ext;
    reg [31:0] dvs_abs;
    reg        dvd_neg;
    reg        dvs_neg;

    always @(*) begin
        is_div_signed = (op == MD_DIVS_W) || (op == MD_DIVS_L);
        is_div_word   = (op == MD_DIVU_W) || (op == MD_DIVS_W);
        if (is_div_word) begin
            dvd_64  = is_div_signed ? {{32{a_lo[31]}}, a_lo} : {32'd0, a_lo};
            dvs_ext = is_div_signed ? {{16{b[15]}}, b[15:0]} : {16'd0, b[15:0]};
        end else if (is_64) begin
            dvd_64  = {a_hi, a_lo};
            dvs_ext = b;
        end else begin
            dvd_64  = is_div_signed ? {{32{a_lo[31]}}, a_lo} : {32'd0, a_lo};
            dvs_ext = b;
        end
        dvd_neg = is_div_signed && dvd_64[63];
        dvs_neg = is_div_signed && dvs_ext[31];
        dvd_abs = dvd_neg ? (64'd0 - dvd_64) : dvd_64;
        dvs_abs = dvs_neg ? (32'd0 - dvs_ext) : dvs_ext;
    end

    // Final signed quotient/remainder adjustment wires
    wire [31:0] fin_q = q_neg_r ? (32'd0 - div_next_quot) : div_next_quot;
    wire [31:0] fin_r = r_neg_r ? (32'd0 - div_next_rem[31:0]) : div_next_rem[31:0];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st       <= ST_IDLE;
            busy     <= 1'b0;
            done     <= 1'b0;
            div_zero <= 1'b0;
            res_lo   <= 32'd0;
            res_hi   <= 32'd0;
            flag_n   <= 1'b0;
            flag_z   <= 1'b0;
            flag_v   <= 1'b0;
            flag_c   <= 1'b0;
            op_r     <= 3'd0;
            is_64_r  <= 1'b0;
            cnt      <= 6'd0;
            p_ll     <= 32'd0;
            p_lh     <= 32'd0;
            p_hl     <= 32'd0;
            p_hh     <= 32'd0;
            mul_a_neg <= 1'b0;
            mul_b_neg <= 1'b0;
            mul_a_r  <= 32'd0;
            mul_b_r  <= 32'd0;
            rem_r    <= 33'd0;
            quot_r   <= 32'd0;
            div_r    <= 32'd0;
            q_neg_r  <= 1'b0;
            r_neg_r  <= 1'b0;
        end else begin
            done     <= 1'b0;
            div_zero <= 1'b0;

            case (st)
                ST_IDLE: begin
                    if (start) begin
                        op_r    <= op;
                        is_64_r <= is_64;
                        if (op[2] == 1'b0) begin
                            // Multiply cycle 1: 4x 16x16 unsigned partial products
                            p_ll      <= mul_in_a[15:0]  * mul_in_b[15:0];
                            p_lh      <= mul_in_a[15:0]  * mul_in_b[31:16];
                            p_hl      <= mul_in_a[31:16] * mul_in_b[15:0];
                            p_hh      <= mul_in_a[31:16] * mul_in_b[31:16];
                            mul_a_neg <= (op[0] == 1'b1) && mul_in_a[31];
                            mul_b_neg <= (op[0] == 1'b1) && mul_in_b[31];
                            mul_a_r   <= mul_in_a;
                            mul_b_r   <= mul_in_b;
                            busy      <= 1'b1;
                            st        <= ST_MUL;
                        end else if (dvs_ext == 32'd0) begin
                            // Divide by zero
                            busy     <= 1'b0;
                            done     <= 1'b1;
                            div_zero <= 1'b1;
                            flag_v   <= 1'b0;
                            flag_c   <= 1'b0;
                        end else if (is_div_word && (dvd_abs[31:16] >= dvs_abs[15:0])) begin
                            // Word divide overflow (unsigned or upper-word magnitude)
                            busy   <= 1'b0;
                            done   <= 1'b1;
                            res_lo <= a_lo;
                            res_hi <= 32'd0;
                            flag_v <= 1'b1;
                            flag_c <= 1'b0;
                        end else if (!is_div_word && (dvd_abs[63:32] >= dvs_abs)) begin
                            // Long divide overflow (quotient >= 2^32)
                            busy   <= 1'b0;
                            done   <= 1'b1;
                            res_lo <= a_lo;
                            res_hi <= a_hi;
                            flag_v <= 1'b1;
                            flag_c <= 1'b0;
                        end else begin
                            rem_r   <= is_div_word ? {17'd0, dvd_abs[31:16]} : {1'b0, dvd_abs[63:32]};
                            quot_r  <= is_div_word ? {dvd_abs[15:0], 16'd0}  : dvd_abs[31:0];
                            div_r   <= dvs_abs;
                            q_neg_r <= dvd_neg ^ dvs_neg;
                            r_neg_r <= dvd_neg;
                            cnt     <= is_div_word ? 6'd15 : 6'd31;
                            busy    <= 1'b1;
                            st      <= ST_DIV;
                        end
                    end
                end

                ST_MUL: begin
                    res_lo <= mul_final[31:0];
                    res_hi <= mul_final[63:32];
                    flag_c <= 1'b0;
                    if (op_r == MD_MULU_W || op_r == MD_MULS_W) begin
                        flag_n <= mul_final[31];
                        flag_z <= (mul_final[31:0] == 32'd0);
                        flag_v <= 1'b0;
                    end else if (is_64_r) begin
                        flag_n <= mul_final[63];
                        flag_z <= (mul_final == 64'd0);
                        flag_v <= 1'b0;
                    end else begin
                        flag_n <= mul_final[31];
                        flag_z <= (mul_final[31:0] == 32'd0);
                        flag_v <= (op_r == MD_MULS_L) ? (mul_final[63:32] != {32{mul_final[31]}}) :
                                                        (mul_final[63:32] != 32'd0);
                    end
                    busy <= 1'b0;
                    done <= 1'b1;
                    st   <= ST_IDLE;
                end

                ST_DIV: begin
                    rem_r  <= div_next_rem;
                    quot_r <= div_next_quot;
                    if (cnt == 6'd0) begin
                        busy   <= 1'b0;
                        done   <= 1'b1;
                        flag_c <= 1'b0;
                        st     <= ST_IDLE;
                        if (op_r == MD_DIVS_W &&
                            (q_neg_r ? (div_next_quot > 32'h0000_8000) : (div_next_quot > 32'h0000_7FFF))) begin
                            flag_v <= 1'b1;
                        end else if (op_r == MD_DIVS_L &&
                                     (q_neg_r ? (div_next_quot > 32'h8000_0000) : (div_next_quot > 32'h7FFF_FFFF))) begin
                            flag_v <= 1'b1;
                        end else if (op_r == MD_DIVU_W || op_r == MD_DIVS_W) begin
                            res_lo <= {16'd0, fin_q[15:0]};
                            res_hi <= {16'd0, fin_r[15:0]};
                            flag_n <= fin_q[15];
                            flag_z <= (fin_q[15:0] == 16'd0);
                            flag_v <= 1'b0;
                        end else begin
                            res_lo <= fin_q;
                            res_hi <= fin_r;
                            flag_n <= fin_q[31];
                            flag_z <= (fin_q == 32'd0);
                            flag_v <= 1'b0;
                        end
                    end else begin
                        cnt <= cnt - 6'd1;
                    end
                end

                default: st <= ST_IDLE;
            endcase
        end
    end

endmodule
