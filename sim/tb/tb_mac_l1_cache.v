// SPDX-License-Identifier: GPL-3.0-or-later
// Icarus Verilog unit testbench for 64 KB 2-way 32-bit mac_l1_cache + m68k_bus16_to_32

`timescale 1ns / 1ps

module tb_mac_l1_cache;
    reg clk = 1'b0;
    always #10 clk = ~clk;

    reg         rst_n = 1'b0;
    reg         cache_en = 1'b1;
    reg         flush_req = 1'b0;
    wire        flushing;
    reg         wcb_drain_req = 1'b0;
    wire        wcb_busy;
    reg         snoop_inv_valid = 1'b0;
    reg  [10:0] snoop_inv_index = 11'd0;
    wire        snoop_inv_busy;

    // Direct 32-bit CPU driver
    reg         d32_valid = 1'b0;
    reg         d32_write = 1'b0;
    reg  [26:2] d32_addr  = 25'd0;
    reg  [3:0]  d32_wstrb = 4'd0;
    reg  [31:0] d32_wdata = 32'd0;
    reg         d32_is_wp = 1'b0;

    // 16-bit TG68K adapter driver
    reg         use_bus16 = 1'b0;
    reg         c16_valid = 1'b0;
    reg         c16_write = 1'b0;
    reg  [26:1] c16_addr  = 26'd0;
    reg         c16_uds_n = 1'b1;
    reg         c16_lds_n = 1'b1;
    reg  [15:0] c16_wdata = 16'd0;
    reg         c16_is_wp = 1'b0;
    wire        c16_ack;
    wire [15:0] c16_rdata;

    wire        a16_valid;
    wire        a16_write;
    wire [26:2] a16_addr;
    wire [3:0]  a16_wstrb;
    wire [31:0] a16_wdata;
    wire        a16_is_wp;

    wire        req_valid = use_bus16 ? a16_valid : d32_valid;
    wire        req_write = use_bus16 ? a16_write : d32_write;
    wire [26:2] req_addr  = use_bus16 ? a16_addr  : d32_addr;
    wire [3:0]  req_wstrb = use_bus16 ? a16_wstrb : d32_wstrb;
    wire [31:0] req_wdata = use_bus16 ? a16_wdata : d32_wdata;
    wire        req_is_wp = use_bus16 ? a16_is_wp : d32_is_wp;
    wire        req_ack;
    wire [31:0] req_rdata;

    m68k_bus16_to_32 #(.MEM_ADDR_W(27)) u_bus16 (
        .cpu_valid (c16_valid),
        .cpu_write (c16_write),
        .cpu_addr  (c16_addr),
        .cpu_uds_n (c16_uds_n),
        .cpu_lds_n (c16_lds_n),
        .cpu_wdata (c16_wdata),
        .cpu_is_wp (c16_is_wp),
        .cpu_ack   (c16_ack),
        .cpu_rdata (c16_rdata),
        .l1_valid  (a16_valid),
        .l1_write  (a16_write),
        .l1_addr   (a16_addr),
        .l1_wstrb  (a16_wstrb),
        .l1_wdata  (a16_wdata),
        .l1_is_wp  (a16_is_wp),
        .l1_ack    (req_ack),
        .l1_rdata  (req_rdata)
    );

    wire        mem_req;
    wire        mem_we;
    wire        mem_burst;
    wire [26:2] mem_addr;
    wire [31:0] mem_wdata;
    wire [31:0] mem_wdata1;
    wire [31:0] mem_wdata2;
    wire [31:0] mem_wdata3;
    wire [3:0]  mem_wstrb;
    wire [3:0]  mem_wstrb1;
    wire [3:0]  mem_wstrb2;
    wire [3:0]  mem_wstrb3;
    reg  [31:0] mem_rdata = 32'd0;
    reg         mem_rvalid = 1'b0;
    reg         mem_ready = 1'b1;

    mac_l1_cache #(.MEM_ADDR_W(27)) dut (
        .clk            (clk),
        .rst_n          (rst_n),
        .cache_en       (cache_en),
        .flush_req      (flush_req),
        .flushing       (flushing),
        .wcb_drain_req  (wcb_drain_req),
        .wcb_busy       (wcb_busy),
        .snoop_inv_valid(snoop_inv_valid),
        .snoop_inv_index(snoop_inv_index),
        .snoop_inv_busy (snoop_inv_busy),
        .req_valid      (req_valid),
        .req_write      (req_write),
        .req_addr       (req_addr),
        .req_wstrb      (req_wstrb),
        .req_wdata      (req_wdata),
        .req_is_wp      (req_is_wp),
        .req_ack        (req_ack),
        .req_rdata      (req_rdata),
        .mem_req        (mem_req),
        .mem_we         (mem_we),
        .mem_burst      (mem_burst),
        .mem_addr       (mem_addr),
        .mem_wdata      (mem_wdata),
        .mem_wdata1     (mem_wdata1),
        .mem_wdata2     (mem_wdata2),
        .mem_wdata3     (mem_wdata3),
        .mem_wstrb      (mem_wstrb),
        .mem_wstrb1     (mem_wstrb1),
        .mem_wstrb2     (mem_wstrb2),
        .mem_wstrb3     (mem_wstrb3),
        .mem_rdata      (mem_rdata),
        .mem_rvalid     (mem_rvalid),
        .mem_ready      (mem_ready)
    );

    // 32K words (128 KB) folded with top address bit so 0x07FF_xxxx & 0x000x_xxxx never collide
    function [14:0] fold_addr;
        input [26:2] wa;
        begin
            fold_addr = {wa[26], wa[15:2]};
        end
    endfunction

    reg [31:0] backing [0:32767];
    integer i;
    integer mem_reads = 0;
    integer mem_writes = 0;

    reg        m_busy = 1'b0;
    reg        m_we = 1'b0;
    reg        m_burst = 1'b0;
    reg [26:2] m_addr = 25'd0;
    reg [31:0] m_wdata0 = 32'd0, m_wdata1 = 32'd0, m_wdata2 = 32'd0, m_wdata3 = 32'd0;
    reg [3:0]  m_wstrb0 = 4'd0,  m_wstrb1 = 4'd0,  m_wstrb2 = 4'd0,  m_wstrb3 = 4'd0;
    reg [3:0]  m_cnt = 4'd0;
    reg [1:0]  m_bidx = 2'd0;

    task apply_word_wr;
        input [14:0] waddr;
        input [31:0] wdat;
        input [3:0]  wstr;
        begin
            if (wstr[0]) backing[waddr][7:0]   <= wdat[7:0];
            if (wstr[1]) backing[waddr][15:8]  <= wdat[15:8];
            if (wstr[2]) backing[waddr][23:16] <= wdat[23:16];
            if (wstr[3]) backing[waddr][31:24] <= wdat[31:24];
        end
    endtask

    always @(posedge clk) begin
        mem_rvalid <= 1'b0;
        if (!m_busy) begin
            mem_ready <= 1'b1;
            if (mem_req && mem_ready) begin
                m_busy    <= 1'b1;
                m_we      <= mem_we;
                m_burst   <= mem_burst;
                m_addr    <= mem_addr;
                m_wdata0  <= mem_wdata;
                m_wdata1  <= mem_wdata1;
                m_wdata2  <= mem_wdata2;
                m_wdata3  <= mem_wdata3;
                m_wstrb0  <= mem_wstrb;
                m_wstrb1  <= mem_wstrb1;
                m_wstrb2  <= mem_wstrb2;
                m_wstrb3  <= mem_wstrb3;
                m_cnt     <= 4'd3;
                m_bidx    <= 2'd0;
                mem_ready <= 1'b0;
                if (mem_we) mem_writes <= mem_writes + 1;
                else        mem_reads  <= mem_reads + 1;
            end
        end else if (m_cnt != 4'd0) begin
            m_cnt <= m_cnt - 4'd1;
        end else if (m_we) begin
            if (m_burst) begin
                apply_word_wr(fold_addr({m_addr[26:4], 2'd0}), m_wdata0, m_wstrb0);
                apply_word_wr(fold_addr({m_addr[26:4], 2'd1}), m_wdata1, m_wstrb1);
                apply_word_wr(fold_addr({m_addr[26:4], 2'd2}), m_wdata2, m_wstrb2);
                apply_word_wr(fold_addr({m_addr[26:4], 2'd3}), m_wdata3, m_wstrb3);
            end else begin
                apply_word_wr(fold_addr(m_addr), m_wdata0, m_wstrb0);
            end
            m_busy    <= 1'b0;
            mem_ready <= 1'b1;
        end else begin
            mem_rvalid <= 1'b1;
            mem_rdata  <= backing[fold_addr({m_addr[26:4], m_addr[3:2] + m_bidx})];
            if (!m_burst || m_bidx == 2'd3) begin
                m_busy    <= 1'b0;
                mem_ready <= 1'b1;
            end else begin
                m_bidx <= m_bidx + 2'd1;
            end
        end
    end

    task do_rd32;
        input  [26:0] baddr;
        output [31:0] val;
        output integer cycs;
        begin
            cycs = 1;
            @(negedge clk);
            use_bus16 = 1'b0;
            d32_valid = 1'b1;
            d32_write = 1'b0;
            d32_addr  = baddr[26:2];
            d32_wstrb = 4'd0;
            d32_wdata = 32'd0;
            d32_is_wp = 1'b0;
            @(posedge clk);
            while (!req_ack) begin
                cycs = cycs + 1;
                @(posedge clk);
            end
            val = req_rdata;
            @(negedge clk);
            d32_valid = 1'b0;
        end
    endtask

    task do_wr32;
        input [26:0] baddr;
        input [3:0]  wstrb;
        input [31:0] wdata;
        input        wp;
        output integer cycs;
        begin
            cycs = 1;
            @(negedge clk);
            use_bus16 = 1'b0;
            d32_valid = 1'b1;
            d32_write = 1'b1;
            d32_addr  = baddr[26:2];
            d32_wstrb = wstrb;
            d32_wdata = wdata;
            d32_is_wp = wp;
            @(posedge clk);
            while (!req_ack) begin
                cycs = cycs + 1;
                @(posedge clk);
            end
            @(negedge clk);
            d32_valid = 1'b0;
            d32_is_wp = 1'b0;
        end
    endtask

    task do_rd16;
        input  [26:0] baddr;
        output [15:0] val;
        begin
            @(negedge clk);
            use_bus16 = 1'b1;
            c16_valid = 1'b1;
            c16_write = 1'b0;
            c16_addr  = baddr[26:1];
            c16_uds_n = 1'b0;
            c16_lds_n = 1'b0;
            c16_wdata = 16'd0;
            c16_is_wp = 1'b0;
            @(posedge clk);
            while (!c16_ack) @(posedge clk);
            val = c16_rdata;
            @(negedge clk);
            c16_valid = 1'b0;
            use_bus16 = 1'b0;
        end
    endtask

    task do_wr16;
        input [26:0] baddr;
        input        uds_n;
        input        lds_n;
        input [15:0] wdata;
        begin
            @(negedge clk);
            use_bus16 = 1'b1;
            c16_valid = 1'b1;
            c16_write = 1'b1;
            c16_addr  = baddr[26:1];
            c16_uds_n = uds_n;
            c16_lds_n = lds_n;
            c16_wdata = wdata;
            c16_is_wp = 1'b0;
            @(posedge clk);
            while (!c16_ack) @(posedge clk);
            @(negedge clk);
            c16_valid = 1'b0;
            use_bus16 = 1'b0;
        end
    endtask

    reg [31:0] r32;
    reg [15:0] r16;
    integer mr_before, mw_before, cycs;
    integer errs = 0;

    initial begin
        for (i = 0; i < 32768; i = i + 1)
            backing[i] = 32'hA000_0000 | i;

        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        while (flushing) @(posedge clk);

        // 1. Cold 32-bit miss & 2-cycle L1 hit
        mr_before = mem_reads;
        do_rd32(27'h000_1000, r32, cycs);
        if (r32 !== 32'hA000_0400 || mem_reads !== mr_before + 1) begin
            $display("FAIL cold 32b miss: %h mr=%0d", r32, mem_reads - mr_before); errs = errs + 1;
        end
        repeat (3) @(posedge clk);
        mr_before = mem_reads;
        do_rd32(27'h000_1004, r32, cycs);
        if (r32 !== 32'hA000_0401 || cycs > 2 || mem_reads !== mr_before) begin
            $display("FAIL 32b hit: %h cycs=%0d", r32, cycs); errs = errs + 1;
        end

        // 2. 64 KB 2-way set-associative co-residency (+32 KB = 0x000_9000) & LRU eviction (+64 KB = 0x001_1000)
        do_rd32(27'h000_9000, r32, cycs); // Way 1 of set 0x100
        if (r32 !== 32'hA000_2400) begin $display("FAIL way1 fill: %h", r32); errs = errs + 1; end
        repeat (3) @(posedge clk);
        mr_before = mem_reads;
        do_rd32(27'h000_1000, r32, cycs); // touches Way 0 -> Way 1 is LRU
        if (r32 !== 32'hA000_0400 || mem_reads !== mr_before || cycs > 2) begin
            $display("FAIL 2-way way0 hit: %h cycs=%0d", r32, cycs); errs = errs + 1;
        end
        do_rd32(27'h000_9000, r32, cycs); // touches Way 1 -> Way 0 is LRU
        if (r32 !== 32'hA000_2400 || mem_reads !== mr_before || cycs > 2) begin
            $display("FAIL 2-way way1 hit: %h cycs=%0d", r32, cycs); errs = errs + 1;
        end
        do_rd32(27'h000_1000, r32, cycs); // make Way 1 LRU again
        backing[fold_addr(25'h100_0400)] = 32'hDEAD_C0DE; // addr 0x0400_1000 (set 0x100, wa[26]=1)
        do_rd32(27'h400_1000, r32, cycs); // fills 3rd tag in set 0x100 (evicts Way 1 = 0x000_9000)
        if (r32 !== 32'hDEAD_C0DE) begin
            $display("FAIL 3rd way fill: %h", r32); errs = errs + 1;
        end
        repeat (3) @(posedge clk);
        mr_before = mem_reads;
        do_rd32(27'h000_1000, r32, cycs); // Way 0 was MRU -> must STILL hit
        if (r32 !== 32'hA000_0400 || mem_reads !== mr_before) begin
            $display("FAIL LRU evicted MRU way0: %h mr=%0d", r32, mem_reads - mr_before); errs = errs + 1;
        end
        do_rd32(27'h000_9000, r32, cycs); // Way 1 was LRU -> must miss and reload (+1 mem_read)
        if (r32 !== 32'hA000_2400 || mem_reads !== mr_before + 1) begin
            $display("FAIL LRU way1 miss expected: %h mr=%0d", r32, mem_reads - mr_before); errs = errs + 1;
        end
        // Restore Way 0 (0x000_1000) before write tests
        do_rd32(27'h000_1000, r32, cycs);
        repeat (3) @(posedge clk);

        // 3. Full 27-bit upper address test (128 MB region: 0x07FF_1000)
        backing[fold_addr(25'h1FFC400)] = 32'h5A5A_7788;
        do_rd32(27'h7FF_1000, r32, cycs);
        if (r32 !== 32'h5A5A_7788) begin
            $display("FAIL 27-bit upper addr read: %h", r32); errs = errs + 1;
        end
        repeat (3) @(posedge clk);

        // 4. Write-hit 2-cycle latency + partial byte strobe + bypass drains WCB
        mw_before = mem_writes;
        do_wr32(27'h000_1000, 4'b1010, 32'h1200_3400, 1'b0, cycs);
        if (cycs > 2) begin $display("FAIL write hit cycs=%0d > 2", cycs); errs = errs + 1; end
        do_rd32(27'h000_1000, r32, cycs);
        if (r32 !== 32'h1200_3400) begin $display("FAIL partial wr32 rb: %h", r32); errs = errs + 1; end

        @(negedge clk); cache_en = 1'b0;
        mr_before = mem_reads;
        do_rd32(27'h000_1000, r32, cycs);
        if (r32 !== 32'h1200_3400 || mem_reads !== mr_before + 1 || mem_writes !== mw_before + 1) begin
            $display("FAIL bypass read after wr32: %h mr=%0d mw=%0d", r32, mem_reads-mr_before, mem_writes-mw_before);
            errs = errs + 1;
        end
        @(negedge clk); cache_en = 1'b1;

        // 5. Write protection silently drops write
        mw_before = mem_writes;
        do_wr32(27'h000_1004, 4'b1111, 32'hDEAD_BEEF, 1'b1, cycs);
        if (mem_writes !== mw_before) begin $display("FAIL wp wrote mem"); errs = errs + 1; end
        do_rd32(27'h000_1004, r32, cycs);
        if (r32 !== 32'hA000_0401) begin $display("FAIL wp modified cache: %h", r32); errs = errs + 1; end

        // 6. 4x32-bit WCB coalescing into single BL=4 burst + flush
        mw_before = mem_writes;
        do_wr32(27'h000_3000, 4'b1111, 32'hC000_0001, 1'b0, cycs);
        do_wr32(27'h000_3004, 4'b1111, 32'hC000_0002, 1'b0, cycs);
        do_wr32(27'h000_3008, 4'b1111, 32'hC000_0003, 1'b0, cycs);
        do_wr32(27'h000_300C, 4'b1111, 32'hC000_0004, 1'b0, cycs);
        @(negedge clk); flush_req = 1'b1;
        @(posedge clk);
        @(negedge clk); flush_req = 1'b0;
        while (flushing) @(posedge clk);
        if (mem_writes !== mw_before + 1) begin
            $display("FAIL coalesced BL=4 write count=%0d (expected 1)", mem_writes - mw_before); errs = errs + 1;
        end
        if (backing[fold_addr(25'h000_0C00)] !== 32'hC000_0001 ||
            backing[fold_addr(25'h000_0C03)] !== 32'hC000_0004) begin
            $display("FAIL coalesced BL=4 data"); errs = errs + 1;
        end

        // 7. 11-bit snoop invalidate across upper set index (set 0x510 = addr 0x000_5100)
        do_rd32(27'h000_5100, r32, cycs);
        do_rd32(27'h000_5110, r32, cycs); // neighbor set 0x511
        backing[fold_addr(25'h000_1440)] = 32'h1357_2468;
        @(negedge clk);
        snoop_inv_index = 11'h510;
        snoop_inv_valid = 1'b1;
        @(posedge clk);
        @(negedge clk);
        snoop_inv_valid = 1'b0;
        while (snoop_inv_busy) @(posedge clk);
        mr_before = mem_reads;
        do_rd32(27'h000_5110, r32, cycs);
        if (mem_reads !== mr_before) begin $display("FAIL snoop_inv hit neighbor"); errs = errs + 1; end
        do_rd32(27'h000_5100, r32, cycs);
        if (r32 !== 32'h1357_2468 || mem_reads !== mr_before + 1) begin
            $display("FAIL snoop_inv reload: %h", r32); errs = errs + 1;
        end

        // 8. m68k_bus16_to_32 adapter verification (big-endian upper/lower + byte strobes)
        do_wr32(27'h000_6000, 4'b1111, 32'h1122_3344, 1'b0, cycs);
        @(negedge clk); wcb_drain_req = 1'b1;
        while (wcb_busy) @(posedge clk);
        @(negedge clk); wcb_drain_req = 1'b0;

        do_rd16(27'h000_6000, r16);
        if (r16 !== 16'h1122) begin $display("FAIL bus16 hi read: %h", r16); errs = errs + 1; end
        do_rd16(27'h000_6002, r16);
        if (r16 !== 16'h3344) begin $display("FAIL bus16 lo read: %h", r16); errs = errs + 1; end

        do_wr16(27'h000_6000, 1'b0, 1'b1, 16'hAA00); // byte 0 (MSB)
        do_wr16(27'h000_6002, 1'b1, 1'b0, 16'h00EE); // byte 3 (LSB)
        do_rd32(27'h000_6000, r32, cycs);
        if (r32 !== 32'hAA22_33EE) begin
            $display("FAIL bus16 byte write -> rd32: %h (expected aa2233ee)", r32); errs = errs + 1;
        end

        // 9. Critical-Word-First early ack for widx = 3 (drain WCB first)
        @(negedge clk); wcb_drain_req = 1'b1;
        while (wcb_busy) @(posedge clk);
        @(negedge clk); wcb_drain_req = 1'b0;
        repeat (3) @(posedge clk);
        backing[fold_addr(25'h000_1C00)] = 32'hF000_0000;
        backing[fold_addr(25'h000_1C03)] = 32'hF000_0003;
        do_rd32(27'h000_700C, r32, cycs);
        if (r32 !== 32'hF000_0003 || cycs !== 8) begin
            $display("FAIL CWF widx=3: %h cycs=%0d", r32, cycs); errs = errs + 1;
        end

        if (errs == 0)
            $display("PASS: tb_mac_l1_cache (64KB 2-way 32-bit, 128MB, 2-cycle hits, CWF, BL=4 WCB, 11-bit snoop, bus16_to_32)");
        else
            $fatal(1);
        $finish;
    end
endmodule
