// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Clean-Room MC68040 Instruction Decoder (ID stage)
// Classifies the 16-bit opcode into instruction class, size, ALU/MD/BF op, and privilege.

`timescale 1ns / 1ps

module m68040_decode (
    input  wire [15:0] op,
    input  wire        sv_mode,
    input  wire        pmmu_stub_en,
    input  wire        hw_fpu_en,

    output reg  [5:0]  cls,
    output reg  [1:0]  size,      // 00=.B, 01=.W, 10=.L
    output reg  [4:0]  alu_op,
    output reg  [2:0]  md_op,
    output reg  [1:0]  sub_op,
    output reg         priv_fault,
    output reg         is_line_a,
    output reg         is_line_f
);

    // Instruction Classes
    localparam [5:0]
        IC_ILLEGAL  = 6'd0,
        IC_MOVE     = 6'd1,
        IC_MOVEQ    = 6'd2,
        IC_LEA      = 6'd3,
        IC_PEA      = 6'd4,
        IC_EXG      = 6'd5,
        IC_SWAP     = 6'd6,
        IC_EXT      = 6'd7,
        IC_LINK_W   = 6'd8,
        IC_LINK_L   = 6'd9,
        IC_UNLK     = 6'd10,
        IC_MOVEM    = 6'd11,
        IC_MOVEP    = 6'd12,
        IC_MOVE16   = 6'd13,
        IC_ALU_IMM  = 6'd14, // ORI/ANDI/SUBI/ADDI/EORI/CMPI
        IC_ALU_EA   = 6'd15, // OR/AND/EOR/ADD/SUB/CMP/CMPA/ADDA/SUBA
        IC_ALU_Q    = 6'd16, // ADDQ/SUBQ
        IC_ALU_X    = 6'd17, // ADDX/SUBX
        IC_UNARY    = 6'd18, // CLR/NEG/NEGX/NOT/TST
        IC_SHIFT    = 6'd19, // ASL/ASR/LSL/LSR/ROL/ROR/ROXL/ROXR
        IC_BIT      = 6'd20, // BTST/BCHG/BCLR/BSET
        IC_BF       = 6'd21, // BFTST..BFINS
        IC_BCD      = 6'd22, // ABCD/SBCD/NBCD
        IC_PACK     = 6'd23, // PACK/UNPK
        IC_MUL_W    = 6'd24, // MULU.W/MULS.W
        IC_DIV_W    = 6'd25, // DIVU.W/DIVS.W
        IC_MULDIV_L = 6'd26, // MULU.L/MULS.L/DIVU.L/DIVS.L
        IC_TAS      = 6'd27,
        IC_CAS      = 6'd28,
        IC_CAS2     = 6'd29,
        IC_CHK      = 6'd30,
        IC_CHK2     = 6'd31, // CHK2/CMP2
        IC_BCC      = 6'd32, // BRA/BSR/Bcc
        IC_DBCC     = 6'd33,
        IC_SCC      = 6'd34,
        IC_JMP      = 6'd35,
        IC_JSR      = 6'd36,
        IC_RTS      = 6'd37,
        IC_RTR      = 6'd38,
        IC_RTD      = 6'd39,
        IC_RTE      = 6'd40,
        IC_NOP      = 6'd41,
        IC_RESET    = 6'd42,
        IC_STOP     = 6'd43,
        IC_TRAP     = 6'd44,
        IC_TRAPV    = 6'd45,
        IC_TRAPCC   = 6'd46,
        IC_BKPT     = 6'd47,
        IC_SR_CCR   = 6'd48, // MOVE from/to SR/CCR, ORI/ANDI/EORI to SR/CCR
        IC_MOVE_USP = 6'd49,
        IC_MOVEC    = 6'd50,
        IC_MOVES    = 6'd51,
        IC_C040_C   = 6'd52, // CINV*/CPUSH*
        IC_C040_M   = 6'd53, // PFLUSH*/PTEST*
        IC_PMMU_STUB= 6'd54, // legacy 0xF000..0xF03F
        IC_FPU      = 6'd55, // 0xF200..0xF3FF
        IC_CMPM     = 6'd56;

    // ALU Ops (matching m68040_alu.v)
    localparam [4:0]
        ALU_PASS  = 5'd0,  ALU_ADD   = 5'd1,  ALU_ADDX  = 5'd2,
        ALU_SUB   = 5'd3,  ALU_SUBX  = 5'd4,  ALU_CMP   = 5'd5,
        ALU_NEG   = 5'd6,  ALU_NEGX  = 5'd7,  ALU_NOT   = 5'd8,
        ALU_AND   = 5'd9,  ALU_OR    = 5'd10, ALU_EOR   = 5'd11,
        ALU_EXT_W = 5'd12, ALU_EXT_L = 5'd13, ALU_EXTB  = 5'd14,
        ALU_SWAP  = 5'd15, ALU_ASL   = 5'd16, ALU_ASR   = 5'd17,
        ALU_LSL   = 5'd18, ALU_LSR   = 5'd19, ALU_ROL   = 5'd20,
        ALU_ROR   = 5'd21, ALU_ROXL  = 5'd22, ALU_ROXR  = 5'd23,
        ALU_ABCD  = 5'd24, ALU_SBCD  = 5'd25, ALU_NBCD  = 5'd26,
        ALU_PACK  = 5'd27, ALU_UNPK  = 5'd28, ALU_BIT   = 5'd29,
        ALU_TAS   = 5'd30;

    wire [3:0] grp  = op[15:12];
    wire [2:0] mode = op[5:3];
    wire [2:0] reg_ = op[2:0];

    always @(*) begin
        cls        = IC_ILLEGAL;
        size       = op[7:6];
        alu_op     = ALU_PASS;
        md_op      = 3'd0;
        sub_op     = 2'd0;
        priv_fault = 1'b0;
        is_line_a  = 1'b0;
        is_line_f  = 1'b0;

        case (grp)
            4'h0: begin
                if (op[8] == 1'b1) begin
                    if (mode == 3'b001) begin
                        cls  = IC_MOVEP;
                        size = op[6] ? 2'b10 : 2'b01;
                    end else begin
                        cls    = IC_BIT;
                        alu_op = ALU_BIT;
                        sub_op = op[7:6];
                        size   = (mode == 3'b000) ? 2'b10 : 2'b00;
                    end
                end else begin
                    case (op[11:9])
                        3'b000: begin // ORI / ORI to CCR/SR
                            if (op[7:0] == 8'h3C) begin cls = IC_SR_CCR; sub_op = 2'd0; alu_op = ALU_OR; size = 2'b00; end
                            else if (op[7:0] == 8'h7C) begin cls = IC_SR_CCR; sub_op = 2'd1; alu_op = ALU_OR; size = 2'b01; priv_fault = !sv_mode; end
                            else if (op[7:6] != 2'b11) begin cls = IC_ALU_IMM; alu_op = ALU_OR; end
                            else begin cls = IC_CHK2; size = 2'b00; end
                        end
                        3'b001: begin // ANDI / ANDI to CCR/SR / CHK2.W
                            if (op[7:0] == 8'h3C) begin cls = IC_SR_CCR; sub_op = 2'd0; alu_op = ALU_AND; size = 2'b00; end
                            else if (op[7:0] == 8'h7C) begin cls = IC_SR_CCR; sub_op = 2'd1; alu_op = ALU_AND; size = 2'b01; priv_fault = !sv_mode; end
                            else if (op[7:6] != 2'b11) begin cls = IC_ALU_IMM; alu_op = ALU_AND; end
                            else begin cls = IC_CHK2; size = 2'b01; end
                        end
                        3'b010: begin // SUBI / CHK2.L
                            if (op[7:6] != 2'b11) begin cls = IC_ALU_IMM; alu_op = ALU_SUB; end
                            else begin cls = IC_CHK2; size = 2'b10; end
                        end
                        3'b011: begin // ADDI
                            if (op[7:6] != 2'b11) begin cls = IC_ALU_IMM; alu_op = ALU_ADD; end
                        end
                        3'b100: begin // Static bit ops (BTST/BCHG/BCLR/BSET #imm)
                            cls    = IC_BIT;
                            alu_op = ALU_BIT;
                            sub_op = op[7:6];
                            size   = (mode == 3'b000) ? 2'b10 : 2'b00;
                        end
                        3'b101: begin // EORI / EORI to CCR/SR / CAS.B
                            if (op[7:0] == 8'h3C) begin cls = IC_SR_CCR; sub_op = 2'd0; alu_op = ALU_EOR; size = 2'b00; end
                            else if (op[7:0] == 8'h7C) begin cls = IC_SR_CCR; sub_op = 2'd1; alu_op = ALU_EOR; size = 2'b01; priv_fault = !sv_mode; end
                            else if (op[7:6] != 2'b11) begin cls = IC_ALU_IMM; alu_op = ALU_EOR; end
                            else begin cls = IC_CAS; size = 2'b00; end
                        end
                        3'b110: begin // CMPI / CAS.W / CAS2.W
                            if (op[7:6] != 2'b11) begin cls = IC_ALU_IMM; alu_op = ALU_CMP; end
                            else if (op[5:0] == 6'b111100) begin cls = IC_CAS2; size = 2'b01; end
                            else begin cls = IC_CAS; size = 2'b01; end
                        end
                        3'b111: begin // MOVES / CAS.L / CAS2.L
                            if (op[7:6] == 2'b11) begin
                                if (op[5:0] == 6'b111100) begin cls = IC_CAS2; size = 2'b10; end
                                else begin cls = IC_CAS; size = 2'b10; end
                            end else begin
                                cls        = IC_MOVES;
                                priv_fault = !sv_mode;
                            end
                        end
                    endcase
                end
            end

            4'h1: begin cls = IC_MOVE; size = 2'b00; end // MOVE.B
            4'h2: begin cls = IC_MOVE; size = 2'b10; end // MOVE.L / MOVEA.L
            4'h3: begin cls = IC_MOVE; size = 2'b01; end // MOVE.W / MOVEA.W

            4'h4: begin
                if (op[8] == 1'b1) begin
                    if (op[8:6] == 3'b100) begin cls = IC_CHK; size = 2'b10; end
                    else if (op[8:6] == 3'b110) begin cls = IC_CHK; size = 2'b01; end
                    else if (op[8:6] == 3'b111) begin cls = IC_LEA; size = 2'b10; end
                    else if (op[15:3] == 13'b0100100111000) begin cls = IC_EXT; alu_op = ALU_EXTB; size = 2'b10; end
                    else begin cls = IC_ILLEGAL; end
                end else begin
                    case (op[11:8])
                        4'h0: begin
                            if (op[7:6] == 2'b11) begin cls = IC_SR_CCR; sub_op = 2'd2; size = 2'b01; priv_fault = !sv_mode; end // MOVE from SR
                            else begin cls = IC_UNARY; alu_op = ALU_NEGX; end
                        end
                        4'h2: begin
                            if (op[7:6] == 2'b11) begin cls = IC_SR_CCR; sub_op = 2'd2; size = 2'b00; end // MOVE from CCR
                            else begin cls = IC_UNARY; alu_op = ALU_PASS; end // CLR (src=0)
                        end
                        4'h4: begin
                            if (op[7:6] == 2'b11) begin cls = IC_SR_CCR; sub_op = 2'd3; size = 2'b00; end // MOVE to CCR
                            else begin cls = IC_UNARY; alu_op = ALU_NEG; end
                        end
                        4'h6: begin
                            if (op[7:6] == 2'b11) begin cls = IC_SR_CCR; sub_op = 2'd3; size = 2'b01; priv_fault = !sv_mode; end // MOVE to SR
                            else begin cls = IC_UNARY; alu_op = ALU_NOT; end
                        end
                        4'h8: begin
                            if (op[7:6] == 2'b00) begin
                                if (mode == 3'b001) begin cls = IC_LINK_L; size = 2'b10; end // 0x4808..480F
                                else begin cls = IC_BCD; alu_op = ALU_NBCD; size = 2'b00; end
                            end else if (op[7:6] == 2'b01) begin
                                if (mode == 3'b000) begin cls = IC_SWAP; alu_op = ALU_SWAP; size = 2'b10; end
                                else if (mode == 3'b001) begin cls = IC_BKPT; end
                                else begin cls = IC_PEA; size = 2'b10; end
                            end else begin
                                // 0x4880..48FF: EXT.W/EXT.L (reg) or MOVEM reg->mem
                                if (mode == 3'b000) begin
                                    cls    = IC_EXT;
                                    alu_op = op[6] ? ALU_EXT_L : ALU_EXT_W;
                                    size   = op[6] ? 2'b10 : 2'b01;
                                end else begin
                                    cls    = IC_MOVEM;
                                    sub_op = 2'd0; // reg->mem
                                    size   = op[6] ? 2'b10 : 2'b01;
                                end
                            end
                        end
                        4'hA: begin
                            if (op == 16'h4AFC) cls = IC_ILLEGAL;
                            else if (op[7:6] == 2'b11) begin cls = IC_TAS; alu_op = ALU_TAS; size = 2'b00; end
                            else begin cls = IC_UNARY; alu_op = ALU_CMP; sub_op = 2'd1; end // TST
                        end
                        4'hC: begin
                            if (op[7:6] == 2'b00) begin
                                cls = IC_MULDIV_L; sub_op = 2'd0; size = 2'b10; // MULU.L / MULS.L
                            end else if (op[7:6] == 2'b01) begin
                                cls = IC_MULDIV_L; sub_op = 2'd1; size = 2'b10; // DIVU.L / DIVS.L
                            end else begin
                                cls    = IC_MOVEM;
                                sub_op = 2'd1; // mem->reg
                                size   = op[6] ? 2'b10 : 2'b01;
                            end
                        end
                        4'hE: begin
                            if (op[7:4] == 4'h4) begin cls = IC_TRAP; end
                            else if (op[7:3] == 5'b01010) begin cls = IC_LINK_W; size = 2'b10; end
                            else if (op[7:3] == 5'b01011) begin cls = IC_UNLK; size = 2'b10; end
                            else if (op[7:4] == 4'h6) begin cls = IC_MOVE_USP; size = 2'b10; priv_fault = !sv_mode; end
                            else if (op == 16'h4E70) begin cls = IC_RESET; priv_fault = !sv_mode; end
                            else if (op == 16'h4E71) begin cls = IC_NOP; end
                            else if (op == 16'h4E72) begin cls = IC_STOP; priv_fault = !sv_mode; end
                            else if (op == 16'h4E73) begin cls = IC_RTE; priv_fault = !sv_mode; end
                            else if (op == 16'h4E74) begin cls = IC_RTD; end
                            else if (op == 16'h4E75) begin cls = IC_RTS; end
                            else if (op == 16'h4E76) begin cls = IC_TRAPV; end
                            else if (op == 16'h4E77) begin cls = IC_RTR; end
                            else if (op == 16'h4E7A || op == 16'h4E7B) begin cls = IC_MOVEC; priv_fault = !sv_mode; end
                            else if (op[7:6] == 2'b10) begin cls = IC_JSR; size = 2'b10; end
                            else if (op[7:6] == 2'b11) begin cls = IC_JMP; size = 2'b10; end
                        end
                        default: ;
                    endcase
                end
                // Catch EXTB.L (0x49C0..49C7) explicitly
                if (op[15:3] == 13'b0100100111000) begin
                    cls    = IC_EXT;
                    alu_op = ALU_EXTB;
                    size   = 2'b10;
                    priv_fault = 1'b0;
                end
            end

            4'h5: begin
                if (op[7:6] == 2'b11) begin
                    if (mode == 3'b001) begin cls = IC_DBCC; size = 2'b01; end
                    else if (mode == 3'b111 && (reg_ == 3'd2 || reg_ == 3'd3 || reg_ == 3'd4)) begin cls = IC_TRAPCC; end
                    else begin cls = IC_SCC; size = 2'b00; end
                end else begin
                    cls    = IC_ALU_Q;
                    alu_op = op[8] ? ALU_SUB : ALU_ADD;
                end
            end

            4'h6: begin cls = IC_BCC; end // BRA / BSR / Bcc

            4'h7: begin
                if (op[8] == 1'b0) begin cls = IC_MOVEQ; size = 2'b10; end
            end

            4'h8: begin
                if (op[7:6] == 2'b11) begin
                    cls   = IC_DIV_W;
                    md_op = op[8] ? 3'd5 : 3'd4;
                    size  = 2'b01;
                end else if (op[8:6] == 3'b100 && mode == 3'b000) begin
                    cls = IC_BCD; alu_op = ALU_SBCD; size = 2'b00; sub_op = 2'd0;
                end else if (op[8:6] == 3'b100 && mode == 3'b001) begin
                    cls = IC_BCD; alu_op = ALU_SBCD; size = 2'b00; sub_op = 2'd1;
                end else if (op[8:6] == 3'b101 && (mode == 3'b000 || mode == 3'b001)) begin
                    cls = IC_PACK; alu_op = ALU_PACK; size = 2'b00; sub_op = {1'b0, op[3]};
                end else if (op[8:6] == 3'b110 && (mode == 3'b000 || mode == 3'b001)) begin
                    cls = IC_PACK; alu_op = ALU_UNPK; size = 2'b01; sub_op = {1'b0, op[3]};
                end else begin
                    cls    = IC_ALU_EA;
                    alu_op = ALU_OR;
                    sub_op = {1'b0, op[8]}; // 0=ea->Dn, 1=Dn->ea
                end
            end

            4'h9: begin
                if (op[7:6] == 2'b11) begin
                    cls    = IC_ALU_EA;
                    alu_op = ALU_SUB;
                    sub_op = 2'd2; // SUBA
                    size   = op[8] ? 2'b10 : 2'b01;
                end else if (op[8] && (mode == 3'b000 || mode == 3'b001)) begin
                    cls    = IC_ALU_X;
                    alu_op = ALU_SUBX;
                    sub_op = {1'b0, op[3]};
                end else begin
                    cls    = IC_ALU_EA;
                    alu_op = ALU_SUB;
                    sub_op = {1'b0, op[8]};
                end
            end

            4'hA: begin is_line_a = 1'b1; cls = IC_ILLEGAL; end

            4'hB: begin
                if (op[7:6] == 2'b11) begin
                    cls    = IC_ALU_EA;
                    alu_op = ALU_CMP;
                    sub_op = 2'd2; // CMPA
                    size   = op[8] ? 2'b10 : 2'b01;
                end else if (op[8] && mode == 3'b001) begin
                    cls    = IC_CMPM;
                    alu_op = ALU_CMP;
                end else if (op[8]) begin
                    cls    = IC_ALU_EA;
                    alu_op = ALU_EOR;
                    sub_op = 2'd1; // Dn -> ea
                end else begin
                    cls    = IC_ALU_EA;
                    alu_op = ALU_CMP;
                    sub_op = 2'd0; // ea -> Dn
                end
            end

            4'hC: begin
                if (op[7:6] == 2'b11) begin
                    cls   = IC_MUL_W;
                    md_op = op[8] ? 3'd1 : 3'd0;
                    size  = 2'b01;
                end else if (op[8:6] == 3'b100 && mode == 3'b000) begin
                    cls = IC_BCD; alu_op = ALU_ABCD; size = 2'b00; sub_op = 2'd0;
                end else if (op[8:6] == 3'b100 && mode == 3'b001) begin
                    cls = IC_BCD; alu_op = ALU_ABCD; size = 2'b00; sub_op = 2'd1;
                end else if (op[8:3] == 6'b101000 || op[8:3] == 6'b101001 || op[8:3] == 6'b110001) begin
                    cls = IC_EXG; size = 2'b10;
                end else begin
                    cls    = IC_ALU_EA;
                    alu_op = ALU_AND;
                    sub_op = {1'b0, op[8]};
                end
            end

            4'hD: begin
                if (op[7:6] == 2'b11) begin
                    cls    = IC_ALU_EA;
                    alu_op = ALU_ADD;
                    sub_op = 2'd2; // ADDA
                    size   = op[8] ? 2'b10 : 2'b01;
                end else if (op[8] && (mode == 3'b000 || mode == 3'b001)) begin
                    cls    = IC_ALU_X;
                    alu_op = ALU_ADDX;
                    sub_op = {1'b0, op[3]};
                end else begin
                    cls    = IC_ALU_EA;
                    alu_op = ALU_ADD;
                    sub_op = {1'b0, op[8]};
                end
            end

            4'hE: begin
                if (op[11:6] == 6'b101011 || op[11:6] == 6'b101111 ||
                    (op[11] == 1'b1 && op[7:6] == 2'b11)) begin
                    // Bitfield: 1110 1ooo 11xx xxxx
                    cls  = IC_BF;
                    size = 2'b10;
                end else begin
                    cls = IC_SHIFT;
                    if (op[7:6] == 2'b11) begin
                        size = 2'b01; // memory shift is always .W
                        case ({op[10:9], op[8]})
                            3'b000: alu_op = ALU_ASR;
                            3'b001: alu_op = ALU_ASL;
                            3'b010: alu_op = ALU_LSR;
                            3'b011: alu_op = ALU_LSL;
                            3'b100: alu_op = ALU_ROXR;
                            3'b101: alu_op = ALU_ROXL;
                            3'b110: alu_op = ALU_ROR;
                            3'b111: alu_op = ALU_ROL;
                        endcase
                    end else begin
                        case ({op[4:3], op[8]})
                            3'b000: alu_op = ALU_ASR;
                            3'b001: alu_op = ALU_ASL;
                            3'b010: alu_op = ALU_LSR;
                            3'b011: alu_op = ALU_LSL;
                            3'b100: alu_op = ALU_ROXR;
                            3'b101: alu_op = ALU_ROXL;
                            3'b110: alu_op = ALU_ROR;
                            3'b111: alu_op = ALU_ROL;
                        endcase
                    end
                end
            end

            4'hF: begin
                if (op[11:8] == 4'h4) begin
                    cls        = IC_C040_C;
                    priv_fault = !sv_mode;
                end else if (op[11:8] == 4'h5) begin
                    cls        = IC_C040_M;
                    priv_fault = !sv_mode;
                end else if (op[11:6] == 6'b011000) begin
                    cls        = IC_MOVE16;
                end else if (op[11:9] == 3'b001 && hw_fpu_en) begin
                    cls        = IC_FPU;
                    priv_fault = (op[8:7] == 2'b10) && !sv_mode;
                end else if (pmmu_stub_en && op[11:6] == 6'b000000) begin
                    cls        = IC_PMMU_STUB;
                end else begin
                    is_line_f  = 1'b1;
                    cls        = IC_ILLEGAL;
                end
            end
        endcase
    end

endmodule
