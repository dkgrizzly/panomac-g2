// SPDX-License-Identifier: GPL-3.0-or-later
// Icarus Verilog integration testbench for TG68KdotC_Kernel + mac_fpu68040

`timescale 1ns / 1ps

module tb_tg68k_fpu68040;
    reg clk = 1'b0;
    always #10 clk = ~clk;

    reg        nReset = 1'b0;
    reg [15:0] data_in = 16'd0;
    reg        berr = 1'b0;
    wire [31:0] addr_out;
    wire [15:0] data_write;
    wire        nWr, nUDS, nLDS, longword, nResetOut, clr_berr, skipFetch, pmmu_op;
    wire [1:0]  busstate;
    wire [2:0]  FC, c040_cache_op, dfc_out, c040_mmu_op;
    wire [1:0]  c040_cache_scope;
    wire [31:0] regin_out, VBR_out, c040_cache_addr;
    wire [31:0] urp_040_out, srp_040_out, itt0_040_out, itt1_040_out, dtt0_040_out, dtt1_040_out;
    wire [3:0]  CACR_out;
    wire [15:0] tc_040_out;

    wire        fpu_active, fpu_start, fpu_svmode;
    wire [15:0] fpu_opcode;
    wire [31:0] fpu_inst_pc, fpu_reg_rdata;
    wire        fpu_done, fpu_trap_en, fpu_trap_fmt2;
    wire [7:0]  fpu_trap_vec;
    wire [31:0] fpu_next_pc, fpu_trap_ea;
    wire [1:0]  fpu_busstate;
    wire [31:0] fpu_bus_addr;
    wire [15:0] fpu_bus_wdata;
    wire        fpu_bus_nuds, fpu_bus_nlds;
    wire [3:0]  fpu_reg_ridx, fpu_reg_widx;
    wire        fpu_reg_we;
    wire [31:0] fpu_reg_wdata;
    wire        dbg_fpu_busy;
    wire [31:0] dbg_fpu_ops, dbg_fpu_traps, dbg_fpu_fsave;

    reg clkena_in = 1'b1;

    TG68KdotC_Kernel u_cpu (
        .clk              (clk),
        .nReset           (nReset),
        .clkena_in        (clkena_in),
        .data_in          (data_in),
        .IPL              (3'b111),
        .IPL_autovector   (1'b1),
        .berr             (berr),
        .CPU              (2'b11),
        .pmmu_stub_en     (1'b1),
        .cpu_040_en       (1'b1),
        .hw_mmu_en        (1'b0),
        .mmusr_040_we     (1'b0),
        .mmusr_040_in     (32'd0),
        .hw_fpu_en        (1'b1),
        .fpu_done         (fpu_done),
        .fpu_next_pc      (fpu_next_pc),
        .fpu_trap_en      (fpu_trap_en),
        .fpu_trap_fmt2    (fpu_trap_fmt2),
        .fpu_trap_vec     (fpu_trap_vec),
        .fpu_trap_ea      (fpu_trap_ea),
        .fpu_busstate     (fpu_busstate),
        .fpu_bus_addr     (fpu_bus_addr),
        .fpu_bus_wdata    (fpu_bus_wdata),
        .fpu_bus_nuds     (fpu_bus_nuds),
        .fpu_bus_nlds     (fpu_bus_nlds),
        .fpu_reg_ridx     (fpu_reg_ridx),
        .fpu_reg_we       (fpu_reg_we),
        .fpu_reg_widx     (fpu_reg_widx),
        .fpu_reg_wdata    (fpu_reg_wdata),
        .addr_out         (addr_out),
        .data_write       (data_write),
        .nWr              (nWr),
        .nUDS             (nUDS),
        .nLDS             (nLDS),
        .busstate         (busstate),
        .longword         (longword),
        .nResetOut        (nResetOut),
        .FC               (FC),
        .clr_berr         (clr_berr),
        .skipFetch        (skipFetch),
        .regin_out        (regin_out),
        .CACR_out         (CACR_out),
        .VBR_out          (VBR_out),
        .pmmu_op          (pmmu_op),
        .c040_cache_op    (c040_cache_op),
        .c040_cache_scope (c040_cache_scope),
        .c040_cache_addr  (c040_cache_addr),
        .tc_040_out       (tc_040_out),
        .urp_040_out      (urp_040_out),
        .srp_040_out      (srp_040_out),
        .itt0_040_out     (itt0_040_out),
        .itt1_040_out     (itt1_040_out),
        .dtt0_040_out     (dtt0_040_out),
        .dtt1_040_out     (dtt1_040_out),
        .dfc_out          (dfc_out),
        .c040_mmu_op      (c040_mmu_op),
        .fpu_active       (fpu_active),
        .fpu_start        (fpu_start),
        .fpu_opcode       (fpu_opcode),
        .fpu_inst_pc      (fpu_inst_pc),
        .fpu_svmode       (fpu_svmode),
        .fpu_reg_rdata    (fpu_reg_rdata)
    );

    mac_fpu68040 u_fpu (
        .clk           (clk),
        .rst_n         (nReset),
        .hw_fpu_en     (1'b1),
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

    reg [15:0] mem [0:32767];
    reg [31:0] status_val = 32'd0;
    reg        got_status = 1'b0;
    integer    cyc = 0;
    integer    idx;

    initial begin
        for (idx = 0; idx < 32768; idx = idx + 1)
            mem[idx] = 16'd0;
        $readmemh("build/test_fpu040.hex", mem);
        repeat (6) @(posedge clk);
        nReset = 1'b1;
    end

    always @(*) begin
        berr    = 1'b0;
        data_in = (addr_out < 32'h0001_0000) ? mem[addr_out[15:1]] : 16'h0000;
    end

    always @(posedge clk) begin
        cyc <= cyc + 1;
        if (nReset && busstate == 2'b11 && !nWr) begin
            if (addr_out == 32'h0000_E000)
                status_val[31:16] <= data_write;
            else if (addr_out == 32'h0000_E002) begin
                status_val[15:0] <= data_write;
                got_status <= 1'b1;
            end
            if (addr_out < 32'h0001_0000) begin
                if (!nUDS) mem[addr_out[15:1]][15:8] <= data_write[15:8];
                if (!nLDS) mem[addr_out[15:1]][7:0]  <= data_write[7:0];
            end
        end

        if (got_status) begin
            if (status_val === 32'h0000_600D) begin
                $display("PASS: tb_tg68k_fpu68040 (ops=%0d traps=%0d fsave=%0d cyc=%0d)",
                         dbg_fpu_ops, dbg_fpu_traps, dbg_fpu_fsave, cyc);
                $finish;
            end else begin
                $display("FAIL: test_fpu040 status=0x%08x (ops=%0d traps=%0d cyc=%0d)",
                         status_val, dbg_fpu_ops, dbg_fpu_traps, cyc);
                $fatal(1);
            end
        end
        if (cyc > 30000) begin
            $display("FAIL: timeout at addr=0x%08x busstate=%b ops=%0d", addr_out, busstate, dbg_fpu_ops);
            $fatal(1);
        end
    end
endmodule
