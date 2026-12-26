// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Clean-Room Native 32-bit MC68040 Core (M5d)
// Features:
//   - Strictly registered 32-bit native bus (automatic 2-beat split on unaligned .W/.L)
//   - 8x16-bit speculative instruction prefetch queue (IFQ) with background 32-bit fills
//   - Registered ID/EX decode + pipelined ALU/barrel shifter + 4xDSP48A1 muldiv
//   - Full 68000/68020/68040 EA modes including full-extension memory indirect
//   - Complete integer ISA: MOVEC, MOVES, MOVE16, CINV*/CPUSH*, PFLUSH*/PTEST*,
//     BF*, CAS/CAS2, CHK/CHK2/CMP2, PACK/UNPK, LINK.L, RTD, and RTE ($0/$1/$2/$3/$7/$A/$B)
//   - MC68040 exception engine with Format $0/$1/$2/$7 stack frames & banked ISP/MSP/USP
//   - Direct coprocessor integration with mac_fpu68040 and mac_mmu68040

`timescale 1ns / 1ps

module m68040_core (
    input  wire        clk,
    input  wire        nReset,

    // Native 32-bit Big-Endian Master Bus (strictly registered outputs)
    output reg         bus_req         = 1'b0,
    output reg         bus_write       = 1'b0,
    output reg  [31:0] bus_addr        = 32'd0,
    output reg  [1:0]  bus_size        = 2'b10, // 00=.B, 01=.W, 10=.L
    output reg  [3:0]  bus_strb        = 4'd0,  // [3]=bits[31:24] (byte at addr+0)
    output reg  [31:0] bus_wdata       = 32'd0,
    output reg  [2:0]  bus_fc          = 3'b101,
    input  wire        bus_ack,
    input  wire [31:0] bus_rdata,
    input  wire        bus_berr,

    // Interrupts & Reset
    input  wire [2:0]  IPL,
    output reg         nResetOut       = 1'b1,

    // Control / Debug / Legacy PMMU Stub
    input  wire        pmmu_stub_en,
    output reg         pmmu_op         = 1'b0,
    output wire [3:0]  CACR_out,
    output wire [31:0] VBR_out,
    output wire [31:0] dbg_pc,

    // 68040 Cache Maintenance
    output reg  [2:0]  c040_cache_op   = 3'd0,
    output reg  [1:0]  c040_cache_scope= 2'd0,
    output reg  [31:0] c040_cache_addr = 32'd0,

    // 68040 Hardware MMU Interface (mac_mmu68040)
    input  wire        hw_mmu_en,
    output wire [15:0] tc_040_out,
    output wire [31:0] urp_040_out,
    output wire [31:0] srp_040_out,
    output wire [31:0] itt0_040_out,
    output wire [31:0] itt1_040_out,
    output wire [31:0] dtt0_040_out,
    output wire [31:0] dtt1_040_out,
    output wire [2:0]  dfc_out,
    output reg  [2:0]  c040_mmu_op     = 3'd0,
    input  wire        mmusr_040_we,
    input  wire [31:0] mmusr_040_in,

    // 68040 Hardware FPU Coprocessor Interface (mac_fpu68040)
    input  wire        hw_fpu_en,
    output reg         fpu_active      = 1'b0,
    output reg         fpu_start       = 1'b0,
    output reg  [15:0] fpu_opcode      = 16'd0,
    output reg  [31:0] fpu_inst_pc     = 32'd0,
    output wire        fpu_svmode,
    output wire        fpu_clkena_out,
    output reg  [15:0] fpu_data_out    = 16'd0,
    output reg         fpu_berr_out    = 1'b0,
    input  wire        fpu_done,
    input  wire [31:0] fpu_next_pc,
    input  wire        fpu_trap_en,
    input  wire        fpu_trap_fmt2,
    input  wire [7:0]  fpu_trap_vec,
    input  wire [31:0] fpu_trap_ea,
    input  wire [1:0]  fpu_busstate,
    input  wire [31:0] fpu_bus_addr,
    input  wire [15:0] fpu_bus_wdata,
    input  wire        fpu_bus_nuds,
    input  wire        fpu_bus_nlds,
    input  wire [3:0]  fpu_reg_ridx,
    output wire [31:0] fpu_reg_rdata,
    input  wire        fpu_reg_we,
    input  wire [3:0]  fpu_reg_widx,
    input  wire [31:0] fpu_reg_wdata
);

    // -------------------------------------------------------------------------
    // Instruction Class Constants (matching m68040_decode.v)
    // -------------------------------------------------------------------------
    localparam [5:0]
        IC_ILLEGAL   = 6'd0,  IC_MOVE      = 6'd1,  IC_MOVEQ     = 6'd2,
        IC_LEA       = 6'd3,  IC_PEA       = 6'd4,  IC_EXG       = 6'd5,
        IC_SWAP      = 6'd6,  IC_EXT       = 6'd7,  IC_LINK_W    = 6'd8,
        IC_LINK_L    = 6'd9,  IC_UNLK      = 6'd10, IC_MOVEM     = 6'd11,
        IC_MOVEP     = 6'd12, IC_MOVE16    = 6'd13, IC_ALU_IMM   = 6'd14,
        IC_ALU_EA    = 6'd15, IC_ALU_Q     = 6'd16, IC_ALU_X     = 6'd17,
        IC_UNARY     = 6'd18, IC_SHIFT     = 6'd19, IC_BIT       = 6'd20,
        IC_BF        = 6'd21, IC_BCD       = 6'd22, IC_PACK      = 6'd23,
        IC_MUL_W     = 6'd24, IC_DIV_W     = 6'd25, IC_MULDIV_L  = 6'd26,
        IC_TAS       = 6'd27, IC_CAS       = 6'd28, IC_CAS2      = 6'd29,
        IC_CHK       = 6'd30, IC_CHK2      = 6'd31, IC_BCC       = 6'd32,
        IC_DBCC      = 6'd33, IC_SCC       = 6'd34, IC_JMP       = 6'd35,
        IC_JSR       = 6'd36, IC_RTS       = 6'd37, IC_RTR       = 6'd38,
        IC_RTD       = 6'd39, IC_RTE       = 6'd40, IC_NOP       = 6'd41,
        IC_RESET     = 6'd42, IC_STOP      = 6'd43, IC_TRAP      = 6'd44,
        IC_TRAPV     = 6'd45, IC_TRAPCC    = 6'd46, IC_BKPT      = 6'd47,
        IC_SR_CCR    = 6'd48, IC_MOVE_USP  = 6'd49, IC_MOVEC     = 6'd50,
        IC_MOVES     = 6'd51, IC_C040_C    = 6'd52, IC_C040_M    = 6'd53,
        IC_PMMU_STUB = 6'd54, IC_FPU       = 6'd55, IC_CMPM      = 6'd56;

    localparam [4:0]
        ALU_PASS = 5'd0, ALU_ADD = 5'd1, ALU_ADDX = 5'd2, ALU_SUB = 5'd3,
        ALU_SUBX = 5'd4, ALU_CMP = 5'd5, ALU_NEG  = 5'd6, ALU_NEGX= 5'd7,
        ALU_NOT  = 5'd8, ALU_AND = 5'd9, ALU_OR   = 5'd10,ALU_EOR = 5'd11,
        ALU_EXT_W= 5'd12,ALU_EXT_L=5'd13,ALU_EXTB = 5'd14,ALU_SWAP= 5'd15,
        ALU_ASL  = 5'd16,ALU_ASR = 5'd17,ALU_LSL  = 5'd18,ALU_LSR = 5'd19,
        ALU_ROL  = 5'd20,ALU_ROR = 5'd21,ALU_ROXL = 5'd22,ALU_ROXR= 5'd23,
        ALU_ABCD = 5'd24,ALU_SBCD= 5'd25,ALU_NBCD = 5'd26,ALU_PACK= 5'd27,
        ALU_UNPK = 5'd28,ALU_BIT = 5'd29,ALU_TAS  = 5'd30;

    // Main FSM States
    localparam [5:0]
        ST_RESET_SP    = 6'd0,
        ST_RESET_PC    = 6'd1,
        ST_FETCH       = 6'd2,
        ST_DISPATCH    = 6'd3,
        ST_IMM         = 6'd4,
        ST_EA_START    = 6'd5,
        ST_EA_EXT      = 6'd6,
        ST_EA_BD       = 6'd7,
        ST_EA_IND_RD   = 6'd8,
        ST_EA_OD       = 6'd9,
        ST_EA_RD       = 6'd10,
        ST_EX          = 6'd11,
        ST_ALU_WB      = 6'd12,
        ST_MD_WAIT     = 6'd13,
        ST_EA_WR       = 6'd14,
        ST_MOVE_WR     = 6'd15,
        ST_MOVEM_EXT   = 6'd16,
        ST_MOVEM_LOOP  = 6'd17,
        ST_MOVEP_LOOP  = 6'd18,
        ST_MOVE16_EXT  = 6'd19,
        ST_MOVE16_RD   = 6'd20,
        ST_MOVE16_WR   = 6'd21,
        ST_BF_EXT      = 6'd22,
        ST_BF_RD       = 6'd23,
        ST_BF_WB       = 6'd24,
        ST_BF_WR       = 6'd25,
        ST_CAS_EXT     = 6'd26,
        ST_CAS_RD      = 6'd27,
        ST_CAS_WR      = 6'd28,
        ST_CAS2_RD2    = 6'd29,
        ST_CAS2_WR2    = 6'd30,
        ST_CHK2_EXT    = 6'd31,
        ST_CHK2_HI     = 6'd32,
        ST_MOVEC_EX    = 6'd33,
        ST_MOVES_EXT   = 6'd34,
        ST_MOVES_EX    = 6'd35,
        ST_LINK_EX     = 6'd36,
        ST_JSR_PUSH    = 6'd37,
        ST_POP_SR      = 6'd38,
        ST_POP_PC      = 6'd39,
        ST_RTE_FMT     = 6'd40,
        ST_RTD_DISP    = 6'd41,
        ST_DBCC_DISP   = 6'd42,
        ST_BCC_DISP    = 6'd43,
        ST_TWO_EA_RD   = 6'd44,
        ST_TWO_EA_RD2  = 6'd45,
        ST_TRAP_PREP   = 6'd46,
        ST_TRAP_SR     = 6'd47,
        ST_TRAP_PC     = 6'd48,
        ST_TRAP_FMT    = 6'd49,
        ST_TRAP_EXTRA  = 6'd50,
        ST_TRAP_VEC    = 6'd51,
        ST_FPU_EXEC    = 6'd52,
        ST_STOP        = 6'd53,
        ST_WAIT_MMU    = 6'd54,
        ST_RESET_HOLD  = 6'd55,
        ST_EA_RD_ALU   = 6'd56,
        ST_WB2         = 6'd57,
        ST_CAS_CMP     = 6'd58;

    // -------------------------------------------------------------------------
    // Register File (1W/3R Distributed RAM for Spartan-6 RAM32M inference)
    // -------------------------------------------------------------------------
    (* ram_style = "distributed" *) reg [31:0] regs [0:15]; // 0..7=D0..D7, 8..14=A0..A6, 15=unused (cur_sp)
    reg [31:0] usp       = 32'd0;
    reg [31:0] isp       = 32'd0;
    reg [31:0] msp       = 32'd0;
    reg [3:0]  wb2_idx   = 4'd0;
    reg [31:0] wb2_data  = 32'd0;
    reg [31:0] pc        = 32'd0;
    reg [15:0] sr        = 16'h2700; // S=1, IPL=7

    reg [31:0] vbr       = 32'd0;
    reg [2:0]  sfc       = 3'd0;
    reg [2:0]  dfc       = 3'd0;
    reg        cacr_de   = 1'b0;
    reg        cacr_ie   = 1'b0;
    reg [15:0] tc_040    = 16'd0;
    reg [31:0] itt0_040  = 32'd0;
    reg [31:0] itt1_040  = 32'd0;
    reg [31:0] dtt0_040  = 32'd0;
    reg [31:0] dtt1_040  = 32'd0;
    reg [31:0] urp_040   = 32'd0;
    reg [31:0] srp_040   = 32'd0;
    reg [31:0] mmusr_040 = 32'd0;

    integer ri;
    initial begin
        for (ri = 0; ri < 16; ri = ri + 1) regs[ri] = 32'd0;
    end

    wire       sr_t1   = sr[15];
    wire       sr_s    = sr[13];
    wire       sr_m    = sr[12];
    wire [2:0] sr_ipl  = sr[10:8];
    wire [4:0] sr_ccr  = sr[4:0];
    wire [2:0] data_fc = {sr_s, 2'b01};
    wire [2:0] code_fc = {sr_s, 2'b10};
    wire [31:0] cur_sp = sr_s ? (sr_m ? msp : isp) : usp;

    // -------------------------------------------------------------------------
    // Shared 1W/3R Register File Ports (eliminates ~20 separate 480->32 muxes)
    // -------------------------------------------------------------------------
    wire [15:0] ifq_mem_1 = ifq_mem[ifq_head + 3'd1];

    reg [3:0] rf_ridx_a;
    reg [3:0] rf_ridx_b;
    reg [3:0] rf_ridx_c;

    wire [31:0] rf_rdata_a = (rf_ridx_a == 4'd15) ? cur_sp : regs[rf_ridx_a];
    wire [31:0] rf_rdata_b = (rf_ridx_b == 4'd15) ? cur_sp : regs[rf_ridx_b];
    wire [31:0] rf_rdata_c = (rf_ridx_c == 4'd15) ? cur_sp : regs[rf_ridx_c];

    // Single shared Register File write-port command variables
    reg        rf_we1;
    reg [3:0]  rf_widx1;
    reg [31:0] rf_wdata1;

    function [31:0] merge_sz;
        input [31:0] old_v;
        input [1:0]  sz;
        input [31:0] val;
        begin
            if (sz == 2'b00)      merge_sz = {old_v[31:8],  val[7:0]};
            else if (sz == 2'b01) merge_sz = {old_v[31:16], val[15:0]};
            else                  merge_sz = val;
        end
    endfunction

    task write_reg;
        input [3:0]  idx;
        input [31:0] val;
        begin
            rf_we1    = 1'b1;
            rf_widx1  = idx;
            rf_wdata1 = val;
        end
    endtask

    task write_reg_sz;
        input [3:0]  idx;
        input [1:0]  sz;
        input [31:0] val;
        input [31:0] old_v;
        begin
            write_reg(idx, merge_sz(old_v, sz, val));
        end
    endtask

    assign CACR_out      = {2'b00, cacr_de, cacr_ie};
    assign VBR_out       = vbr;
    assign tc_040_out    = tc_040;
    assign urp_040_out   = urp_040;
    assign srp_040_out   = srp_040;
    assign itt0_040_out  = itt0_040;
    assign itt1_040_out  = itt1_040;
    assign dtt0_040_out  = dtt0_040;
    assign dtt1_040_out  = dtt1_040;
    assign dfc_out       = dfc;
    assign fpu_svmode    = sr_s;
    assign fpu_reg_rdata = rf_rdata_c;
    assign dbg_pc        = pc;

    // Interrupt level helper (active-low IPL pins)
    wire [2:0] ipl_level = ~IPL;
    reg        prev_nmi  = 1'b0;
    reg        nmi_pend  = 1'b0;
    wire       irq_take  = (ipl_level == 3'd7) ? nmi_pend : (ipl_level > sr_ipl);

    // -------------------------------------------------------------------------
    // 32-bit Big-Endian BIU (registered outputs + automatic unaligned split)
    // -------------------------------------------------------------------------
    reg        biu_busy       = 1'b0;
    reg        biu_is_ifetch  = 1'b0;
    reg        biu_discard    = 1'b0;
    reg        biu_split      = 1'b0;
    reg [1:0]  biu_orig_off   = 2'd0;
    reg [1:0]  biu_orig_sz    = 2'd0;
    reg [31:0] biu_orig_addr  = 32'd0;
    reg [31:0] biu_orig_wdata = 32'd0;
    reg [31:0] biu_first_rd   = 32'd0;
    reg        biu_done       = 1'b0;
    reg        biu_err        = 1'b0;
    reg [31:0] biu_rdata      = 32'd0;

    // Single shared BIU / IFETCH command variables
    reg        biu_cmd_go;
    reg        biu_cmd_wr;
    reg [31:0] biu_cmd_addr;
    reg [1:0]  biu_cmd_sz;
    reg [31:0] biu_cmd_wd;
    reg [2:0]  biu_cmd_fc;
    reg        ifetch_cmd_go;
    reg [1:0]  biu_c_off;
    reg [2:0]  biu_c_len;
    reg        biu_c_split;
    reg [3:0]  biu_c_strb;
    reg [31:0] biu_c_wd;

    task start_biu;
        input        wr;
        input [31:0] addr;
        input [1:0]  sz;     // 00=.B, 01=.W, 10=.L
        input [31:0] wdata;
        input [2:0]  fc;
        begin
            biu_cmd_go   = 1'b1;
            biu_cmd_wr   = wr;
            biu_cmd_addr = addr;
            biu_cmd_sz   = sz;
            biu_cmd_wd   = wdata;
            biu_cmd_fc   = fc;
        end
    endtask

    function [31:0] align_rd_word;
        input [1:0]  sz;
        input [1:0]  off;
        input [31:0] w0;
        input [31:0] w1;
        begin
            if (sz == 2'b00) begin
                case (off)
                    2'd0: align_rd_word = {24'd0, w0[31:24]};
                    2'd1: align_rd_word = {24'd0, w0[23:16]};
                    2'd2: align_rd_word = {24'd0, w0[15:8]};
                    2'd3: align_rd_word = {24'd0, w0[7:0]};
                endcase
            end else if (sz == 2'b01) begin
                case (off)
                    2'd0: align_rd_word = {16'd0, w0[31:16]};
                    2'd1: align_rd_word = {16'd0, w0[23:8]};
                    2'd2: align_rd_word = {16'd0, w0[15:0]};
                    2'd3: align_rd_word = {16'd0, w0[7:0], w1[31:24]};
                endcase
            end else begin
                case (off)
                    2'd0: align_rd_word = w0;
                    2'd1: align_rd_word = {w0[23:0], w1[31:24]};
                    2'd2: align_rd_word = {w0[15:0], w1[31:16]};
                    2'd3: align_rd_word = {w0[7:0],  w1[31:8]};
                endcase
            end
        end
    endfunction

    function [31:0] sz_bytes;
        input [1:0] sz;
        begin
            sz_bytes = (sz == 2'b00) ? 32'd1 : (sz == 2'b01) ? 32'd2 : 32'd4;
        end
    endfunction

    function [31:0] sz_step;
        input [1:0] sz;
        input [2:0] rg;
        begin
            if (sz == 2'b00 && rg != 3'd7) sz_step = 32'd1;
            else if (sz == 2'b10)          sz_step = 32'd4;
            else                           sz_step = 32'd2;
        end
    endfunction

    function [31:0] get_index_scaled;
        input [15:0] ext;
        input [31:0] rv;
        reg   [31:0] sx;
        begin
            sx = ext[11] ? rv : {{16{rv[15]}}, rv[15:0]};
            get_index_scaled = (sx << ext[10:9]);
        end
    endfunction

    function [31:0] mask_val;
        input [31:0] v;
        input [1:0]  sz;
        begin
            mask_val = (sz == 2'b00) ? {24'd0, v[7:0]} :
                       (sz == 2'b01) ? {16'd0, v[15:0]} : v;
        end
    endfunction

    function [31:0] sext_val;
        input [31:0] v;
        input [1:0]  sz;
        begin
            sext_val = (sz == 2'b00) ? {{24{v[7]}}, v[7:0]} :
                       (sz == 2'b01) ? {{16{v[15]}}, v[15:0]} : v;
        end
    endfunction

    function alu_cond_eval;
        input [3:0] cc;
        input [4:0] ccr;
        reg n, z, v, c;
        begin
            n = ccr[3]; z = ccr[2]; v = ccr[1]; c = ccr[0];
            case (cc)
                4'h0: alu_cond_eval = 1'b1;
                4'h1: alu_cond_eval = 1'b0;
                4'h2: alu_cond_eval = !c && !z;
                4'h3: alu_cond_eval =  c ||  z;
                4'h4: alu_cond_eval = !c;
                4'h5: alu_cond_eval =  c;
                4'h6: alu_cond_eval = !z;
                4'h7: alu_cond_eval =  z;
                4'h8: alu_cond_eval = !v;
                4'h9: alu_cond_eval =  v;
                4'hA: alu_cond_eval = !n;
                4'hB: alu_cond_eval =  n;
                4'hC: alu_cond_eval = (n == v);
                4'hD: alu_cond_eval = (n != v);
                4'hE: alu_cond_eval = !z && (n == v);
                4'hF: alu_cond_eval =  z || (n != v);
            endcase
        end
    endfunction

    // -------------------------------------------------------------------------
    // 8x16-bit Instruction Prefetch Queue (IFQ)
    // -------------------------------------------------------------------------
    reg [15:0] ifq_mem  [0:7];
    reg [7:0]  ifq_berr = 8'd0;
    reg [2:0]  ifq_head = 3'd0;
    reg [2:0]  ifq_tail = 3'd0;
    reg [3:0]  ifq_cnt  = 4'd0;
    reg [31:0] fetch_pc = 32'd0;
    reg        fetch_in_flight = 1'b0;
    reg        fetch_odd_word  = 1'b0;

    wire [15:0] ifq_top     = ifq_mem[ifq_head];
    wire        ifq_top_err = ifq_berr[ifq_head];
    wire        ifq_has1    = (ifq_cnt >= 4'd1);
    wire        ifq_has2    = (ifq_cnt >= 4'd2);

    task start_ifetch;
        begin
            ifetch_cmd_go = 1'b1;
        end
    endtask

    task pop_ifq;
        begin
            ifq_head <= ifq_head + 3'd1;
            ifq_cnt  <= ifq_cnt - 4'd1;
            pc       <= pc + 32'd2;
        end
    endtask

    task flush_ifq;
        input [31:0] new_pc;
        begin
            pc       <= new_pc;
            fetch_pc <= new_pc;
            ifq_head <= 3'd0;
            ifq_tail <= 3'd0;
            ifq_cnt  <= 4'd0;
            ifq_berr <= 8'd0;
            if (fetch_in_flight) begin
                biu_discard     <= 1'b1;
                fetch_in_flight <= 1'b0;
            end
        end
    endtask

    // -------------------------------------------------------------------------
    // Submodules: Decode, ALU, Mul/Div, Bitfield
    // -------------------------------------------------------------------------
    wire [5:0] dec_cls;
    wire [1:0] dec_size;
    wire [4:0] dec_alu_op;
    wire [2:0] dec_md_op;
    wire [1:0] dec_sub_op;
    wire       dec_priv_fault;
    wire       dec_line_a;
    wire       dec_line_f;

    m68040_decode u_dec (
        .op(ifq_top), .sv_mode(sr_s), .pmmu_stub_en(pmmu_stub_en), .hw_fpu_en(hw_fpu_en),
        .cls(dec_cls), .size(dec_size), .alu_op(dec_alu_op), .md_op(dec_md_op),
        .sub_op(dec_sub_op), .priv_fault(dec_priv_fault), .is_line_a(dec_line_a), .is_line_f(dec_line_f)
    );

    reg  [4:0]  alu_op_r   = 5'd0;
    reg  [1:0]  alu_sz_r   = 2'b10;
    reg  [1:0]  alu_sub_r  = 2'd0;
    reg  [31:0] alu_dst_r  = 32'd0;
    reg  [31:0] alu_src_r  = 32'd0;
    wire [31:0] alu_res;
    wire [4:0]  alu_ccr;
    wire        cond_true_unused;

    m68040_alu u_alu (
        .op(alu_op_r), .size(alu_sz_r), .sub_op(alu_sub_r),
        .dst(alu_dst_r), .src(alu_src_r), .ccr_in(sr_ccr),
        .cond_code(4'd0),
        .result(alu_res), .ccr_out(alu_ccr), .cond_true(cond_true_unused)
    );

    reg         md_start   = 1'b0;
    reg  [2:0]  md_op_r    = 3'd0;
    reg         md_is_64_r = 1'b0;
    reg  [31:0] md_alo_r   = 32'd0;
    reg  [31:0] md_ahi_r   = 32'd0;
    reg  [31:0] md_b_r     = 32'd0;
    wire        md_busy, md_done, md_dz, md_n, md_z, md_v, md_c;
    wire [31:0] md_rlo, md_rhi;

    m68040_muldiv u_muldiv (
        .clk(clk), .rst_n(nReset),
        .start(md_start), .op(md_op_r), .is_64(md_is_64_r),
        .a_lo(md_alo_r), .a_hi(md_ahi_r), .b(md_b_r),
        .busy(md_busy), .done(md_done), .div_zero(md_dz),
        .res_lo(md_rlo), .res_hi(md_rhi),
        .flag_n(md_n), .flag_z(md_z), .flag_v(md_v), .flag_c(md_c)
    );

    reg  [2:0]  bf_op_r    = 3'd0;
    reg         bf_ismem_r = 1'b0;
    reg  [4:0]  bf_off_r   = 5'd0;
    reg  [5:0]  bf_wid_r   = 6'd1;
    reg  [63:0] bf_mem_r   = 64'd0;
    reg  [31:0] bf_reg_r   = 32'd0;
    reg  [31:0] bf_ins_r   = 32'd0;
    wire [63:0] bf_mem_out;
    wire [31:0] bf_reg_out, bf_dst_val;
    wire [4:0]  bf_ccr_out;

    m68040_bf u_bf (
        .bf_op(bf_op_r), .is_mem(bf_ismem_r), .off_bit(bf_off_r), .width(bf_wid_r),
        .mem_in(bf_mem_r), .reg_in(bf_reg_r), .ins_val(bf_ins_r), .x_in(sr[4]),
        .mem_out(bf_mem_out), .reg_out(bf_reg_out), .dst_val(bf_dst_val), .ccr_out(bf_ccr_out)
    );

    // -------------------------------------------------------------------------
    // Execution State Registers
    // -------------------------------------------------------------------------
    reg [5:0]  st          = ST_RESET_SP;
    reg [5:0]  ret_st      = ST_FETCH;
    reg [5:0]  ex_cls      = IC_NOP;
    reg [1:0]  ex_sz       = 2'b10;
    reg [4:0]  ex_alu_op   = 5'd0;
    reg [2:0]  ex_md_op    = 3'd0;
    reg [1:0]  ex_sub_op   = 2'd0;
    reg [15:0] ir          = 16'd0;
    reg [31:0] inst_pc     = 32'd0;
    reg        trace_pend  = 1'b0;
    reg        in_stop     = 1'b0;
    reg [6:0]  reset_cnt   = 7'd0;

    // EA State
    reg [2:0]  ea_mode     = 3'd0;
    reg [2:0]  ea_reg      = 3'd0;
    reg [1:0]  ea_sz       = 2'd0;
    reg        ea_is_mem   = 1'b0;
    reg        ea_is_areg  = 1'b0;
    reg [31:0] ea_addr     = 32'd0;
    reg [31:0] ea_base     = 32'd0;
    reg [31:0] ea_idx_val  = 32'd0;
    reg [31:0] ea_bd       = 32'd0;
    reg [1:0]  ea_bd_sz    = 2'd0;
    reg [1:0]  ea_od_sz    = 2'd0;
    reg        ea_is_post  = 1'b0;
    reg        ea_no_ind   = 1'b0;
    reg        ea_wait_hi  = 1'b0;
    reg        ea_no_adv   = 1'b0;
    reg [2:0]  ea_fc       = 3'b101;
    reg        use_ea_fc   = 1'b0;

    reg [31:0] src_val     = 32'd0;
    reg [31:0] dst_val     = 32'd0;
    reg [31:0] wr_data     = 32'd0;
    reg [15:0] ext_w       = 16'd0;
    reg [15:0] ext_w2      = 16'd0;
    reg [31:0] imm_val     = 32'd0;
    reg        imm_wait_hi = 1'b0;
    reg        wb_to_dn    = 1'b0;
    reg        wb_to_an    = 1'b0;
    reg        wb_to_ea    = 1'b0;
    reg [3:0]  wb_reg      = 4'd0;
    reg        wb_ccr_en   = 1'b0;
    reg        wb_sr_en    = 1'b0;
    reg [15:0] wb_sr_hi    = 16'd0;

    // Special Instruction State
    reg [15:0] mm_mask     = 16'd0;
    reg [3:0]  mm_cur_bit  = 4'd0;
    reg [3:0]  mm_cur_reg  = 4'd0;
    reg        mm_has_bit_r= 1'b0;
    reg        mm_prep     = 1'b0;
    reg [31:0] mm_addr     = 32'd0;
    reg [4:0]  mm_idx      = 5'd0;
    reg [31:0] m16_src     = 32'd0;
    reg [31:0] m16_dst     = 32'd0;
    reg [31:0] m16_buf [0:3];
    reg [2:0]  m16_idx     = 3'd0;
    reg [31:0] bf_raw_off  = 32'd0;
    reg [3:0]  bf_byte_cnt = 4'd0;
    reg [2:0]  bf_byte_idx = 3'd0;
    reg [31:0] bf_base_addr= 32'd0;
    reg [63:0] bf_wr_buf   = 64'd0;
    reg [31:0] cas_addr2   = 32'd0;
    reg [31:0] cas_old1    = 32'd0;
    reg [31:0] cas_old2    = 32'd0;
    reg [31:0] chk_lo      = 32'd0;
    reg [3:0]  md_dq       = 4'd0;
    reg [3:0]  md_dr       = 4'd0;
    reg        md_64       = 1'b0;
    reg        md_rem_wr   = 1'b0;

    // Trap & RTE State
    reg [7:0]  trap_vec    = 8'd0;
    reg [3:0]  trap_fmt    = 4'd0;
    reg [15:0] trap_sr     = 16'd0;
    reg [31:0] trap_pc     = 32'd0;
    reg [31:0] trap_ea     = 32'd0;
    reg [31:0] trap_fa     = 32'd0;
    reg        trap_berr_rw= 1'b0;
    reg        trap_throw  = 1'b0;
    reg [4:0]  trap_pad    = 5'd0;
    reg [3:0]  rte_fmt     = 4'd0;
    reg [15:0] rte_new_sr  = 16'd0;
    reg [31:0] rte_new_pc  = 32'd0;
    reg [31:0] tmp_val     = 32'd0;
    reg [31:0] scr_val;

    // FPU bus bridge state
    reg        fpu_bus_inflight = 1'b0;
    reg        fpu_bus_ack_r    = 1'b0;
    reg        fpu_bus_cool     = 1'b0;
    reg        fpu_bus_is_byte  = 1'b0;

    assign fpu_clkena_out = fpu_active && ((fpu_busstate == 2'b01) || fpu_bus_ack_r);

    // MOVEM next-set-bit finder (lowest set bit)
    reg [3:0] mm_next_bit;
    reg       mm_has_bit;
    integer   mk;
    always @(*) begin
        mm_next_bit = 4'd0;
        mm_has_bit  = 1'b0;
        for (mk = 15; mk >= 0; mk = mk - 1) begin
            if (mm_mask[mk]) begin
                mm_next_bit = mk[3:0];
                mm_has_bit  = 1'b1;
            end
        end
    end
    wire [3:0] mm_reg_idx = (ex_sub_op == 2'd0 && ea_mode == 3'b100) ? (4'd15 - mm_next_bit) : mm_next_bit;

    // Single shared TRAP command variables
    reg        trap_cmd_go;
    reg [7:0]  trap_cmd_vec;
    reg [3:0]  trap_cmd_fmt;
    reg [31:0] trap_cmd_pc;
    reg [31:0] trap_cmd_ea;
    reg [31:0] trap_cmd_fa;
    reg        trap_cmd_rw;

    task raise_trap;
        input [7:0]  vec;
        input [3:0]  fmt;
        input [31:0] stk_pc;
        input [31:0] ea_val;
        input [31:0] fa_val;
        input        is_rw;
        begin
            trap_cmd_go  = 1'b1;
            trap_cmd_vec = vec;
            trap_cmd_fmt = fmt;
            trap_cmd_pc  = stk_pc;
            trap_cmd_ea  = ea_val;
            trap_cmd_fa  = fa_val;
            trap_cmd_rw  = is_rw;
        end
    endtask

    wire [2:0]  move_dst_mode = ir[8:6];
    wire [2:0]  move_dst_reg  = ir[11:9];
    wire [31:0] q_data        = (ir[11:9] == 3'd0) ? 32'd8 : {29'd0, ir[11:9]};

    reg        biu_busy_now;
    reg        can_ifetch;
    reg [31:0] ea_tmp;
    reg [31:0] new_sp;
    reg [31:0] f_addr;
    reg [1:0]  f_sz;
    reg [31:0] f_wd;
    reg [2:0]  f_fc;
    reg [5:0]  bf_w_tmp;
    reg [31:0] bf_o_tmp;
    reg [31:0] bf_end_b;
    reg [31:0] chk_s_v, chk_s_l, chk_s_h;
    reg [2:0]  c040_m_op;
    reg        bf_out_of_range;
    reg [31:0] c_val;
    reg        md_is_div;
    reg        md_is_s;
    reg [3:0]  md_dc;
    reg [31:0] rte_skip;
    reg        do_movec_flush;
    reg        movec_bad;
    reg [31:0] movec_rd;

    // -------------------------------------------------------------------------
    // Shared 3-Port Register Read Index Mux (single source of reads from regs[])
    // -------------------------------------------------------------------------
    always @(*) begin
        rf_ridx_a = {1'b1, ir[2:0]};
        rf_ridx_b = {1'b0, ir[11:9]};
        rf_ridx_c = fpu_active ? fpu_reg_ridx : {1'b0, ext_w[14:12]};
        case (st)
            ST_DISPATCH: begin
                if (ex_cls == IC_EXG) begin
                    rf_ridx_a = (ir[7:3] == 5'b01000) ? {1'b0, ir[2:0]} : {1'b1, ir[2:0]};
                    rf_ridx_b = (ir[7:3] == 5'b01001) ? {1'b1, ir[11:9]} : {1'b0, ir[11:9]};
                end else if (ex_cls == IC_SWAP || ex_cls == IC_EXT || ex_cls == IC_SHIFT ||
                             ((ex_cls == IC_ALU_X || ex_cls == IC_BCD || ex_cls == IC_PACK) && !ex_sub_op[0])) begin
                    rf_ridx_a = {1'b0, ir[2:0]};
                    rf_ridx_b = {1'b0, ir[11:9]};
                end else begin
                    rf_ridx_a = {1'b1, ir[2:0]};
                    rf_ridx_b = {1'b0, ir[11:9]};
                end
            end
            ST_EA_START:   rf_ridx_a = (ea_mode == 3'b000) ? {1'b0, ea_reg} : {1'b1, ea_reg};
            ST_EA_EXT:     rf_ridx_a = ifq_top[15:12];
            ST_TWO_EA_RD:  rf_ridx_a = {1'b1, ir[11:9]};
            ST_EX: begin
                if (ex_cls == IC_ALU_EA && ex_sub_op == 2'd2)      rf_ridx_a = {1'b1, ir[11:9]};
                else if (ex_cls == IC_MOVE)                        rf_ridx_a = {1'b0, move_dst_reg};
                else if (ex_cls == IC_SCC || ex_cls == IC_SR_CCR)  rf_ridx_a = {1'b0, ea_reg};
                else if (ex_cls == IC_MULDIV_L)                    rf_ridx_a = {1'b0, ext_w[14:12]};
                else                                               rf_ridx_a = {1'b0, ir[11:9]};
                rf_ridx_b = (ex_cls == IC_MULDIV_L) ? {1'b0, ext_w[2:0]} : {1'b0, ir[11:9]};
            end
            ST_ALU_WB:     rf_ridx_a = wb_reg;
            ST_DBCC_DISP:  rf_ridx_a = {1'b0, ir[2:0]};
            ST_LINK_EX:    rf_ridx_a = {1'b1, ir[2:0]};
            ST_MOVE16_EXT: begin
                rf_ridx_a = {1'b1, ir[2:0]};
                rf_ridx_b = {1'b1, ext_w[14:12]};
            end
            ST_MOVEM_LOOP: rf_ridx_a = mm_cur_reg;
            ST_MOVEP_LOOP: rf_ridx_a = {1'b0, ir[11:9]};
            ST_BF_EXT: begin
                rf_ridx_a = {1'b0, ext_w[8:6]};
                rf_ridx_b = {1'b0, ext_w[2:0]};
                rf_ridx_c = {1'b0, ext_w[14:12]};
            end
            ST_CAS_EXT: begin
                rf_ridx_a = ext_w[15:12];
                rf_ridx_b = ext_w2[15:12];
            end
            ST_CAS_RD: begin
                rf_ridx_a = {1'b0, ext_w[2:0]};
                rf_ridx_b = {1'b0, ext_w[8:6]};
            end
            ST_CAS2_RD2: begin
                rf_ridx_a = {1'b0, ext_w[2:0]};
                rf_ridx_b = {1'b0, ext_w2[2:0]};
                rf_ridx_c = {1'b0, ext_w[8:6]};
            end
            ST_CAS_WR:     rf_ridx_b = {1'b0, ext_w2[8:6]};
            ST_CHK2_EXT:   rf_ridx_a = ext_w[15:12];
            ST_MOVEC_EX:   rf_ridx_a = ext_w[15:12];
            ST_MOVES_EXT:  rf_ridx_a = ext_w[15:12];
            ST_FPU_EXEC:   rf_ridx_c = fpu_reg_ridx;
            default: ;
        endcase
    end

    // Synchronous reset allows XST 14.7 to infer Spartan-6 RAM32M for regs[0:15]
    always @(posedge clk) begin
        if (!nReset) begin
            st               <= ST_RESET_SP;
            ret_st           <= ST_FETCH;
            bus_req          <= 1'b0;
            bus_write        <= 1'b0;
            bus_addr         <= 32'd0;
            bus_size         <= 2'b10;
            bus_strb         <= 4'd0;
            bus_wdata        <= 32'd0;
            bus_fc           <= 3'b101;
            nResetOut        <= 1'b1;
            pmmu_op          <= 1'b0;
            c040_cache_op    <= 3'd0;
            c040_cache_scope <= 2'd0;
            c040_cache_addr  <= 32'd0;
            c040_mmu_op      <= 3'd0;
            fpu_active       <= 1'b0;
            fpu_start        <= 1'b0;
            fpu_data_out     <= 16'd0;
            fpu_berr_out     <= 1'b0;
            fpu_bus_inflight <= 1'b0;
            fpu_bus_ack_r    <= 1'b0;
            fpu_bus_cool     <= 1'b0;
            fpu_bus_is_byte  <= 1'b0;
            biu_busy         <= 1'b0;
            biu_is_ifetch    <= 1'b0;
            biu_discard      <= 1'b0;
            biu_split        <= 1'b0;
            biu_done         <= 1'b0;
            biu_err          <= 1'b0;
            ifq_head         <= 3'd0;
            ifq_tail         <= 3'd0;
            ifq_cnt          <= 4'd0;
            ifq_berr         <= 8'd0;
            fetch_pc         <= 32'd0;
            fetch_in_flight  <= 1'b0;
            fetch_odd_word   <= 1'b0;
            pc               <= 32'd0;
            sr               <= 16'h2700;
            vbr              <= 32'd0;
            sfc              <= 3'd0;
            dfc              <= 3'd0;
            cacr_de          <= 1'b0;
            cacr_ie          <= 1'b0;
            tc_040           <= 16'd0;
            itt0_040         <= 32'd0;
            itt1_040         <= 32'd0;
            dtt0_040         <= 32'd0;
            dtt1_040         <= 32'd0;
            urp_040          <= 32'd0;
            srp_040          <= 32'd0;
            mmusr_040        <= 32'd0;
            usp              <= 32'd0;
            isp              <= 32'd0;
            msp              <= 32'd0;
            md_start         <= 1'b0;
            trace_pend       <= 1'b0;
            in_stop          <= 1'b0;
            prev_nmi         <= 1'b0;
            nmi_pend         <= 1'b0;
            use_ea_fc        <= 1'b0;
            ea_no_adv        <= 1'b0;
            trap_throw       <= 1'b0;
            reset_cnt        <= 7'd0;
            wb_to_dn         <= 1'b0;
            wb_to_an         <= 1'b0;
            wb_to_ea         <= 1'b0;
            wb_ccr_en        <= 1'b0;
            wb_sr_en         <= 1'b0;
            mm_cur_bit       <= 4'd0;
            mm_cur_reg       <= 4'd0;
            mm_has_bit_r     <= 1'b0;
            mm_prep          <= 1'b0;
            cas_old2         <= 32'd0;
            wb2_idx          <= 4'd0;
            wb2_data         <= 32'd0;
            for (ri = 0; ri < 4; ri = ri + 1)  m16_buf[ri] <= 32'd0;
        end else begin
            // Clear per-cycle shared command signals
            rf_we1        = 1'b0;
            rf_widx1      = 4'd0;
            rf_wdata1     = 32'd0;
            biu_cmd_go    = 1'b0;
            biu_cmd_wr    = 1'b0;
            biu_cmd_addr  = 32'd0;
            biu_cmd_sz    = 2'd0;
            biu_cmd_wd    = 32'd0;
            biu_cmd_fc    = 3'd0;
            ifetch_cmd_go = 1'b0;
            trap_cmd_go   = 1'b0;
            trap_cmd_vec  = 8'd0;
            trap_cmd_fmt  = 4'd0;
            trap_cmd_pc   = 32'd0;
            trap_cmd_ea   = 32'd0;
            trap_cmd_fa   = 32'd0;
            trap_cmd_rw   = 1'b0;

            // 1-cycle pulses
            pmmu_op       <= 1'b0;
            c040_cache_op <= 3'd0;
            c040_mmu_op   <= 3'd0;
            fpu_start     <= 1'b0;
            fpu_bus_ack_r <= 1'b0;
            fpu_bus_cool  <= fpu_bus_ack_r;
            fpu_berr_out  <= 1'b0;
            md_start      <= 1'b0;
            biu_done      <= 1'b0;
            biu_err       <= 1'b0;

            if (mmusr_040_we)
                mmusr_040 <= mmusr_040_in;

            if (ipl_level == 3'd7 && !prev_nmi) nmi_pend <= 1'b1;
            prev_nmi <= (ipl_level == 3'd7);

            // -----------------------------------------------------------------
            // BIU Completion Handling
            // -----------------------------------------------------------------
            biu_busy_now = biu_busy;
            if (biu_busy && (bus_ack || bus_berr)) begin
                if (biu_split && !bus_berr && !biu_discard) begin
                    biu_first_rd <= bus_rdata;
                    biu_split    <= 1'b0;
                    bus_req      <= 1'b1;
                    bus_addr     <= {biu_orig_addr[31:2], 2'b00} + 32'd4;
                    if (biu_orig_sz == 2'b01) begin
                        bus_strb  <= 4'b1000;
                        bus_wdata <= {biu_orig_wdata[7:0], 24'd0};
                    end else begin
                        case (biu_orig_off)
                            2'd1: begin bus_strb <= 4'b1000; bus_wdata <= {biu_orig_wdata[7:0], 24'd0}; end
                            2'd2: begin bus_strb <= 4'b1100; bus_wdata <= {biu_orig_wdata[15:0], 16'd0}; end
                            2'd3: begin bus_strb <= 4'b1110; bus_wdata <= {biu_orig_wdata[23:0], 8'd0}; end
                            default: begin bus_strb <= 4'b0000; bus_wdata <= 32'd0; end
                        endcase
                    end
                end else begin
                    bus_req      <= 1'b0;
                    biu_busy     <= 1'b0;
                    biu_busy_now = 1'b0;
                    biu_split    <= 1'b0;
                    if (biu_is_ifetch) begin
                        fetch_in_flight <= 1'b0;
                        if (!biu_discard) begin
                            if (fetch_odd_word) begin
                                ifq_mem[ifq_tail]  <= bus_rdata[15:0];
                                ifq_berr[ifq_tail] <= bus_berr;
                                ifq_tail <= ifq_tail + 3'd1;
                                ifq_cnt  <= ifq_cnt + 4'd1;
                                fetch_pc <= fetch_pc + 32'd2;
                            end else begin
                                ifq_mem[ifq_tail]         <= bus_rdata[31:16];
                                ifq_berr[ifq_tail]        <= bus_berr;
                                ifq_mem[ifq_tail + 3'd1]  <= bus_rdata[15:0];
                                ifq_berr[ifq_tail + 3'd1] <= bus_berr;
                                ifq_tail <= ifq_tail + 3'd2;
                                ifq_cnt  <= ifq_cnt + 4'd2;
                                fetch_pc <= fetch_pc + 32'd4;
                            end
                        end
                        biu_discard   <= 1'b0;
                        biu_is_ifetch <= 1'b0;
                    end else if (!biu_discard) begin
                        biu_done  <= 1'b1;
                        biu_err   <= bus_berr;
                        biu_rdata <= (({1'b0, biu_orig_addr[1:0]} + sz_bytes(biu_orig_sz)) <= 3'd4)
                                     ? align_rd_word(biu_orig_sz, biu_orig_addr[1:0], bus_rdata, 32'd0)
                                     : align_rd_word(biu_orig_sz, biu_orig_addr[1:0], biu_first_rd, bus_rdata);
                    end else begin
                        biu_discard <= 1'b0;
                    end
                end
            end

            can_ifetch = !biu_busy_now && !fetch_in_flight && (ifq_cnt <= 4'd6) && !fpu_active && !in_stop;

            // -----------------------------------------------------------------
            // Main FSM
            // -----------------------------------------------------------------
            case (st)
                ST_RESET_SP: begin
                    if (!biu_busy && !biu_done) start_biu(1'b0, 32'h0000_0000, 2'b10, 32'd0, 3'b101);
                    else if (biu_done) begin
                        isp <= biu_rdata;
                        st  <= ST_RESET_PC;
                    end
                end

                ST_RESET_PC: begin
                    if (!biu_busy && !biu_done) start_biu(1'b0, 32'h0000_0004, 2'b10, 32'd0, 3'b101);
                    else if (biu_done) begin
                        flush_ifq(biu_rdata);
                        st <= ST_FETCH;
                    end
                end

                ST_RESET_HOLD: begin
                    if (reset_cnt == 7'd0) begin
                        nResetOut <= 1'b1;
                        st        <= ST_FETCH;
                    end else reset_cnt <= reset_cnt - 7'd1;
                end

                ST_STOP: begin
                    if (irq_take) begin
                        in_stop <= 1'b0;
                        st      <= ST_FETCH;
                    end
                end

                ST_WAIT_MMU: st <= ST_FETCH;

                ST_FETCH: begin
                    if (irq_take) begin
                        if (ipl_level == 3'd7) nmi_pend <= 1'b0;
                        trap_throw <= (sr_s && sr_m);
                        raise_trap({5'b00011, ipl_level}, 4'd0, pc, pc, pc, 1'b1);
                    end else if (trace_pend) begin
                        trap_throw <= 1'b0;
                        raise_trap(8'd9, 4'd2, pc, inst_pc, inst_pc, 1'b1);
                    end else if (ifq_has1) begin
                        if (ifq_top_err) begin
                            pop_ifq();
                            trap_throw <= 1'b0;
                            raise_trap(8'd2, 4'd7, pc, pc, pc, 1'b1);
                        end else begin
                            ir           <= ifq_top;
                            inst_pc      <= pc;
                            ex_cls       <= dec_cls;
                            ex_sz        <= dec_size;
                            ex_alu_op    <= dec_alu_op;
                            ex_md_op     <= dec_md_op;
                            ex_sub_op    <= dec_sub_op;
                            trace_pend   <= sr_t1;
                            use_ea_fc    <= 1'b0;
                            ea_no_adv    <= 1'b0;
                            wb_to_dn     <= 1'b0;
                            wb_to_an     <= 1'b0;
                            wb_to_ea     <= 1'b0;
                            wb_ccr_en    <= 1'b0;
                            wb_sr_en     <= 1'b0;
                            pop_ifq();
                            if (dec_priv_fault) begin
                                trap_throw <= 1'b0;
                                raise_trap(8'd8, 4'd0, pc, pc, pc, 1'b1);
                            end else if (dec_line_a) begin
                                trap_throw <= 1'b0;
                                raise_trap(8'd10, 4'd0, pc, pc, pc, 1'b1);
                            end else if (dec_line_f) begin
                                trap_throw <= 1'b0;
                                raise_trap(8'd11, 4'd0, pc, pc, pc, 1'b1);
                            end else if (dec_cls == IC_ILLEGAL) begin
                                trap_throw <= 1'b0;
                                raise_trap(8'd4, 4'd0, pc, pc, pc, 1'b1);
                            end else begin
                                st <= ST_DISPATCH;
                            end
                        end
                    end else if (can_ifetch) begin
                        start_ifetch();
                    end
                end

                ST_DISPATCH: begin
                    case (ex_cls)
                        IC_NOP: st <= ST_FETCH;

                        IC_RESET: begin
                            nResetOut <= 1'b0;
                            reset_cnt <= 7'd64;
                            st        <= ST_RESET_HOLD;
                        end

                        IC_STOP: begin
                            if (ifq_has1) begin
                                sr      <= ifq_top & 16'hF71F;
                                in_stop <= 1'b1;
                                pop_ifq();
                                st      <= ST_STOP;
                            end else if (can_ifetch) start_ifetch();
                        end

                        IC_TRAP: begin
                            trap_throw <= 1'b0;
                            raise_trap({4'd2, ir[3:0]}, 4'd0, pc, inst_pc, inst_pc, 1'b1);
                        end

                        IC_TRAPV: begin
                            if (sr[1]) begin
                                trap_throw <= 1'b0;
                                raise_trap(8'd7, 4'd2, pc, inst_pc, inst_pc, 1'b1);
                            end else st <= ST_FETCH;
                        end

                        IC_BKPT: begin
                            trap_throw <= 1'b0;
                            raise_trap(8'd4, 4'd0, inst_pc, inst_pc, inst_pc, 1'b1);
                        end

                        IC_TRAPCC: begin
                            if (ir[2:0] == 3'd4) begin
                                if (alu_cond_eval(ir[11:8], sr_ccr)) begin
                                    trap_throw <= 1'b0;
                                    raise_trap(8'd7, 4'd2, pc, inst_pc, inst_pc, 1'b1);
                                end else st <= ST_FETCH;
                            end else begin
                                ea_sz <= (ir[2:0] == 3'd2) ? 2'b01 : 2'b10;
                                imm_wait_hi <= (ir[2:0] == 3'd3);
                                ret_st <= ST_EX;
                                st <= ST_IMM;
                            end
                        end

                        IC_MOVEQ: begin
                            write_reg({1'b0, ir[11:9]}, {{24{ir[7]}}, ir[7:0]});
                            sr[3] <= ir[7];
                            sr[2] <= (ir[7:0] == 8'd0);
                            sr[1] <= 1'b0;
                            sr[0] <= 1'b0;
                            st    <= ST_FETCH;
                        end

                        IC_EXG: begin
                            if (ir[7:3] == 5'b01000) begin
                                write_reg({1'b0, ir[11:9]}, rf_rdata_a);
                                wb2_idx  <= {1'b0, ir[2:0]};
                                wb2_data <= rf_rdata_b;
                            end else if (ir[7:3] == 5'b01001) begin
                                write_reg({1'b1, ir[11:9]}, rf_rdata_a);
                                wb2_idx  <= {1'b1, ir[2:0]};
                                wb2_data <= rf_rdata_b;
                            end else begin
                                write_reg({1'b0, ir[11:9]}, rf_rdata_a);
                                wb2_idx  <= {1'b1, ir[2:0]};
                                wb2_data <= rf_rdata_b;
                            end
                            st <= ST_WB2;
                        end

                        IC_SWAP, IC_EXT: begin
                            alu_op_r  <= ex_alu_op;
                            alu_sz_r  <= ex_sz;
                            alu_dst_r <= rf_rdata_a;
                            alu_src_r <= 32'd0;
                            wb_to_dn  <= 1'b1;
                            wb_reg    <= {1'b0, ir[2:0]};
                            wb_ccr_en <= 1'b1;
                            st        <= ST_ALU_WB;
                        end

                        IC_UNLK: begin
                            if (!biu_busy_now) begin
                                ea_addr <= rf_rdata_a;
                                start_biu(1'b0, rf_rdata_a, 2'b10, 32'd0, data_fc);
                                st <= ST_EX;
                            end
                        end

                        IC_LINK_W, IC_LINK_L: begin
                            ea_sz       <= (ex_cls == IC_LINK_W) ? 2'b01 : 2'b10;
                            imm_wait_hi <= (ex_cls == IC_LINK_L);
                            ret_st      <= ST_LINK_EX;
                            st          <= ST_IMM;
                        end

                        IC_MOVE_USP: begin
                            if (ir[3]) begin
                                wb2_idx  <= {1'b1, ir[2:0]};
                                wb2_data <= usp;
                                st       <= ST_WB2;
                            end else begin
                                usp <= rf_rdata_a;
                                st  <= ST_FETCH;
                            end
                        end

                        IC_RTS: begin
                            if (!biu_busy_now) begin
                                start_biu(1'b0, cur_sp, 2'b10, 32'd0, data_fc);
                                write_reg(4'd15, cur_sp + 32'd4);
                                st <= ST_POP_PC;
                            end
                        end

                        IC_RTD: begin
                            if (ifq_has1) begin
                                imm_val <= {{16{ifq_top[15]}}, ifq_top};
                                pop_ifq();
                                st <= ST_RTD_DISP;
                            end else if (can_ifetch) start_ifetch();
                        end

                        IC_RTR: begin
                            if (!biu_busy_now) begin
                                start_biu(1'b0, cur_sp, 2'b01, 32'd0, data_fc);
                                write_reg(4'd15, cur_sp + 32'd2);
                                st <= ST_POP_SR;
                            end
                        end

                        IC_RTE: begin
                            if (!biu_busy_now) begin
                                start_biu(1'b0, cur_sp, 2'b01, 32'd0, data_fc);
                                st <= ST_POP_SR;
                            end
                        end

                        IC_BCC: begin
                            if (ir[7:0] == 8'h00) begin
                                ea_sz <= 2'b01; imm_wait_hi <= 1'b0; ret_st <= ST_BCC_DISP; st <= ST_IMM;
                            end else if (ir[7:0] == 8'hFF) begin
                                ea_sz <= 2'b10; imm_wait_hi <= 1'b1; ret_st <= ST_BCC_DISP; st <= ST_IMM;
                            end else begin
                                imm_val <= {{24{ir[7]}}, ir[7:0]};
                                st      <= ST_BCC_DISP;
                            end
                        end

                        IC_DBCC: begin
                            ea_sz <= 2'b01; imm_wait_hi <= 1'b0; ret_st <= ST_DBCC_DISP; st <= ST_IMM;
                        end

                        IC_MOVEC: begin
                            if (ifq_has1) begin
                                ext_w <= ifq_top;
                                pop_ifq();
                                st <= ST_MOVEC_EX;
                            end else if (can_ifetch) start_ifetch();
                        end

                        IC_MOVES: begin
                            if (ifq_has1) begin
                                ext_w     <= ifq_top;
                                pop_ifq();
                                use_ea_fc <= 1'b1;
                                ea_fc     <= ifq_top[11] ? dfc : sfc;
                                ea_mode   <= ir[5:3];
                                ea_reg    <= ir[2:0];
                                ea_sz     <= ex_sz;
                                ret_st    <= ST_MOVES_EXT;
                                st        <= ST_EA_START;
                            end else if (can_ifetch) start_ifetch();
                        end

                        IC_C040_C: begin
                            c040_cache_addr  <= rf_rdata_a;
                            c040_cache_scope <= ir[4:3];
                            c040_cache_op    <= {1'b1, ir[5], (ir[7:6] != 2'b00)};
                            if (ir[7]) flush_ifq(pc);
                            st <= ST_FETCH;
                        end

                        IC_C040_M: begin
                            c040_cache_addr <= rf_rdata_a;
                            case (ir[7:3])
                                5'b00000: c040_m_op = 3'b001;
                                5'b00001: c040_m_op = 3'b010;
                                5'b00010: c040_m_op = 3'b011;
                                5'b00011: c040_m_op = 3'b100;
                                5'b01001: c040_m_op = 3'b101;
                                5'b01101: c040_m_op = 3'b110;
                                default:  c040_m_op = 3'b000;
                            endcase
                            c040_mmu_op <= c040_m_op;
                            if (!hw_mmu_en && (ir[7:3] == 5'b01001 || ir[7:3] == 5'b01101))
                                mmusr_040 <= (rf_rdata_a & 32'hFFFF_F000) | 32'h0000_0001;
                            if (ir[7:3] <= 5'b00011) flush_ifq(pc);
                            st <= ST_WAIT_MMU;
                        end

                        IC_PMMU_STUB: begin
                            pmmu_op <= 1'b1;
                            if (ifq_has1) begin
                                pop_ifq();
                                if (ir[5:4] != 2'b00) begin
                                    ea_mode <= ir[5:3]; ea_reg <= ir[2:0]; ea_sz <= 2'b10;
                                    ret_st  <= ST_FETCH;
                                    st      <= ST_EA_START;
                                end else st <= ST_FETCH;
                            end else if (can_ifetch) start_ifetch();
                        end

                        IC_FPU: begin
                            fpu_active       <= 1'b1;
                            fpu_start        <= 1'b1;
                            fpu_opcode       <= ir;
                            fpu_inst_pc      <= inst_pc;
                            fpu_bus_inflight <= 1'b0;
                            flush_ifq(pc);
                            st <= ST_FPU_EXEC;
                        end

                        IC_MOVE16: begin
                            if (ir[5]) begin
                                if (ifq_has1) begin
                                    ext_w   <= ifq_top;
                                    pop_ifq();
                                    st      <= ST_MOVE16_EXT;
                                end else if (can_ifetch) start_ifetch();
                            end else begin
                                ea_sz       <= 2'b10;
                                imm_wait_hi <= 1'b1;
                                ret_st      <= ST_MOVE16_EXT;
                                st          <= ST_IMM;
                            end
                        end

                        IC_MOVEM: begin
                            if (ifq_has1) begin
                                mm_mask   <= ifq_top;
                                pop_ifq();
                                ea_mode   <= ir[5:3];
                                ea_reg    <= ir[2:0];
                                ea_sz     <= ex_sz;
                                ea_no_adv <= (ir[5:3] == 3'b011 || ir[5:3] == 3'b100);
                                ret_st    <= ST_MOVEM_EXT;
                                st        <= ST_EA_START;
                            end else if (can_ifetch) start_ifetch();
                        end

                        IC_MOVEP: begin
                            if (ifq_has1) begin
                                mm_addr <= rf_rdata_a + {{16{ifq_top[15]}}, ifq_top};
                                mm_idx  <= (ex_sz == 2'b10) ? 5'd3 : 5'd1;
                                src_val <= rf_rdata_b;
                                dst_val <= 32'd0;
                                pop_ifq();
                                st <= ST_MOVEP_LOOP;
                            end else if (can_ifetch) start_ifetch();
                        end

                        IC_ALU_IMM: begin
                            ea_sz       <= (ex_sz == 2'b10) ? 2'b10 : 2'b01;
                            imm_wait_hi <= (ex_sz == 2'b10);
                            ret_st      <= ST_TWO_EA_RD;
                            st          <= ST_IMM;
                        end

                        IC_BIT: begin
                            if (ir[8]) begin
                                imm_val <= rf_rdata_b;
                                ea_mode <= ir[5:3]; ea_reg <= ir[2:0]; ea_sz <= ex_sz;
                                ret_st  <= ST_EA_RD;
                                st      <= ST_EA_START;
                            end else begin
                                ea_sz <= 2'b01; imm_wait_hi <= 1'b0;
                                ret_st <= ST_TWO_EA_RD;
                                st <= ST_IMM;
                            end
                        end

                        IC_BF: begin
                            if (ifq_has1) begin
                                ext_w   <= ifq_top;
                                pop_ifq();
                                ea_mode <= ir[5:3]; ea_reg <= ir[2:0]; ea_sz <= 2'b10;
                                ret_st  <= ST_BF_EXT;
                                st      <= ST_EA_START;
                            end else if (can_ifetch) start_ifetch();
                        end

                        IC_MULDIV_L: begin
                            if (ifq_has1) begin
                                ext_w   <= ifq_top;
                                pop_ifq();
                                ea_mode <= ir[5:3]; ea_reg <= ir[2:0]; ea_sz <= 2'b10;
                                ret_st  <= ST_EA_RD;
                                st      <= ST_EA_START;
                            end else if (can_ifetch) start_ifetch();
                        end

                        IC_CAS: begin
                            if (ifq_has1) begin
                                ext_w   <= ifq_top;
                                pop_ifq();
                                ea_mode <= ir[5:3]; ea_reg <= ir[2:0]; ea_sz <= ex_sz;
                                ret_st  <= ST_CAS_EXT;
                                st      <= ST_EA_START;
                            end else if (can_ifetch) start_ifetch();
                        end

                        IC_CAS2: begin
                            if (ifq_has2) begin
                                ext_w     <= ifq_top;
                                ext_w2    <= ifq_mem[ifq_head + 3'd1];
                                ifq_head  <= ifq_head + 3'd2;
                                ifq_cnt   <= ifq_cnt - 4'd2;
                                pc        <= pc + 32'd4;
                                st        <= ST_CAS_EXT;
                            end else if (can_ifetch) start_ifetch();
                        end

                        IC_CHK2: begin
                            if (ifq_has1) begin
                                ext_w   <= ifq_top;
                                pop_ifq();
                                ea_mode <= ir[5:3]; ea_reg <= ir[2:0]; ea_sz <= ex_sz;
                                ret_st  <= ST_CHK2_EXT;
                                st      <= ST_EA_START;
                            end else if (can_ifetch) start_ifetch();
                        end

                        IC_SR_CCR: begin
                            if (ex_sub_op[1] == 1'b0) begin
                                ea_sz <= 2'b01; imm_wait_hi <= 1'b0;
                                ret_st <= ST_EX;
                                st <= ST_IMM;
                            end else begin
                                ea_mode <= ir[5:3]; ea_reg <= ir[2:0]; ea_sz <= 2'b01;
                                ret_st  <= (ex_sub_op == 2'd2) ? ST_EX : ST_EA_RD;
                                st      <= ST_EA_START;
                            end
                        end

                        IC_ALU_X, IC_BCD, IC_PACK: begin
                            if (ex_cls == IC_BCD && ex_alu_op == ALU_NBCD) begin
                                ea_mode <= ir[5:3]; ea_reg <= ir[2:0]; ea_sz <= 2'b00;
                                ret_st  <= ST_EA_RD;
                                st      <= ST_EA_START;
                            end else if (ex_sub_op[0] == 1'b0) begin
                                src_val <= rf_rdata_a;
                                dst_val <= rf_rdata_b;
                                if (ex_cls == IC_PACK) begin
                                    ea_sz <= 2'b01; imm_wait_hi <= 1'b0; ret_st <= ST_EX; st <= ST_IMM;
                                end else st <= ST_EX;
                            end else begin
                                scr_val = rf_rdata_a - sz_step(ex_sz, ir[2:0]);
                                write_reg({1'b1, ir[2:0]}, scr_val);
                                ea_addr <= scr_val;
                                st      <= ST_TWO_EA_RD;
                            end
                        end

                        IC_CMPM: begin
                            ea_addr <= rf_rdata_a;
                            write_reg({1'b1, ir[2:0]}, rf_rdata_a + sz_step(ex_sz, ir[2:0]));
                            st <= ST_TWO_EA_RD;
                        end

                        IC_SHIFT: begin
                            if (ir[7:6] == 2'b11) begin
                                ea_mode <= ir[5:3]; ea_reg <= ir[2:0]; ea_sz <= 2'b01;
                                ret_st  <= ST_EA_RD;
                                st      <= ST_EA_START;
                            end else begin
                                dst_val   <= rf_rdata_a;
                                src_val   <= ir[5] ? {26'd0, rf_rdata_b[5:0]} :
                                                     {26'd0, (ir[11:9] == 3'd0 ? 6'd8 : {3'd0, ir[11:9]})};
                                ea_reg    <= ir[2:0];
                                ea_is_mem <= 1'b0;
                                st        <= ST_EX;
                            end
                        end

                        default: begin
                            ea_mode <= ir[5:3];
                            ea_reg  <= ir[2:0];
                            ea_sz   <= ex_sz;
                            if (ex_cls == IC_LEA || ex_cls == IC_PEA || ex_cls == IC_JMP || ex_cls == IC_JSR ||
                                ex_cls == IC_SCC || (ex_cls == IC_UNARY && ex_alu_op == ALU_PASS && ex_sub_op == 2'd0))
                                ret_st <= ST_EX;
                            else
                                ret_st <= ST_EA_RD;
                            st <= ST_EA_START;
                        end
                    endcase
                end

                // -------------------------------------------------------------
                // Immediate Fetch
                // -------------------------------------------------------------
                ST_IMM: begin
                    if (ifq_has1) begin
                        if (imm_wait_hi) begin
                            imm_val[31:16] <= ifq_top;
                            imm_wait_hi    <= 1'b0;
                            pop_ifq();
                        end else if (ea_sz == 2'b10) begin
                            imm_val[15:0] <= ifq_top;
                            pop_ifq();
                            st <= ret_st;
                        end else begin
                            imm_val <= {{16{ifq_top[15]}}, ifq_top};
                            pop_ifq();
                            st <= ret_st;
                        end
                    end else if (can_ifetch) start_ifetch();
                end

                // -------------------------------------------------------------
                // Full MC68000/68020/68040 EA Resolver
                // -------------------------------------------------------------
                ST_EA_START: begin
                    ea_is_mem  <= 1'b0;
                    ea_is_areg <= 1'b0;
                    case (ea_mode)
                        3'b000: begin
                            src_val <= rf_rdata_a;
                            dst_val <= rf_rdata_a;
                            st      <= ret_st;
                        end
                        3'b001: begin
                            ea_is_areg <= 1'b1;
                            src_val    <= rf_rdata_a;
                            dst_val    <= rf_rdata_a;
                            st         <= ret_st;
                        end
                        3'b010: begin
                            ea_is_mem <= 1'b1;
                            ea_addr   <= rf_rdata_a;
                            st        <= ret_st;
                        end
                        3'b011: begin
                            ea_is_mem <= 1'b1;
                            ea_addr   <= rf_rdata_a;
                            if (!ea_no_adv)
                                write_reg({1'b1, ea_reg}, rf_rdata_a + sz_step(ea_sz, ea_reg));
                            st <= ret_st;
                        end
                        3'b100: begin
                            ea_is_mem <= 1'b1;
                            ea_tmp    = rf_rdata_a - sz_step(ea_sz, ea_reg);
                            ea_addr   <= ea_tmp;
                            if (!ea_no_adv)
                                write_reg({1'b1, ea_reg}, ea_tmp);
                            st <= ret_st;
                        end
                        3'b101: begin
                            if (ifq_has1) begin
                                ea_is_mem <= 1'b1;
                                ea_addr   <= rf_rdata_a + {{16{ifq_top[15]}}, ifq_top};
                                pop_ifq();
                                st <= ret_st;
                            end else if (can_ifetch) start_ifetch();
                        end
                        3'b110: begin
                            ea_base <= rf_rdata_a;
                            st      <= ST_EA_EXT;
                        end
                        3'b111: begin
                            case (ea_reg)
                                3'd0: begin
                                    if (ifq_has1) begin
                                        ea_is_mem <= 1'b1;
                                        ea_addr   <= {{16{ifq_top[15]}}, ifq_top};
                                        pop_ifq();
                                        st <= ret_st;
                                    end else if (can_ifetch) start_ifetch();
                                end
                                3'd1: begin
                                    if (ifq_has2) begin
                                        ea_is_mem <= 1'b1;
                                        ea_addr   <= {ifq_top, ifq_mem[ifq_head + 3'd1]};
                                        ifq_head  <= ifq_head + 3'd2;
                                        ifq_cnt   <= ifq_cnt - 4'd2;
                                        pc        <= pc + 32'd4;
                                        st        <= ret_st;
                                    end else if (can_ifetch) start_ifetch();
                                end
                                3'd2: begin
                                    if (ifq_has1) begin
                                        ea_is_mem <= 1'b1;
                                        ea_addr   <= pc + {{16{ifq_top[15]}}, ifq_top};
                                        pop_ifq();
                                        st <= ret_st;
                                    end else if (can_ifetch) start_ifetch();
                                end
                                3'd3: begin
                                    ea_base <= pc;
                                    st      <= ST_EA_EXT;
                                end
                                3'd4: begin
                                    if (ea_sz == 2'b10) begin
                                        if (ifq_has2) begin
                                            src_val  <= {ifq_top, ifq_mem[ifq_head + 3'd1]};
                                            ifq_head <= ifq_head + 3'd2;
                                            ifq_cnt  <= ifq_cnt - 4'd2;
                                            pc       <= pc + 32'd4;
                                            st       <= ret_st;
                                        end else if (can_ifetch) start_ifetch();
                                    end else begin
                                        if (ifq_has1) begin
                                            src_val <= (ea_sz == 2'b00) ? {24'd0, ifq_top[7:0]} : {16'd0, ifq_top};
                                            pop_ifq();
                                            st <= ret_st;
                                        end else if (can_ifetch) start_ifetch();
                                    end
                                end
                                default: begin
                                    trap_throw <= 1'b0;
                                    raise_trap(8'd4, 4'd0, pc, inst_pc, inst_pc, 1'b1);
                                end
                            endcase
                        end
                    endcase
                end

                ST_EA_EXT: begin
                    if (ifq_has1) begin
                        pop_ifq();
                        ea_is_mem <= 1'b1;
                        if (ifq_top[8] == 1'b0) begin
                            ea_addr <= ea_base + {{24{ifq_top[7]}}, ifq_top[7:0]} + get_index_scaled(ifq_top, rf_rdata_a);
                            st      <= ret_st;
                        end else begin
                            ea_base    <= ifq_top[7] ? 32'd0 : ea_base;
                            ea_idx_val <= ifq_top[6] ? 32'd0 : get_index_scaled(ifq_top, rf_rdata_a);
                            ea_bd_sz   <= ifq_top[5:4];
                            ea_bd      <= 32'd0;
                            ea_wait_hi <= (ifq_top[5:4] == 2'b11);
                            case (ifq_top[2:0])
                                3'b000: begin ea_no_ind <= 1'b1; ea_is_post <= 1'b0; ea_od_sz <= 2'b01; end
                                3'b001: begin ea_no_ind <= 1'b0; ea_is_post <= 1'b0; ea_od_sz <= 2'b01; end
                                3'b010: begin ea_no_ind <= 1'b0; ea_is_post <= 1'b0; ea_od_sz <= 2'b10; end
                                3'b011: begin ea_no_ind <= 1'b0; ea_is_post <= 1'b0; ea_od_sz <= 2'b11; end
                                3'b101: begin ea_no_ind <= 1'b0; ea_is_post <= 1'b1; ea_od_sz <= 2'b01; end
                                3'b110: begin ea_no_ind <= 1'b0; ea_is_post <= 1'b1; ea_od_sz <= 2'b10; end
                                3'b111: begin ea_no_ind <= 1'b0; ea_is_post <= 1'b1; ea_od_sz <= 2'b11; end
                                default: begin ea_no_ind <= 1'b1; ea_is_post <= 1'b0; ea_od_sz <= 2'b01; end
                            endcase
                            st <= ST_EA_BD;
                        end
                    end else if (can_ifetch) start_ifetch();
                end

                ST_EA_BD: begin
                    if (ea_bd_sz == 2'b01) begin
                        ea_addr <= ea_base + (ea_is_post ? 32'd0 : ea_idx_val);
                        st      <= ea_no_ind ? ret_st : ST_EA_IND_RD;
                    end else if (ifq_has1) begin
                        if (ea_wait_hi) begin
                            ea_bd[31:16] <= ifq_top;
                            ea_wait_hi   <= 1'b0;
                            pop_ifq();
                        end else if (ea_bd_sz == 2'b11) begin
                            ea_addr <= ea_base + {ea_bd[31:16], ifq_top} + (ea_is_post ? 32'd0 : ea_idx_val);
                            pop_ifq();
                            st <= ea_no_ind ? ret_st : ST_EA_IND_RD;
                        end else begin
                            ea_addr <= ea_base + {{16{ifq_top[15]}}, ifq_top} + (ea_is_post ? 32'd0 : ea_idx_val);
                            pop_ifq();
                            st <= ea_no_ind ? ret_st : ST_EA_IND_RD;
                        end
                    end else if (can_ifetch) start_ifetch();
                end

                ST_EA_IND_RD: begin
                    if (!biu_busy && !biu_done) start_biu(1'b0, ea_addr, 2'b10, 32'd0, data_fc);
                    else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, 1'b1); end
                        else begin
                            ea_addr    <= biu_rdata + (ea_is_post ? ea_idx_val : 32'd0);
                            ea_wait_hi <= (ea_od_sz == 2'b11);
                            ea_bd      <= 32'd0;
                            st         <= (ea_od_sz == 2'b01) ? ret_st : ST_EA_OD;
                        end
                    end
                end

                ST_EA_OD: begin
                    if (ifq_has1) begin
                        if (ea_wait_hi) begin
                            ea_bd[31:16] <= ifq_top;
                            ea_wait_hi   <= 1'b0;
                            pop_ifq();
                        end else if (ea_od_sz == 2'b11) begin
                            ea_addr <= ea_addr + {ea_bd[31:16], ifq_top};
                            pop_ifq();
                            st <= ret_st;
                        end else begin
                            ea_addr <= ea_addr + {{16{ifq_top[15]}}, ifq_top};
                            pop_ifq();
                            st <= ret_st;
                        end
                    end else if (can_ifetch) start_ifetch();
                end

                // -------------------------------------------------------------
                // Operand Read Helpers
                // -------------------------------------------------------------
                ST_EA_RD: begin
                    if (!ea_is_mem) st <= ST_EX;
                    else if (!biu_busy && !biu_done) start_biu(1'b0, ea_addr, ea_sz, 32'd0, use_ea_fc ? ea_fc : data_fc);
                    else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, 1'b1); end
                        else begin
                            src_val <= biu_rdata;
                            dst_val <= biu_rdata;
                            st      <= ST_EX;
                        end
                    end
                end

                ST_TWO_EA_RD: begin
                    if (ex_cls == IC_ALU_IMM || ex_cls == IC_BIT) begin
                        ea_mode <= ir[5:3]; ea_reg <= ir[2:0]; ea_sz <= ex_sz;
                        ret_st  <= ST_EA_RD;
                        st      <= ST_EA_START;
                    end else if (ex_cls == IC_ALU_X || ex_cls == IC_BCD || ex_cls == IC_PACK) begin
                        if (!biu_busy && !biu_done) start_biu(1'b0, ea_addr, ex_sz, 32'd0, data_fc);
                        else if (biu_done) begin
                            if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, 1'b1); end
                            else begin
                                src_val   <= biu_rdata;
                                scr_val   = rf_rdata_a - sz_step(ex_sz, ir[11:9]);
                                write_reg({1'b1, ir[11:9]}, scr_val);
                                ea_addr   <= scr_val;
                                ea_is_mem <= 1'b1;
                                ea_sz     <= ex_sz;
                                st        <= ST_TWO_EA_RD2;
                            end
                        end
                    end else begin // IC_CMPM
                        if (!biu_busy && !biu_done) start_biu(1'b0, ea_addr, ex_sz, 32'd0, data_fc);
                        else if (biu_done) begin
                            if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, 1'b1); end
                            else begin
                                src_val   <= biu_rdata;
                                ea_addr   <= rf_rdata_a;
                                write_reg({1'b1, ir[11:9]}, rf_rdata_a + sz_step(ex_sz, ir[11:9]));
                                ea_is_mem <= 1'b1;
                                ea_sz     <= ex_sz;
                                st        <= ST_TWO_EA_RD2;
                            end
                        end
                    end
                end

                ST_TWO_EA_RD2: begin
                    if (!biu_busy && !biu_done) start_biu(1'b0, ea_addr, ea_sz, 32'd0, data_fc);
                    else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, 1'b1); end
                        else begin
                            dst_val <= biu_rdata;
                            if (ex_cls == IC_PACK) begin
                                ea_sz <= 2'b01; imm_wait_hi <= 1'b0; ret_st <= ST_EX; st <= ST_IMM;
                            end else st <= ST_EX;
                        end
                    end
                end

                ST_EA_RD_ALU: begin
                    // Helper state kept reserved for clarity
                    st <= ST_EX;
                end

                // -------------------------------------------------------------
                // Execute Core: sets up pipelined ALU (ST_ALU_WB), MulDiv, or Write
                // -------------------------------------------------------------
                ST_EX: begin
                    wb_to_dn  <= 1'b0;
                    wb_to_an  <= 1'b0;
                    wb_to_ea  <= 1'b0;
                    wb_ccr_en <= 1'b0;
                    wb_sr_en  <= 1'b0;

                    case (ex_cls)
                        IC_MOVE: begin
                            if (move_dst_mode == 3'b001) begin
                                write_reg({1'b1, move_dst_reg}, sext_val(src_val, ex_sz));
                                st <= ST_FETCH;
                            end else begin
                                scr_val = mask_val(src_val, ex_sz);
                                wr_data <= scr_val;
                                sr[3] <= (ex_sz == 2'b00) ? scr_val[7] : (ex_sz == 2'b01) ? scr_val[15] : scr_val[31];
                                sr[2] <= (scr_val == 32'd0);
                                sr[1] <= 1'b0;
                                sr[0] <= 1'b0;
                                if (move_dst_mode == 3'b000) begin
                                    write_reg_sz({1'b0, move_dst_reg}, ex_sz, scr_val, rf_rdata_a);
                                    st <= ST_FETCH;
                                end else begin
                                    ea_mode <= move_dst_mode;
                                    ea_reg  <= move_dst_reg;
                                    ea_sz   <= ex_sz;
                                    ret_st  <= ST_MOVE_WR;
                                    st      <= ST_EA_START;
                                end
                            end
                        end

                        IC_LEA: begin
                            write_reg({1'b1, ir[11:9]}, ea_addr);
                            st <= ST_FETCH;
                        end

                        IC_PEA: begin
                            new_sp = cur_sp - 32'd4;
                            write_reg(4'd15, new_sp);
                            ea_addr <= new_sp;
                            ea_sz   <= 2'b10;
                            wr_data <= ea_addr;
                            st      <= ST_EA_WR;
                        end

                        IC_JMP: begin
                            flush_ifq(ea_addr);
                            st <= ST_FETCH;
                        end

                        IC_JSR: begin
                            new_sp = cur_sp - 32'd4;
                            write_reg(4'd15, new_sp);
                            ea_addr <= new_sp;
                            wr_data <= pc;
                            tmp_val <= ea_addr;
                            st      <= ST_JSR_PUSH;
                        end

                        IC_SCC: begin
                            c_val = alu_cond_eval(ir[11:8], sr_ccr) ? 32'h0000_00FF : 32'd0;
                            if (!ea_is_mem) begin
                                wb2_idx  <= {1'b0, ea_reg};
                                wb2_data <= merge_sz(rf_rdata_a, 2'b00, c_val);
                                st       <= ST_WB2;
                            end else begin
                                wr_data <= c_val; ea_sz <= 2'b00; st <= ST_EA_WR;
                            end
                        end

                        IC_TRAPCC: begin
                            if (alu_cond_eval(ir[11:8], sr_ccr)) begin
                                trap_throw <= 1'b0;
                                raise_trap(8'd7, 4'd2, pc, inst_pc, inst_pc, 1'b1);
                            end else st <= ST_FETCH;
                        end

                        IC_UNLK: begin
                            if (biu_done) begin
                                if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, 1'b1); end
                                else begin
                                    write_reg(4'd15, ea_addr + 32'd4);
                                    wb2_idx  <= {1'b1, ir[2:0]};
                                    wb2_data <= biu_rdata;
                                    st       <= ST_WB2;
                                end
                            end
                        end

                        IC_SR_CCR: begin
                            if (ex_sub_op == 2'd0) begin
                                alu_op_r <= ex_alu_op; alu_sz_r <= 2'b00;
                                alu_dst_r <= {27'd0, sr_ccr}; alu_src_r <= {24'd0, imm_val[7:0]};
                                wb_sr_en <= 1'b1; wb_sr_hi <= sr; ex_sz <= 2'b00;
                                st <= ST_ALU_WB;
                            end else if (ex_sub_op == 2'd1) begin
                                alu_op_r <= ex_alu_op; alu_sz_r <= 2'b01;
                                alu_dst_r <= {16'd0, sr}; alu_src_r <= {16'd0, imm_val[15:0]};
                                wb_sr_en <= 1'b1; ex_sz <= 2'b01;
                                st <= ST_ALU_WB;
                            end else if (ex_sub_op == 2'd2) begin
                                c_val = (ex_sz == 2'b00) ? {27'd0, sr_ccr} : {16'd0, sr};
                                if (!ea_is_mem) begin
                                    wb2_idx  <= {1'b0, ea_reg};
                                    wb2_data <= merge_sz(rf_rdata_a, 2'b01, c_val);
                                    st       <= ST_WB2;
                                end else begin
                                    wr_data <= c_val; ea_sz <= 2'b01; st <= ST_EA_WR;
                                end
                            end else begin
                                if (ex_sz == 2'b00) sr[4:0] <= src_val[4:0];
                                else                sr      <= src_val[15:0] & 16'hF71F;
                                st <= ST_FETCH;
                            end
                        end

                        IC_ALU_IMM: begin
                            alu_op_r  <= ex_alu_op;
                            alu_sz_r  <= ex_sz;
                            alu_dst_r <= dst_val;
                            alu_src_r <= imm_val;
                            wb_ccr_en <= 1'b1;
                            if (ex_alu_op != ALU_CMP) begin
                                wb_to_ea <= ea_is_mem;
                                wb_to_dn <= !ea_is_mem;
                                wb_reg   <= {1'b0, ea_reg};
                            end
                            st <= ST_ALU_WB;
                        end

                        IC_ALU_EA: begin
                            alu_op_r <= ex_alu_op;
                            alu_sz_r <= ex_sz;
                            if (ex_sub_op == 2'd2) begin
                                // ADDA / SUBA / CMPA (sign-extend .W source!)
                                alu_sz_r  <= 2'b10;
                                alu_dst_r <= rf_rdata_a;
                                alu_src_r <= sext_val(src_val, ex_sz);
                                if (ex_alu_op == ALU_CMP) begin
                                    wb_ccr_en <= 1'b1;
                                end else begin
                                    wb_to_an  <= 1'b1;
                                    wb_reg    <= {1'b1, ir[11:9]};
                                    wb_ccr_en <= 1'b0;
                                end
                            end else if (ex_sub_op == 2'd0) begin
                                // ea -> Dn
                                alu_dst_r <= rf_rdata_b;
                                alu_src_r <= src_val;
                                wb_ccr_en <= 1'b1;
                                if (ex_alu_op != ALU_CMP) begin
                                    wb_to_dn <= 1'b1;
                                    wb_reg   <= {1'b0, ir[11:9]};
                                end
                            end else begin
                                // Dn -> ea
                                alu_dst_r <= dst_val;
                                alu_src_r <= rf_rdata_b;
                                wb_ccr_en <= 1'b1;
                                wb_to_ea  <= ea_is_mem;
                                wb_to_dn  <= !ea_is_mem;
                                wb_reg    <= {1'b0, ea_reg};
                            end
                            st <= ST_ALU_WB;
                        end

                        IC_ALU_Q: begin
                            if (ea_is_areg) begin
                                // ADDQ/SUBQ to An: always 32-bit, no flags!
                                alu_op_r  <= ex_alu_op;
                                alu_sz_r  <= 2'b10;
                                alu_dst_r <= dst_val;
                                alu_src_r <= q_data;
                                wb_to_an  <= 1'b1;
                                wb_reg    <= {1'b1, ea_reg};
                                wb_ccr_en <= 1'b0;
                            end else begin
                                alu_op_r  <= ex_alu_op;
                                alu_sz_r  <= ex_sz;
                                alu_dst_r <= dst_val;
                                alu_src_r <= q_data;
                                wb_to_ea  <= ea_is_mem;
                                wb_to_dn  <= !ea_is_mem;
                                wb_reg    <= {1'b0, ea_reg};
                                wb_ccr_en <= 1'b1;
                            end
                            st <= ST_ALU_WB;
                        end

                        IC_ALU_X, IC_BCD, IC_PACK: begin
                            alu_op_r  <= ex_alu_op;
                            alu_sz_r  <= ex_sz;
                            alu_dst_r <= (ex_cls == IC_PACK) ? src_val : dst_val;
                            alu_src_r <= (ex_cls == IC_PACK) ? imm_val : src_val;
                            wb_ccr_en <= (ex_cls != IC_PACK);
                            if (ex_cls == IC_BCD && ex_alu_op == ALU_NBCD) begin
                                wb_to_ea <= ea_is_mem;
                                wb_to_dn <= !ea_is_mem;
                                wb_reg   <= {1'b0, ea_reg};
                            end else if (ex_sub_op[0]) begin
                                wb_to_ea <= 1'b1;
                            end else begin
                                wb_to_dn <= 1'b1;
                                wb_reg   <= {1'b0, ir[11:9]};
                            end
                            st <= ST_ALU_WB;
                        end

                        IC_CMPM: begin
                            alu_op_r  <= ALU_CMP;
                            alu_sz_r  <= ex_sz;
                            alu_dst_r <= dst_val;
                            alu_src_r <= src_val;
                            wb_ccr_en <= 1'b1;
                            st        <= ST_ALU_WB;
                        end

                        IC_UNARY: begin
                            alu_op_r  <= ex_alu_op;
                            alu_sz_r  <= ex_sz;
                            alu_dst_r <= (ex_alu_op == ALU_PASS) ? 32'd0 : dst_val;
                            alu_src_r <= 32'd0;
                            wb_ccr_en <= 1'b1;
                            if (ex_sub_op != 2'd1) begin
                                wb_to_ea <= ea_is_mem;
                                wb_to_dn <= !ea_is_mem;
                                wb_reg   <= {1'b0, ea_reg};
                            end
                            st <= ST_ALU_WB;
                        end

                        IC_TAS: begin
                            alu_op_r  <= ALU_TAS;
                            alu_sz_r  <= 2'b00;
                            alu_dst_r <= dst_val;
                            alu_src_r <= 32'd0;
                            wb_ccr_en <= 1'b1;
                            wb_to_ea  <= ea_is_mem;
                            wb_to_dn  <= !ea_is_mem;
                            wb_reg    <= {1'b0, ea_reg};
                            st        <= ST_ALU_WB;
                        end

                        IC_SHIFT: begin
                            alu_op_r  <= ex_alu_op;
                            alu_sz_r  <= ex_sz;
                            alu_dst_r <= dst_val;
                            alu_src_r <= (ir[7:6] == 2'b11) ? 32'd1 : src_val;
                            wb_ccr_en <= 1'b1;
                            wb_to_ea  <= ea_is_mem;
                            wb_to_dn  <= !ea_is_mem;
                            wb_reg    <= {1'b0, ea_reg};
                            st        <= ST_ALU_WB;
                        end

                        IC_BIT: begin
                            alu_op_r  <= ALU_BIT;
                            alu_sz_r  <= ex_sz;
                            alu_sub_r <= ex_sub_op;
                            alu_dst_r <= dst_val;
                            alu_src_r <= ea_is_mem ? {29'd0, imm_val[2:0]} : {27'd0, imm_val[4:0]};
                            wb_ccr_en <= 1'b1;
                            if (ex_sub_op != 2'd0) begin
                                wb_to_ea <= ea_is_mem;
                                wb_to_dn <= !ea_is_mem;
                                wb_reg   <= {1'b0, ea_reg};
                            end
                            st <= ST_ALU_WB;
                        end

                        IC_MUL_W, IC_DIV_W: begin
                            md_op_r    <= ex_md_op;
                            md_is_64_r <= 1'b0;
                            md_alo_r   <= rf_rdata_b;
                            md_ahi_r   <= 32'd0;
                            md_b_r     <= src_val;
                            md_dq      <= {1'b0, ir[11:9]};
                            md_dr      <= {1'b0, ir[11:9]};
                            md_64      <= 1'b0;
                            md_rem_wr  <= 1'b0;
                            md_start   <= 1'b1;
                            st         <= ST_MD_WAIT;
                        end

                        IC_MULDIV_L: begin
                            md_is_div  = ex_sub_op[0];
                            md_is_s    = ext_w[11];
                            md_dc      = ext_w[10] ? 1'b1 : 1'b0;
                            md_op_r    <= md_is_div ? (md_is_s ? 3'd7 : 3'd6) : (md_is_s ? 3'd3 : 3'd2);
                            md_is_64_r <= ext_w[10];
                            md_alo_r   <= rf_rdata_a;
                            md_ahi_r   <= rf_rdata_b;
                            md_b_r     <= src_val;
                            md_dq      <= {1'b0, ext_w[14:12]};
                            md_dr      <= {1'b0, ext_w[2:0]};
                            md_64      <= ext_w[10];
                            md_rem_wr  <= (ext_w[10] || (md_is_div && (ext_w[2:0] != ext_w[14:12])));
                            md_start   <= 1'b1;
                            st         <= ST_MD_WAIT;
                        end

                        IC_CHK: begin
                            chk_s_v = sext_val(rf_rdata_b, ex_sz);
                            chk_s_h = sext_val(src_val, ex_sz);
                            if ($signed(chk_s_v) < 0) begin
                                sr[3] <= 1'b1;
                                trap_throw <= 1'b0;
                                raise_trap(8'd6, 4'd2, pc, inst_pc, inst_pc, 1'b1);
                            end else if ($signed(chk_s_v) > $signed(chk_s_h)) begin
                                sr[3] <= 1'b0;
                                trap_throw <= 1'b0;
                                raise_trap(8'd6, 4'd2, pc, inst_pc, inst_pc, 1'b1);
                            end else st <= ST_FETCH;
                        end

                        default: st <= ST_FETCH;
                    endcase
                end

                // -------------------------------------------------------------
                // Registered ALU Writeback Stage (clean 50 MHz timing boundary!)
                // -------------------------------------------------------------
                ST_ALU_WB: begin
                    if (wb_sr_en) begin
                        if (ex_sz == 2'b00) sr[4:0] <= alu_res[4:0];
                        else                sr      <= alu_res[15:0] & 16'hF71F;
                        st <= ST_FETCH;
                    end else begin
                        if (wb_ccr_en) sr[4:0] <= alu_ccr;
                        if (wb_to_an) begin
                            wb2_idx  <= wb_reg;
                            wb2_data <= alu_res;
                            st       <= ST_WB2;
                        end else if (wb_to_dn) begin
                            wb2_idx  <= wb_reg;
                            wb2_data <= merge_sz(rf_rdata_a, ex_sz, alu_res);
                            st       <= ST_WB2;
                        end else if (wb_to_ea) begin
                            wr_data <= alu_res;
                            ea_sz   <= ex_sz;
                            st      <= ST_EA_WR;
                        end else begin
                            st <= ST_FETCH;
                        end
                    end
                end

                ST_MD_WAIT: begin
                    if (md_done) begin
                        if (md_dz) begin
                            trap_throw <= 1'b0;
                            raise_trap(8'd5, 4'd2, pc, inst_pc, inst_pc, 1'b1);
                        end else begin
                            sr[3:0] <= {md_n, md_z, md_v, md_c};
                            if (!md_v) begin
                                if (md_op_r == 3'd4 || md_op_r == 3'd5) begin
                                    wb2_idx  <= {1'b0, md_dq[2:0]};
                                    wb2_data <= {md_rhi[15:0], md_rlo[15:0]};
                                    st       <= ST_WB2;
                                end else if (!md_rem_wr) begin
                                    wb2_idx  <= {1'b0, md_dq[2:0]};
                                    wb2_data <= md_rlo;
                                    st       <= ST_WB2;
                                end else begin
                                    write_reg({1'b0, md_dq[2:0]}, md_rlo);
                                    wb2_idx  <= {1'b0, md_dr[2:0]};
                                    wb2_data <= md_rhi;
                                    st       <= ST_WB2;
                                end
                            end else st <= ST_FETCH;
                        end
                    end
                end

                ST_EA_WR: begin
                    if (!biu_busy && !biu_done) start_biu(1'b1, ea_addr, ea_sz, wr_data, use_ea_fc ? ea_fc : data_fc);
                    else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, 1'b0); end
                        else st <= ST_FETCH;
                    end
                end

                ST_MOVE_WR: begin
                    if (!biu_busy && !biu_done) start_biu(1'b1, ea_addr, ea_sz, wr_data, data_fc);
                    else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, 1'b0); end
                        else st <= ST_FETCH;
                    end
                end

                // -------------------------------------------------------------
                // Branches, DBcc, LINK, JSR, Returns
                // -------------------------------------------------------------
                ST_BCC_DISP: begin
                    if (ir[11:8] == 4'h1) begin
                        // BSR: push PC of next instruction
                        new_sp = cur_sp - 32'd4;
                        write_reg(4'd15, new_sp);
                        ea_addr <= new_sp;
                        wr_data <= pc;
                        tmp_val <= (inst_pc + 32'd2) + imm_val;
                        st      <= ST_JSR_PUSH;
                    end else if (alu_cond_eval(ir[11:8], sr_ccr)) begin
                        flush_ifq((inst_pc + 32'd2) + imm_val);
                        st <= ST_FETCH;
                    end else st <= ST_FETCH;
                end

                ST_DBCC_DISP: begin
                    if (!alu_cond_eval(ir[11:8], sr_ccr)) begin
                        scr_val = {16'd0, rf_rdata_a[15:0] - 16'd1};
                        write_reg({1'b0, ir[2:0]}, {rf_rdata_a[31:16], scr_val[15:0]});
                        if (scr_val[15:0] != 16'hFFFF)
                            flush_ifq((inst_pc + 32'd2) + imm_val);
                    end
                    st <= ST_FETCH;
                end

                ST_LINK_EX: begin
                    if (!biu_busy && !biu_done) begin
                        new_sp = cur_sp - 32'd4;
                        ea_addr <= new_sp;
                        start_biu(1'b1, new_sp, 2'b10, rf_rdata_a, data_fc);
                    end else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, 1'b0); end
                        else begin
                            write_reg({1'b1, ir[2:0]}, ea_addr);
                            wb2_idx  <= 4'd15;
                            wb2_data <= ea_addr + imm_val;
                            st       <= ST_WB2;
                        end
                    end
                end

                ST_JSR_PUSH: begin
                    if (!biu_busy && !biu_done) start_biu(1'b1, ea_addr, 2'b10, wr_data, data_fc);
                    else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, 1'b0); end
                        else begin
                            flush_ifq(tmp_val);
                            st <= ST_FETCH;
                        end
                    end
                end

                ST_RTD_DISP: begin
                    if (!biu_busy && !biu_done) begin
                        start_biu(1'b0, cur_sp, 2'b10, 32'd0, data_fc);
                        write_reg(4'd15, cur_sp + 32'd4 + imm_val);
                        st <= ST_POP_PC;
                    end
                end

                ST_POP_SR: begin
                    if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, cur_sp, cur_sp, 1'b1); end
                        else begin
                            rte_new_sr <= biu_rdata[15:0];
                            if (ex_cls == IC_RTR) begin
                                sr[4:0] <= biu_rdata[4:0];
                                start_biu(1'b0, cur_sp, 2'b10, 32'd0, data_fc);
                                write_reg(4'd15, cur_sp + 32'd4);
                                st <= ST_POP_PC;
                            end else begin
                                start_biu(1'b0, cur_sp + 32'd2, 2'b10, 32'd0, data_fc);
                                st <= ST_RTE_FMT;
                            end
                        end
                    end
                end

                ST_POP_PC: begin
                    if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, cur_sp, cur_sp, 1'b1); end
                        else begin
                            flush_ifq(biu_rdata);
                            st <= ST_FETCH;
                        end
                    end
                end

                ST_RTE_FMT: begin
                    if (!biu_busy && !biu_done) begin
                        start_biu(1'b0, cur_sp + 32'd6, 2'b01, 32'd0, data_fc);
                    end else if (biu_done && !rte_fmt[3]) begin
                        if (ex_sub_op == 2'd0) begin
                            rte_new_pc <= biu_rdata;
                            ex_sub_op  <= 2'd1;
                            start_biu(1'b0, cur_sp + 32'd6, 2'b01, 32'd0, data_fc);
                        end else begin
                            // Got format word!
                            ex_sub_op <= 2'd0;
                            case (biu_rdata[15:12])
                                4'h0: rte_skip = 32'd8;
                                4'h1: rte_skip = 32'd8;
                                4'h2: rte_skip = 32'd12;
                                4'h3: rte_skip = 32'd12;
                                4'h7: rte_skip = 32'd60;
                                4'hA: rte_skip = 32'd32;
                                4'hB: rte_skip = 32'd92;
                                default: rte_skip = 32'd8;
                            endcase
                            write_reg(4'd15, cur_sp + rte_skip);
                            sr <= rte_new_sr & 16'hF71F;
                            if (biu_rdata[15:12] == 4'h1) begin
                                // Throwaway frame: immediately unwind next frame on new SP (MSP)
                                st <= ST_DISPATCH;
                            end else begin
                                flush_ifq(rte_new_pc);
                                st <= ST_FETCH;
                            end
                        end
                    end
                end

                // -------------------------------------------------------------
                // MOVEM / MOVEP / MOVE16
                // -------------------------------------------------------------
                ST_MOVEM_EXT: begin
                    mm_addr      <= ea_addr;
                    mm_cur_bit   <= mm_next_bit;
                    mm_cur_reg   <= mm_reg_idx;
                    mm_has_bit_r <= mm_has_bit;
                    mm_prep      <= 1'b0;
                    st           <= ST_MOVEM_LOOP;
                end

                ST_MOVEM_LOOP: begin
                    if (mm_prep) begin
                        mm_cur_bit   <= mm_next_bit;
                        mm_cur_reg   <= mm_reg_idx;
                        mm_has_bit_r <= mm_has_bit;
                        mm_prep      <= 1'b0;
                    end else if (!mm_has_bit_r) begin
                        if (ex_sub_op == 2'd0 && ea_mode == 3'b100) begin
                            wb2_idx  <= {1'b1, ea_reg};
                            wb2_data <= mm_addr + sz_bytes(ea_sz);
                            st       <= ST_WB2;
                        end else if (ex_sub_op == 2'd1 && ea_mode == 3'b011) begin
                            wb2_idx  <= {1'b1, ea_reg};
                            wb2_data <= mm_addr;
                            st       <= ST_WB2;
                        end else st <= ST_FETCH;
                    end else if (!biu_busy && !biu_done) begin
                        if (ex_sub_op == 2'd0)
                            start_biu(1'b1, mm_addr, ea_sz, rf_rdata_a, data_fc);
                        else
                            start_biu(1'b0, mm_addr, ea_sz, 32'd0, data_fc);
                    end else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, mm_addr, mm_addr, ex_sub_op[0]); end
                        else begin
                            if (ex_sub_op == 2'd1)
                                write_reg(mm_cur_reg, sext_val(biu_rdata, ea_sz));
                            mm_mask[mm_cur_bit] <= 1'b0;
                            if (ex_sub_op == 2'd0 && ea_mode == 3'b100)
                                mm_addr <= mm_addr - sz_bytes(ea_sz);
                            else
                                mm_addr <= mm_addr + sz_bytes(ea_sz);
                            mm_prep <= 1'b1;
                        end
                    end
                end

                ST_MOVEP_LOOP: begin
                    if (!biu_busy && !biu_done) begin
                        if (ir[7]) start_biu(1'b1, mm_addr, 2'b00, src_val >> {mm_idx[1:0], 3'b000}, data_fc);
                        else       start_biu(1'b0, mm_addr, 2'b00, 32'd0, data_fc);
                    end else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, mm_addr, mm_addr, ~ir[7]); end
                        else begin
                            if (!ir[7]) begin
                                case (mm_idx[1:0])
                                    2'd3: dst_val[31:24] <= biu_rdata[7:0];
                                    2'd2: dst_val[23:16] <= biu_rdata[7:0];
                                    2'd1: dst_val[15:8]  <= biu_rdata[7:0];
                                    2'd0: dst_val[7:0]   <= biu_rdata[7:0];
                                endcase
                            end
                            if (mm_idx == 5'd0) begin
                                if (!ir[7]) begin
                                    wb2_idx  <= {1'b0, ir[11:9]};
                                    wb2_data <= (ex_sz == 2'b10) ? {dst_val[31:8], biu_rdata[7:0]} :
                                                                   {rf_rdata_a[31:16], dst_val[15:8], biu_rdata[7:0]};
                                    st       <= ST_WB2;
                                end else st <= ST_FETCH;
                            end else begin
                                mm_idx  <= mm_idx - 5'd1;
                                mm_addr <= mm_addr + 32'd2;
                            end
                        end
                    end
                end

                ST_MOVE16_EXT: begin
                    if (ir[5]) begin
                        m16_src <= rf_rdata_a;
                        m16_dst <= rf_rdata_b;
                    end else if (ir[3]) begin
                        m16_src <= imm_val;
                        m16_dst <= rf_rdata_a;
                    end else begin
                        m16_src <= rf_rdata_a;
                        m16_dst <= imm_val;
                    end
                    m16_idx <= 3'd0;
                    st      <= ST_MOVE16_RD;
                end

                ST_MOVE16_RD: begin
                    if (!biu_busy && !biu_done)
                        start_biu(1'b0, {m16_src[31:4], m16_idx[1:0], 2'b00}, 2'b10, 32'd0, data_fc);
                    else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, m16_src, m16_src, 1'b1); end
                        else begin
                            m16_buf[m16_idx[1:0]] <= biu_rdata;
                            if (m16_idx == 3'd3) begin
                                m16_idx <= 3'd0;
                                st      <= ST_MOVE16_WR;
                            end else m16_idx <= m16_idx + 3'd1;
                        end
                    end
                end

                ST_MOVE16_WR: begin
                    if (!biu_busy && !biu_done)
                        start_biu(1'b1, {m16_dst[31:4], m16_idx[1:0], 2'b00}, 2'b10, m16_buf[m16_idx[1:0]], data_fc);
                    else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, m16_dst, m16_dst, 1'b0); end
                        else if (m16_idx == 3'd3) begin
                            if (ir[5]) begin
                                write_reg({1'b1, ir[2:0]}, m16_src + 32'd16);
                                wb2_idx  <= {1'b1, ext_w[14:12]};
                                wb2_data <= m16_dst + 32'd16;
                                st       <= ST_WB2;
                            end else if (!ir[4]) begin
                                wb2_idx  <= {1'b1, ir[2:0]};
                                wb2_data <= (ir[3] ? m16_dst : m16_src) + 32'd16;
                                st       <= ST_WB2;
                            end else st <= ST_FETCH;
                        end else m16_idx <= m16_idx + 3'd1;
                    end
                end

                // -------------------------------------------------------------
                // Bitfield Instructions (BFTST..BFINS)
                // -------------------------------------------------------------
                ST_BF_EXT: begin
                    bf_o_tmp = ext_w[11] ? rf_rdata_a : {27'd0, ext_w[10:6]};
                    bf_w_tmp = ext_w[5]  ? (rf_rdata_b[4:0] == 5'd0 ? 6'd32 : {1'b0, rf_rdata_b[4:0]}) :
                                           (ext_w[4:0] == 5'd0 ? 6'd32 : {1'b0, ext_w[4:0]});
                    bf_raw_off  <= bf_o_tmp;
                    bf_op_r     <= ir[10:8];
                    bf_wid_r    <= bf_w_tmp;
                    bf_ins_r    <= rf_rdata_c;
                    bf_ismem_r  <= ea_is_mem;
                    if (!ea_is_mem) begin
                        bf_off_r <= bf_o_tmp[4:0];
                        bf_reg_r <= dst_val;
                        bf_mem_r <= 64'd0;
                        st       <= ST_BF_WB;
                    end else begin
                        bf_base_addr <= ea_addr + {{3{bf_o_tmp[31]}}, bf_o_tmp[31:3]};
                        bf_off_r     <= {2'd0, bf_o_tmp[2:0]};
                        bf_end_b     = {29'd0, bf_o_tmp[2:0]} + {26'd0, bf_w_tmp} + 32'd7;
                        bf_byte_cnt  <= bf_end_b[6:3]; // 1..5 bytes
                        bf_byte_idx  <= 3'd0;
                        bf_mem_r     <= 64'd0;
                        st           <= ST_BF_RD;
                    end
                end

                ST_BF_RD: begin
                    if (!biu_busy && !biu_done)
                        start_biu(1'b0, bf_base_addr + {29'd0, bf_byte_idx}, 2'b00, 32'd0, data_fc);
                    else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, bf_base_addr, bf_base_addr, 1'b1); end
                        else begin
                            case (bf_byte_idx)
                                3'd0: bf_mem_r[63:56] <= biu_rdata[7:0];
                                3'd1: bf_mem_r[55:48] <= biu_rdata[7:0];
                                3'd2: bf_mem_r[47:40] <= biu_rdata[7:0];
                                3'd3: bf_mem_r[39:32] <= biu_rdata[7:0];
                                3'd4: bf_mem_r[31:24] <= biu_rdata[7:0];
                                default: ;
                            endcase
                            if ({1'b0, bf_byte_idx} + 4'd1 >= bf_byte_cnt) st <= ST_BF_WB;
                            else bf_byte_idx <= bf_byte_idx + 3'd1;
                        end
                    end
                end

                ST_BF_WB: begin
                    sr[4:0] <= bf_ccr_out;
                    if (bf_op_r == 3'd1 || bf_op_r == 3'd3) begin
                        wb2_idx  <= {1'b0, ext_w[14:12]};
                        wb2_data <= bf_dst_val;
                        st       <= ST_WB2;
                    end else if (bf_op_r == 3'd5) begin
                        wb2_idx  <= {1'b0, ext_w[14:12]};
                        wb2_data <= bf_raw_off + bf_dst_val;
                        st       <= ST_WB2;
                    end else if (bf_op_r == 3'd2 || bf_op_r == 3'd4 || bf_op_r == 3'd6 || bf_op_r == 3'd7) begin
                        if (!bf_ismem_r) begin
                            wb2_idx  <= {1'b0, ea_reg};
                            wb2_data <= bf_reg_out;
                            st       <= ST_WB2;
                        end else begin
                            bf_wr_buf   <= bf_mem_out;
                            bf_byte_idx <= 3'd0;
                            st          <= ST_BF_WR;
                        end
                    end else st <= ST_FETCH;
                end

                ST_BF_WR: begin
                    if (!biu_busy && !biu_done) begin
                        case (bf_byte_idx)
                            3'd0: start_biu(1'b1, bf_base_addr + 32'd0, 2'b00, {24'd0, bf_wr_buf[63:56]}, data_fc);
                            3'd1: start_biu(1'b1, bf_base_addr + 32'd1, 2'b00, {24'd0, bf_wr_buf[55:48]}, data_fc);
                            3'd2: start_biu(1'b1, bf_base_addr + 32'd2, 2'b00, {24'd0, bf_wr_buf[47:40]}, data_fc);
                            3'd3: start_biu(1'b1, bf_base_addr + 32'd3, 2'b00, {24'd0, bf_wr_buf[39:32]}, data_fc);
                            default: start_biu(1'b1, bf_base_addr + 32'd4, 2'b00, {24'd0, bf_wr_buf[31:24]}, data_fc);
                        endcase
                    end else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, bf_base_addr, bf_base_addr, 1'b0); end
                        else if ({1'b0, bf_byte_idx} + 4'd1 >= bf_byte_cnt) st <= ST_FETCH;
                        else bf_byte_idx <= bf_byte_idx + 3'd1;
                    end
                end

                // -------------------------------------------------------------
                // CAS / CAS2 / CHK2 / CMP2
                // -------------------------------------------------------------
                ST_CAS_EXT: begin
                    if (ex_cls == IC_CAS2) begin
                        ea_addr   <= rf_rdata_a;
                        cas_addr2 <= rf_rdata_b;
                    end
                    st <= ST_CAS_RD;
                end

                ST_CAS_RD: begin
                    if (!biu_busy && !biu_done) begin
                        src_val <= rf_rdata_a;
                        dst_val <= rf_rdata_b;
                        start_biu(1'b0, ea_addr, ex_sz, 32'd0, data_fc);
                    end else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, 1'b1); end
                        else begin
                            cas_old1 <= biu_rdata;
                            st       <= (ex_cls == IC_CAS2) ? ST_CAS2_RD2 : ST_CAS_CMP;
                        end
                    end
                end

                ST_CAS2_RD2: begin
                    if (!biu_busy && !biu_done) begin
                        src_val <= rf_rdata_a;
                        dst_val <= rf_rdata_b;
                        tmp_val <= rf_rdata_c;
                        start_biu(1'b0, cas_addr2, ex_sz, 32'd0, data_fc);
                    end else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, cas_addr2, cas_addr2, 1'b1); end
                        else begin
                            cas_old2 <= biu_rdata;
                            st       <= ST_CAS_CMP;
                        end
                    end
                end

                ST_CAS_CMP: begin
                    if (ex_cls == IC_CAS2) begin
                        if (mask_val(cas_old1, ex_sz) == mask_val(src_val, ex_sz) &&
                            mask_val(cas_old2, ex_sz) == mask_val(dst_val, ex_sz)) begin
                            sr[2] <= 1'b1; sr[3] <= 1'b0; sr[1] <= 1'b0; sr[0] <= 1'b0;
                            wr_data <= tmp_val;
                            st      <= ST_CAS_WR;
                        end else begin
                            sr[2] <= 1'b0; sr[3] <= 1'b0; sr[1] <= 1'b0; sr[0] <= 1'b0;
                            write_reg_sz({1'b0, ext_w[2:0]}, ex_sz, cas_old1, src_val);
                            wb2_idx  <= {1'b0, ext_w2[2:0]};
                            wb2_data <= merge_sz(dst_val, ex_sz, cas_old2);
                            st       <= ST_WB2;
                        end
                    end else begin
                        scr_val = mask_val(src_val, ex_sz) - mask_val(cas_old1, ex_sz);
                        sr[3] <= (ex_sz == 2'b00) ? scr_val[7] : (ex_sz == 2'b01) ? scr_val[15] : scr_val[31];
                        sr[2] <= (mask_val(cas_old1, ex_sz) == mask_val(src_val, ex_sz));
                        sr[1] <= 1'b0; sr[0] <= 1'b0;
                        if (mask_val(cas_old1, ex_sz) == mask_val(src_val, ex_sz)) begin
                            wr_data <= dst_val;
                            st      <= ST_CAS_WR;
                        end else begin
                            wb2_idx  <= {1'b0, ext_w[2:0]};
                            wb2_data <= merge_sz(src_val, ex_sz, cas_old1);
                            st       <= ST_WB2;
                        end
                    end
                end

                ST_CAS_WR: begin
                    if (!biu_busy && !biu_done) start_biu(1'b1, ea_addr, ex_sz, wr_data, data_fc);
                    else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, 1'b0); end
                        else if (ex_cls == IC_CAS2) begin
                            wr_data <= rf_rdata_b;
                            st      <= ST_CAS2_WR2;
                        end else st <= ST_FETCH;
                    end
                end

                ST_CAS2_WR2: begin
                    if (!biu_busy && !biu_done) start_biu(1'b1, cas_addr2, ex_sz, wr_data, data_fc);
                    else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, cas_addr2, cas_addr2, 1'b0); end
                        else st <= ST_FETCH;
                    end
                end

                ST_CHK2_EXT: begin
                    if (!biu_busy && !biu_done) begin
                        src_val <= rf_rdata_a;
                        start_biu(1'b0, ea_addr, ex_sz, 32'd0, data_fc);
                    end else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, 1'b1); end
                        else begin
                            chk_lo <= biu_rdata;
                            st     <= ST_CHK2_HI;
                        end
                    end
                end

                ST_CHK2_HI: begin
                    if (!biu_busy && !biu_done) start_biu(1'b0, ea_addr + sz_bytes(ex_sz), ex_sz, 32'd0, data_fc);
                    else if (biu_done) begin
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, 1'b1); end
                        else begin
                            chk_s_v = ext_w[15] ? src_val : sext_val(src_val, ex_sz);
                            chk_s_l = sext_val(chk_lo, ex_sz);
                            chk_s_h = sext_val(biu_rdata, ex_sz);
                            bf_out_of_range = ($signed(chk_s_v) < $signed(chk_s_l)) || ($signed(chk_s_v) > $signed(chk_s_h));
                            sr[2] <= (chk_s_v == chk_s_l) || (chk_s_v == chk_s_h);
                            sr[0] <= bf_out_of_range;
                            if (ext_w[11] && bf_out_of_range) begin
                                trap_throw <= 1'b0;
                                raise_trap(8'd6, 4'd2, pc, inst_pc, inst_pc, 1'b1);
                            end else st <= ST_FETCH;
                        end
                    end
                end

                // -------------------------------------------------------------
                // MOVEC / MOVES
                // -------------------------------------------------------------
                ST_MOVEC_EX: begin
                    movec_bad      = 1'b0;
                    do_movec_flush = 1'b0;
                    movec_rd       = 32'd0;
                    if (ir[0] == 1'b0) begin
                        // Rc -> Rn
                        case (ext_w[11:0])
                            12'h000: movec_rd = {29'd0, sfc};
                            12'h001: movec_rd = {29'd0, dfc};
                            12'h002: movec_rd = {cacr_de, 15'd0, cacr_ie, 15'd0};
                            12'h003: movec_rd = {16'd0, tc_040};
                            12'h004: movec_rd = itt0_040;
                            12'h005: movec_rd = itt1_040;
                            12'h006: movec_rd = dtt0_040;
                            12'h007: movec_rd = dtt1_040;
                            12'h800: movec_rd = usp;
                            12'h801: movec_rd = vbr;
                            12'h803: movec_rd = msp;
                            12'h804: movec_rd = isp;
                            12'h805: movec_rd = mmusr_040;
                            12'h806: movec_rd = urp_040;
                            12'h807: movec_rd = srp_040;
                            default: movec_bad = 1'b1; // includes CAAR 0x802!
                        endcase
                        if (movec_bad) begin
                            trap_throw <= 1'b0;
                            raise_trap(8'd4, 4'd0, pc, inst_pc, inst_pc, 1'b1);
                        end else begin
                            wb2_idx  <= ext_w[15:12];
                            wb2_data <= movec_rd;
                            st       <= ST_WB2;
                        end
                    end else begin
                        // Rn -> Rc
                        c_val = rf_rdata_a;
                        case (ext_w[11:0])
                            12'h000: sfc       <= c_val[2:0];
                            12'h001: dfc       <= c_val[2:0];
                            12'h002: begin cacr_de <= c_val[31]; cacr_ie <= c_val[15]; do_movec_flush = 1'b1; end
                            12'h003: begin tc_040  <= {c_val[15:14], 14'd0}; do_movec_flush = 1'b1; end
                            12'h004: begin itt0_040 <= c_val; do_movec_flush = 1'b1; end
                            12'h005: begin itt1_040 <= c_val; do_movec_flush = 1'b1; end
                            12'h006: begin dtt0_040 <= c_val; do_movec_flush = 1'b1; end
                            12'h007: begin dtt1_040 <= c_val; do_movec_flush = 1'b1; end
                            12'h800: usp       <= c_val;
                            12'h801: vbr       <= c_val;
                            12'h803: msp       <= c_val;
                            12'h804: isp       <= c_val;
                            12'h805: mmusr_040 <= c_val;
                            12'h806: begin urp_040 <= {c_val[31:9], 9'd0}; do_movec_flush = 1'b1; end
                            12'h807: begin srp_040 <= {c_val[31:9], 9'd0}; do_movec_flush = 1'b1; end
                            default: movec_bad = 1'b1;
                        endcase
                        if (movec_bad) begin
                            trap_throw <= 1'b0;
                            raise_trap(8'd4, 4'd0, pc, inst_pc, inst_pc, 1'b1);
                        end else begin
                            if (do_movec_flush) flush_ifq(pc);
                            st <= ST_FETCH;
                        end
                    end
                end

                ST_MOVES_EXT: begin
                    if (!biu_busy && !biu_done) begin
                        if (ext_w[11])
                            start_biu(1'b1, ea_addr, ex_sz, rf_rdata_a, dfc);
                        else
                            start_biu(1'b0, ea_addr, ex_sz, 32'd0, sfc);
                    end else if (biu_done) begin
                        use_ea_fc <= 1'b0;
                        if (biu_err) begin trap_throw <= 1'b0; raise_trap(8'd2, 4'd7, pc, ea_addr, ea_addr, ~ext_w[11]); end
                        else begin
                            if (!ext_w[11]) begin
                                wb2_idx  <= ext_w[15:12];
                                wb2_data <= merge_sz(rf_rdata_a, ex_sz, biu_rdata);
                                st       <= ST_WB2;
                            end else st <= ST_FETCH;
                        end
                    end
                end

                ST_MOVES_EX: st <= ST_FETCH;

                // -------------------------------------------------------------
                // MC68040 Exception Engine (Format $0, $1 MSP throwaway, $2, $7)
                // -------------------------------------------------------------
                ST_TRAP_PREP: begin
                    if (trap_throw) begin
                        new_sp = msp - 32'd8;
                        msp <= new_sp;
                        ea_addr <= new_sp;
                        st <= ST_TRAP_SR;
                    end else begin
                        if (!sr_s) begin
                            sr[13] <= 1'b1;
                            if (sr_m && trap_vec >= 8'd25 && trap_vec <= 8'd31) sr[12] <= 1'b0;
                        end
                        sr[15] <= 1'b0; // clear T1
                        if (trap_vec >= 8'd25 && trap_vec <= 8'd31)
                            sr[10:8] <= trap_vec[2:0];
                        // Pick destination SP cleanly (if entering S from U, use ISP or MSP)
                        c_val = (!sr_s) ? (sr_m ? msp : isp) : cur_sp;
                        if (trap_fmt == 4'd7)      new_sp = c_val - 32'd60;
                        else if (trap_fmt == 4'd2) new_sp = c_val - 32'd12;
                        else                       new_sp = c_val - 32'd8;
                        if (!sr_s) begin
                            if (sr_m && !(trap_vec >= 8'd25 && trap_vec <= 8'd31)) msp <= new_sp;
                            else isp <= new_sp;
                        end else if (sr_m) msp <= new_sp;
                        else               isp <= new_sp;
                        ea_addr <= new_sp;
                        st <= ST_TRAP_SR;
                    end
                end

                ST_TRAP_SR: begin
                    if (!biu_busy && !biu_done) start_biu(1'b1, ea_addr, 2'b01, {16'd0, trap_sr}, 3'b101);
                    else if (biu_done) st <= ST_TRAP_PC;
                end

                ST_TRAP_PC: begin
                    if (!biu_busy && !biu_done) start_biu(1'b1, ea_addr + 32'd2, 2'b10, trap_pc, 3'b101);
                    else if (biu_done) st <= ST_TRAP_FMT;
                end

                ST_TRAP_FMT: begin
                    if (!biu_busy && !biu_done)
                        start_biu(1'b1, ea_addr + 32'd6, 2'b01, {16'd0, (trap_throw ? 4'h1 : trap_fmt), 2'b00, trap_vec, 2'b00}, 3'b101);
                    else if (biu_done) begin
                        if (trap_throw) begin
                            trap_throw <= 1'b0;
                            sr[12]     <= 1'b0; // M=0 -> switch to ISP
                            st         <= ST_TRAP_PREP;
                        end else if (trap_fmt == 4'd2 || trap_fmt == 4'd7) begin
                            trap_pad <= 5'd0;
                            st       <= ST_TRAP_EXTRA;
                        end else st <= ST_TRAP_VEC;
                    end
                end

                ST_TRAP_EXTRA: begin
                    if (!biu_busy && !biu_done) begin
                        if (trap_fmt == 4'd2)
                            start_biu(1'b1, ea_addr + 32'd8, 2'b10, trap_ea, 3'b101);
                        else begin
                            // Format $7 (60 B): +8=EA, +12=SSW, +16=0, +20=FA, +24..56=0
                            case (trap_pad)
                                5'd0:    start_biu(1'b1, ea_addr + 32'd8,  2'b10, trap_ea, 3'b101);
                                5'd1:    start_biu(1'b1, ea_addr + 32'd12, 2'b10, {7'd0, trap_berr_rw, 24'h050000}, 3'b101);
                                5'd3:    start_biu(1'b1, ea_addr + 32'd20, 2'b10, trap_fa, 3'b101);
                                default: start_biu(1'b1, ea_addr + 32'd8 + {25'd0, trap_pad, 2'b00}, 2'b10, 32'd0, 3'b101);
                            endcase
                        end
                    end else if (biu_done) begin
                        if (trap_fmt == 4'd2 || trap_pad == 5'd12) st <= ST_TRAP_VEC;
                        else trap_pad <= trap_pad + 5'd1;
                    end
                end

                ST_TRAP_VEC: begin
                    if (!biu_busy && !biu_done)
                        start_biu(1'b0, vbr + {22'd0, trap_vec, 2'b00}, 2'b10, 32'd0, 3'b101);
                    else if (biu_done) begin
                        flush_ifq(biu_rdata);
                        st <= ST_FETCH;
                    end
                end

                // -------------------------------------------------------------
                // Hardware MC68040 FPU Coprocessor Execution (mac_fpu68040)
                // -------------------------------------------------------------
                ST_FPU_EXEC: begin
                    if (fpu_reg_we)
                        write_reg(fpu_reg_widx, fpu_reg_wdata);

                    if (fpu_done) begin
                        fpu_active       <= 1'b0;
                        fpu_bus_inflight <= 1'b0;
                        if (fpu_trap_en) begin
                            trap_throw <= 1'b0;
                            raise_trap(fpu_trap_vec, fpu_trap_fmt2 ? 4'd2 : 4'd0, fpu_next_pc, fpu_trap_ea, fpu_trap_ea, 1'b1);
                        end else begin
                            flush_ifq(fpu_next_pc);
                            st <= ST_FETCH;
                        end
                    end else if (biu_done && fpu_bus_inflight) begin
                        fpu_bus_inflight <= 1'b0;
                        fpu_bus_ack_r    <= 1'b1;
                        fpu_berr_out     <= biu_err;
                        fpu_data_out     <= fpu_bus_is_byte ? {biu_rdata[7:0], biu_rdata[7:0]} : biu_rdata[15:0];
                    end else if (fpu_busstate != 2'b01) begin
                        if (!fpu_bus_inflight && !fpu_bus_ack_r && !fpu_bus_cool && !biu_busy && !biu_done) begin
                            f_fc = (fpu_busstate == 2'b00) ? code_fc : data_fc;
                            if (!fpu_bus_nuds && !fpu_bus_nlds) begin
                                f_sz   = 2'b01;
                                f_addr = {fpu_bus_addr[31:1], 1'b0};
                                f_wd   = {16'd0, fpu_bus_wdata};
                                fpu_bus_is_byte <= 1'b0;
                            end else if (!fpu_bus_nuds) begin
                                f_sz   = 2'b00;
                                f_addr = {fpu_bus_addr[31:1], 1'b0};
                                f_wd   = {24'd0, fpu_bus_wdata[15:8]};
                                fpu_bus_is_byte <= 1'b1;
                            end else begin
                                f_sz   = 2'b00;
                                f_addr = {fpu_bus_addr[31:1], 1'b1};
                                f_wd   = {24'd0, fpu_bus_wdata[7:0]};
                                fpu_bus_is_byte <= 1'b1;
                            end
                            start_biu(fpu_busstate == 2'b11, f_addr, f_sz, f_wd, f_fc);
                            fpu_bus_inflight <= 1'b1;
                        end
                    end
                end

                ST_WB2: begin
                    write_reg(wb2_idx, wb2_data);
                    st <= ST_FETCH;
                end

                default: st <= ST_FETCH;
            endcase

            // -----------------------------------------------------------------
            // Shared Single Register File Write Port (infers RAM32M!)
            // -----------------------------------------------------------------
            if (rf_we1) begin
                if (rf_widx1 == 4'd15) begin
                    if (!sr_s)     usp <= rf_wdata1;
                    else if (sr_m) msp <= rf_wdata1;
                    else           isp <= rf_wdata1;
                end else begin
                    regs[rf_widx1] <= rf_wdata1;
                end
            end

            // -----------------------------------------------------------------
            // Shared Trap Launcher (1 mux block for entire core)
            // -----------------------------------------------------------------
            if (trap_cmd_go) begin
                trap_vec     <= trap_cmd_vec;
                trap_fmt     <= trap_cmd_fmt;
                trap_sr      <= sr;
                trap_pc      <= trap_cmd_pc;
                trap_ea      <= trap_cmd_ea;
                trap_fa      <= trap_cmd_fa;
                trap_berr_rw <= trap_cmd_rw;
                trap_pad     <= 5'd0;
                trace_pend   <= 1'b0;
                in_stop      <= 1'b0;
                fpu_active   <= 1'b0;
                use_ea_fc    <= 1'b0;
                st           <= ST_TRAP_PREP;
            end

            // -----------------------------------------------------------------
            // Shared BIU / IFETCH Launcher (1 aligner + strobe mux for entire core)
            // -----------------------------------------------------------------
            if (biu_cmd_go) begin
                biu_c_off   = biu_cmd_addr[1:0];
                biu_c_len   = (biu_cmd_sz == 2'b00) ? 3'd1 : (biu_cmd_sz == 2'b01) ? 3'd2 : 3'd4;
                biu_c_split = ({1'b0, biu_c_off} + biu_c_len) > 3'd4;
                biu_c_strb  = 4'd0;
                biu_c_wd    = 32'd0;
                if (biu_cmd_sz == 2'b00) begin
                    case (biu_c_off)
                        2'd0: begin biu_c_strb = 4'b1000; biu_c_wd = {biu_cmd_wd[7:0], 24'd0}; end
                        2'd1: begin biu_c_strb = 4'b0100; biu_c_wd = {8'd0, biu_cmd_wd[7:0], 16'd0}; end
                        2'd2: begin biu_c_strb = 4'b0010; biu_c_wd = {16'd0, biu_cmd_wd[7:0], 8'd0}; end
                        2'd3: begin biu_c_strb = 4'b0001; biu_c_wd = {24'd0, biu_cmd_wd[7:0]}; end
                    endcase
                end else if (biu_cmd_sz == 2'b01) begin
                    case (biu_c_off)
                        2'd0: begin biu_c_strb = 4'b1100; biu_c_wd = {biu_cmd_wd[15:0], 16'd0}; end
                        2'd1: begin biu_c_strb = 4'b0110; biu_c_wd = {8'd0, biu_cmd_wd[15:0], 8'd0}; end
                        2'd2: begin biu_c_strb = 4'b0011; biu_c_wd = {16'd0, biu_cmd_wd[15:0]}; end
                        2'd3: begin biu_c_strb = 4'b0001; biu_c_wd = {24'd0, biu_cmd_wd[15:8]}; end
                    endcase
                end else begin
                    case (biu_c_off)
                        2'd0: begin biu_c_strb = 4'b1111; biu_c_wd = biu_cmd_wd; end
                        2'd1: begin biu_c_strb = 4'b0111; biu_c_wd = {8'd0, biu_cmd_wd[31:8]}; end
                        2'd2: begin biu_c_strb = 4'b0011; biu_c_wd = {16'd0, biu_cmd_wd[31:16]}; end
                        2'd3: begin biu_c_strb = 4'b0001; biu_c_wd = {24'd0, biu_cmd_wd[31:24]}; end
                    endcase
                end
                bus_req        <= 1'b1;
                bus_write      <= biu_cmd_wr;
                bus_addr       <= {biu_cmd_addr[31:2], 2'b00};
                bus_size       <= biu_cmd_sz;
                bus_strb       <= biu_c_strb;
                bus_wdata      <= biu_c_wd;
                bus_fc         <= biu_cmd_fc;
                biu_busy       <= 1'b1;
                biu_is_ifetch  <= 1'b0;
                biu_discard    <= 1'b0;
                biu_split      <= biu_c_split;
                biu_orig_off   <= biu_c_off;
                biu_orig_sz    <= biu_cmd_sz;
                biu_orig_addr  <= biu_cmd_addr;
                biu_orig_wdata <= biu_cmd_wd;
            end else if (ifetch_cmd_go) begin
                bus_req         <= 1'b1;
                bus_write       <= 1'b0;
                bus_addr        <= {fetch_pc[31:2], 2'b00};
                bus_size        <= 2'b10;
                bus_strb        <= fetch_pc[1] ? 4'b0011 : 4'b1111;
                bus_fc          <= code_fc;
                biu_busy        <= 1'b1;
                biu_is_ifetch   <= 1'b1;
                biu_discard     <= 1'b0;
                biu_split       <= 1'b0;
                fetch_in_flight <= 1'b1;
                fetch_odd_word  <= fetch_pc[1];
            end
        end
    end

endmodule
