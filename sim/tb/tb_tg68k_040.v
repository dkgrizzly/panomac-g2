// SPDX-License-Identifier: GPL-3.0-or-later
// Icarus Verilog unit testbench for TG68KdotC_Kernel 68040 ISA extensions

`timescale 1ns / 1ps

module tb_tg68k_040;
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

    reg clkena_in = 1'b1;

    TG68KdotC_Kernel dut (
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
        .hw_fpu_en        (1'b0),
        .fpu_done         (1'b0),
        .fpu_next_pc      (32'd0),
        .fpu_trap_en      (1'b0),
        .fpu_trap_fmt2    (1'b0),
        .fpu_trap_vec     (8'd0),
        .fpu_trap_ea      (32'd0),
        .fpu_busstate     (2'b01),
        .fpu_bus_addr     (32'd0),
        .fpu_bus_wdata    (16'd0),
        .fpu_bus_nuds     (1'b1),
        .fpu_bus_nlds     (1'b1),
        .fpu_reg_ridx     (4'd0),
        .fpu_reg_we       (1'b0),
        .fpu_reg_widx     (4'd0),
        .fpu_reg_wdata    (32'd0),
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
        .c040_mmu_op      (c040_mmu_op)
    );

    reg [15:0] mem [0:32767]; // 64 KB
    reg [31:0] status_val = 32'd0;
    reg        got_status = 1'b0;
    integer    cinv_cnt = 0;
    integer    cpush_cnt = 0;
    integer    pflush_cnt = 0;
    integer    ptest_cnt = 0;
    reg        saw_line_addr = 1'b0;
    integer    cyc = 0;
    integer    f, idx;

    initial begin
        for (idx = 0; idx < 32768; idx = idx + 1)
            mem[idx] = 16'd0;
        $readmemh("build/test_040.hex", mem);
        repeat (6) @(posedge clk);
        nReset = 1'b1;
    end

    always @(*) begin
        berr = (busstate != 2'b01) && (addr_out[31:4] == 28'h000DEAD);
        if (addr_out < 32'h0001_0000)
            data_in = mem[addr_out[15:1]];
        else
            data_in = 16'h0000;
    end

    always @(posedge clk) begin
        cyc <= cyc + 1;
        if (nReset && c040_cache_op[2]) begin
            if (c040_cache_op[1]) cpush_cnt <= cpush_cnt + 1;
            else                  cinv_cnt  <= cinv_cnt + 1;
            if (c040_cache_scope == 2'b01 && c040_cache_addr == 32'h0000_3450)
                saw_line_addr <= 1'b1;
        end
        if (nReset && c040_mmu_op != 3'b000) begin
            if (c040_mmu_op <= 3'b100) pflush_cnt <= pflush_cnt + 1;
            else                       ptest_cnt  <= ptest_cnt + 1;
        end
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
                if (cinv_cnt == 2 && cpush_cnt == 2 && saw_line_addr && pflush_cnt > 0 && ptest_cnt > 0) begin
                    $display("PASS: tb_tg68k_040 (MOVEC/CAAR/CINV/CPUSH/PFLUSH(%0d)/PTEST(%0d)/MOVE16/Fmt$7/LineF, cyc=%0d)", pflush_cnt, ptest_cnt, cyc);
                    $finish;
                end else begin
                    $display("FAIL: op counters cinv=%0d cpush=%0d line_addr=%0d pflush=%0d ptest=%0d", cinv_cnt, cpush_cnt, saw_line_addr, pflush_cnt, ptest_cnt);
                    $fatal(1);
                end
            end else begin
                $display("FAIL: test_040 status=0x%08x (cyc=%0d)", status_val, cyc);
                $fatal(1);
            end
        end
        if (cyc > 20000) begin
            $display("FAIL: timeout at addr=0x%08x busstate=%b", addr_out, busstate);
            $fatal(1);
        end
    end
endmodule
