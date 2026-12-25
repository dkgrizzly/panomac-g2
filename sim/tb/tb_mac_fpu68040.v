// SPDX-License-Identifier: GPL-3.0-or-later
// Standalone Icarus Verilog Unit Testbench for mac_fpu68040 (MC68040 Hardware FPU)

`timescale 1ns / 1ps

module tb_mac_fpu68040;
    reg clk = 1'b0;
    always #10 clk = ~clk;

    reg         rst_n        = 1'b0;
    reg         hw_fpu_en    = 1'b1;
    reg         fpu_active   = 1'b0;
    reg         fpu_start    = 1'b0;
    reg  [15:0] fpu_opcode   = 16'd0;
    reg  [31:0] fpu_inst_pc  = 32'd0;
    reg         fpu_svmode   = 1'b1;

    wire        fpu_done;
    wire [31:0] fpu_next_pc;
    wire        fpu_trap_en;
    wire        fpu_trap_fmt2;
    wire [7:0]  fpu_trap_vec;
    wire [31:0] fpu_trap_ea;

    reg         clkena_in    = 1'b1;
    reg  [15:0] data_in      = 16'd0;
    reg         berr         = 1'b0;
    wire [1:0]  fpu_busstate;
    wire [31:0] fpu_bus_addr;
    wire [15:0] fpu_bus_wdata;
    wire        fpu_bus_nuds;
    wire        fpu_bus_nlds;

    wire [3:0]  fpu_reg_ridx;
    reg  [31:0] fpu_reg_rdata = 32'd0;
    wire        fpu_reg_we;
    wire [3:0]  fpu_reg_widx;
    wire [31:0] fpu_reg_wdata;

    wire        dbg_fpu_busy;
    wire [31:0] dbg_fpu_ops, dbg_fpu_traps, dbg_fpu_fsave;

    mac_fpu68040 dut (
        .clk           (clk),
        .rst_n         (rst_n),
        .hw_fpu_en     (hw_fpu_en),
        .fpu_active    (fpu_active),
        .fpu_start     (fpu_start),
        .fpu_opcode    (fpu_opcode),
        .fpu_inst_pc   (fpu_inst_pc),
        .fpu_svmode    (fpu_svmode),
        .fpu_done      (fpu_done),
        .fpu_next_pc   (fpu_next_pc),
        .fpu_trap_en   (fpu_trap_en),
        .fpu_trap_fmt2 (fpu_trap_fmt2),
        .fpu_trap_vec  (fpu_trap_vec),
        .fpu_trap_ea   (fpu_trap_ea),
        .clkena_in     (clkena_in),
        .data_in       (data_in),
        .berr          (berr),
        .fpu_busstate  (fpu_busstate),
        .fpu_bus_addr  (fpu_bus_addr),
        .fpu_bus_wdata (fpu_bus_wdata),
        .fpu_bus_nuds  (fpu_bus_nuds),
        .fpu_bus_nlds  (fpu_bus_nlds),
        .fpu_reg_ridx  (fpu_reg_ridx),
        .fpu_reg_rdata (fpu_reg_rdata),
        .fpu_reg_we    (fpu_reg_we),
        .fpu_reg_widx  (fpu_reg_widx),
        .fpu_reg_wdata (fpu_reg_wdata),
        .dbg_fpu_busy  (dbg_fpu_busy),
        .dbg_fpu_ops   (dbg_fpu_ops),
        .dbg_fpu_traps (dbg_fpu_traps),
        .dbg_fpu_fsave (dbg_fpu_fsave)
    );

    reg [15:0] mem [0:32767]; // 64 KB
    reg [31:0] regs [0:15];   // D0..D7, A0..A7
    integer    errors = 0;

    wire [15:0] cur_mem_r = mem[fpu_bus_addr[15:1]];
    always @(*) begin
        data_in = cur_mem_r;
    end

    wire [31:0] cur_reg_r = regs[fpu_reg_ridx];
    always @(*) begin
        fpu_reg_rdata = cur_reg_r;
    end

    always @(posedge clk) begin
        if (fpu_reg_we)
            regs[fpu_reg_widx] <= fpu_reg_wdata;
        if (fpu_busstate == 2'b11) begin
            if (!fpu_bus_nuds) mem[fpu_bus_addr[15:1]][15:8] <= fpu_bus_wdata[15:8];
            if (!fpu_bus_nlds) mem[fpu_bus_addr[15:1]][7:0]  <= fpu_bus_wdata[7:0];
        end
    end

    task write16;
        input [31:0] addr;
        input [15:0] val;
        begin
            mem[addr[15:1]] = val;
        end
    endtask

    task write32;
        input [31:0] addr;
        input [31:0] val;
        begin
            mem[addr[15:1]]     = val[31:16];
            mem[addr[15:1] + 1] = val[15:0];
        end
    endtask

    task write64;
        input [31:0] addr;
        input [63:0] val;
        begin
            write32(addr,     val[63:32]);
            write32(addr + 4, val[31:0]);
        end
    endtask

    task write96;
        input [31:0] addr;
        input [15:0] w0;
        input [63:0] mant;
        begin
            write16(addr,     w0);
            write16(addr + 2, 16'h0000);
            write64(addr + 4, mant);
        end
    endtask

    function [31:0] read32;
        input [31:0] addr;
        begin
            read32 = {mem[addr[15:1]], mem[addr[15:1] + 1]};
        end
    endfunction

    function [63:0] read64;
        input [31:0] addr;
        begin
            read64 = {read32(addr), read32(addr + 4)};
        end
    endfunction

    reg        last_trap_en = 1'b0;

    task exec_fpu;
        input [31:0] pc;
        input [15:0] op1;
        integer cycs;
        begin
            @(negedge clk);
            fpu_inst_pc = pc;
            fpu_opcode  = op1;
            fpu_active  = 1'b1;
            fpu_start   = 1'b1;
            @(posedge clk);
            @(negedge clk);
            fpu_start   = 1'b0;
            cycs = 0;
            while (!fpu_done && cycs < 400) begin
                @(posedge clk);
                #1;
                cycs = cycs + 1;
            end
            if (!fpu_done) begin
                $display("FAIL timeout pc=%08x op=%04x", pc, op1);
                errors = errors + 1;
            end
            last_trap_en = fpu_trap_en;
            @(negedge clk);
            fpu_active = 1'b0;
            @(posedge clk);
            #1;
        end
    endtask

    task check32;
        input [127:0] tag;
        input [31:0]  got;
        input [31:0]  exp;
        begin
            if (got !== exp) begin
                $display("FAIL %0s: got=%08x exp=%08x", tag, got, exp);
                errors = errors + 1;
            end
        end
    endtask

    task check64;
        input [127:0] tag;
        input [63:0]  got;
        input [63:0]  exp;
        begin
            if (got !== exp) begin
                $display("FAIL %0s: got=%016x exp=%016x", tag, got, exp);
                errors = errors + 1;
            end
        end
    endtask

    integer i;
    reg [31:0] fpsr_val, fpcr_val;

    initial begin
        for (i = 0; i < 32768; i = i + 1) mem[i] = 16'd0;
        for (i = 0; i < 16; i = i + 1)    regs[i] = 32'd0;

        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);

        // 1. FNOP -> F280 0000 at PC=0x1000
        write16(32'h1000, 16'hF280);
        write16(32'h1002, 16'h0000);
        exec_fpu(32'h1000, 16'hF280);
        check32("FNOP next_pc", fpu_next_pc, 32'h1004);
        if (fpu_trap_en) begin $display("FAIL FNOP trapped"); errors = errors + 1; end

        // 2. FMOVE.L #-42, FP0  (op1=F23C, cmd=4000, imm=-42) & FMOVE.L FP0, D0 (op1=F200, cmd=6000)
        write16(32'h1010, 16'hF23C);
        write16(32'h1012, 16'h4000);
        write32(32'h1014, 32'hFFFF_FFD6); // -42
        exec_fpu(32'h1010, 16'hF23C);
        check32("FMOVE.L imm next_pc", fpu_next_pc, 32'h1018);

        write16(32'h1018, 16'hF200);
        write16(32'h101A, 16'h6000); // FP0 -> D0 (.L)
        exec_fpu(32'h1018, 16'hF200);
        check32("FMOVE.L D0", regs[0], 32'hFFFF_FFD6);

        // 3. FMOVE.W #30000, FP1 & FMOVE.B #-100, FP2 -> FADD FP2, FP1 -> -100 + 30000 = 29900
        write16(32'h1020, 16'hF23C);
        write16(32'h1022, 16'h5080); // .W -> FP1 (fmt=4, dst=1 -> 0x4000 | 0x1000 | 0x0080 = 0x5080)
        write16(32'h1024, 16'h7530); // 30000
        exec_fpu(32'h1020, 16'hF23C);

        write16(32'h1028, 16'hF23C);
        write16(32'h102A, 16'h5900); // .B -> FP2 (fmt=6, dst=2 -> 0x4000 | 0x1800 | 0x0100 = 0x5900)
        write16(32'h102C, 16'h009C); // -100
        exec_fpu(32'h1028, 16'hF23C);

        write16(32'h1030, 16'hF200);
        write16(32'h1032, 16'h08A2); // FADD FP2, FP1 (grp=0, src=2 -> 0x0800, dst=1 -> 0x0080, op=0x22)
        exec_fpu(32'h1030, 16'hF200);

        write16(32'h1034, 16'hF200);
        write16(32'h1036, 16'h6080); // FMOVE.L FP1, D0
        exec_fpu(32'h1034, 16'hF200);
        check32("FADD 30000-100", regs[0], 32'd29900);

        // 4. FMUL.D 1.5 * 2.5 = 3.75 (0x400E_0000_0000_0000)
        write64(32'h2000, 64'h3FF8_0000_0000_0000); // 1.5
        write64(32'h2008, 64'h4004_0000_0000_0000); // 2.5
        regs[8] = 32'h0000_2000; // A0
        write16(32'h1040, 16'hF218); // (A0)+
        write16(32'h1042, 16'h5400); // FMOVE.D (A0)+, FP0
        exec_fpu(32'h1040, 16'hF218);
        check32("FMOVE.D (A0)+ A0", regs[8], 32'h0000_2008);

        write16(32'h1044, 16'hF218);
        write16(32'h1046, 16'h5423); // FMUL.D (A0)+, FP0
        exec_fpu(32'h1044, 16'hF218);

        write16(32'h1048, 16'hF210); // (A0)
        write16(32'h104A, 16'h7400); // FMOVE.D FP0, (A0)
        exec_fpu(32'h1048, 16'hF210);
        check64("FMUL.D 1.5*2.5", read64(32'h0000_2010), 64'h400E_0000_0000_0000);

        // 5. FDIV.S 1.0 / 3.0 -> rounded .S (0x3EAAAAAB)
        write16(32'h1050, 16'hF23C);
        write16(32'h1052, 16'h4400); // FMOVE.S #1.0, FP0
        write32(32'h1054, 32'h3F80_0000);
        exec_fpu(32'h1050, 16'hF23C);

        write16(32'h1058, 16'hF23C);
        write16(32'h105A, 16'h4460); // FSDIV.S #3.0, FP0 (op=0x60)
        write32(32'h105C, 32'h4040_0000);
        exec_fpu(32'h1058, 16'hF23C);

        write16(32'h1060, 16'hF200);
        write16(32'h1062, 16'h6400); // FMOVE.S FP0, D0
        exec_fpu(32'h1060, 16'hF200);
        check32("FSDIV 1/3", regs[0], 32'h3EAAAAAB);

        // 6. FSQRT.D 2.0 -> 0x3FF6A09E_667F3BCD
        write64(32'h2020, 64'h4000_0000_0000_0000); // 2.0
        regs[8] = 32'h0000_2020;
        write16(32'h1070, 16'hF210);
        write16(32'h1072, 16'h5445); // FDSQRT.D (A0), FP0 (fmt=5, op=0x45)
        exec_fpu(32'h1070, 16'hF210);
        write16(32'h1074, 16'hF22D); // d16(A5)
        regs[13] = 32'h0000_2000;
        write16(32'h1076, 16'h7400);
        write16(32'h1078, 16'h0030); // addr = 0x2030
        exec_fpu(32'h1074, 16'hF22D);
        check64("FDSQRT 2.0", read64(32'h0000_2030), 64'h3FF6A09E_667F3BCD);

        // 7. FMOVECR #0 (pi) -> single 0x40490FDB
        write16(32'h1080, 16'hF200);
        write16(32'h1082, 16'h5C00); // grp=2, sfmt=7, dst=0, imm=0 (pi)
        exec_fpu(32'h1080, 16'hF200);
        write16(32'h1084, 16'hF200);
        write16(32'h1086, 16'h6400);
        exec_fpu(32'h1084, 16'hF200);
        check32("FMOVECR pi->S", regs[0], 32'h4049_0FDB);

        // 8. FGETEXP / FGETMAN / FSCALE
        write16(32'h1090, 16'hF23C);
        write16(32'h1092, 16'h4400); // FMOVE.S #12.0, FP0 (1.5 * 2^3)
        write32(32'h1094, 32'h4140_0000);
        exec_fpu(32'h1090, 16'hF23C);
        write16(32'h1098, 16'hF200);
        write16(32'h109A, 16'h009E); // FGETEXP FP0, FP1
        exec_fpu(32'h1098, 16'hF200);
        write16(32'h109C, 16'hF200);
        write16(32'h109E, 16'h6080); // -> D0 (3)
        exec_fpu(32'h109C, 16'hF200);
        check32("FGETEXP(12)", regs[0], 32'd3);

        write16(32'h10A0, 16'hF200);
        write16(32'h10A2, 16'h009F); // FGETMAN FP0, FP1 (1.5)
        exec_fpu(32'h10A0, 16'hF200);
        write16(32'h10A4, 16'hF200);
        write16(32'h10A6, 16'h6480); // -> D0 (1.5 = 0x3FC00000)
        exec_fpu(32'h10A4, 16'hF200);
        check32("FGETMAN(12)", regs[0], 32'h3FC0_0000);

        write16(32'h10A8, 16'hF23C);
        write16(32'h10AA, 16'h4026); // FSCALE.L #2, FP0 -> 12 * 4 = 48
        write32(32'h10AC, 32'd2);
        exec_fpu(32'h10A8, 16'hF23C);
        write16(32'h10B0, 16'hF200);
        write16(32'h10B2, 16'h6000);
        exec_fpu(32'h10B0, 16'hF200);
        check32("FSCALE(12, 2)", regs[0], 32'd48);

        // 9. FINT / FINTRZ + Rounding Modes (RM on -2.5 -> -3, RZ -> -2)
        regs[1] = 32'h0000_0020; // FPCR = RM (2 << 4 = 0x20)
        write16(32'h10B8, 16'hF201);
        write16(32'h10BA, 16'h9000); // FMOVE.L D1, FPCR (grp=4, mask=4)
        exec_fpu(32'h10B8, 16'hF201);

        write16(32'h10BC, 16'hF23C);
        write16(32'h10BE, 16'h4400); // FP0 = -2.5 (0xC0200000)
        write32(32'h10C0, 32'hC020_0000);
        exec_fpu(32'h10BC, 16'hF23C);

        write16(32'h10C4, 16'hF200);
        write16(32'h10C6, 16'h0081); // FINT FP0, FP1 -> -3
        exec_fpu(32'h10C4, 16'hF200);
        write16(32'h10C8, 16'hF200);
        write16(32'h10CA, 16'h6080);
        exec_fpu(32'h10C8, 16'hF200);
        check32("FINT RM(-2.5)", regs[0], 32'hFFFF_FFFD);

        write16(32'h10CC, 16'hF200);
        write16(32'h10CE, 16'h0083); // FINTRZ FP0, FP1 -> -2
        exec_fpu(32'h10CC, 16'hF200);
        write16(32'h10D0, 16'hF200);
        write16(32'h10D2, 16'h6080);
        exec_fpu(32'h10D0, 16'hF200);
        check32("FINTRZ(-2.5)", regs[0], 32'hFFFF_FFFE);

        // Reset FPCR = 0
        regs[1] = 32'd0;
        write16(32'h10D4, 16'hF201);
        write16(32'h10D6, 16'h9000);
        exec_fpu(32'h10D4, 16'hF201);

        // 10. FCMP + FBcc + FScc + FTRAPcc
        write16(32'h10E0, 16'hF200);
        write16(32'h10E2, 16'h00B8); // FCMP FP0 (-2.5), FP1 (0? Wait: FP1=-2 -> -2 - (-2.5) = +0.5 > 0)
        exec_fpu(32'h10E0, 16'hF200);

        write16(32'h10E4, 16'hF292); // FBGT.W (cond=0x12) disp=+0x10
        write16(32'h10E6, 16'h0010);
        exec_fpu(32'h10E4, 16'hF292);
        check32("FBGT taken", fpu_next_pc, 32'h10F6);

        write16(32'h10E8, 16'hF240); // FScc D0 (cond=0x12 = GT)
        write16(32'h10EA, 16'h0012);
        exec_fpu(32'h10E8, 16'hF240);
        check32("FSGT D0", regs[0] & 32'hFF, 32'hFF);

        write16(32'h10EC, 16'hF27C); // FTRAPcc (no operand)
        write16(32'h10EE, 16'h0012); // GT -> traps Vec 7!
        exec_fpu(32'h10EC, 16'hF27C);
        if (!last_trap_en || !fpu_trap_fmt2 || fpu_trap_vec != 8'd7) begin
            $display("FAIL FTRAPcc en=%b fmt2=%b vec=%d", last_trap_en, fpu_trap_fmt2, fpu_trap_vec);
            errors = errors + 1;
        end

        // 11. FMOVEM.X predec -(A7) & postinc (A7)+
        regs[15] = 32'h0000_4000;
        write16(32'h1100, 16'hF227); // -(A7)
        write16(32'h1102, 16'hE0C0); // grp=7 (to mem), mode=00 (predec), mask=0xC0 -> bit 7=FP0? Wait: predec bit0=FP0, bit1=FP1 -> mask=0x03 or bit6/7=FP0/FP1 -> test static predec mask=0x03!
        // Note: test mask 0x03 (FP0 & FP1) -> 24 bytes pushed!
        write16(32'h1102, 16'hE003);
        exec_fpu(32'h1100, 16'hF227);
        check32("FMOVEM -(sp) A7", regs[15], 32'h0000_3FE8);

        // Overwrite FP0/FP1 with 0 and restore via FMOVEM.X (A7)+, FP0-FP1 (mask = 0xC0 in postinc!)
        write16(32'h1104, 16'hF23C); write16(32'h1106, 16'h4000); write32(32'h1108, 32'd0); exec_fpu(32'h1104, 16'hF23C);
        write16(32'h110C, 16'hF23C); write16(32'h110E, 16'h4080); write32(32'h1110, 32'd0); exec_fpu(32'h110C, 16'hF23C);
        write16(32'h1114, 16'hF21F); // (A7)+
        write16(32'h1116, 16'hD0C0); // grp=6 (mem->FP), mode=10 (postinc), mask=0xC0 (FP0, FP1)
        exec_fpu(32'h1114, 16'hF21F);
        check32("FMOVEM (sp)+ A7", regs[15], 32'h0000_4000);
        write16(32'h1118, 16'hF200); write16(32'h111A, 16'h6400); exec_fpu(32'h1118, 16'hF200);
        check32("FMOVEM restored FP0", regs[0], 32'hC020_0000); // -2.5

        // 12. Unimplemented FSIN -> Format $2 Vector 11 + FSAVE $4130 frame layout check
        write16(32'h1120, 16'hF200);
        write16(32'h1122, 16'h008E); // FSIN FP0, FP1
        exec_fpu(32'h1120, 16'hF200);
        if (!last_trap_en || !fpu_trap_fmt2 || fpu_trap_vec != 8'd11 || fpu_next_pc != 32'h1124) begin
            $display("FAIL FSIN trap en=%b fmt2=%b vec=%d npc=%08x", last_trap_en, fpu_trap_fmt2, fpu_trap_vec, fpu_next_pc);
            errors = errors + 1;
        end
        regs[15] = 32'h0000_4000;
        write16(32'h1124, 16'hF327); // FSAVE -(A7)
        exec_fpu(32'h1124, 16'hF327);
        check32("FSAVE $4130 SP",   regs[15], 32'h0000_3FCC); // 0x4000 - 52
        check32("FSAVE $4130 hdr",  read32(32'h3FCC), 32'h4130_0000);
        check32("FSAVE CMDREG1B",   read32(32'h3FCC + 32'h10), 32'h008E_0000);
        check32("FSAVE ETEMP[31:0]",read32(32'h3FCC + 32'h28), 32'hC000_0000); // exp word of -2.5

        // Next FSAVE after $4130 must be Idle $4100 (4 bytes)
        write16(32'h1128, 16'hF327);
        exec_fpu(32'h1128, 16'hF327);
        check32("FSAVE $4100 SP",  regs[15], 32'h0000_3FC8);
        check32("FSAVE $4100 hdr", read32(32'h3FC8), 32'h4100_0000);

        // 13. Divide-by-zero exception + enabled trap check (Vector 50)
        regs[1] = 32'h0000_0400; // FPCR enable DZ (bit 10)
        write16(32'h1130, 16'hF201); write16(32'h1132, 16'h9000); exec_fpu(32'h1130, 16'hF201);
        write16(32'h1134, 16'hF23C); write16(32'h1136, 16'h4020); write32(32'h1138, 32'd0); // FDIV.L #0, FP0
        exec_fpu(32'h1134, 16'hF23C);
        if (!last_trap_en || !fpu_trap_fmt2 || fpu_trap_vec != 8'd50) begin
            $display("FAIL DZ trap en=%b fmt2=%b vec=%d", last_trap_en, fpu_trap_fmt2, fpu_trap_vec);
            errors = errors + 1;
        end

        // 13b. Single-precision subnormal decode -> round-trip check
        regs[1] = 32'd0;
        write16(32'h113A, 16'hF201); write16(32'h113C, 16'h9000); exec_fpu(32'h113A, 16'hF201);
        write16(32'h1140, 16'hF23C); write16(32'h1142, 16'h4400); write32(32'h1144, 32'h0040_0000); // 2^-127 subnormal .S
        exec_fpu(32'h1140, 16'hF23C);
        write16(32'h1148, 16'hF200); write16(32'h114A, 16'h6400); exec_fpu(32'h1148, 16'hF200);
        check32("Subnormal .S->.S", regs[0], 32'h0040_0000);

        // 14. Null FRESTORE -> Next FSAVE is $0000_0000
        write32(32'h3FC8, 32'h0000_0000);
        regs[15] = 32'h0000_3FC8;
        write16(32'h1150, 16'hF35F); // FRESTORE (A7)+
        exec_fpu(32'h1150, 16'hF35F);
        check32("Null FRESTORE SP", regs[15], 32'h0000_3FCC);
        write16(32'h1154, 16'hF327); // FSAVE -(A7)
        exec_fpu(32'h1154, 16'hF327);
        check32("Null FSAVE hdr", read32(32'h3FC8), 32'h0000_0000);

        if (errors == 0) begin
            $display("PASS: tb_mac_fpu68040 (ops=%0d traps=%0d fsave=%0d)", dbg_fpu_ops, dbg_fpu_traps, dbg_fpu_fsave);
            $finish;
        end else begin
            $display("FAIL: tb_mac_fpu68040 errors=%0d", errors);
            $fatal(1);
        end
    end
endmodule
