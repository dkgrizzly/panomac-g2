// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac Clean-Room MC68040 Hardware IEEE-754 Extended-Precision FPU Core
// Connects to TG68KdotC_Kernel (or M5d native 68040 core) via registered coprocessor bus/regfile handshake.
// Implements MC68040 native FP0-FP7 arithmetic, conversions, FMOVECR, FMOVEM, conditionals,
// FSAVE/FRESTORE, IEEE-754 rounding/exceptions, and $4130 Unimplemented FPSP trap frames.

`timescale 1ns / 1ps

module mac_fpu68040 (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        hw_fpu_en,

    // Instruction Launch & Core Status
    input  wire        fpu_active,
    input  wire        fpu_start,
    input  wire [15:0] fpu_opcode,
    input  wire [31:0] fpu_inst_pc,
    input  wire        fpu_svmode,

    // Completion & Trap Outputs (strictly registered)
    output reg         fpu_done       = 1'b0,
    output reg  [31:0] fpu_next_pc    = 32'd0,
    output reg         fpu_trap_en    = 1'b0,
    output reg         fpu_trap_fmt2  = 1'b0,
    output reg  [7:0]  fpu_trap_vec   = 8'd0,
    output reg  [31:0] fpu_trap_ea    = 32'd0,

    // Master Bus Interface (shares MMU & L1 Cache via TG68K bus mux during fpu_active)
    input  wire        clkena_in,
    input  wire [15:0] data_in,
    input  wire        berr,
    output reg  [1:0]  fpu_busstate   = 2'b01, // 00=code rd, 01=idle, 10=data rd, 11=data wr
    output reg  [31:0] fpu_bus_addr   = 32'd0,
    output reg  [15:0] fpu_bus_wdata  = 16'd0,
    output reg         fpu_bus_nuds   = 1'b1,
    output reg         fpu_bus_nlds   = 1'b1,

    // CPU Dn/An Register File Access
    output reg  [3:0]  fpu_reg_ridx   = 4'd0,
    input  wire [31:0] fpu_reg_rdata,
    output reg         fpu_reg_we     = 1'b0,
    output reg  [3:0]  fpu_reg_widx   = 4'd0,
    output reg  [31:0] fpu_reg_wdata  = 32'd0,

    // Debug / Telemetry
    output wire        dbg_fpu_busy,
    output reg  [31:0] dbg_fpu_ops    = 32'd0,
    output reg  [31:0] dbg_fpu_traps  = 32'd0,
    output reg  [31:0] dbg_fpu_fsave  = 32'd0
);

    // -------------------------------------------------------------------------
    // Number Classes & Rounding/Precision Constants
    // -------------------------------------------------------------------------
    localparam [1:0]
        CLS_ZERO = 2'd0,
        CLS_NORM = 2'd1,
        CLS_INF  = 2'd2,
        CLS_NAN  = 2'd3;

    localparam [1:0]
        PREC_EXT = 2'd0,
        PREC_SGL = 2'd1,
        PREC_DBL = 2'd2;

    localparam [1:0]
        RND_RN   = 2'd0,
        RND_RZ   = 2'd1,
        RND_RM   = 2'd2,
        RND_RP   = 2'd3;

    // -------------------------------------------------------------------------
    // Architecturally Visible MC68040 FPU State
    // -------------------------------------------------------------------------
    reg [1:0]         fp_cls  [0:7];
    reg               fp_sign [0:7];
    reg signed [16:0] fp_exp  [0:7];
    reg [63:0]        fp_mant [0:7];

    reg [31:0] fpcr     = 32'd0;
    reg [31:0] fpsr     = 32'd0;
    reg [31:0] fpiar    = 32'd0;
    reg        fpu_null = 1'b1;

    // Unimplemented Instruction $4130 Frame Latch (for Apple/Motorola FPSP)
    reg               unimp_pending = 1'b0;
    reg [15:0]        unimp_cmd     = 16'd0;
    reg [2:0]         unimp_stag    = 3'd0;
    reg [2:0]         unimp_dtag    = 3'd0;
    reg [1:0]         unimp_e_cls   = CLS_ZERO;
    reg               unimp_e_sign  = 1'b0;
    reg signed [16:0] unimp_e_exp   = 17'sd0;
    reg [63:0]        unimp_e_mant  = 64'd0;
    reg [1:0]         unimp_f_cls   = CLS_ZERO;
    reg               unimp_f_sign  = 1'b0;
    reg signed [16:0] unimp_f_exp   = 17'sd0;
    reg [63:0]        unimp_f_mant  = 64'd0;

    // -------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------
    function [6:0] clz64;
        input [63:0] x;
        integer k;
        begin
            clz64 = 7'd64;
            for (k = 0; k < 64; k = k + 1) begin
                if (x[k])
                    clz64 = 7'd63 - k[6:0];
            end
        end
    endfunction

    function [2:0] calc_tag;
        input [1:0]         cls;
        input signed [16:0] exp_in;
        begin
            case (cls)
                CLS_ZERO: calc_tag = 3'b001;
                CLS_INF:  calc_tag = 3'b010;
                CLS_NAN:  calc_tag = 3'b011;
                default:  calc_tag = (exp_in < -17'sd16382) ? 3'b100 : 3'b000;
            endcase
        end
    endfunction

    function eval_fcond;
        input [4:0] cond;
        input [3:0] cc; // {N, Z, I, NAN}
        reg n, z, nan;
        begin
            n   = cc[3];
            z   = cc[2];
            nan = cc[0];
            case (cond[3:0])
                4'h0: eval_fcond = 1'b0;
                4'h1: eval_fcond = z;
                4'h2: eval_fcond = !(nan || z || n);
                4'h3: eval_fcond = z || !(nan || n);
                4'h4: eval_fcond = n && !(nan || z);
                4'h5: eval_fcond = z || (n && !nan);
                4'h6: eval_fcond = !(nan || z);
                4'h7: eval_fcond = !nan;
                4'h8: eval_fcond = nan;
                4'h9: eval_fcond = nan || z;
                4'hA: eval_fcond = nan || !(n || z);
                4'hB: eval_fcond = nan || z || !n;
                4'hC: eval_fcond = nan || (n && !z);
                4'hD: eval_fcond = nan || z || n;
                4'hE: eval_fcond = !z;
                4'hF: eval_fcond = 1'b1;
            endcase
        end
    endfunction

    function [7:0] fmt_to_bytes;
        input [2:0] fmt;
        begin
            case (fmt)
                3'd0: fmt_to_bytes = 8'd4;  // .L
                3'd1: fmt_to_bytes = 8'd4;  // .S
                3'd2: fmt_to_bytes = 8'd12; // .X
                3'd3: fmt_to_bytes = 8'd12; // .P
                3'd4: fmt_to_bytes = 8'd2;  // .W
                3'd5: fmt_to_bytes = 8'd8;  // .D
                3'd6: fmt_to_bytes = 8'd1;  // .B
                3'd7: fmt_to_bytes = 8'd12; // .P dyn
            endcase
        end
    endfunction

    // Encode extended FP tuple into 96-bit memory format {w0[15:0], 16'h0, hi[31:0], lo[31:0]}
    function [95:0] encode_x80;
        input [1:0]         cls;
        input               sign;
        input signed [16:0] exp_in;
        input [63:0]        mant_in;
        reg signed [16:0] sh;
        reg [63:0]        m_sub;
        reg [14:0]        exp15;
        begin
            if (cls == CLS_NAN) begin
                encode_x80 = {sign, 15'h7FFF, 16'h0000, mant_in[63:32] | 32'h4000_0000, mant_in[31:0]};
            end else if (cls == CLS_INF) begin
                encode_x80 = {sign, 15'h7FFF, 16'h0000, 32'h8000_0000, 32'h0000_0000};
            end else if (cls == CLS_ZERO) begin
                encode_x80 = {sign, 15'h0000, 16'h0000, 64'd0};
            end else if (exp_in < -17'sd16382) begin
                sh = -17'sd16382 - exp_in;
                m_sub = (sh >= 17'sd64) ? 64'd0 : (mant_in >> sh[5:0]);
                encode_x80 = {sign, 15'h0000, 16'h0000, m_sub};
            end else if (exp_in > 17'sd16383) begin
                encode_x80 = {sign, 15'h7FFF, 16'h0000, 32'h8000_0000, 32'h0000_0000};
            end else begin
                exp15 = exp_in[14:0] + 15'd16383;
                encode_x80 = {sign, exp15, 16'h0000, mant_in};
            end
        end
    endfunction

    // Apply FPSR exception flags and return accumulated exc[7:0] (BSUN..INEX2)
    function [7:0] map_exc_byte;
        input exc_bsun;
        input exc_snan;
        input exc_operr;
        input exc_ovfl;
        input exc_unfl;
        input exc_dz;
        input exc_inex;
        begin
            map_exc_byte = {exc_bsun, exc_snan, exc_operr, exc_ovfl, exc_unfl, exc_dz, exc_inex, 1'b0};
        end
    endfunction

    function [7:0] pick_trap_vec;
        input [7:0] masked_exc;
        begin
            if (masked_exc[7])      pick_trap_vec = 8'd48; // BSUN
            else if (masked_exc[6]) pick_trap_vec = 8'd54; // SNAN
            else if (masked_exc[5]) pick_trap_vec = 8'd52; // OPERR
            else if (masked_exc[4]) pick_trap_vec = 8'd53; // OVFL
            else if (masked_exc[3]) pick_trap_vec = 8'd51; // UNFL
            else if (masked_exc[2]) pick_trap_vec = 8'd50; // DZ
            else                    pick_trap_vec = 8'd49; // INEX
        end
    endfunction

    // -------------------------------------------------------------------------
    // Main FSM States
    // -------------------------------------------------------------------------
    localparam [5:0]
        S_IDLE            = 6'd0,
        S_FETCH_CMD       = 6'd1,
        S_DECODE_OP       = 6'd2,
        // Effective Address Calculation
        S_EA_START        = 6'd3,
        S_EA_REG_WAIT     = 6'd4,
        S_EA_DISP16       = 6'd5,
        S_EA_ABS32        = 6'd6,
        S_EA_EXT_WORD     = 6'd7,
        S_EA_EXT_REG_WAIT = 6'd8,
        S_EA_EXT_BD       = 6'd9,
        S_EA_EXT_IND      = 6'd10,
        S_EA_EXT_OD       = 6'd11,
        S_EA_DONE         = 6'd12,
        // Operand Fetch & Decode
        S_RD_MEM_OP       = 6'd13,
        S_RD_REG_WAIT     = 6'd14,
        S_DEC_UNPACK      = 6'd15,
        S_DEC_NORM_CLZ    = 6'd16,
        S_DEC_NORM_SHL    = 6'd17,
        // Arithmetic Execution
        S_OP_DISPATCH     = 6'd18,
        S_ARITH_ADD_1     = 6'd19,
        S_ARITH_ADD_2     = 6'd20,
        S_ARITH_ADD_3     = 6'd21,
        S_ARITH_ADD_4     = 6'd22,
        S_ARITH_ADD_5     = 6'd23,
        S_ARITH_MUL       = 6'd24,
        S_ARITH_DIV       = 6'd25,
        S_ARITH_SQRT      = 6'd26,
        S_ARITH_FINT      = 6'd27,
        // Unified Rounder & Pack
        S_RND_1           = 6'd28,
        S_RND_2           = 6'd29,
        S_RND_3           = 6'd30,
        S_RND_4           = 6'd49,
        S_ARITH_COMMIT    = 6'd31,
        // Memory Write Out (FMOVE out, FScc)
        S_OUT_CONV_1      = 6'd32,
        S_OUT_CONV_2      = 6'd33,
        S_OUT_WR          = 6'd34,
        // FMOVEM Control & FPn Lists
        S_CTRL_START      = 6'd35,
        S_CTRL_LOOP       = 6'd36,
        S_CTRL_DONE       = 6'd37,
        S_MOVEM_LOOP      = 6'd38,
        // Branch / Trap / Conditional
        S_COND_FETCH      = 6'd39,
        S_COND_REG_WAIT   = 6'd40,
        S_COND_DISP       = 6'd41,
        // FSAVE / FRESTORE
        S_FSAVE_START     = 6'd42,
        S_FSAVE_LOOP      = 6'd43,
        S_FRESTORE_HDR    = 6'd44,
        S_FRESTORE_AN     = 6'd45,
        S_MOVEM_NORM      = 6'd50,
        // Post-inc / Pre-dec writeback & Finish
        S_AN_WB           = 6'd46,
        S_UNIMP_TRAP      = 6'd47,
        S_DONE            = 6'd48;

    reg [5:0] state     = S_IDLE;
    reg [5:0] ret_state = S_IDLE;

    // Decoded Instruction Fields
    reg [15:0] op1_r     = 16'd0;
    reg [15:0] cmd_r     = 16'd0;
    reg [31:0] inst_pc_r = 32'd0;
    reg [31:0] cur_pc_r  = 32'd0;
    reg [2:0]  itype_r   = 3'd0;
    reg [2:0]  grp_r     = 3'd0;
    reg [2:0]  fmt_r     = 3'd0;
    reg [2:0]  dst_freg_r= 3'd0;
    reg [6:0]  fop_r     = 7'd0;
    reg [5:0]  cond_r    = 6'd0;

    // EA State
    reg [7:0]  ea_xfer_r   = 8'd0;
    reg        ea_is_reg_r = 1'b0;
    reg        ea_is_areg_r= 1'b0;
    reg [2:0]  ea_reg_r    = 3'd0;
    reg [2:0]  ea_mode_r   = 3'd0;
    reg        ea_post_r   = 1'b0;
    reg        ea_pre_r    = 1'b0;
    reg [31:0] ea_an_step_r= 32'd0;
    reg        ea_an_upd_r = 1'b0;
    reg [31:0] ea_addr_r   = 32'd0;
    reg [31:0] ea_base_r   = 32'd0;
    reg [31:0] ea_xval_r   = 32'd0;
    reg [15:0] ea_ext_r    = 16'd0;
    reg [31:0] ea_bd_r     = 32'd0;

    // Bus Sub-Engine State
    localparam [2:0]
        BUS_IDLE  = 3'd0,
        BUS_STEP  = 3'd1,
        BUS_WAIT  = 3'd2;

    reg [2:0]  bus_fsm     = BUS_IDLE;
    reg [5:0]  bus_ret     = S_IDLE;
    reg        bus_is_wr_r = 1'b0;
    reg        bus_is_cd_r = 1'b0;
    reg [3:0]  bus_len_r   = 4'd0;
    reg [3:0]  bus_pos_r   = 4'd0;
    reg [31:0] bus_cur_a_r = 32'd0;
    reg [95:0] bus_rbuf_r  = 96'd0;
    reg [95:0] bus_wbuf_r  = 96'd0;
    reg [3:0]  bus_left_r  = 4'd0;
    reg        bus_step_2b = 1'b0;

    // Multi-word Loop State (FMOVEM / FSAVE / Ctrl Regs)
    reg [7:0]  loop_mask_r = 8'd0;
    reg [3:0]  loop_idx_r  = 4'd0;
    reg [3:0]  loop_cnt_r  = 4'd0;
    reg [31:0] loop_addr_r = 32'd0;
    reg        loop_dir_r  = 1'b0;
    reg        loop_rev_r  = 1'b0;

    // Operand & Result Working Registers
    reg [1:0]         src_cls  = CLS_ZERO, dst_cls  = CLS_ZERO, res_cls  = CLS_ZERO;
    reg               src_sign = 1'b0,     dst_sign = 1'b0,     res_sign = 1'b0;
    reg signed [16:0] src_exp  = 17'sd0,   dst_exp  = 17'sd0,   res_exp  = 17'sd0;
    reg [63:0]        src_mant = 64'd0,    dst_mant = 64'd0,    res_mant = 64'd0;
    reg [63:0]        norm_in  = 64'd0;
    reg [6:0]         norm_lz  = 7'd0;
    reg [31:0]        reg_val_r= 32'd0;
    reg [95:0]        unimp_raw_p_val_r = 96'd0;
    reg               unimp_raw_p_r     = 1'b0;
    wire [31:0]       ctrl_wr_val       = ea_is_reg_r ? fpu_reg_rdata : bus_rbuf_r[31:0];
    wire [95:0]       unimp_f_x80       = encode_x80(unimp_f_cls, unimp_f_sign, unimp_f_exp, unimp_f_mant);
    wire [95:0]       unimp_e_x80       = unimp_raw_p_r ? unimp_raw_p_val_r
                                          : encode_x80(unimp_e_cls, unimp_e_sign, unimp_e_exp, unimp_e_mant);

    // Precision & Exception Working Flags
    reg [1:0]  op_prec_r      = PREC_EXT;
    reg        op_sgl_mant_r  = 1'b0;
    reg [1:0]  op_rnd_r       = RND_RN;
    reg        op_write_fp_r  = 1'b0;
    reg        op_is_cmp_r    = 1'b0;
    reg        op_is_tst_r    = 1'b0;
    reg        op_is_moveout_r= 1'b0;
    reg        exc_bsun_r     = 1'b0;
    reg        exc_snan_r     = 1'b0;
    reg        exc_operr_r    = 1'b0;
    reg        exc_ovfl_r     = 1'b0;
    reg        exc_unfl_r     = 1'b0;
    reg        exc_dz_r       = 1'b0;
    reg        exc_inex_r     = 1'b0;
    reg        res_guard_r    = 1'b0;
    reg        res_sticky_r   = 1'b0;

    // -------------------------------------------------------------------------
    // Shared Pipeline: Add/Sub/Cmp Registers
    // -------------------------------------------------------------------------
    reg [1:0]         add_big_cls, add_sml_cls;
    reg               add_big_sign, add_sml_sign;
    reg signed [16:0] add_big_exp, add_sml_exp;
    reg [63:0]        add_big_mant, add_sml_mant;
    reg               add_eff_sub;
    reg [63:0]        add_aligned_b;
    reg               add_align_g, add_align_r, add_align_s;
    reg [67:0]        add_sum68; // bit 67 = carry, [66:3] = 64b mant, [2:0] = {g,r,s}
    reg [6:0]         add_lz_r;

    // -------------------------------------------------------------------------
    // Shared Pipeline: 64x64 Multiplier (8x MULT18X18SIO), Radix-4 Div & Sqrt
    // -------------------------------------------------------------------------
    reg [5:0]   iter_r   = 6'd0;
    reg [63:0]  math_a   = 64'd0;
    reg [63:0]  math_b   = 64'd0;
    reg [127:0] math_acc = 128'd0;
    reg [66:0]  math_rem = 67'd0;
    reg         div_sh_r = 1'b0;

    wire [31:0] mul_x = iter_r[0] ? math_a[63:32] : math_a[31:0];
    wire signed [17:0] ax_lo  = {2'b00, mul_x[15:0]};
    wire signed [17:0] ax_hi  = {2'b00, mul_x[31:16]};
    wire signed [17:0] blo_lo = {2'b00, math_b[15:0]};
    wire signed [17:0] blo_hi = {2'b00, math_b[31:16]};
    wire signed [17:0] bhi_lo = {2'b00, math_b[47:32]};
    wire signed [17:0] bhi_hi = {2'b00, math_b[63:48]};

    reg signed [35:0] pA_ll = 36'sd0, pA_lh = 36'sd0, pA_hl = 36'sd0, pA_hh = 36'sd0;
    reg signed [35:0] pB_ll = 36'sd0, pB_lh = 36'sd0, pB_hl = 36'sd0, pB_hh = 36'sd0;

    wire [63:0] mul_prodA = {32'd0, pA_ll[31:0]} +
                            {16'd0, pA_lh[31:0], 16'd0} +
                            {16'd0, pA_hl[31:0], 16'd0} +
                            {pA_hh[31:0], 32'd0};
    wire [63:0] mul_prodB = {32'd0, pB_ll[31:0]} +
                            {16'd0, pB_lh[31:0], 16'd0} +
                            {16'd0, pB_hl[31:0], 16'd0} +
                            {pB_hh[31:0], 32'd0};
    wire [95:0] mul_row_sum = {mul_prodB, 32'd0} + {32'd0, mul_prodA};

    wire        div_ge1  = (math_rem[64:0] >= {1'b0, math_b});
    wire [64:0] div_sub1 = div_ge1 ? (math_rem[64:0] - {1'b0, math_b}) : math_rem[64:0];
    wire [64:0] div_rem1 = {div_sub1[63:0], 1'b0};
    wire        div_ge2  = (div_rem1 >= {1'b0, math_b});
    wire [64:0] div_sub2 = div_ge2 ? (div_rem1 - {1'b0, math_b}) : div_rem1;

    wire [66:0] sqrt_rem_in1 = {math_rem[64:0], math_acc[63:62]};
    wire [66:0] sqrt_trial1  = {1'b0, math_acc[127:64], 2'b01};
    wire        sqrt_ge1     = (sqrt_rem_in1 >= sqrt_trial1);
    wire [66:0] sqrt_sub1    = sqrt_ge1 ? (sqrt_rem_in1 - sqrt_trial1) : sqrt_rem_in1;
    wire [63:0] sqrt_q1      = {math_acc[126:64], sqrt_ge1};

    wire [66:0] sqrt_rem_in2 = {sqrt_sub1[64:0], math_acc[61:60]};
    wire [66:0] sqrt_trial2  = {1'b0, sqrt_q1, 2'b01};
    wire        sqrt_ge2     = (sqrt_rem_in2 >= sqrt_trial2);
    wire [66:0] sqrt_sub2    = sqrt_ge2 ? (sqrt_rem_in2 - sqrt_trial2) : sqrt_rem_in2;

    // Integer / Out conversion working registers
    reg [31:0] out_i32_min = 32'd0, out_i32_max = 32'd0;
    reg [31:0] out_sgl_r   = 32'd0;
    reg [63:0] out_dbl_r   = 64'd0;

    assign dbg_fpu_busy = (state != S_IDLE);

    // -------------------------------------------------------------------------
    // Task-like helpers via synchronous signals inside always @(posedge clk)
    // -------------------------------------------------------------------------
    task reset_fpu_regs;
        integer r;
        begin
            for (r = 0; r < 8; r = r + 1) begin
                fp_cls[r]  <= CLS_NAN;
                fp_sign[r] <= 1'b0;
                fp_exp[r]  <= 17'sd16383;
                fp_mant[r] <= 64'hFFFF_FFFF_FFFF_FFFF;
            end
            fpcr          <= 32'd0;
            fpsr          <= 32'd0;
            fpiar         <= 32'd0;
            fpu_null      <= 1'b1;
            unimp_pending <= 1'b0;
        end
    endtask

    // Shift-register bus sub-engine: bus_wbuf_r[95:80] holds next output word;
    // bus_rbuf_r shifts in from LSB so result sits in bus_rbuf_r[len*8-1 : 0].
    task start_bus_read;
        input        is_code;
        input [31:0] baddr;
        input [3:0]  blen;
        input [5:0]  rstate;
        begin
            bus_is_wr_r  <= 1'b0;
            bus_is_cd_r  <= is_code;
            bus_cur_a_r  <= baddr;
            bus_len_r    <= blen;
            bus_pos_r    <= 4'd0;
            bus_rbuf_r   <= 96'd0;
            bus_ret      <= rstate;
            bus_fsm      <= BUS_STEP;
        end
    endtask

    task start_bus_write;
        input [31:0] baddr;
        input [3:0]  blen;
        input [95:0] wdata;
        input [5:0]  rstate;
        begin
            bus_is_wr_r  <= 1'b1;
            bus_is_cd_r  <= 1'b0;
            bus_cur_a_r  <= baddr;
            bus_len_r    <= blen;
            bus_pos_r    <= 4'd0;
            case (blen)
                4'd1:    bus_wbuf_r <= {wdata[7:0],  88'd0};
                4'd2:    bus_wbuf_r <= {wdata[15:0], 80'd0};
                4'd4:    bus_wbuf_r <= {wdata[31:0], 64'd0};
                4'd8:    bus_wbuf_r <= {wdata[63:0], 32'd0};
                default: bus_wbuf_r <= wdata;
            endcase
            bus_ret      <= rstate;
            bus_fsm      <= BUS_STEP;
        end
    endtask

    // -------------------------------------------------------------------------
    // Combinational helpers for AD_CMP / AD_ALIGN / RND
    // -------------------------------------------------------------------------
    wire [5:0] add_sh_amt = (add_big_exp - add_sml_exp > 17'sd63)
                            ? 6'd63
                            : (add_big_exp[5:0] - add_sml_exp[5:0]);
    wire signed [16:0] add_diff_full = add_big_exp - add_sml_exp;

    reg [63:0] add_shr_val;
    reg [63:0] add_lost_mask;
    reg        add_tmp_g, add_tmp_r, add_tmp_s;
    always @(*) begin
        if (add_diff_full > 17'sd66) begin
            add_shr_val = 64'd0;
            add_tmp_g   = 1'b0;
            add_tmp_r   = 1'b0;
            add_tmp_s   = (add_sml_mant != 64'd0);
        end else if (add_diff_full == 17'sd66) begin
            add_shr_val = 64'd0;
            add_tmp_g   = 1'b0;
            add_tmp_r   = 1'b0;
            add_tmp_s   = (add_sml_mant != 64'd0);
        end else if (add_diff_full == 17'sd65) begin
            add_shr_val = 64'd0;
            add_tmp_g   = 1'b0;
            add_tmp_r   = add_sml_mant[63];
            add_tmp_s   = (add_sml_mant[62:0] != 63'd0);
        end else if (add_diff_full == 17'sd64) begin
            add_shr_val = 64'd0;
            add_tmp_g   = add_sml_mant[63];
            add_tmp_r   = add_sml_mant[62];
            add_tmp_s   = (add_sml_mant[61:0] != 62'd0);
        end else if (add_diff_full == 17'sd0) begin
            add_shr_val = add_sml_mant;
            add_tmp_g   = 1'b0;
            add_tmp_r   = 1'b0;
            add_tmp_s   = 1'b0;
        end else begin
            add_shr_val   = add_sml_mant >> add_sh_amt;
            add_lost_mask = (64'd1 << add_sh_amt) - 64'd1;
            add_tmp_g     = add_sml_mant[add_sh_amt - 6'd1];
            add_tmp_r     = (add_sh_amt >= 6'd2) ? add_sml_mant[add_sh_amt - 6'd2] : 1'b0;
            add_tmp_s     = (add_sh_amt >= 6'd3)
                            ? ((add_sml_mant & (add_lost_mask >> 2)) != 64'd0)
                            : 1'b0;
        end
    end

    // Rounder combinational limits & drop mask
    reg signed [16:0] rnd_min_exp;
    reg signed [16:0] rnd_max_exp;
    reg [5:0]         rnd_drop_bits;
    always @(*) begin
        if (op_sgl_mant_r) begin
            rnd_min_exp   = -17'sd16382;
            rnd_max_exp   = 17'sd16383;
            rnd_drop_bits = 6'd40;
        end else if (op_prec_r == PREC_SGL) begin
            rnd_min_exp   = -17'sd126;
            rnd_max_exp   = 17'sd127;
            rnd_drop_bits = 6'd40;
        end else if (op_prec_r == PREC_DBL) begin
            rnd_min_exp   = -17'sd1022;
            rnd_max_exp   = 17'sd1023;
            rnd_drop_bits = 6'd11;
        end else begin
            rnd_min_exp   = -17'sd16382;
            rnd_max_exp   = 17'sd16383;
            rnd_drop_bits = 6'd0;
        end
    end

    function rnd_inc_fn;
        input [1:0] rmode;
        input       sign;
        input       lsb;
        input       g;
        input       s;
        begin
            if (!g && !s) begin
                rnd_inc_fn = 1'b0;
            end else begin
                case (rmode)
                    RND_RN: rnd_inc_fn = g && (s || lsb);
                    RND_RZ: rnd_inc_fn = 1'b0;
                    RND_RM: rnd_inc_fn = sign;
                    RND_RP: rnd_inc_fn = !sign;
                endcase
            end
        end
    endfunction

    // -------------------------------------------------------------------------
    // Main Sequential Logic
    // -------------------------------------------------------------------------
    reg signed [16:0] dec_exp_tmp;
    reg [63:0]        dec_mant_tmp;
    reg [1:0]         dec_cls_tmp;
    reg               dec_sign_tmp;
    reg               dec_snan_tmp;
    reg [6:0]         norm_sh_amt;
    reg [63:0]        fint_mask;
    reg [5:0]         fint_fbits;
    reg [63:0]        fint_frac;
    reg               fint_inc;
    reg [31:0]        fpsr_next;
    reg [7:0]         exc_byte_w;
    reg [7:0]         trap_mask_w;
    reg [63:0]        rnd_mask64;
    reg [63:0]        rnd_low64;
    reg               rnd_g2, rnd_s2, rnd_lsb, rnd_do_inc;
    reg [63:0]        rnd_inc_val;
    reg signed [16:0] sub_sh;
    reg [63:0]        sub_lost;

    integer           init_i;

    initial begin
        for (init_i = 0; init_i < 8; init_i = init_i + 1) begin
            fp_cls[init_i]  = CLS_NAN;
            fp_sign[init_i] = 1'b0;
            fp_exp[init_i]  = 17'sd16383;
            fp_mant[init_i] = 64'hFFFF_FFFF_FFFF_FFFF;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            reset_fpu_regs();
            fpu_done      <= 1'b0;
            fpu_next_pc   <= 32'd0;
            fpu_trap_en   <= 1'b0;
            fpu_trap_fmt2 <= 1'b0;
            fpu_trap_vec  <= 8'd0;
            fpu_trap_ea   <= 32'd0;
            fpu_busstate  <= 2'b01;
            fpu_bus_addr  <= 32'd0;
            fpu_bus_wdata <= 16'd0;
            fpu_bus_nuds  <= 1'b1;
            fpu_bus_nlds  <= 1'b1;
            fpu_reg_ridx  <= 4'd0;
            fpu_reg_we    <= 1'b0;
            fpu_reg_widx  <= 4'd0;
            fpu_reg_wdata <= 32'd0;
            state         <= S_IDLE;
            ret_state     <= S_IDLE;
            bus_fsm       <= BUS_IDLE;
            dbg_fpu_ops   <= 32'd0;
            dbg_fpu_traps <= 32'd0;
            dbg_fpu_fsave <= 32'd0;
            iter_r        <= 6'd0;
            pA_ll <= 36'sd0; pA_lh <= 36'sd0; pA_hl <= 36'sd0; pA_hh <= 36'sd0;
            pB_ll <= 36'sd0; pB_lh <= 36'sd0; pB_hl <= 36'sd0; pB_hh <= 36'sd0;
        end else begin
            // Clear 1-cycle register write strobe by default
            fpu_reg_we <= 1'b0;

            // Registered 18x18 multiplier DSP inputs/outputs always advance cleanly
            pA_ll <= ax_lo * blo_lo;
            pA_lh <= ax_lo * blo_hi;
            pA_hl <= ax_hi * blo_lo;
            pA_hh <= ax_hi * blo_hi;
            pB_ll <= ax_lo * bhi_lo;
            pB_lh <= ax_lo * bhi_hi;
            pB_hl <= ax_hi * bhi_lo;
            pB_hh <= ax_hi * bhi_hi;

            // -----------------------------------------------------------------
            // Bus Sub-Engine (aligned 16-bit and odd-byte 8-bit safe)
            // -----------------------------------------------------------------
            if (bus_fsm != BUS_IDLE) begin
                case (bus_fsm)
                    BUS_STEP: begin
                        bus_left_r   <= bus_len_r - bus_pos_r;
                        bus_step_2b  <= (!bus_cur_a_r[0]) && ((bus_len_r - bus_pos_r) >= 4'd2);
                        fpu_bus_addr <= {bus_cur_a_r[31:1], 1'b0};
                        fpu_busstate <= bus_is_wr_r ? 2'b11 : (bus_is_cd_r ? 2'b00 : 2'b10);
                        if (!bus_cur_a_r[0] && ((bus_len_r - bus_pos_r) >= 4'd2)) begin
                            // Aligned 16-bit word
                            fpu_bus_nuds <= 1'b0;
                            fpu_bus_nlds <= 1'b0;
                            if (bus_is_wr_r)
                                fpu_bus_wdata <= bus_wbuf_r[95:80];
                        end else if (!bus_cur_a_r[0]) begin
                            // Even byte (UDS)
                            fpu_bus_nuds <= 1'b0;
                            fpu_bus_nlds <= 1'b1;
                            if (bus_is_wr_r)
                                fpu_bus_wdata <= {bus_wbuf_r[95:88], 8'h00};
                        end else begin
                            // Odd byte (LDS)
                            fpu_bus_nuds <= 1'b1;
                            fpu_bus_nlds <= 1'b0;
                            if (bus_is_wr_r)
                                fpu_bus_wdata <= {8'h00, bus_wbuf_r[95:88]};
                        end
                        bus_fsm <= BUS_WAIT;
                    end

                    BUS_WAIT: begin
                        if (clkena_in) begin
                            if (berr) begin
                                // Abort cleanly without modifying architectural FPU state
                                fpu_busstate  <= 2'b01;
                                fpu_bus_nuds  <= 1'b1;
                                fpu_bus_nlds  <= 1'b1;
                                bus_fsm       <= BUS_IDLE;
                                fpu_done      <= 1'b1;
                                fpu_next_pc   <= inst_pc_r;
                                fpu_trap_en   <= 1'b0;
                                state         <= S_DONE;
                            end else begin
                                if (!bus_is_wr_r) begin
                                    if (bus_step_2b)
                                        bus_rbuf_r <= {bus_rbuf_r[79:0], data_in};
                                    else if (!bus_cur_a_r[0])
                                        bus_rbuf_r <= {bus_rbuf_r[87:0], data_in[15:8]};
                                    else
                                        bus_rbuf_r <= {bus_rbuf_r[87:0], data_in[7:0]};
                                end else begin
                                    if (bus_step_2b)
                                        bus_wbuf_r <= {bus_wbuf_r[79:0], 16'd0};
                                    else
                                        bus_wbuf_r <= {bus_wbuf_r[87:0], 8'd0};
                                end

                                if ((bus_pos_r + (bus_step_2b ? 4'd2 : 4'd1)) >= bus_len_r) begin
                                    fpu_busstate <= 2'b01;
                                    fpu_bus_nuds <= 1'b1;
                                    fpu_bus_nlds <= 1'b1;
                                    bus_fsm      <= BUS_IDLE;
                                    state        <= bus_ret;
                                end else begin
                                    bus_pos_r    <= bus_pos_r + (bus_step_2b ? 4'd2 : 4'd1);
                                    bus_cur_a_r  <= bus_cur_a_r + (bus_step_2b ? 32'd2 : 32'd1);
                                    bus_fsm      <= BUS_STEP;
                                end
                            end
                        end
                    end

                    default: bus_fsm <= BUS_IDLE;
                endcase
            end else begin
                // -------------------------------------------------------------
                // Main FPU Instruction FSM
                // -------------------------------------------------------------
                case (state)
                    S_IDLE: begin
                        fpu_done     <= 1'b0;
                        fpu_trap_en  <= 1'b0;
                        fpu_busstate <= 2'b01;
                        fpu_bus_nuds <= 1'b1;
                        fpu_bus_nlds <= 1'b1;
                        if (hw_fpu_en && fpu_start) begin
                            op1_r          <= fpu_opcode;
                            inst_pc_r      <= fpu_inst_pc;
                            cur_pc_r       <= fpu_inst_pc + 32'd2;
                            itype_r        <= fpu_opcode[8:6];
                            ea_an_upd_r    <= 1'b0;
                            ea_post_r      <= 1'b0;
                            ea_pre_r       <= 1'b0;
                            exc_bsun_r     <= 1'b0;
                            exc_snan_r     <= 1'b0;
                            exc_operr_r    <= 1'b0;
                            exc_ovfl_r     <= 1'b0;
                            exc_unfl_r     <= 1'b0;
                            exc_dz_r       <= 1'b0;
                            exc_inex_r     <= 1'b0;
                            op_sgl_mant_r  <= 1'b0;
                            op_write_fp_r  <= 1'b0;
                            op_is_cmp_r    <= 1'b0;
                            op_is_tst_r    <= 1'b0;
                            op_is_moveout_r<= 1'b0;
                            unimp_raw_p_r  <= 1'b0;
                            dbg_fpu_ops    <= dbg_fpu_ops + 32'd1;

                            if (fpu_opcode[8:6] == 3'd0 || fpu_opcode[8:6] == 3'd1) begin
                                // Fetch second instruction word (cmd / cond)
                                state <= S_FETCH_CMD;
                                start_bus_read(1'b1, fpu_inst_pc + 32'd2, 4'd2, S_DECODE_OP);
                            end else if (fpu_opcode[8:6] == 3'd2 || fpu_opcode[8:6] == 3'd3) begin
                                // FBcc.W / FBcc.L
                                cond_r <= fpu_opcode[5:0];
                                if (fpu_opcode == 16'hF280) begin
                                    // Read disp16 (checks for FNOP = 0x0000)
                                    state <= S_COND_FETCH;
                                    start_bus_read(1'b1, fpu_inst_pc + 32'd2, 4'd2, S_COND_DISP);
                                end else begin
                                    state <= S_COND_FETCH;
                                    start_bus_read(1'b1, fpu_inst_pc + 32'd2, fpu_opcode[6] ? 4'd4 : 4'd2, S_COND_DISP);
                                end
                            end else if (fpu_opcode[8:6] == 3'd4) begin
                                // FSAVE <ea>
                                state <= S_FSAVE_START;
                            end else if (fpu_opcode[8:6] == 3'd5) begin
                                // FRESTORE <ea>
                                ea_xfer_r <= 8'd4;
                                ea_mode_r <= fpu_opcode[5:3];
                                ea_reg_r  <= fpu_opcode[2:0];
                                ret_state <= S_FRESTORE_HDR;
                                state     <= S_EA_START;
                            end else begin
                                // Undefined type 6/7 -> Line-F
                                fpu_done      <= 1'b1;
                                fpu_next_pc   <= fpu_inst_pc;
                                fpu_trap_en   <= 1'b1;
                                fpu_trap_fmt2 <= 1'b0;
                                fpu_trap_vec  <= 8'h0B;
                                fpu_trap_ea   <= fpu_inst_pc;
                                dbg_fpu_traps <= dbg_fpu_traps + 32'd1;
                                state         <= S_DONE;
                            end
                        end
                    end

                    S_FETCH_CMD: begin
                        // Waiting for bus_fsm -> S_DECODE_OP
                    end

                    S_DECODE_OP: begin
                        cmd_r    <= bus_rbuf_r[15:0];
                        cur_pc_r <= cur_pc_r + 32'd2;
                        if (itype_r == 3'd0) begin
                            grp_r      <= bus_rbuf_r[15:13];
                            fmt_r      <= bus_rbuf_r[12:10];
                            dst_freg_r <= bus_rbuf_r[9:7];
                            fop_r      <= bus_rbuf_r[6:0];
                            fpu_null   <= 1'b0;

                            case (bus_rbuf_r[15:13])
                                3'd0: begin
                                    // FPm -> FPn (clear pending FPIAR/unimp; run op)
                                    fpiar     <= inst_pc_r;
                                    src_cls   <= fp_cls[bus_rbuf_r[12:10]];
                                    src_sign  <= fp_sign[bus_rbuf_r[12:10]];
                                    src_exp   <= fp_exp[bus_rbuf_r[12:10]];
                                    src_mant  <= fp_mant[bus_rbuf_r[12:10]];
                                    ea_addr_r <= inst_pc_r;
                                    state     <= S_OP_DISPATCH;
                                end
                                3'd2: begin
                                    fpiar <= inst_pc_r;
                                    if (bus_rbuf_r[12:10] == 3'd7 && op1_r[5:0] == 6'd0) begin
                                        // FMOVECR #ccc, FPn (inline LUT)
                                        src_sign <= 1'b0;
                                        src_cls  <= CLS_NORM;
                                        case (bus_rbuf_r[6:0])
                                            7'h00: begin src_exp <= 17'sd1;     src_mant <= 64'hC90FDAA2_2168C235; end
                                            7'h0B: begin src_exp <= -17'sd2;    src_mant <= 64'h9A209A84_FBCFF799; end
                                            7'h0C: begin src_exp <= 17'sd1;     src_mant <= 64'hADF85458_A2BB4A9A; end
                                            7'h0D: begin src_exp <= 17'sd0;     src_mant <= 64'hB8AA3B29_5C17F0BC; end
                                            7'h0E: begin src_exp <= -17'sd2;    src_mant <= 64'hDE5BD8A9_37287195; end
                                            7'h0F: begin src_cls <= CLS_ZERO;   src_exp <= 17'sd0; src_mant <= 64'd0; end
                                            7'h30: begin src_exp <= -17'sd1;    src_mant <= 64'hB17217F7_D1CF79AC; end
                                            7'h31: begin src_exp <= 17'sd1;     src_mant <= 64'h935D8DDD_AAA8AC17; end
                                            7'h32: begin src_exp <= 17'sd0;     src_mant <= 64'h80000000_00000000; end
                                            7'h33: begin src_exp <= 17'sd3;     src_mant <= 64'hA0000000_00000000; end
                                            7'h34: begin src_exp <= 17'sd6;     src_mant <= 64'hC8000000_00000000; end
                                            7'h35: begin src_exp <= 17'sd13;    src_mant <= 64'h9C400000_00000000; end
                                            7'h36: begin src_exp <= 17'sd26;    src_mant <= 64'hBEBC2000_00000000; end
                                            7'h37: begin src_exp <= 17'sd53;    src_mant <= 64'h8E1BC9BF_04000000; end
                                            7'h38: begin src_exp <= 17'sd106;   src_mant <= 64'h9DC5ADA8_2B70B59E; end
                                            7'h39: begin src_exp <= 17'sd212;   src_mant <= 64'hC2781F49_FFCFA6D5; end
                                            7'h3A: begin src_exp <= 17'sd425;   src_mant <= 64'h93BA47C9_80E98CE0; end
                                            7'h3B: begin src_exp <= 17'sd850;   src_mant <= 64'hAA7EEBFB_9DF9DE8E; end
                                            7'h3C: begin src_exp <= 17'sd1700;  src_mant <= 64'hE319A0AE_A60E91C7; end
                                            7'h3D: begin src_exp <= 17'sd3401;  src_mant <= 64'hC9767586_81750C17; end
                                            7'h3E: begin src_exp <= 17'sd6803;  src_mant <= 64'h9E8B3B5D_C53D5DE5; end
                                            7'h3F: begin src_exp <= 17'sd13606; src_mant <= 64'hC4605202_8A20979B; end
                                            default: begin src_cls <= CLS_ZERO; src_exp <= 17'sd0; src_mant <= 64'd0; end
                                        endcase
                                        fop_r <= 7'h00; // treat as FMOVE
                                        state <= S_OP_DISPATCH;
                                    end else begin
                                        ea_xfer_r <= fmt_to_bytes(bus_rbuf_r[12:10]);
                                        ea_mode_r <= op1_r[5:3];
                                        ea_reg_r  <= op1_r[2:0];
                                        ret_state <= S_RD_MEM_OP;
                                        state     <= S_EA_START;
                                    end
                                end
                                3'd3: begin
                                    // FMOVE FPn, <ea>
                                    fpiar     <= inst_pc_r;
                                    ea_xfer_r <= fmt_to_bytes(bus_rbuf_r[12:10]);
                                    ea_mode_r <= op1_r[5:3];
                                    ea_reg_r  <= op1_r[2:0];
                                    ret_state <= S_OUT_CONV_1;
                                    state     <= S_EA_START;
                                end
                                3'd4, 3'd5: begin
                                    // FMOVE/FMOVEM Control Registers (FPCR/FPSR/FPIAR)
                                    state <= S_CTRL_START;
                                end
                                3'd6, 3'd7: begin
                                    // FMOVEM.X FP register list
                                    loop_dir_r <= bus_rbuf_r[13]; // 1=reg->mem
                                    loop_rev_r <= bus_rbuf_r[12]; // 0=predec order when dir=1 & mode[1]=0
                                    if (bus_rbuf_r[11]) begin
                                        // Dynamic mask in Dn (wait 1 cycle)
                                        fpu_reg_ridx <= {1'b0, bus_rbuf_r[6:4]};
                                        state        <= S_EA_REG_WAIT;
                                        ret_state    <= S_CTRL_START; // reuse loop_mask setup
                                    end else begin
                                        loop_mask_r <= bus_rbuf_r[7:0];
                                        state       <= S_CTRL_START;
                                    end
                                end
                                default: state <= S_DONE;
                            endcase
                        end else begin
                            // Type 1: FScc / FDBcc / FTRAPcc
                            cond_r <= bus_rbuf_r[5:0];
                            fpu_null <= 1'b0;
                            if ((fpsr[24]) && bus_rbuf_r[4])
                                exc_bsun_r <= 1'b1;
                            if (op1_r[5:3] == 3'd1) begin
                                // FDBcc Dn, <disp16>
                                fpu_reg_ridx <= {1'b0, op1_r[2:0]};
                                state        <= S_COND_REG_WAIT;
                            end else if (op1_r[5:3] == 3'd7 &&
                                         (op1_r[2:0] == 3'd2 || op1_r[2:0] == 3'd3 || op1_r[2:0] == 3'd4)) begin
                                // FTRAPcc
                                state <= S_COND_DISP;
                                if (op1_r[2:0] == 3'd2)
                                    cur_pc_r <= inst_pc_r + 32'd6;
                                else if (op1_r[2:0] == 3'd3)
                                    cur_pc_r <= inst_pc_r + 32'd8;
                                else
                                    cur_pc_r <= inst_pc_r + 32'd4;
                            end else begin
                                // FScc <ea>
                                ea_xfer_r <= 8'd1;
                                ea_mode_r <= op1_r[5:3];
                                ea_reg_r  <= op1_r[2:0];
                                ret_state <= S_OUT_WR;
                                state     <= S_EA_START;
                            end
                        end
                    end

                    // ---------------------------------------------------------
                    // EA Decoder FSM
                    // ---------------------------------------------------------
                    S_EA_START: begin
                        ea_is_reg_r <= 1'b0;
                        ea_is_areg_r<= 1'b0;
                        ea_post_r   <= 1'b0;
                        ea_pre_r    <= 1'b0;
                        case (ea_mode_r)
                            3'd0: begin
                                ea_is_reg_r <= 1'b1;
                                state       <= S_EA_DONE;
                            end
                            3'd1: begin
                                ea_is_reg_r  <= 1'b1;
                                ea_is_areg_r <= 1'b1;
                                state        <= S_EA_DONE;
                            end
                            3'd2, 3'd3, 3'd4, 3'd5: begin
                                fpu_reg_ridx <= {1'b1, ea_reg_r};
                                ret_state    <= ret_state; // keep
                                state        <= S_EA_REG_WAIT;
                            end
                            3'd6: begin
                                ea_base_r    <= 32'd0;
                                fpu_reg_ridx <= {1'b1, ea_reg_r};
                                state        <= S_EA_REG_WAIT;
                            end
                            3'd7: begin
                                case (ea_reg_r)
                                    3'd0: start_bus_read(1'b1, cur_pc_r, 4'd2, S_EA_DISP16);
                                    3'd1: start_bus_read(1'b1, cur_pc_r, 4'd4, S_EA_ABS32);
                                    3'd2: start_bus_read(1'b1, cur_pc_r, 4'd2, S_EA_DISP16);
                                    3'd3: begin
                                        ea_base_r <= cur_pc_r;
                                        start_bus_read(1'b1, cur_pc_r, 4'd2, S_EA_EXT_WORD);
                                    end
                                    3'd4: begin
                                        ea_addr_r <= cur_pc_r;
                                        cur_pc_r  <= cur_pc_r + ((ea_xfer_r == 8'd1) ? 32'd2 : {24'd0, (ea_xfer_r + 8'd1) & 8'hFE});
                                        state     <= S_EA_DONE;
                                    end
                                    default: state <= S_EA_DONE;
                                endcase
                            end
                        endcase
                    end

                    S_EA_REG_WAIT: begin
                        if (itype_r == 3'd0 && (grp_r == 3'd6 || grp_r == 3'd7) && cmd_r[11] && bus_fsm == BUS_IDLE && state == S_EA_REG_WAIT && ret_state == S_CTRL_START) begin
                            // Dynamic FMOVEM mask from Dn
                            loop_mask_r <= fpu_reg_rdata[7:0];
                            state       <= S_CTRL_START;
                        end else begin
                            ea_base_r <= fpu_reg_rdata;
                            case (ea_mode_r)
                                3'd2: begin
                                    ea_addr_r <= fpu_reg_rdata;
                                    state     <= S_EA_DONE;
                                end
                                3'd3: begin
                                    ea_addr_r    <= fpu_reg_rdata;
                                    ea_post_r    <= 1'b1;
                                    ea_an_step_r <= (ea_xfer_r == 8'd1 && ea_reg_r == 3'd7) ? 32'd2 : {24'd0, ea_xfer_r};
                                    ea_an_upd_r  <= 1'b1;
                                    state        <= S_EA_DONE;
                                end
                                3'd4: begin
                                    ea_an_step_r <= (ea_xfer_r == 8'd1 && ea_reg_r == 3'd7) ? 32'd2 : {24'd0, ea_xfer_r};
                                    ea_addr_r    <= fpu_reg_rdata - ((ea_xfer_r == 8'd1 && ea_reg_r == 3'd7) ? 32'd2 : {24'd0, ea_xfer_r});
                                    ea_pre_r     <= 1'b1;
                                    ea_an_upd_r  <= 1'b1;
                                    state        <= S_EA_DONE;
                                end
                                3'd5: begin
                                    start_bus_read(1'b1, cur_pc_r, 4'd2, S_EA_DISP16);
                                end
                                3'd6: begin
                                    start_bus_read(1'b1, cur_pc_r, 4'd2, S_EA_EXT_WORD);
                                end
                                default: state <= S_EA_DONE;
                            endcase
                        end
                    end

                    S_EA_DISP16: begin
                        cur_pc_r <= cur_pc_r + 32'd2;
                        if (ea_mode_r == 3'd7 && ea_reg_r == 3'd0)
                            ea_addr_r <= {{16{bus_rbuf_r[15]}}, bus_rbuf_r[15:0]};
                        else if (ea_mode_r == 3'd7 && ea_reg_r == 3'd2)
                            ea_addr_r <= cur_pc_r + {{16{bus_rbuf_r[15]}}, bus_rbuf_r[15:0]};
                        else
                            ea_addr_r <= ea_base_r + {{16{bus_rbuf_r[15]}}, bus_rbuf_r[15:0]};
                        state <= S_EA_DONE;
                    end

                    S_EA_ABS32: begin
                        cur_pc_r  <= cur_pc_r + 32'd4;
                        ea_addr_r <= bus_rbuf_r[31:0];
                        state     <= S_EA_DONE;
                    end

                    S_EA_EXT_WORD: begin
                        ea_ext_r     <= bus_rbuf_r[15:0];
                        cur_pc_r     <= cur_pc_r + 32'd2;
                        fpu_reg_ridx <= bus_rbuf_r[15:12];
                        state        <= S_EA_EXT_REG_WAIT;
                    end

                    S_EA_EXT_REG_WAIT: begin
                        // Sign-extend if .W (ext[11]=0), scale by ext[10:9]
                        if (!ea_ext_r[11])
                            ea_xval_r <= ({{16{fpu_reg_rdata[15]}}, fpu_reg_rdata[15:0]}) << ea_ext_r[10:9];
                        else
                            ea_xval_r <= fpu_reg_rdata << ea_ext_r[10:9];

                        if (!ea_ext_r[8]) begin
                            // Brief extension word
                            ea_addr_r <= ea_base_r + {{24{ea_ext_r[7]}}, ea_ext_r[7:0]} +
                                         ((!ea_ext_r[11] ? {{16{fpu_reg_rdata[15]}}, fpu_reg_rdata[15:0]} : fpu_reg_rdata) << ea_ext_r[10:9]);
                            state     <= S_EA_DONE;
                        end else begin
                            // Full extension word
                            if (ea_ext_r[7]) ea_base_r <= 32'd0; // BS
                            if (ea_ext_r[6]) ea_xval_r <= 32'd0; // IS
                            if (ea_ext_r[5:4] == 2'd2) begin
                                start_bus_read(1'b1, cur_pc_r, 4'd2, S_EA_EXT_BD);
                            end else if (ea_ext_r[5:4] == 2'd3) begin
                                start_bus_read(1'b1, cur_pc_r, 4'd4, S_EA_EXT_BD);
                            end else begin
                                ea_bd_r <= 32'd0;
                                state   <= S_EA_EXT_BD;
                            end
                        end
                    end

                    S_EA_EXT_BD: begin
                        if (ea_ext_r[5:4] == 2'd2) begin
                            cur_pc_r <= cur_pc_r + 32'd2;
                            ea_bd_r  <= {{16{bus_rbuf_r[15]}}, bus_rbuf_r[15:0]};
                        end else if (ea_ext_r[5:4] == 2'd3) begin
                            cur_pc_r <= cur_pc_r + 32'd4;
                            ea_bd_r  <= bus_rbuf_r[31:0];
                        end

                        if (ea_ext_r[2:0] == 3'd0) begin
                            ea_addr_r <= ea_base_r +
                                         ((ea_ext_r[5:4] == 2'd2) ? {{16{bus_rbuf_r[15]}}, bus_rbuf_r[15:0]} :
                                          (ea_ext_r[5:4] == 2'd3) ? bus_rbuf_r[31:0] : 32'd0) +
                                         ea_xval_r;
                            state <= S_EA_DONE;
                        end else begin
                            start_bus_read(1'b0,
                                ea_base_r +
                                ((ea_ext_r[5:4] == 2'd2) ? {{16{bus_rbuf_r[15]}}, bus_rbuf_r[15:0]} :
                                 (ea_ext_r[5:4] == 2'd3) ? bus_rbuf_r[31:0] : 32'd0) +
                                (ea_ext_r[2] ? 32'd0 : ea_xval_r),
                                4'd4, S_EA_EXT_IND);
                        end
                    end

                    S_EA_EXT_IND: begin
                        ea_base_r <= bus_rbuf_r[31:0] + (ea_ext_r[2] ? ea_xval_r : 32'd0);
                        if (ea_ext_r[1:0] == 2'd2)
                            start_bus_read(1'b1, cur_pc_r, 4'd2, S_EA_EXT_OD);
                        else if (ea_ext_r[1:0] == 2'd3)
                            start_bus_read(1'b1, cur_pc_r, 4'd4, S_EA_EXT_OD);
                        else begin
                            ea_addr_r <= bus_rbuf_r[31:0] + (ea_ext_r[2] ? ea_xval_r : 32'd0);
                            state     <= S_EA_DONE;
                        end
                    end

                    S_EA_EXT_OD: begin
                        if (ea_ext_r[1:0] == 2'd2) begin
                            cur_pc_r  <= cur_pc_r + 32'd2;
                            ea_addr_r <= ea_base_r + {{16{bus_rbuf_r[15]}}, bus_rbuf_r[15:0]};
                        end else begin
                            cur_pc_r  <= cur_pc_r + 32'd4;
                            ea_addr_r <= ea_base_r + bus_rbuf_r[31:0];
                        end
                        state <= S_EA_DONE;
                    end

                    S_EA_DONE: begin
                        // Dispatch based on caller
                        if (itype_r == 3'd0 && grp_r == 3'd2) begin
                            // Read memory/reg operand for grp=2
                            if (ea_is_reg_r) begin
                                fpu_reg_ridx <= {ea_is_areg_r, ea_reg_r};
                                state        <= S_RD_REG_WAIT;
                            end else if (fmt_r == 3'd3 || fmt_r == 3'd7) begin
                                // .P source: read 12 raw bytes into bus_rbuf_r, then trap $4130 Vector 11
                                unimp_raw_p_r <= 1'b1;
                                start_bus_read(1'b0, ea_addr_r, 4'd12, S_UNIMP_TRAP);
                            end else begin
                                start_bus_read(1'b0, ea_addr_r,
                                    (fmt_r == 3'd6 && op1_r[5:0] == 6'h3C) ? 4'd2 : ea_xfer_r[3:0],
                                    S_DEC_UNPACK);
                            end
                        end else if (itype_r == 3'd0 && grp_r == 3'd3) begin
                            if (fmt_r == 3'd3 || fmt_r == 3'd7) begin
                                // FMOVE.P FPn, <ea> -> unimplemented $4130 trap
                                unimp_e_cls  <= fp_cls[dst_freg_r];
                                unimp_e_sign <= fp_sign[dst_freg_r];
                                unimp_e_exp  <= fp_exp[dst_freg_r];
                                unimp_e_mant <= fp_mant[dst_freg_r];
                                unimp_f_cls  <= fp_cls[dst_freg_r];
                                unimp_f_sign <= fp_sign[dst_freg_r];
                                unimp_f_exp  <= fp_exp[dst_freg_r];
                                unimp_f_mant <= fp_mant[dst_freg_r];
                                state        <= S_UNIMP_TRAP;
                            end else begin
                                state <= S_OUT_CONV_1;
                            end
                        end else if (itype_r == 3'd0 && (grp_r == 3'd4 || grp_r == 3'd5)) begin
                            loop_addr_r <= ea_addr_r;
                            state       <= S_CTRL_LOOP;
                        end else if (itype_r == 3'd0 && (grp_r == 3'd6 || grp_r == 3'd7)) begin
                            loop_addr_r <= ea_addr_r;
                            loop_idx_r  <= 4'd0;
                            state       <= S_MOVEM_LOOP;
                        end else if (itype_r == 3'd1) begin
                            // FScc <ea>
                            if (exc_bsun_r) begin
                                fpsr <= (fpsr | 32'h0000_8080) & 32'h0FFF_FFF8;
                                if (fpcr[15]) begin
                                    fpu_done      <= 1'b1;
                                    fpu_next_pc   <= cur_pc_r;
                                    fpu_trap_en   <= 1'b1;
                                    fpu_trap_fmt2 <= 1'b1;
                                    fpu_trap_vec  <= 8'd48;
                                    fpu_trap_ea   <= inst_pc_r;
                                    dbg_fpu_traps <= dbg_fpu_traps + 32'd1;
                                    state         <= S_DONE;
                                end else begin
                                    bus_wbuf_r <= {88'd0, eval_fcond(cond_r[4:0], fpsr[27:24]) ? 8'hFF : 8'h00};
                                    if (ea_is_reg_r) begin
                                        fpu_reg_ridx <= {ea_is_areg_r, ea_reg_r};
                                        state        <= S_OUT_WR;
                                    end else begin
                                        start_bus_write(ea_addr_r, 4'd1, {88'd0, eval_fcond(cond_r[4:0], fpsr[27:24]) ? 8'hFF : 8'h00}, S_AN_WB);
                                    end
                                end
                            end else begin
                                bus_wbuf_r <= {88'd0, eval_fcond(cond_r[4:0], fpsr[27:24]) ? 8'hFF : 8'h00};
                                if (ea_is_reg_r) begin
                                    fpu_reg_ridx <= {ea_is_areg_r, ea_reg_r};
                                    state        <= S_OUT_WR;
                                end else begin
                                    start_bus_write(ea_addr_r, 4'd1, {88'd0, eval_fcond(cond_r[4:0], fpsr[27:24]) ? 8'hFF : 8'h00}, S_AN_WB);
                                end
                            end
                        end else if (itype_r == 3'd4) begin
                            // FSAVE <ea>
                            loop_addr_r <= ea_addr_r;
                            loop_idx_r  <= 4'd0;
                            state       <= S_FSAVE_LOOP;
                        end else if (itype_r == 3'd5) begin
                            // FRESTORE <ea> header read
                            start_bus_read(1'b0, ea_addr_r, 4'd4, S_FRESTORE_HDR);
                        end else begin
                            state <= S_DONE;
                        end
                    end

                    S_RD_MEM_OP: state <= S_DEC_UNPACK;

                    S_RD_REG_WAIT: begin
                        reg_val_r <= fpu_reg_rdata;
                        if (fmt_r == 3'd6)
                            bus_rbuf_r <= {88'd0, fpu_reg_rdata[7:0]};
                        else if (fmt_r == 3'd4)
                            bus_rbuf_r <= {80'd0, fpu_reg_rdata[15:0]};
                        else
                            bus_rbuf_r <= {64'd0, fpu_reg_rdata};
                        state <= S_DEC_UNPACK;
                    end

                    // ---------------------------------------------------------
                    // Operand Unpack + Normalize (2-stage registered CLZ + SHL)
                    // ---------------------------------------------------------
                    S_DEC_UNPACK: begin
                        dec_snan_tmp = 1'b0;
                        case (fmt_r)
                            3'd0: begin // .L (int32)
                                dec_sign_tmp = bus_rbuf_r[31];
                                dec_mant_tmp = {(bus_rbuf_r[31] ? (~bus_rbuf_r[31:0] + 32'd1) : bus_rbuf_r[31:0]), 32'd0};
                                if (bus_rbuf_r[31:0] == 32'd0) begin
                                    dec_cls_tmp = CLS_ZERO;
                                    dec_exp_tmp = 17'sd0;
                                end else begin
                                    dec_cls_tmp = CLS_NORM;
                                    dec_exp_tmp = 17'sd31;
                                end
                            end
                            3'd1: begin // .S (IEEE single)
                                dec_sign_tmp = bus_rbuf_r[31];
                                if (bus_rbuf_r[30:23] == 8'hFF) begin
                                    if (bus_rbuf_r[22:0] != 23'd0) begin
                                        dec_cls_tmp  = CLS_NAN;
                                        dec_exp_tmp  = 17'sd16383;
                                        dec_snan_tmp = !bus_rbuf_r[22];
                                        dec_mant_tmp = {1'b1, bus_rbuf_r[22:0], 40'd0} | 64'h4000_0000_0000_0000;
                                    end else begin
                                        dec_cls_tmp  = CLS_INF;
                                        dec_exp_tmp  = 17'sd16383;
                                        dec_mant_tmp = 64'h8000_0000_0000_0000;
                                    end
                                end else if (bus_rbuf_r[30:23] == 8'h00) begin
                                    if (bus_rbuf_r[22:0] == 23'd0) begin
                                        dec_cls_tmp  = CLS_ZERO;
                                        dec_exp_tmp  = 17'sd0;
                                        dec_mant_tmp = 64'd0;
                                    end else begin
                                        dec_cls_tmp  = CLS_NORM;
                                        dec_exp_tmp  = -17'sd126;
                                        dec_mant_tmp = {1'b0, bus_rbuf_r[22:0], 40'd0};
                                    end
                                end else begin
                                    dec_cls_tmp  = CLS_NORM;
                                    dec_exp_tmp  = $signed({9'd0, bus_rbuf_r[30:23]}) - 17'sd127;
                                    dec_mant_tmp = {1'b1, bus_rbuf_r[22:0], 40'd0};
                                end
                            end
                            3'd2: begin // .X (80-bit extended in 96 bits: w0, 0, hi, lo)
                                dec_sign_tmp = bus_rbuf_r[95];
                                if (bus_rbuf_r[94:80] == 15'h7FFF) begin
                                    if (bus_rbuf_r[62:0] != 63'd0) begin
                                        dec_cls_tmp  = CLS_NAN;
                                        dec_exp_tmp  = 17'sd16383;
                                        dec_snan_tmp = !bus_rbuf_r[62];
                                        dec_mant_tmp = bus_rbuf_r[63:0] | 64'h4000_0000_0000_0000;
                                    end else begin
                                        dec_cls_tmp  = CLS_INF;
                                        dec_exp_tmp  = 17'sd16383;
                                        dec_mant_tmp = 64'h8000_0000_0000_0000;
                                    end
                                end else if (bus_rbuf_r[63:0] == 64'd0) begin
                                    dec_cls_tmp  = CLS_ZERO;
                                    dec_exp_tmp  = 17'sd0;
                                    dec_mant_tmp = 64'd0;
                                end else begin
                                    dec_cls_tmp  = CLS_NORM;
                                    dec_exp_tmp  = (bus_rbuf_r[94:80] == 15'h0000)
                                                   ? -17'sd16382
                                                   : ($signed({2'b00, bus_rbuf_r[94:80]}) - 17'sd16383);
                                    dec_mant_tmp = bus_rbuf_r[63:0];
                                end
                            end
                            3'd4: begin // .W (int16)
                                dec_sign_tmp = bus_rbuf_r[15];
                                dec_mant_tmp = {(bus_rbuf_r[15] ? (~{{16{bus_rbuf_r[15]}}, bus_rbuf_r[15:0]} + 32'd1) : {16'd0, bus_rbuf_r[15:0]}), 32'd0};
                                if (bus_rbuf_r[15:0] == 16'd0) begin
                                    dec_cls_tmp = CLS_ZERO;
                                    dec_exp_tmp = 17'sd0;
                                end else begin
                                    dec_cls_tmp = CLS_NORM;
                                    dec_exp_tmp = 17'sd31;
                                end
                            end
                            3'd5: begin // .D (IEEE double)
                                dec_sign_tmp = bus_rbuf_r[63];
                                if (bus_rbuf_r[62:52] == 11'h7FF) begin
                                    if (bus_rbuf_r[51:0] != 52'd0) begin
                                        dec_cls_tmp  = CLS_NAN;
                                        dec_exp_tmp  = 17'sd16383;
                                        dec_snan_tmp = !bus_rbuf_r[51];
                                        dec_mant_tmp = {1'b1, bus_rbuf_r[51:0], 11'd0} | 64'h4000_0000_0000_0000;
                                    end else begin
                                        dec_cls_tmp  = CLS_INF;
                                        dec_exp_tmp  = 17'sd16383;
                                        dec_mant_tmp = 64'h8000_0000_0000_0000;
                                    end
                                end else if (bus_rbuf_r[62:52] == 11'h000) begin
                                    if (bus_rbuf_r[51:0] == 52'd0) begin
                                        dec_cls_tmp  = CLS_ZERO;
                                        dec_exp_tmp  = 17'sd0;
                                        dec_mant_tmp = 64'd0;
                                    end else begin
                                        dec_cls_tmp  = CLS_NORM;
                                        dec_exp_tmp  = -17'sd1022;
                                        dec_mant_tmp = {1'b0, bus_rbuf_r[51:0], 11'd0};
                                    end
                                end else begin
                                    dec_cls_tmp  = CLS_NORM;
                                    dec_exp_tmp  = $signed({6'd0, bus_rbuf_r[62:52]}) - 17'sd1023;
                                    dec_mant_tmp = {1'b1, bus_rbuf_r[51:0], 11'd0};
                                end
                            end
                            default: begin // .B (int8, low byte of 16-bit word for imm)
                                dec_sign_tmp = bus_rbuf_r[7];
                                dec_mant_tmp = {(bus_rbuf_r[7] ? (~{{24{bus_rbuf_r[7]}}, bus_rbuf_r[7:0]} + 32'd1) : {24'd0, bus_rbuf_r[7:0]}), 32'd0};
                                if (bus_rbuf_r[7:0] == 8'd0) begin
                                    dec_cls_tmp = CLS_ZERO;
                                    dec_exp_tmp = 17'sd0;
                                end else begin
                                    dec_cls_tmp = CLS_NORM;
                                    dec_exp_tmp = 17'sd31;
                                end
                            end
                        endcase

                        src_cls  <= dec_cls_tmp;
                        src_sign <= dec_sign_tmp;
                        src_exp  <= dec_exp_tmp;
                        src_mant <= dec_mant_tmp;
                        norm_in  <= dec_mant_tmp;
                        if (dec_snan_tmp)
                            exc_snan_r <= 1'b1;

                        if (dec_cls_tmp == CLS_NORM && !dec_mant_tmp[63])
                            state <= S_DEC_NORM_CLZ;
                        else
                            state <= S_OP_DISPATCH;
                    end

                    S_DEC_NORM_CLZ: begin
                        norm_lz <= clz64(norm_in);
                        state   <= S_DEC_NORM_SHL;
                    end

                    S_DEC_NORM_SHL: begin
                        if (norm_lz >= 7'd64) begin
                            src_cls  <= CLS_ZERO;
                            src_mant <= 64'd0;
                            src_exp  <= 17'sd0;
                        end else begin
                            src_mant <= norm_in << norm_lz[5:0];
                            src_exp  <= src_exp - $signed({10'd0, norm_lz});
                        end
                        state <= S_OP_DISPATCH;
                    end

                    // ---------------------------------------------------------
                    // Arithmetic Operation Dispatch (Native MC68040 Set vs FPSP)
                    // ---------------------------------------------------------
                    S_OP_DISPATCH: begin
                        dst_cls  <= fp_cls[dst_freg_r];
                        dst_sign <= fp_sign[dst_freg_r];
                        dst_exp  <= fp_exp[dst_freg_r];
                        dst_mant <= fp_mant[dst_freg_r];

                        // Precision & Rounding defaults
                        op_rnd_r      <= fpcr[5:4];
                        op_prec_r     <= (fpcr[7:6] == 2'd3) ? PREC_EXT : fpcr[7:6];
                        op_sgl_mant_r <= 1'b0;
                        op_write_fp_r <= 1'b1;
                        op_is_cmp_r   <= 1'b0;
                        op_is_tst_r   <= 1'b0;
                        res_guard_r   <= 1'b0;
                        res_sticky_r  <= 1'b0;

                        case (fop_r)
                            7'h00, 7'h40, 7'h44: begin // FMOVE, FSMOVE, FDMOVE
                                if (fop_r == 7'h40) op_prec_r <= PREC_SGL;
                                else if (fop_r == 7'h44) op_prec_r <= PREC_DBL;
                                res_cls  <= src_cls;
                                res_sign <= src_sign;
                                res_exp  <= src_exp;
                                res_mant <= src_mant;
                                state    <= (src_cls == CLS_NORM) ? S_RND_1 : S_ARITH_COMMIT;
                            end

                            7'h18, 7'h58, 7'h5C: begin // FABS, FSABS, FDABS
                                if (fop_r == 7'h58) op_prec_r <= PREC_SGL;
                                else if (fop_r == 7'h5C) op_prec_r <= PREC_DBL;
                                res_cls  <= src_cls;
                                res_sign <= (src_cls == CLS_NAN) ? src_sign : 1'b0;
                                res_exp  <= src_exp;
                                res_mant <= src_mant;
                                state    <= (src_cls == CLS_NORM) ? S_RND_1 : S_ARITH_COMMIT;
                            end

                            7'h1A, 7'h5A, 7'h5E: begin // FNEG, FSNEG, FDNEG
                                if (fop_r == 7'h5A) op_prec_r <= PREC_SGL;
                                else if (fop_r == 7'h5E) op_prec_r <= PREC_DBL;
                                res_cls  <= src_cls;
                                res_sign <= (src_cls == CLS_NAN) ? src_sign : !src_sign;
                                res_exp  <= src_exp;
                                res_mant <= src_mant;
                                state    <= (src_cls == CLS_NORM) ? S_RND_1 : S_ARITH_COMMIT;
                            end

                            7'h01, 7'h03: begin // FINT, FINTRZ
                                if (fop_r == 7'h03)
                                    op_rnd_r <= RND_RZ;
                                if (src_cls != CLS_NORM || src_exp >= 17'sd63) begin
                                    res_cls  <= src_cls;
                                    res_sign <= src_sign;
                                    res_exp  <= src_exp;
                                    res_mant <= src_mant;
                                    state    <= S_ARITH_COMMIT;
                                end else begin
                                    state <= S_ARITH_FINT;
                                end
                            end

                            7'h1E: begin // FGETEXP
                                if (src_cls == CLS_NAN) begin
                                    res_cls <= CLS_NAN; res_sign <= src_sign; res_exp <= src_exp; res_mant <= src_mant;
                                    state   <= S_ARITH_COMMIT;
                                end else if (src_cls == CLS_INF) begin
                                    exc_operr_r <= 1'b1;
                                    res_cls <= CLS_NAN; res_sign <= 1'b0; res_exp <= 17'sd16383; res_mant <= 64'hFFFF_FFFF_FFFF_FFFF;
                                    state   <= S_ARITH_COMMIT;
                                end else if (src_cls == CLS_ZERO) begin
                                    res_cls <= CLS_ZERO; res_sign <= src_sign; res_exp <= 17'sd0; res_mant <= 64'd0;
                                    state   <= S_ARITH_COMMIT;
                                end else if (src_exp == 17'sd0) begin
                                    res_cls <= CLS_ZERO; res_sign <= 1'b0; res_exp <= 17'sd0; res_mant <= 64'd0;
                                    state   <= S_ARITH_COMMIT;
                                end else begin
                                    res_cls  <= CLS_NORM;
                                    res_sign <= src_exp[16];
                                    res_exp  <= 17'sd31;
                                    norm_in  <= {(src_exp[16] ? (-src_exp[15:0]) : src_exp[15:0]), 48'd0};
                                    // Reuse S_DEC_NORM -> redirect via out flag? Better do direct quick CLZ
                                    res_mant <= {(src_exp[16] ? (~{{15{src_exp[16]}}, src_exp} + 32'd1) : {15'd0, src_exp}), 32'd0};
                                    // Normalize inside S_ARITH_FINT or a dedicated norm check: use S_ARITH_ADD_4!
                                    add_sum68 <= {1'b0, (src_exp[16] ? (~{{15{src_exp[16]}}, src_exp} + 32'd1) : {15'd0, src_exp}), 35'd0};
                                    add_big_sign <= src_exp[16];
                                    add_big_exp  <= 17'sd31;
                                    op_prec_r    <= PREC_EXT;
                                    state        <= S_ARITH_ADD_4;
                                end
                            end

                            7'h1F: begin // FGETMAN
                                if (src_cls == CLS_INF) begin
                                    exc_operr_r <= 1'b1;
                                    res_cls <= CLS_NAN; res_sign <= 1'b0; res_exp <= 17'sd16383; res_mant <= 64'hFFFF_FFFF_FFFF_FFFF;
                                end else begin
                                    res_cls  <= src_cls;
                                    res_sign <= src_sign;
                                    res_exp  <= (src_cls == CLS_NORM) ? 17'sd0 : src_exp;
                                    res_mant <= src_mant;
                                end
                                state <= S_ARITH_COMMIT;
                            end

                            7'h22, 7'h62, 7'h66, // FADD, FSADD, FDADD
                            7'h28, 7'h68, 7'h6C: // FSUB, FSSUB, FDSUB
                            begin
                                if (fop_r == 7'h62 || fop_r == 7'h68) op_prec_r <= PREC_SGL;
                                else if (fop_r == 7'h66 || fop_r == 7'h6C) op_prec_r <= PREC_DBL;
                                // Note dst is FP[dst_freg_r], src is input operand
                                if (fp_cls[dst_freg_r] == CLS_NAN) begin
                                    res_cls <= CLS_NAN; res_sign <= fp_sign[dst_freg_r]; res_exp <= 17'sd16383; res_mant <= fp_mant[dst_freg_r];
                                    state   <= S_ARITH_COMMIT;
                                end else if (src_cls == CLS_NAN) begin
                                    res_cls <= CLS_NAN; res_sign <= src_sign; res_exp <= 17'sd16383; res_mant <= src_mant;
                                    state   <= S_ARITH_COMMIT;
                                end else begin
                                    add_eff_sub <= fop_r[3]; // 0x28/68/6C has bit 3=1 (FSUB); 0x22/62/66 has bit 3=0 (FADD)
                                    state       <= S_ARITH_ADD_1;
                                end
                            end

                            7'h38: begin // FCMP: compute dst - src, do not write FPn
                                op_write_fp_r <= 1'b0;
                                op_is_cmp_r   <= 1'b1;
                                op_prec_r     <= PREC_EXT;
                                if (fp_cls[dst_freg_r] == CLS_NAN) begin
                                    res_cls <= CLS_NAN; res_sign <= fp_sign[dst_freg_r]; res_exp <= 17'sd16383; res_mant <= fp_mant[dst_freg_r];
                                    state   <= S_ARITH_COMMIT;
                                end else if (src_cls == CLS_NAN) begin
                                    res_cls <= CLS_NAN; res_sign <= src_sign; res_exp <= 17'sd16383; res_mant <= src_mant;
                                    state   <= S_ARITH_COMMIT;
                                end else if (fp_cls[dst_freg_r] == CLS_ZERO && src_cls == CLS_ZERO) begin
                                    res_cls <= CLS_ZERO; res_sign <= fp_sign[dst_freg_r]; res_exp <= 17'sd0; res_mant <= 64'd0;
                                    state   <= S_ARITH_COMMIT;
                                end else if (fp_cls[dst_freg_r] == CLS_INF && src_cls == CLS_INF &&
                                             fp_sign[dst_freg_r] == src_sign) begin
                                    res_cls <= CLS_ZERO; res_sign <= fp_sign[dst_freg_r]; res_exp <= 17'sd0; res_mant <= 64'd0;
                                    state   <= S_ARITH_COMMIT;
                                end else begin
                                    add_eff_sub <= 1'b1;
                                    state       <= S_ARITH_ADD_1;
                                end
                            end

                            7'h3A: begin // FTST
                                op_write_fp_r <= 1'b0;
                                op_is_tst_r   <= 1'b1;
                                res_cls       <= src_cls;
                                res_sign      <= src_sign;
                                res_exp       <= src_exp;
                                res_mant      <= src_mant;
                                state         <= S_ARITH_COMMIT;
                            end

                            7'h23, 7'h63, 7'h67, 7'h27: begin // FMUL, FSMUL, FDMUL, FSGLMUL
                                if (fop_r == 7'h63) op_prec_r <= PREC_SGL;
                                else if (fop_r == 7'h67) op_prec_r <= PREC_DBL;
                                else if (fop_r == 7'h27) op_sgl_mant_r <= 1'b1;

                                if (fp_cls[dst_freg_r] == CLS_NAN) begin
                                    res_cls <= CLS_NAN; res_sign <= fp_sign[dst_freg_r]; res_exp <= 17'sd16383; res_mant <= fp_mant[dst_freg_r];
                                    state   <= S_ARITH_COMMIT;
                                end else if (src_cls == CLS_NAN) begin
                                    res_cls <= CLS_NAN; res_sign <= src_sign; res_exp <= 17'sd16383; res_mant <= src_mant;
                                    state   <= S_ARITH_COMMIT;
                                end else if ((fp_cls[dst_freg_r] == CLS_INF && src_cls == CLS_ZERO) ||
                                             (fp_cls[dst_freg_r] == CLS_ZERO && src_cls == CLS_INF)) begin
                                    exc_operr_r <= 1'b1;
                                    res_cls <= CLS_NAN; res_sign <= 1'b0; res_exp <= 17'sd16383; res_mant <= 64'hFFFF_FFFF_FFFF_FFFF;
                                    state   <= S_ARITH_COMMIT;
                                end else if (fp_cls[dst_freg_r] == CLS_INF || src_cls == CLS_INF) begin
                                    res_cls <= CLS_INF; res_sign <= fp_sign[dst_freg_r] ^ src_sign; res_exp <= 17'sd16383; res_mant <= 64'h8000_0000_0000_0000;
                                    state   <= S_ARITH_COMMIT;
                                end else if (fp_cls[dst_freg_r] == CLS_ZERO || src_cls == CLS_ZERO) begin
                                    res_cls <= CLS_ZERO; res_sign <= fp_sign[dst_freg_r] ^ src_sign; res_exp <= 17'sd0; res_mant <= 64'd0;
                                    state   <= S_ARITH_COMMIT;
                                end else begin
                                    math_a   <= fp_mant[dst_freg_r];
                                    math_b   <= src_mant;
                                    math_acc <= 128'd0;
                                    iter_r   <= 6'd0;
                                    res_sign <= fp_sign[dst_freg_r] ^ src_sign;
                                    res_exp  <= fp_exp[dst_freg_r] + src_exp + 17'sd1;
                                    state    <= S_ARITH_MUL;
                                end
                            end

                            7'h20, 7'h60, 7'h64, 7'h24: begin // FDIV, FSDIV, FDDIV, FSGLDIV
                                if (fop_r == 7'h60) op_prec_r <= PREC_SGL;
                                else if (fop_r == 7'h64) op_prec_r <= PREC_DBL;
                                else if (fop_r == 7'h24) op_sgl_mant_r <= 1'b1;

                                if (fp_cls[dst_freg_r] == CLS_NAN) begin
                                    res_cls <= CLS_NAN; res_sign <= fp_sign[dst_freg_r]; res_exp <= 17'sd16383; res_mant <= fp_mant[dst_freg_r];
                                    state   <= S_ARITH_COMMIT;
                                end else if (src_cls == CLS_NAN) begin
                                    res_cls <= CLS_NAN; res_sign <= src_sign; res_exp <= 17'sd16383; res_mant <= src_mant;
                                    state   <= S_ARITH_COMMIT;
                                end else if ((fp_cls[dst_freg_r] == CLS_ZERO && src_cls == CLS_ZERO) ||
                                             (fp_cls[dst_freg_r] == CLS_INF && src_cls == CLS_INF)) begin
                                    exc_operr_r <= 1'b1;
                                    res_cls <= CLS_NAN; res_sign <= 1'b0; res_exp <= 17'sd16383; res_mant <= 64'hFFFF_FFFF_FFFF_FFFF;
                                    state   <= S_ARITH_COMMIT;
                                end else if (src_cls == CLS_ZERO) begin
                                    exc_dz_r <= 1'b1;
                                    res_cls <= CLS_INF; res_sign <= fp_sign[dst_freg_r] ^ src_sign; res_exp <= 17'sd16383; res_mant <= 64'h8000_0000_0000_0000;
                                    state   <= S_ARITH_COMMIT;
                                end else if (fp_cls[dst_freg_r] == CLS_ZERO || src_cls == CLS_INF) begin
                                    res_cls <= CLS_ZERO; res_sign <= fp_sign[dst_freg_r] ^ src_sign; res_exp <= 17'sd0; res_mant <= 64'd0;
                                    state   <= S_ARITH_COMMIT;
                                end else if (fp_cls[dst_freg_r] == CLS_INF) begin
                                    res_cls <= CLS_INF; res_sign <= fp_sign[dst_freg_r] ^ src_sign; res_exp <= 17'sd16383; res_mant <= 64'h8000_0000_0000_0000;
                                    state   <= S_ARITH_COMMIT;
                                end else begin
                                    math_a   <= fp_mant[dst_freg_r];
                                    math_b   <= src_mant;
                                    math_acc <= 128'd0;
                                    div_sh_r <= (fp_mant[dst_freg_r] < src_mant);
                                    math_rem <= (fp_mant[dst_freg_r] < src_mant)
                                                ? {2'b00, fp_mant[dst_freg_r], 1'b0}
                                                : {3'b000, fp_mant[dst_freg_r]};
                                    iter_r   <= 6'd0;
                                    res_sign <= fp_sign[dst_freg_r] ^ src_sign;
                                    res_exp  <= fp_exp[dst_freg_r] - src_exp;
                                    state    <= S_ARITH_DIV;
                                end
                            end

                            7'h04, 7'h41, 7'h45: begin // FSQRT, FSSQRT, FDSQRT
                                if (fop_r == 7'h41) op_prec_r <= PREC_SGL;
                                else if (fop_r == 7'h45) op_prec_r <= PREC_DBL;

                                if (src_cls == CLS_NAN || src_cls == CLS_ZERO) begin
                                    res_cls <= src_cls; res_sign <= src_sign; res_exp <= src_exp; res_mant <= src_mant;
                                    state   <= S_ARITH_COMMIT;
                                end else if (src_sign) begin
                                    exc_operr_r <= 1'b1;
                                    res_cls <= CLS_NAN; res_sign <= 1'b0; res_exp <= 17'sd16383; res_mant <= 64'hFFFF_FFFF_FFFF_FFFF;
                                    state   <= S_ARITH_COMMIT;
                                end else if (src_cls == CLS_INF) begin
                                    res_cls <= CLS_INF; res_sign <= 1'b0; res_exp <= 17'sd16383; res_mant <= 64'h8000_0000_0000_0000;
                                    state   <= S_ARITH_COMMIT;
                                end else begin
                                    math_acc <= {64'd0, src_exp[0] ? src_mant : {1'b0, src_mant[63:1]}};
                                    math_rem <= 67'd0;
                                    iter_r   <= 6'd0;
                                    res_sign <= 1'b0;
                                    res_exp  <= (src_exp[0] ? (src_exp - 17'sd1) : src_exp) >>> 1;
                                    state    <= S_ARITH_SQRT;
                                end
                            end

                            7'h26: begin // FSCALE
                                if (fp_cls[dst_freg_r] == CLS_NAN) begin
                                    res_cls <= CLS_NAN; res_sign <= fp_sign[dst_freg_r]; res_exp <= 17'sd16383; res_mant <= fp_mant[dst_freg_r];
                                    state   <= S_ARITH_COMMIT;
                                end else if (src_cls == CLS_NAN) begin
                                    res_cls <= CLS_NAN; res_sign <= src_sign; res_exp <= 17'sd16383; res_mant <= src_mant;
                                    state   <= S_ARITH_COMMIT;
                                end else if (src_cls == CLS_INF) begin
                                    exc_operr_r <= 1'b1;
                                    res_cls <= CLS_NAN; res_sign <= 1'b0; res_exp <= 17'sd16383; res_mant <= 64'hFFFF_FFFF_FFFF_FFFF;
                                    state   <= S_ARITH_COMMIT;
                                end else if (fp_cls[dst_freg_r] == CLS_ZERO || fp_cls[dst_freg_r] == CLS_INF || src_cls == CLS_ZERO) begin
                                    res_cls <= fp_cls[dst_freg_r]; res_sign <= fp_sign[dst_freg_r]; res_exp <= fp_exp[dst_freg_r]; res_mant <= fp_mant[dst_freg_r];
                                    state   <= S_ARITH_COMMIT;
                                end else if (src_exp < 17'sd0) begin
                                    // Truncated towards zero = 0
                                    res_cls <= CLS_NORM; res_sign <= fp_sign[dst_freg_r]; res_exp <= fp_exp[dst_freg_r]; res_mant <= fp_mant[dst_freg_r];
                                    state   <= S_RND_1;
                                end else if (src_exp >= 17'sd15) begin
                                    if (src_sign) begin
                                        exc_unfl_r <= 1'b1; exc_inex_r <= 1'b1;
                                        res_cls <= CLS_ZERO; res_sign <= fp_sign[dst_freg_r]; res_exp <= 17'sd0; res_mant <= 64'd0;
                                    end else begin
                                        exc_ovfl_r <= 1'b1; exc_inex_r <= 1'b1;
                                        res_cls <= CLS_INF; res_sign <= fp_sign[dst_freg_r]; res_exp <= 17'sd16383; res_mant <= 64'h8000_0000_0000_0000;
                                    end
                                    state <= S_ARITH_COMMIT;
                                end else begin
                                    res_cls  <= CLS_NORM;
                                    res_sign <= fp_sign[dst_freg_r];
                                    res_mant <= fp_mant[dst_freg_r];
                                    if (src_sign)
                                        res_exp <= fp_exp[dst_freg_r] - $signed({2'd0, src_mant[63 -: 15] >> (14 - src_exp[3:0])});
                                    else
                                        res_exp <= fp_exp[dst_freg_r] + $signed({2'd0, src_mant[63 -: 15] >> (14 - src_exp[3:0])});
                                    state <= S_RND_1;
                                end
                            end

                            default: begin
                                // Unimplemented 68881/68882 instruction -> $4130 Unimplemented Trap
                                unimp_e_cls  <= src_cls;
                                unimp_e_sign <= src_sign;
                                unimp_e_exp  <= src_exp;
                                unimp_e_mant <= src_mant;
                                unimp_f_cls  <= fp_cls[dst_freg_r];
                                unimp_f_sign <= fp_sign[dst_freg_r];
                                unimp_f_exp  <= fp_exp[dst_freg_r];
                                unimp_f_mant <= fp_mant[dst_freg_r];
                                state        <= S_UNIMP_TRAP;
                            end
                        endcase
                    end

                    // ---------------------------------------------------------
                    // 5-Stage Pipelined Add / Sub / Cmp
                    // ---------------------------------------------------------
                    S_ARITH_ADD_1: begin
                        // Handle Inf / Zero fast paths and compare magnitudes
                        if (dst_cls == CLS_INF) begin
                            if (src_cls == CLS_INF && (dst_sign != (src_sign ^ add_eff_sub))) begin
                                exc_operr_r <= 1'b1;
                                res_cls <= CLS_NAN; res_sign <= 1'b0; res_exp <= 17'sd16383; res_mant <= 64'hFFFF_FFFF_FFFF_FFFF;
                            end else begin
                                res_cls <= CLS_INF; res_sign <= dst_sign; res_exp <= 17'sd16383; res_mant <= 64'h8000_0000_0000_0000;
                            end
                            state <= S_ARITH_COMMIT;
                        end else if (src_cls == CLS_INF) begin
                            res_cls <= CLS_INF; res_sign <= src_sign ^ add_eff_sub; res_exp <= 17'sd16383; res_mant <= 64'h8000_0000_0000_0000;
                            state   <= S_ARITH_COMMIT;
                        end else if (dst_cls == CLS_ZERO && src_cls == CLS_ZERO) begin
                            res_cls <= CLS_ZERO;
                            res_sign <= (dst_sign == (src_sign ^ add_eff_sub)) ? dst_sign : (op_rnd_r == RND_RM);
                            res_exp <= 17'sd0; res_mant <= 64'd0;
                            state   <= S_ARITH_COMMIT;
                        end else if (dst_cls == CLS_ZERO) begin
                            res_cls <= src_cls; res_sign <= src_sign ^ add_eff_sub; res_exp <= src_exp; res_mant <= src_mant;
                            state   <= S_RND_1;
                        end else if (src_cls == CLS_ZERO) begin
                            res_cls <= dst_cls; res_sign <= dst_sign; res_exp <= dst_exp; res_mant <= dst_mant;
                            state   <= S_RND_1;
                        end else begin
                            if ((dst_exp > src_exp) || ((dst_exp == src_exp) && (dst_mant >= src_mant))) begin
                                add_big_cls  <= dst_cls;  add_big_sign <= dst_sign;
                                add_big_exp  <= dst_exp;  add_big_mant <= dst_mant;
                                add_sml_cls  <= src_cls;  add_sml_sign <= src_sign ^ add_eff_sub;
                                add_sml_exp  <= src_exp;  add_sml_mant <= src_mant;
                            end else begin
                                add_big_cls  <= src_cls;  add_big_sign <= src_sign ^ add_eff_sub;
                                add_big_exp  <= src_exp;  add_big_mant <= src_mant;
                                add_sml_cls  <= dst_cls;  add_sml_sign <= dst_sign;
                                add_sml_exp  <= dst_exp;  add_sml_mant <= dst_mant;
                            end
                            state <= S_ARITH_ADD_2;
                        end
                    end

                    S_ARITH_ADD_2: begin
                        add_aligned_b <= add_shr_val;
                        add_align_g   <= add_tmp_g;
                        add_align_r   <= add_tmp_r;
                        add_align_s   <= add_tmp_s;
                        state         <= S_ARITH_ADD_3;
                    end

                    S_ARITH_ADD_3: begin
                        if (add_big_sign == add_sml_sign) begin
                            add_sum68 <= {1'b0, add_big_mant, 3'b000} +
                                         {1'b0, add_aligned_b, add_align_g, add_align_r, add_align_s};
                        end else begin
                            add_sum68 <= {1'b0, add_big_mant, 3'b000} -
                                         {1'b0, add_aligned_b, add_align_g, add_align_r, add_align_s};
                        end
                        state <= S_ARITH_ADD_4;
                    end

                    S_ARITH_ADD_4: begin
                        if (add_sum68 == 68'd0) begin
                            res_cls  <= CLS_ZERO;
                            res_sign <= (op_rnd_r == RND_RM) ? 1'b1 : 1'b0;
                            res_exp  <= 17'sd0;
                            res_mant <= 64'd0;
                            state    <= S_ARITH_COMMIT;
                        end else if (add_sum68[67]) begin
                            res_cls      <= CLS_NORM;
                            res_sign     <= add_big_sign;
                            res_exp      <= add_big_exp + 17'sd1;
                            res_mant     <= add_sum68[67:4];
                            res_guard_r  <= add_sum68[3];
                            res_sticky_r <= (add_sum68[2:0] != 3'd0);
                            state        <= S_RND_1;
                        end else begin
                            add_lz_r <= clz64(add_sum68[66:3]);
                            state    <= S_ARITH_ADD_5;
                        end
                    end

                    S_ARITH_ADD_5: begin
                        if (add_lz_r >= 7'd64) begin
                            // Significant bits live only in [2:0]
                            if (add_sum68[2]) begin
                                res_cls <= CLS_NORM; res_sign <= add_big_sign;
                                res_exp <= add_big_exp - 17'sd64;
                                res_mant <= {add_sum68[2:0], 61'd0};
                            end else if (add_sum68[1]) begin
                                res_cls <= CLS_NORM; res_sign <= add_big_sign;
                                res_exp <= add_big_exp - 17'sd65;
                                res_mant <= {add_sum68[1:0], 62'd0};
                            end else begin
                                res_cls <= CLS_NORM; res_sign <= add_big_sign;
                                res_exp <= add_big_exp - 17'sd66;
                                res_mant <= {add_sum68[0], 63'd0};
                            end
                            res_guard_r  <= 1'b0;
                            res_sticky_r <= 1'b0;
                        end else begin
                            // Shift {add_sum68[66:0]} left by add_lz_r
                            res_cls <= CLS_NORM;
                            res_sign <= add_big_sign;
                            res_exp  <= add_big_exp - $signed({10'd0, add_lz_r});
                            case (add_lz_r[5:0])
                                6'd0: begin
                                    res_mant     <= add_sum68[66:3];
                                    res_guard_r  <= add_sum68[2];
                                    res_sticky_r <= (add_sum68[1:0] != 2'd0);
                                end
                                6'd1: begin
                                    res_mant     <= add_sum68[65:2];
                                    res_guard_r  <= add_sum68[1];
                                    res_sticky_r <= add_sum68[0];
                                end
                                6'd2: begin
                                    res_mant     <= add_sum68[64:1];
                                    res_guard_r  <= add_sum68[0];
                                    res_sticky_r <= 1'b0;
                                end
                                6'd3: begin
                                    res_mant     <= add_sum68[63:0];
                                    res_guard_r  <= 1'b0;
                                    res_sticky_r <= 1'b0;
                                end
                                default: begin
                                    res_mant     <= add_sum68[63:0] << (add_lz_r[5:0] - 6'd3);
                                    res_guard_r  <= 1'b0;
                                    res_sticky_r <= 1'b0;
                                end
                            endcase
                        end
                        state <= S_RND_1;
                    end

                    // ---------------------------------------------------------
                    // Pipelined 64x64 Multiply (3 cycles), Radix-4 Div & Sqrt (33 cycles)
                    // ---------------------------------------------------------
                    S_ARITH_MUL: begin
                        if (iter_r == 6'd1) begin
                            math_acc <= {32'd0, mul_row_sum};
                            iter_r   <= 6'd2;
                        end else if (iter_r == 6'd2) begin
                            math_acc[127:32] <= math_acc[127:32] + mul_row_sum;
                            iter_r           <= 6'd3;
                        end else if (iter_r == 6'd3) begin
                            res_cls <= CLS_NORM;
                            if (math_acc[127]) begin
                                res_mant     <= math_acc[127:64];
                                res_guard_r  <= math_acc[63];
                                res_sticky_r <= (math_acc[62:0] != 63'd0);
                            end else begin
                                res_exp      <= res_exp - 17'sd1;
                                res_mant     <= math_acc[126:63];
                                res_guard_r  <= math_acc[62];
                                res_sticky_r <= (math_acc[61:0] != 62'd0);
                            end
                            state <= S_RND_1;
                        end else begin
                            iter_r <= iter_r + 6'd1;
                        end
                    end

                    S_ARITH_DIV: begin
                        if (iter_r < 6'd32) begin
                            math_acc[127:64] <= {math_acc[125:64], div_ge1, div_ge2};
                            math_rem[64:0]   <= {div_sub2[63:0], 1'b0};
                            iter_r           <= iter_r + 6'd1;
                        end else begin
                            res_cls      <= CLS_NORM;
                            res_exp      <= div_sh_r ? (res_exp - 17'sd1) : res_exp;
                            res_mant     <= math_acc[127:64];
                            res_guard_r  <= div_ge1;
                            res_sticky_r <= (div_sub1 != 65'd0);
                            state        <= S_RND_1;
                        end
                    end

                    S_ARITH_SQRT: begin
                        if (iter_r < 6'd32) begin
                            math_acc[127:64] <= {math_acc[125:64], sqrt_ge1, sqrt_ge2};
                            math_acc[63:0]   <= {math_acc[59:0], 4'b0000};
                            math_rem         <= sqrt_sub2;
                            iter_r           <= iter_r + 6'd1;
                        end else begin
                            res_cls      <= CLS_NORM;
                            res_mant     <= math_acc[127:64];
                            res_guard_r  <= sqrt_ge1;
                            res_sticky_r <= (sqrt_sub1 != 67'd0);
                            state        <= S_RND_1;
                        end
                    end

                    S_ARITH_FINT: begin
                        if (src_exp < 17'sd0) begin
                            exc_inex_r <= 1'b1;
                            if (rnd_inc_fn(op_rnd_r, src_sign, 1'b0, (src_exp == -17'sd1),
                                           (src_exp < -17'sd1) || (src_mant[62:0] != 63'd0))) begin
                                res_cls  <= CLS_NORM;
                                res_sign <= src_sign;
                                res_exp  <= 17'sd0;
                                res_mant <= 64'h8000_0000_0000_0000;
                            end else begin
                                res_cls  <= CLS_ZERO;
                                res_sign <= src_sign;
                                res_exp  <= 17'sd0;
                                res_mant <= 64'd0;
                            end
                        end else begin
                            fint_fbits = 6'd63 - src_exp[5:0];
                            fint_mask  = (64'd1 << fint_fbits) - 64'd1;
                            fint_frac  = src_mant & fint_mask;
                            if (fint_frac == 64'd0) begin
                                res_cls <= CLS_NORM; res_sign <= src_sign; res_exp <= src_exp; res_mant <= src_mant;
                            end else begin
                                exc_inex_r <= 1'b1;
                                fint_inc   = rnd_inc_fn(op_rnd_r, src_sign,
                                                        src_mant[fint_fbits],
                                                        src_mant[fint_fbits - 6'd1],
                                                        (fint_fbits >= 6'd2) ? ((fint_frac & (fint_mask >> 1)) != 64'd0) : 1'b0);
                                res_cls  <= CLS_NORM;
                                res_sign <= src_sign;
                                if (fint_inc && ((src_mant & ~fint_mask) == ~fint_mask)) begin
                                    res_mant <= 64'h8000_0000_0000_0000;
                                    res_exp  <= src_exp + 17'sd1;
                                end else if (fint_inc) begin
                                    res_mant <= (src_mant & ~fint_mask) + (64'd1 << fint_fbits);
                                    res_exp  <= src_exp;
                                end else begin
                                    res_mant <= src_mant & ~fint_mask;
                                    res_exp  <= src_exp;
                                end
                            end
                        end
                        state <= S_ARITH_COMMIT;
                    end

                    // ---------------------------------------------------------
                    // Unified 3-Stage Registered IEEE-754 Rounder & Packer
                    // ---------------------------------------------------------
                    S_RND_1: begin
                        if (res_cls != CLS_NORM || res_mant == 64'd0) begin
                            if (res_cls == CLS_NORM)
                                res_cls <= CLS_ZERO;
                            state <= S_ARITH_COMMIT;
                        end else if (res_exp < rnd_min_exp) begin
                            sub_sh = rnd_min_exp - res_exp;
                            if (sub_sh > 17'sd64) begin
                                res_sticky_r <= res_sticky_r | res_guard_r | (res_mant != 64'd0);
                                res_guard_r  <= 1'b0;
                                res_mant     <= 64'd0;
                                res_exp      <= rnd_min_exp;
                            end else if (sub_sh == 17'sd64) begin
                                res_sticky_r <= res_sticky_r | res_guard_r | (res_mant[62:0] != 63'd0);
                                res_guard_r  <= res_mant[63];
                                res_mant     <= 64'd0;
                                res_exp      <= rnd_min_exp;
                            end else begin
                                sub_lost     = res_mant & ((64'd1 << sub_sh[5:0]) - 64'd1);
                                res_sticky_r <= res_sticky_r | res_guard_r |
                                                ((sub_sh >= 17'sd2) ? ((sub_lost & (((64'd1 << sub_sh[5:0]) - 64'd1) >> 1)) != 64'd0) : 1'b0);
                                res_guard_r  <= res_mant[sub_sh[5:0] - 6'd1];
                                res_mant     <= res_mant >> sub_sh[5:0];
                                res_exp      <= rnd_min_exp;
                            end
                            state <= S_RND_2;
                        end else begin
                            state <= S_RND_2;
                        end
                    end

                    S_RND_2: begin
                        if (res_exp == rnd_min_exp && (res_guard_r || res_sticky_r) && !res_mant[63]) begin
                            exc_unfl_r <= 1'b1;
                            exc_inex_r <= 1'b1;
                        end
                        if (rnd_drop_bits > 6'd0) begin
                            rnd_mask64  = (64'd1 << rnd_drop_bits) - 64'd1;
                            rnd_low64   = res_mant & rnd_mask64;
                            rnd_g2      = rnd_low64[rnd_drop_bits - 6'd1];
                            rnd_s2      = res_guard_r | res_sticky_r | ((rnd_low64 & (rnd_mask64 >> 1)) != 64'd0);
                            rnd_lsb     = res_mant[rnd_drop_bits];
                            rnd_inc_val = 64'd1 << rnd_drop_bits;
                        end else begin
                            rnd_mask64  = 64'd0;
                            rnd_g2      = res_guard_r;
                            rnd_s2      = res_sticky_r;
                            rnd_lsb     = res_mant[0];
                            rnd_inc_val = 64'd1;
                        end
                        if (rnd_g2 || rnd_s2)
                            exc_inex_r <= 1'b1;
                        rnd_do_inc = rnd_inc_fn(op_rnd_r, res_sign, rnd_lsb, rnd_g2, rnd_s2);
                        if (rnd_do_inc) begin
                            if ((res_mant & ~rnd_mask64) > ~rnd_inc_val) begin
                                res_mant <= 64'h8000_0000_0000_0000;
                                res_exp  <= res_exp + 17'sd1;
                            end else begin
                                res_mant <= (res_mant & ~rnd_mask64) + rnd_inc_val;
                            end
                        end else begin
                            res_mant <= res_mant & ~rnd_mask64;
                        end
                        state <= S_RND_3;
                    end

                    S_RND_3: begin
                        if (res_mant == 64'd0) begin
                            res_cls <= CLS_ZERO;
                            state   <= S_ARITH_COMMIT;
                        end else if (res_exp > rnd_max_exp) begin
                            exc_ovfl_r <= 1'b1;
                            exc_inex_r <= 1'b1;
                            if (op_rnd_r == RND_RZ || (op_rnd_r == RND_RM && !res_sign) || (op_rnd_r == RND_RP && res_sign)) begin
                                res_mant <= (rnd_drop_bits > 6'd0) ? ~((64'd1 << rnd_drop_bits) - 64'd1) : 64'hFFFF_FFFF_FFFF_FFFF;
                                res_exp  <= rnd_max_exp;
                            end else begin
                                res_cls  <= CLS_INF;
                                res_exp  <= 17'sd16383;
                                res_mant <= 64'h8000_0000_0000_0000;
                            end
                            state <= S_ARITH_COMMIT;
                        end else if (!res_mant[63]) begin
                            norm_lz <= clz64(res_mant);
                            state   <= S_RND_4;
                        end else begin
                            state <= S_ARITH_COMMIT;
                        end
                    end

                    S_RND_4: begin
                        res_mant <= res_mant << norm_lz[5:0];
                        res_exp  <= res_exp - $signed({10'd0, norm_lz});
                        state    <= S_ARITH_COMMIT;
                    end

                    // ---------------------------------------------------------
                    // Commit Arithmetic Result & Update FPSR / Exception Check
                    // ---------------------------------------------------------
                    S_ARITH_COMMIT: begin
                        if (op_write_fp_r) begin
                            fp_cls[dst_freg_r]  <= res_cls;
                            fp_sign[dst_freg_r] <= res_sign;
                            fp_exp[dst_freg_r]  <= res_exp;
                            fp_mant[dst_freg_r] <= res_mant;
                        end

                        exc_byte_w = map_exc_byte(exc_bsun_r, exc_snan_r, exc_operr_r,
                                                  exc_ovfl_r, exc_unfl_r, exc_dz_r, exc_inex_r);

                        fpsr_next = fpsr;
                        if (!op_is_moveout_r) begin
                            fpsr_next[27] = res_sign;
                            fpsr_next[26] = (res_cls == CLS_ZERO);
                            fpsr_next[25] = (res_cls == CLS_INF);
                            fpsr_next[24] = (res_cls == CLS_NAN);
                        end
                        fpsr_next[15:8] = exc_byte_w;
                        if (exc_bsun_r || exc_snan_r || exc_operr_r) fpsr_next[7] = 1'b1;
                        if (exc_ovfl_r)                              fpsr_next[6] = 1'b1;
                        if (exc_unfl_r)                              fpsr_next[5] = 1'b1;
                        if (exc_dz_r)                                fpsr_next[4] = 1'b1;
                        if (exc_inex_r || exc_ovfl_r)                fpsr_next[3] = 1'b1;
                        fpsr <= fpsr_next & 32'h0FFF_FFF8;

                        trap_mask_w = exc_byte_w & fpcr[15:8];
                        if (trap_mask_w != 8'd0) begin
                            fpu_done      <= 1'b1;
                            fpu_next_pc   <= cur_pc_r;
                            fpu_trap_en   <= 1'b1;
                            fpu_trap_fmt2 <= 1'b1;
                            fpu_trap_vec  <= pick_trap_vec(trap_mask_w);
                            fpu_trap_ea   <= inst_pc_r;
                            dbg_fpu_traps <= dbg_fpu_traps + 32'd1;
                            state         <= S_DONE;
                        end else if (op_is_moveout_r) begin
                            state <= S_OUT_WR;
                        end else begin
                            state <= S_AN_WB;
                        end
                    end

                    // ---------------------------------------------------------
                    // FMOVE FPn, <ea> Conversion & Writeout
                    // ---------------------------------------------------------
                    S_OUT_CONV_1: begin
                        src_cls         <= fp_cls[dst_freg_r];
                        src_sign        <= fp_sign[dst_freg_r];
                        src_exp         <= fp_exp[dst_freg_r];
                        src_mant        <= fp_mant[dst_freg_r];
                        op_write_fp_r   <= 1'b0;
                        op_is_moveout_r <= 1'b1;
                        op_rnd_r        <= fpcr[5:4];
                        res_guard_r     <= 1'b0;
                        res_sticky_r    <= 1'b0;
                        if (fp_cls[dst_freg_r] == CLS_NAN && !fp_mant[dst_freg_r][62])
                            exc_snan_r <= 1'b1;

                        case (fmt_r)
                            3'd1: begin // .S
                                op_prec_r <= PREC_SGL;
                                res_cls   <= fp_cls[dst_freg_r];
                                res_sign  <= fp_sign[dst_freg_r];
                                res_exp   <= fp_exp[dst_freg_r];
                                res_mant  <= fp_mant[dst_freg_r];
                                state     <= (fp_cls[dst_freg_r] == CLS_NORM) ? S_RND_1 : S_ARITH_COMMIT;
                            end
                            3'd5: begin // .D
                                op_prec_r <= PREC_DBL;
                                res_cls   <= fp_cls[dst_freg_r];
                                res_sign  <= fp_sign[dst_freg_r];
                                res_exp   <= fp_exp[dst_freg_r];
                                res_mant  <= fp_mant[dst_freg_r];
                                state     <= (fp_cls[dst_freg_r] == CLS_NORM) ? S_RND_1 : S_ARITH_COMMIT;
                            end
                            3'd2: begin // .X
                                res_cls  <= fp_cls[dst_freg_r];
                                res_sign <= fp_sign[dst_freg_r];
                                res_exp  <= fp_exp[dst_freg_r];
                                res_mant <= fp_mant[dst_freg_r];
                                state    <= S_ARITH_COMMIT;
                            end
                            default: begin // .L (0), .W (4), .B (6)
                                if (fmt_r == 3'd4) begin
                                    out_i32_min <= 32'hFFFF_8000; out_i32_max <= 32'h0000_7FFF;
                                end else if (fmt_r == 3'd6) begin
                                    out_i32_min <= 32'hFFFF_FF80; out_i32_max <= 32'h0000_007F;
                                end else begin
                                    out_i32_min <= 32'h8000_0000; out_i32_max <= 32'h7FFF_FFFF;
                                end
                                state <= S_OUT_CONV_2;
                            end
                        endcase
                    end

                    S_OUT_CONV_2: begin
                        if (src_cls == CLS_NAN || src_cls == CLS_INF) begin
                            exc_operr_r <= 1'b1;
                            bus_wbuf_r  <= {64'd0, src_sign ? out_i32_min : out_i32_max};
                        end else if (src_cls == CLS_ZERO) begin
                            bus_wbuf_r  <= 96'd0;
                        end else if (src_exp < 17'sd0) begin
                            exc_inex_r <= 1'b1;
                            if (rnd_inc_fn(op_rnd_r, src_sign, 1'b0, (src_exp == -17'sd1),
                                           (src_exp < -17'sd1) || (src_mant[62:0] != 63'd0)))
                                bus_wbuf_r <= {64'd0, src_sign ? 32'hFFFF_FFFF : 32'd1};
                            else
                                bus_wbuf_r <= 96'd0;
                        end else if (src_exp > 17'sd31) begin
                            exc_operr_r <= 1'b1;
                            bus_wbuf_r  <= {64'd0, src_sign ? out_i32_min : out_i32_max};
                        end else begin
                            fint_fbits = 6'd63 - src_exp[5:0];
                            fint_mask  = (64'd1 << fint_fbits) - 64'd1;
                            fint_frac  = src_mant & fint_mask;
                            fint_inc   = (fint_frac != 64'd0) &&
                                         rnd_inc_fn(op_rnd_r, src_sign,
                                                    src_mant[fint_fbits],
                                                    src_mant[fint_fbits - 6'd1],
                                                    (fint_fbits >= 6'd2) ? ((fint_frac & (fint_mask >> 1)) != 64'd0) : 1'b0);
                            if (fint_frac != 64'd0)
                                exc_inex_r <= 1'b1;
                            // Rounded unsigned magnitude in 33 bits
                            dec_mant_tmp = ((src_mant & ~fint_mask) >> fint_fbits) + (fint_inc ? 64'd1 : 64'd0);
                            if (src_sign) begin
                                if (dec_mant_tmp > {32'd0, (~out_i32_min + 32'd1)}) begin
                                    exc_operr_r <= 1'b1;
                                    bus_wbuf_r  <= {64'd0, out_i32_min};
                                end else begin
                                    bus_wbuf_r <= {64'd0, (~dec_mant_tmp[31:0] + 32'd1)};
                                end
                            end else begin
                                if (dec_mant_tmp > {32'd0, out_i32_max}) begin
                                    exc_operr_r <= 1'b1;
                                    bus_wbuf_r  <= {64'd0, out_i32_max};
                                end else begin
                                    bus_wbuf_r <= {64'd0, dec_mant_tmp[31:0]};
                                end
                            end
                        end
                        state <= S_ARITH_COMMIT;
                    end

                    S_OUT_WR: begin
                        if (itype_r == 3'd1) begin
                            // FScc register write
                            if (ea_is_reg_r) begin
                                fpu_reg_we    <= 1'b1;
                                fpu_reg_widx  <= {ea_is_areg_r, ea_reg_r};
                                fpu_reg_wdata <= {fpu_reg_rdata[31:8], bus_wbuf_r[7:0]};
                                state         <= S_AN_WB;
                            end else begin
                                state <= S_AN_WB;
                            end
                        end else begin
                            // Encode .S/.D/.X or use prepared integer in bus_wbuf_r[31:0]
                            if (fmt_r == 3'd1) begin
                                if (res_cls == CLS_NAN)
                                    out_sgl_r = {res_sign, 8'hFF, 1'b1, res_mant[61:40]};
                                else if (res_cls == CLS_INF)
                                    out_sgl_r = {res_sign, 8'hFF, 23'd0};
                                else if (res_cls == CLS_ZERO)
                                    out_sgl_r = {res_sign, 31'd0};
                                else if (res_exp < -17'sd126) begin
                                    sub_sh       = -17'sd126 - res_exp;
                                    dec_mant_tmp = (sub_sh >= 17'sd24) ? 64'd0 : (res_mant >> (6'd40 + sub_sh[5:0]));
                                    out_sgl_r    = {res_sign, 8'h00, dec_mant_tmp[22:0]};
                                end else if (res_exp > 17'sd127)
                                    out_sgl_r = {res_sign, 8'hFF, 23'd0};
                                else
                                    out_sgl_r = {res_sign, (res_exp[7:0] + 8'd127), res_mant[62:40]};

                                if (ea_is_reg_r) begin
                                    fpu_reg_we    <= 1'b1;
                                    fpu_reg_widx  <= {ea_is_areg_r, ea_reg_r};
                                    fpu_reg_wdata <= out_sgl_r;
                                    state         <= S_AN_WB;
                                end else begin
                                    start_bus_write(ea_addr_r, 4'd4, {64'd0, out_sgl_r}, S_AN_WB);
                                end
                            end else if (fmt_r == 3'd5) begin
                                if (res_cls == CLS_NAN)
                                    out_dbl_r = {res_sign, 11'h7FF, 1'b1, res_mant[61:11]};
                                else if (res_cls == CLS_INF)
                                    out_dbl_r = {res_sign, 11'h7FF, 52'd0};
                                else if (res_cls == CLS_ZERO)
                                    out_dbl_r = {res_sign, 63'd0};
                                else if (res_exp < -17'sd1022) begin
                                    sub_sh    = -17'sd1022 - res_exp;
                                    dec_mant_tmp = (sub_sh >= 17'sd53) ? 64'd0 : (res_mant >> (6'd11 + sub_sh[5:0]));
                                    out_dbl_r = {res_sign, 11'h000, dec_mant_tmp[51:0]};
                                end else if (res_exp > 17'sd1023)
                                    out_dbl_r = {res_sign, 11'h7FF, 52'd0};
                                else
                                    out_dbl_r = {res_sign, (res_exp[10:0] + 11'd1023), res_mant[62:11]};
                                start_bus_write(ea_addr_r, 4'd8, {32'd0, out_dbl_r}, S_AN_WB);
                            end else if (fmt_r == 3'd2) begin
                                start_bus_write(ea_addr_r, 4'd12, encode_x80(res_cls, res_sign, res_exp, res_mant), S_AN_WB);
                            end else begin
                                if (ea_is_reg_r) begin
                                    fpu_reg_ridx <= {ea_is_areg_r, ea_reg_r};
                                    // Direct register write (for .W/.B need read-modify-write, wait 1 cycle? Already read in S_EA_DONE? No, fetch first!)
                                    if (fmt_r == 3'd0) begin
                                        fpu_reg_we    <= 1'b1;
                                        fpu_reg_widx  <= {ea_is_areg_r, ea_reg_r};
                                        fpu_reg_wdata <= bus_wbuf_r[31:0];
                                        state         <= S_AN_WB;
                                    end else begin
                                        // Fetch current Dn/An to merge .W/.B
                                        state <= S_CTRL_DONE; // reuse small 1-cycle merge
                                    end
                                end else begin
                                    start_bus_write(ea_addr_r, ea_xfer_r[3:0], bus_wbuf_r, S_AN_WB);
                                end
                            end
                        end
                    end

                    S_CTRL_DONE: begin
                        // 1-cycle delayed merge write for FMOVE.W/B FPn, Dn
                        fpu_reg_we    <= 1'b1;
                        fpu_reg_widx  <= {ea_is_areg_r, ea_reg_r};
                        fpu_reg_wdata <= (fmt_r == 3'd4)
                                         ? {fpu_reg_rdata[31:16], bus_wbuf_r[15:0]}
                                         : {fpu_reg_rdata[31:8],  bus_wbuf_r[7:0]};
                        state         <= S_AN_WB;
                    end

                    // ---------------------------------------------------------
                    // FMOVE/FMOVEM Control Registers & FMOVEM.X FP0..FP7
                    // ---------------------------------------------------------
                    S_CTRL_START: begin
                        if (grp_r == 3'd4 || grp_r == 3'd5) begin
                            loop_dir_r  <= (grp_r == 3'd5); // 1 = to mem/reg
                            loop_mask_r <= {5'd0, fmt_r};
                            loop_cnt_r  <= {2'd0, fmt_r[2]} + {2'd0, fmt_r[1]} + {2'd0, fmt_r[0]};
                            loop_idx_r  <= 4'd0;
                            if ((fmt_r == 3'd0)) begin
                                state <= S_AN_WB;
                            end else begin
                                ea_xfer_r <= ({5'd0, fmt_r[2]} + {5'd0, fmt_r[1]} + {5'd0, fmt_r[0]}) * 8'd4;
                                ea_mode_r <= op1_r[5:3];
                                ea_reg_r  <= op1_r[2:0];
                                ret_state <= S_CTRL_LOOP;
                                state     <= S_EA_START;
                            end
                        end else begin
                            // grp 6 or 7: FMOVEM.X
                            loop_cnt_r <= {3'd0, loop_mask_r[7]} + {3'd0, loop_mask_r[6]} +
                                          {3'd0, loop_mask_r[5]} + {3'd0, loop_mask_r[4]} +
                                          {3'd0, loop_mask_r[3]} + {3'd0, loop_mask_r[2]} +
                                          {3'd0, loop_mask_r[1]} + {3'd0, loop_mask_r[0]};
                            if (loop_mask_r == 8'd0) begin
                                state <= S_AN_WB;
                            end else begin
                                ea_xfer_r <= ({5'd0, loop_mask_r[7]} + {5'd0, loop_mask_r[6]} +
                                              {5'd0, loop_mask_r[5]} + {5'd0, loop_mask_r[4]} +
                                              {5'd0, loop_mask_r[3]} + {5'd0, loop_mask_r[2]} +
                                              {5'd0, loop_mask_r[1]} + {5'd0, loop_mask_r[0]}) * 8'd12;
                                ea_mode_r <= op1_r[5:3];
                                ea_reg_r  <= op1_r[2:0];
                                ret_state <= S_MOVEM_LOOP;
                                state     <= S_EA_START;
                            end
                        end
                    end

                    S_CTRL_LOOP: begin
                        if (loop_mask_r[2]) begin // FPCR
                            loop_mask_r[2] <= 1'b0;
                            if (loop_dir_r) begin
                                if (ea_is_reg_r) begin
                                    fpu_reg_we <= 1'b1; fpu_reg_widx <= {ea_is_areg_r, ea_reg_r}; fpu_reg_wdata <= fpcr;
                                    state <= S_AN_WB;
                                end else begin
                                    loop_addr_r <= loop_addr_r + 32'd4;
                                    start_bus_write(loop_addr_r, 4'd4, {64'd0, fpcr}, S_CTRL_LOOP);
                                end
                            end else if (ea_is_reg_r) begin
                                fpu_reg_ridx <= {ea_is_areg_r, ea_reg_r};
                                loop_idx_r   <= 4'd1; // FPCR
                                state        <= S_COND_REG_WAIT; // wait 1 cycle & write
                            end else begin
                                loop_idx_r <= 4'd1;
                                start_bus_read(1'b0, loop_addr_r, 4'd4, S_COND_REG_WAIT);
                                loop_addr_r <= loop_addr_r + 32'd4;
                            end
                        end else if (loop_mask_r[1]) begin // FPSR
                            loop_mask_r[1] <= 1'b0;
                            if (loop_dir_r) begin
                                if (ea_is_reg_r) begin
                                    fpu_reg_we <= 1'b1; fpu_reg_widx <= {ea_is_areg_r, ea_reg_r}; fpu_reg_wdata <= fpsr;
                                    state <= S_AN_WB;
                                end else begin
                                    loop_addr_r <= loop_addr_r + 32'd4;
                                    start_bus_write(loop_addr_r, 4'd4, {64'd0, fpsr}, S_CTRL_LOOP);
                                end
                            end else if (ea_is_reg_r) begin
                                fpu_reg_ridx <= {ea_is_areg_r, ea_reg_r};
                                loop_idx_r   <= 4'd2; // FPSR
                                state        <= S_COND_REG_WAIT;
                            end else begin
                                loop_idx_r <= 4'd2;
                                start_bus_read(1'b0, loop_addr_r, 4'd4, S_COND_REG_WAIT);
                                loop_addr_r <= loop_addr_r + 32'd4;
                            end
                        end else if (loop_mask_r[0]) begin // FPIAR
                            loop_mask_r[0] <= 1'b0;
                            if (loop_dir_r) begin
                                if (ea_is_reg_r) begin
                                    fpu_reg_we <= 1'b1; fpu_reg_widx <= {ea_is_areg_r, ea_reg_r}; fpu_reg_wdata <= fpiar;
                                    state <= S_AN_WB;
                                end else begin
                                    loop_addr_r <= loop_addr_r + 32'd4;
                                    start_bus_write(loop_addr_r, 4'd4, {64'd0, fpiar}, S_CTRL_LOOP);
                                end
                            end else if (ea_is_reg_r) begin
                                fpu_reg_ridx <= {ea_is_areg_r, ea_reg_r};
                                loop_idx_r   <= 4'd3; // FPIAR
                                state        <= S_COND_REG_WAIT;
                            end else begin
                                loop_idx_r <= 4'd3;
                                start_bus_read(1'b0, loop_addr_r, 4'd4, S_COND_REG_WAIT);
                                loop_addr_r <= loop_addr_r + 32'd4;
                            end
                        end else begin
                            state <= S_AN_WB;
                        end
                    end

                    S_MOVEM_LOOP: begin
                        if (loop_idx_r >= 4'd8) begin
                            state <= S_AN_WB;
                        end else if (loop_dir_r && !loop_rev_r) begin
                            // Pre-decrement mask order: bit r -> FP[r] ascending from An - 12*cnt
                            if (loop_mask_r[loop_idx_r[2:0]]) begin
                                loop_idx_r  <= loop_idx_r + 4'd1;
                                loop_addr_r <= loop_addr_r + 32'd12;
                                start_bus_write(loop_addr_r, 4'd12,
                                    encode_x80(fp_cls[loop_idx_r[2:0]], fp_sign[loop_idx_r[2:0]],
                                               fp_exp[loop_idx_r[2:0]], fp_mant[loop_idx_r[2:0]]),
                                    S_MOVEM_LOOP);
                            end else begin
                                loop_idx_r <= loop_idx_r + 4'd1;
                            end
                        end else begin
                            // Control/post-inc mask order: bit (7-r) -> FP[r] ascending
                            if (loop_mask_r[3'd7 - loop_idx_r[2:0]]) begin
                                if (loop_dir_r) begin
                                    loop_idx_r  <= loop_idx_r + 4'd1;
                                    loop_addr_r <= loop_addr_r + 32'd12;
                                    start_bus_write(loop_addr_r, 4'd12,
                                        encode_x80(fp_cls[loop_idx_r[2:0]], fp_sign[loop_idx_r[2:0]],
                                                   fp_exp[loop_idx_r[2:0]], fp_mant[loop_idx_r[2:0]]),
                                        S_MOVEM_LOOP);
                                end else begin
                                    start_bus_read(1'b0, loop_addr_r, 4'd12, S_FRESTORE_AN);
                                end
                            end else begin
                                loop_idx_r <= loop_idx_r + 4'd1;
                            end
                        end
                    end

                    S_FRESTORE_AN: begin
                        // Used here as FMOVEM.X read-into-FP[loop_idx_r] target before looping
                        if (itype_r == 3'd0) begin
                            if (bus_rbuf_r[94:80] == 15'h7FFF) begin
                                if (bus_rbuf_r[62:0] != 63'd0) begin
                                    fp_cls[loop_idx_r[2:0]]  <= CLS_NAN;
                                    fp_sign[loop_idx_r[2:0]] <= bus_rbuf_r[95];
                                    fp_exp[loop_idx_r[2:0]]  <= 17'sd16383;
                                    fp_mant[loop_idx_r[2:0]] <= bus_rbuf_r[63:0];
                                end else begin
                                    fp_cls[loop_idx_r[2:0]]  <= CLS_INF;
                                    fp_sign[loop_idx_r[2:0]] <= bus_rbuf_r[95];
                                    fp_exp[loop_idx_r[2:0]]  <= 17'sd16383;
                                    fp_mant[loop_idx_r[2:0]] <= 64'h8000_0000_0000_0000;
                                end
                            end else if (bus_rbuf_r[63:0] == 64'd0) begin
                                fp_cls[loop_idx_r[2:0]]  <= CLS_ZERO;
                                fp_sign[loop_idx_r[2:0]] <= bus_rbuf_r[95];
                                fp_exp[loop_idx_r[2:0]]  <= 17'sd0;
                                fp_mant[loop_idx_r[2:0]] <= 64'd0;
                            end else begin
                                fp_cls[loop_idx_r[2:0]]  <= CLS_NORM;
                                fp_sign[loop_idx_r[2:0]] <= bus_rbuf_r[95];
                                if (bus_rbuf_r[63]) begin
                                    fp_exp[loop_idx_r[2:0]]  <= (bus_rbuf_r[94:80] == 15'd0)
                                                                ? -17'sd16382
                                                                : ($signed({2'b00, bus_rbuf_r[94:80]}) - 17'sd16383);
                                    fp_mant[loop_idx_r[2:0]] <= bus_rbuf_r[63:0];
                                    loop_idx_r               <= loop_idx_r + 4'd1;
                                    loop_addr_r              <= loop_addr_r + 32'd12;
                                    state                    <= S_MOVEM_LOOP;
                                end else begin
                                    fp_exp[loop_idx_r[2:0]]  <= (bus_rbuf_r[94:80] == 15'd0)
                                                                ? -17'sd16382
                                                                : ($signed({2'b00, bus_rbuf_r[94:80]}) - 17'sd16383);
                                    norm_lz                  <= clz64(bus_rbuf_r[63:0]);
                                    state                    <= S_MOVEM_NORM;
                                end
                            end
                            if (bus_rbuf_r[94:80] == 15'h7FFF || bus_rbuf_r[63:0] == 64'd0) begin
                                loop_idx_r  <= loop_idx_r + 4'd1;
                                loop_addr_r <= loop_addr_r + 32'd12;
                                state       <= S_MOVEM_LOOP;
                            end
                        end else begin
                            state <= S_AN_WB;
                        end
                    end

                    S_MOVEM_NORM: begin
                        fp_mant[loop_idx_r[2:0]] <= bus_rbuf_r[63:0] << norm_lz[5:0];
                        fp_exp[loop_idx_r[2:0]]  <= fp_exp[loop_idx_r[2:0]] - $signed({10'd0, norm_lz});
                        loop_idx_r               <= loop_idx_r + 4'd1;
                        loop_addr_r              <= loop_addr_r + 32'd12;
                        state                    <= S_MOVEM_LOOP;
                    end

                    // ---------------------------------------------------------
                    // Conditional Instructions (FBcc, FDBcc, FTRAPcc) & Ctrl Reg Read
                    // ---------------------------------------------------------
                    S_COND_FETCH: begin
                        // Waiting on bus_fsm
                    end

                    S_COND_REG_WAIT: begin
                        if (itype_r == 3'd0) begin
                            // Control reg load (from register if ea_is_reg_r, else bus_rbuf_r)
                            if (loop_idx_r == 4'd1)      fpcr  <= ctrl_wr_val & 32'h0000_FFF0;
                            else if (loop_idx_r == 4'd2) fpsr  <= ctrl_wr_val & 32'h0FFF_FFF8;
                            else if (loop_idx_r == 4'd3) fpiar <= ctrl_wr_val;
                            if (ea_is_reg_r) state <= S_AN_WB;
                            else             state <= S_CTRL_LOOP;
                        end else begin
                            // FDBcc Dn, <disp16>
                            reg_val_r <= fpu_reg_rdata;
                            start_bus_read(1'b1, cur_pc_r, 4'd2, S_COND_DISP);
                        end
                    end

                    S_COND_DISP: begin
                        fpu_null <= 1'b0;
                        if ((fpsr[24]) && cond_r[4]) begin
                            exc_bsun_r <= 1'b1;
                            fpsr       <= (fpsr | 32'h0000_8080) & 32'h0FFF_FFF8; // BSUN | AEXC.IOP
                            if (fpcr[15]) begin
                                fpu_done      <= 1'b1;
                                fpu_next_pc   <= inst_pc_r;
                                fpu_trap_en   <= 1'b1;
                                fpu_trap_fmt2 <= 1'b1;
                                fpu_trap_vec  <= 8'd48;
                                fpu_trap_ea   <= inst_pc_r;
                                dbg_fpu_traps <= dbg_fpu_traps + 32'd1;
                                state         <= S_DONE;
                            end else if (itype_r == 3'd2 || itype_r == 3'd3) begin
                                fpu_done <= 1'b1;
                                if (eval_fcond(cond_r[4:0], fpsr[27:24]))
                                    fpu_next_pc <= cur_pc_r + ((itype_r == 3'd2) ? {{16{bus_rbuf_r[15]}}, bus_rbuf_r[15:0]} : bus_rbuf_r[31:0]);
                                else
                                    fpu_next_pc <= cur_pc_r + (op1_r[6] ? 32'd4 : 32'd2);
                                state <= S_DONE;
                            end else begin
                                state <= S_DONE;
                            end
                        end else if (itype_r == 3'd2 || itype_r == 3'd3) begin
                            // FBcc.W / FBcc.L / FNOP
                            fpu_done <= 1'b1;
                            if (op1_r == 16'hF280 && bus_rbuf_r[15:0] == 16'd0) begin
                                fpu_next_pc <= cur_pc_r + 32'd2;
                            end else if (eval_fcond(cond_r[4:0], fpsr[27:24])) begin
                                fpu_next_pc <= cur_pc_r + ((itype_r == 3'd2) ? {{16{bus_rbuf_r[15]}}, bus_rbuf_r[15:0]} : bus_rbuf_r[31:0]);
                            end else begin
                                fpu_next_pc <= cur_pc_r + (op1_r[6] ? 32'd4 : 32'd2);
                            end
                            state <= S_DONE;
                        end else if (op1_r[5:3] == 3'd1) begin
                            // FDBcc
                            if (!eval_fcond(cond_r[4:0], fpsr[27:24])) begin
                                fpu_reg_we    <= 1'b1;
                                fpu_reg_widx  <= {1'b0, op1_r[2:0]};
                                fpu_reg_wdata <= {reg_val_r[31:16], (reg_val_r[15:0] - 16'd1)};
                                if ((reg_val_r[15:0] - 16'd1) != 16'hFFFF)
                                    fpu_next_pc <= cur_pc_r + {{16{bus_rbuf_r[15]}}, bus_rbuf_r[15:0]};
                                else
                                    fpu_next_pc <= cur_pc_r + 32'd2;
                            end else begin
                                fpu_next_pc <= cur_pc_r + 32'd2;
                            end
                            fpu_done <= 1'b1;
                            state    <= S_DONE;
                        end else begin
                            // FTRAPcc
                            fpu_done    <= 1'b1;
                            fpu_next_pc <= cur_pc_r;
                            if (eval_fcond(cond_r[4:0], fpsr[27:24])) begin
                                fpu_trap_en   <= 1'b1;
                                fpu_trap_fmt2 <= 1'b1;
                                fpu_trap_vec  <= 8'd7; // Vector 7 ($1C)
                                fpu_trap_ea   <= inst_pc_r;
                                dbg_fpu_traps <= dbg_fpu_traps + 32'd1;
                            end
                            state <= S_DONE;
                        end
                    end

                    // ---------------------------------------------------------
                    // FSAVE / FRESTORE (MC68040 Null $0000 / Idle $4100 / Unimp $4130)
                    // ---------------------------------------------------------
                    S_FSAVE_START: begin
                        dbg_fpu_fsave <= dbg_fpu_fsave + 32'd1;
                        ea_xfer_r <= unimp_pending ? 8'd52 : 8'd4;
                        ea_mode_r <= op1_r[5:3];
                        ea_reg_r  <= op1_r[2:0];
                        ret_state <= S_FSAVE_LOOP;
                        state     <= S_EA_START;
                    end

                    S_FSAVE_LOOP: begin
                        if (loop_idx_r == 4'd0) begin
                            if (fpu_null && !unimp_pending) begin
                                loop_idx_r <= 4'd13;
                                start_bus_write(loop_addr_r, 4'd4, 96'd0, S_FSAVE_LOOP);
                            end else if (!unimp_pending) begin
                                loop_idx_r <= 4'd13;
                                start_bus_write(loop_addr_r, 4'd4, {64'd0, 32'h4100_0000}, S_FSAVE_LOOP);
                            end else begin
                                loop_idx_r  <= 4'd1;
                                loop_addr_r <= loop_addr_r + 32'd4;
                                start_bus_write(loop_addr_r, 4'd4, {64'd0, 32'h4130_0000}, S_FSAVE_LOOP);
                            end
                        end else if (loop_idx_r < 4'd13) begin
                            loop_idx_r  <= loop_idx_r + 4'd1;
                            loop_addr_r <= loop_addr_r + 32'd4;
                            case (loop_idx_r)
                                4'd1:  start_bus_write(loop_addr_r, 4'd4, {64'd0, unimp_cmd, 16'h0000}, S_FSAVE_LOOP);     // +0x04 CMDREG3B
                                4'd2:  start_bus_write(loop_addr_r, 4'd4, 96'd0, S_FSAVE_LOOP);                             // +0x08 CU_SAVEPC
                                4'd3:  start_bus_write(loop_addr_r, 4'd4, {64'd0, unimp_stag, 5'd0, 24'd0}, S_FSAVE_LOOP);  // +0x0C STAG
                                4'd4:  start_bus_write(loop_addr_r, 4'd4, {64'd0, unimp_cmd, 16'h0000}, S_FSAVE_LOOP);     // +0x10 CMDREG1B
                                4'd5:  start_bus_write(loop_addr_r, 4'd4, {64'd0, unimp_dtag, 5'd0, 24'd0}, S_FSAVE_LOOP);  // +0x14 DTAG
                                4'd6:  start_bus_write(loop_addr_r, 4'd4, 96'd0, S_FSAVE_LOOP);                             // +0x18 E1/T=0
                                4'd7:  start_bus_write(loop_addr_r, 4'd4, {64'd0, unimp_f_x80[95:64]}, S_FSAVE_LOOP); // +0x1C FPTEMP
                                4'd8:  start_bus_write(loop_addr_r, 4'd4, {64'd0, unimp_f_x80[63:32]}, S_FSAVE_LOOP);
                                4'd9:  start_bus_write(loop_addr_r, 4'd4, {64'd0, unimp_f_x80[31:0]},  S_FSAVE_LOOP);
                                4'd10: start_bus_write(loop_addr_r, 4'd4, {64'd0, unimp_e_x80[95:64]}, S_FSAVE_LOOP); // +0x28 ETEMP
                                4'd11: start_bus_write(loop_addr_r, 4'd4, {64'd0, unimp_e_x80[63:32]}, S_FSAVE_LOOP);
                                4'd12: start_bus_write(loop_addr_r, 4'd4, {64'd0, unimp_e_x80[31:0]},  S_FSAVE_LOOP);
                                default: ;
                            endcase
                        end else begin
                            unimp_pending <= 1'b0;
                            state         <= S_AN_WB;
                        end
                    end

                    S_FRESTORE_HDR: begin
                        unimp_pending <= 1'b0;
                        if (bus_rbuf_r[31:24] == 8'h00) begin
                            reset_fpu_regs();
                            ea_an_step_r <= 32'd4;
                        end else begin
                            fpu_null     <= 1'b0;
                            ea_an_step_r <= 32'd4 + {24'd0, bus_rbuf_r[23:16]};
                        end
                        state <= S_AN_WB;
                    end

                    // ---------------------------------------------------------
                    // Post-increment Writeback & Instruction Completion
                    // ---------------------------------------------------------
                    S_AN_WB: begin
                        if (ea_an_upd_r) begin
                            fpu_reg_we    <= 1'b1;
                            fpu_reg_widx  <= {1'b1, ea_reg_r};
                            fpu_reg_wdata <= ea_post_r ? (ea_addr_r + ea_an_step_r) : ea_addr_r;
                        end
                        fpu_done    <= 1'b1;
                        fpu_next_pc <= cur_pc_r;
                        fpu_trap_en <= 1'b0;
                        state       <= S_DONE;
                    end

                    S_UNIMP_TRAP: begin
                        unimp_pending <= 1'b1;
                        unimp_cmd     <= cmd_r;
                        unimp_stag    <= unimp_raw_p_r ? 3'b000 : calc_tag(unimp_e_cls, unimp_e_exp);
                        unimp_dtag    <= calc_tag(unimp_f_cls, unimp_f_exp);
                        if (unimp_raw_p_r) begin
                            unimp_raw_p_val_r <= bus_rbuf_r;
                            unimp_f_cls       <= fp_cls[dst_freg_r];
                            unimp_f_sign      <= fp_sign[dst_freg_r];
                            unimp_f_exp       <= fp_exp[dst_freg_r];
                            unimp_f_mant      <= fp_mant[dst_freg_r];
                        end
                        // Commit (An)+/-(An) before trapping on FPSP so <ea> side effects match 68040!
                        if (ea_an_upd_r) begin
                            fpu_reg_we    <= 1'b1;
                            fpu_reg_widx  <= {1'b1, ea_reg_r};
                            fpu_reg_wdata <= ea_post_r ? (ea_addr_r + ea_an_step_r) : ea_addr_r;
                        end
                        fpu_done      <= 1'b1;
                        fpu_next_pc   <= cur_pc_r;
                        fpu_trap_en   <= 1'b1;
                        fpu_trap_fmt2 <= 1'b1;
                        fpu_trap_vec  <= 8'h0B; // Line-F Vector 11 ($2C)
                        fpu_trap_ea   <= (grp_r == 3'd2 || grp_r == 3'd3) ? ea_addr_r : inst_pc_r;
                        dbg_fpu_traps <= dbg_fpu_traps + 32'd1;
                        state         <= S_DONE;
                    end

                    S_DONE: begin
                        if (!fpu_active) begin
                            fpu_done    <= 1'b0;
                            fpu_trap_en <= 1'b0;
                            state       <= S_IDLE;
                        end
                    end

                    default: state <= S_IDLE;
                endcase
            end
        end
    end

endmodule
