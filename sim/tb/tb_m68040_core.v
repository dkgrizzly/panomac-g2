// SPDX-License-Identifier: GPL-3.0-or-later
// Icarus Verilog verification testbench for clean-room m68040_core
// Runs: test_040, test_fpu040 (with mac_fpu68040), and test_m5d (plus optional TG68K diff).

`timescale 1ns / 1ps

module tb_m68040_core;
    parameter integer TEST_MODE = 0; // 0=test_040, 1=test_fpu040, 2=test_m5d

    reg clk = 1'b0;
    always #10 clk = ~clk;

    reg nReset = 1'b0;

    // 32-bit Native Core Bus
    wire        bus_req, bus_write;
    wire [31:0] bus_addr, bus_wdata;
    wire [1:0]  bus_size;
    wire [3:0]  bus_strb;
    wire [2:0]  bus_fc;
    reg         bus_ack   = 1'b0;
    reg  [31:0] bus_rdata = 32'd0;
    reg         bus_berr  = 1'b0;

    wire        nResetOut, pmmu_op;
    wire [3:0]  CACR_out;
    wire [31:0] VBR_out, dbg_pc;
    wire [2:0]  c040_cache_op, dfc_out, c040_mmu_op;
    wire [1:0]  c040_cache_scope;
    wire [31:0] c040_cache_addr;
    wire [15:0] tc_040_out;
    wire [31:0] urp_040_out, srp_040_out, itt0_040_out, itt1_040_out, dtt0_040_out, dtt1_040_out;

    // FPU wires
    wire        fpu_active, fpu_start, fpu_svmode, fpu_clkena_out, fpu_berr_out;
    wire [15:0] fpu_opcode, fpu_data_out;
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

    wire hw_fpu_en = (TEST_MODE == 1) ? 1'b1 : 1'b0;

    m68040_core u_cpu (
        .clk              (clk),
        .nReset           (nReset),
        .bus_req          (bus_req),
        .bus_write        (bus_write),
        .bus_addr         (bus_addr),
        .bus_size         (bus_size),
        .bus_strb         (bus_strb),
        .bus_wdata        (bus_wdata),
        .bus_fc           (bus_fc),
        .bus_ack          (bus_ack),
        .bus_rdata        (bus_rdata),
        .bus_berr         (bus_berr),
        .IPL              (3'b111),
        .nResetOut        (nResetOut),
        .pmmu_stub_en     (1'b1),
        .pmmu_op          (pmmu_op),
        .CACR_out         (CACR_out),
        .VBR_out          (VBR_out),
        .dbg_pc           (dbg_pc),
        .c040_cache_op    (c040_cache_op),
        .c040_cache_scope (c040_cache_scope),
        .c040_cache_addr  (c040_cache_addr),
        .hw_mmu_en        (1'b0),
        .tc_040_out       (tc_040_out),
        .urp_040_out      (urp_040_out),
        .srp_040_out      (srp_040_out),
        .itt0_040_out     (itt0_040_out),
        .itt1_040_out     (itt1_040_out),
        .dtt0_040_out     (dtt0_040_out),
        .dtt1_040_out     (dtt1_040_out),
        .dfc_out          (dfc_out),
        .c040_mmu_op      (c040_mmu_op),
        .mmusr_040_we     (1'b0),
        .mmusr_040_in     (32'd0),
        .hw_fpu_en        (hw_fpu_en),
        .fpu_active       (fpu_active),
        .fpu_start        (fpu_start),
        .fpu_opcode       (fpu_opcode),
        .fpu_inst_pc      (fpu_inst_pc),
        .fpu_svmode       (fpu_svmode),
        .fpu_clkena_out   (fpu_clkena_out),
        .fpu_data_out     (fpu_data_out),
        .fpu_berr_out     (fpu_berr_out),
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
        .fpu_reg_rdata    (fpu_reg_rdata),
        .fpu_reg_we       (fpu_reg_we),
        .fpu_reg_widx     (fpu_reg_widx),
        .fpu_reg_wdata    (fpu_reg_wdata)
    );

    mac_fpu68040 u_fpu (
        .clk           (clk),
        .rst_n         (nReset),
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
        .clkena_in     (fpu_clkena_out),
        .data_in       (fpu_data_out),
        .berr          (fpu_berr_out),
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

    // 64 KB big-endian memory (16-bit loader -> 32-bit word array)
    reg [15:0] mem16 [0:32767];
    reg [31:0] mem32 [0:16383];

    integer idx;
    integer cyc = 0;
    integer cinv_cnt = 0, cpush_cnt = 0, pflush_cnt = 0, ptest_cnt = 0;
    reg     saw_line_addr = 1'b0;
    reg [31:0] status_val = 32'd0;
    reg [31:0] csum_val   = 32'd0;
    reg        got_status = 1'b0;

    initial begin
        for (idx = 0; idx < 32768; idx = idx + 1)
            mem16[idx] = 16'd0;
        if (TEST_MODE == 0)
            $readmemh("build/test_040.hex", mem16);
        else if (TEST_MODE == 1)
            $readmemh("build/test_fpu040.hex", mem16);
        else
            $readmemh("build/test_m5d.hex", mem16);
        for (idx = 0; idx < 16384; idx = idx + 1)
            mem32[idx] = {mem16[idx*2], mem16[idx*2+1]};
        repeat (6) @(posedge clk);
        nReset = 1'b1;
    end

    // Track 68040 cache/MMU sideband pulses (rising edge)
    reg [2:0] prev_cop = 3'd0;
    reg [2:0] prev_mop = 3'd0;

    always @(posedge clk) begin
        cyc <= cyc + 1;
        bus_ack  <= 1'b0;
        bus_berr <= 1'b0;

        if (nReset) begin
            if (c040_cache_op[2]) begin
                if (c040_cache_op[1]) cpush_cnt <= cpush_cnt + 1;
                else                  cinv_cnt  <= cinv_cnt + 1;
                if (c040_cache_scope == 2'b01 && c040_cache_addr == 32'h0000_3450)
                    saw_line_addr <= 1'b1;
            end
            prev_cop <= c040_cache_op;

            if (c040_mmu_op != 3'b000) begin
                if (c040_mmu_op <= 3'b100) pflush_cnt <= pflush_cnt + 1;
                else                       ptest_cnt  <= ptest_cnt + 1;
            end
            prev_mop <= c040_mmu_op;

            // Respond to bus_req in 1 cycle (like L1 hit / fast RAM)
            if (bus_req && !bus_ack && !bus_berr) begin
                if (TEST_MODE == 0 && (bus_addr & 32'hFFFF_FFFC) == 32'h000D_EAD0) begin
                    bus_berr <= 1'b1;
                end else begin
                    bus_ack <= 1'b1;
                    if (bus_write) begin
                        if ((bus_addr & 32'hFFFF_FFFC) == 32'h0000_E000) begin
                            status_val <= bus_wdata;
                            got_status <= 1'b1;
                        end else if ((bus_addr & 32'hFFFF_FFFC) == 32'h0000_E004) begin
                            csum_val <= bus_wdata;
                        end
                        if (bus_addr < 32'h0001_0000) begin
                            if (bus_strb[3]) mem32[bus_addr[15:2]][31:24] <= bus_wdata[31:24];
                            if (bus_strb[2]) mem32[bus_addr[15:2]][23:16] <= bus_wdata[23:16];
                            if (bus_strb[1]) mem32[bus_addr[15:2]][15:8]  <= bus_wdata[15:8];
                            if (bus_strb[0]) mem32[bus_addr[15:2]][7:0]   <= bus_wdata[7:0];
                        end
                    end else begin
                        bus_rdata <= (bus_addr < 32'h0001_0000) ? mem32[bus_addr[15:2]] : 32'd0;
                    end
                end
            end
        end

        if (got_status) begin
            if (status_val === 32'h0000_600D) begin
                if (TEST_MODE == 0) begin
                    if (cinv_cnt == 2 && cpush_cnt == 2 && saw_line_addr && pflush_cnt >= 2 && ptest_cnt >= 2) begin
                        $display("PASS: tb_m68040_core test_040 (cinv=%0d cpush=%0d line=%0d pflush=%0d ptest=%0d cyc=%0d)",
                                 cinv_cnt, cpush_cnt, saw_line_addr, pflush_cnt, ptest_cnt, cyc);
                        $finish;
                    end else begin
                        $display("FAIL: test_040 sideband mismatch (cinv=%0d cpush=%0d line=%0d pflush=%0d ptest=%0d)",
                                 cinv_cnt, cpush_cnt, saw_line_addr, pflush_cnt, ptest_cnt);
                        $fatal(1);
                    end
                end else if (TEST_MODE == 1) begin
                    if (dbg_fpu_ops == 52 && dbg_fpu_traps == 2 && dbg_fpu_fsave == 3) begin
                        $display("PASS: tb_m68040_core test_fpu040 (ops=%0d traps=%0d fsave=%0d cyc=%0d)",
                                 dbg_fpu_ops, dbg_fpu_traps, dbg_fpu_fsave, cyc);
                        $finish;
                    end else begin
                        $display("FAIL: test_fpu040 stats (ops=%0d traps=%0d fsave=%0d cyc=%0d)",
                                 dbg_fpu_ops, dbg_fpu_traps, dbg_fpu_fsave, cyc);
                        $fatal(1);
                    end
                end else begin
                    $display("PASS: tb_m68040_core test_m5d (csum=0x%08x cyc=%0d)", csum_val, cyc);
                    $finish;
                end
            end else begin
                $display("FAIL: tb_m68040_core mode=%0d status=0x%08x csum=0x%08x pc=0x%08x cyc=%0d",
                         TEST_MODE, status_val, csum_val, dbg_pc, cyc);
                $fatal(1);
            end
        end

        if (cyc > 50000) begin
            $display("FAIL: tb_m68040_core timeout mode=%0d pc=0x%08x bus_addr=0x%08x fpu_busy=%0d ops=%0d",
                     TEST_MODE, dbg_pc, bus_addr, dbg_fpu_busy, dbg_fpu_ops);
            $fatal(1);
        end
    end
endmodule
