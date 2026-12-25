// SPDX-License-Identifier: GPL-3.0-or-later
// Icarus Verilog unit testbench for mac_mmu68040

`timescale 1ns / 1ps

module tb_mac_mmu68040;
    reg clk = 1'b0;
    always #10 clk = ~clk;

    reg        rst_n = 1'b0;
    reg        hw_mmu_en = 1'b0;
    reg [15:0] tc = 16'd0;
    reg [31:0] urp = 32'd0, srp = 32'd0;
    reg [31:0] itt0 = 32'd0, itt1 = 32'd0, dtt0 = 32'd0, dtt1 = 32'd0;
    reg [2:0]  dfc = 3'd0;
    reg [2:0]  mmu_op = 3'd0;
    reg [31:0] mmu_op_addr = 32'd0;
    reg        req_valid = 1'b0;
    reg        req_write = 1'b0;
    reg [31:0] req_addr = 32'd0;
    reg [2:0]  req_fc = 3'd5;
    reg        cpu_clkena = 1'b0;

    wire [31:0] phys_addr;
    wire        mmu_ready, mmu_busy, mmu_fault, mmu_ci;
    wire        mmusr_we;
    wire [31:0] mmusr_out;
    wire        walk_req, walk_we;
    wire [31:2] walk_addr;
    wire [31:0] walk_wdata;
    reg         walk_ack = 1'b0;
    reg  [31:0] walk_rdata = 32'd0;
    wire        walk_berr;
    wire [31:0] dbg_mmu_walks, dbg_mmu_atc_hits, dbg_mmu_faults, dbg_mmu_pflush, dbg_mmu_ptest;

    mac_mmu68040 dut (
        .clk              (clk),
        .rst_n            (rst_n),
        .hw_mmu_en        (hw_mmu_en),
        .tc               (tc),
        .urp              (urp),
        .srp              (srp),
        .itt0             (itt0),
        .itt1             (itt1),
        .dtt0             (dtt0),
        .dtt1             (dtt1),
        .dfc              (dfc),
        .mmu_op           (mmu_op),
        .mmu_op_addr      (mmu_op_addr),
        .req_valid        (req_valid),
        .req_write        (req_write),
        .req_addr         (req_addr),
        .req_fc           (req_fc),
        .cpu_clkena       (cpu_clkena),
        .phys_addr        (phys_addr),
        .mmu_ready        (mmu_ready),
        .mmu_busy         (mmu_busy),
        .mmu_fault        (mmu_fault),
        .mmu_ci           (mmu_ci),
        .mmusr_we         (mmusr_we),
        .mmusr_out        (mmusr_out),
        .walk_req         (walk_req),
        .walk_we          (walk_we),
        .walk_addr        (walk_addr),
        .walk_wdata       (walk_wdata),
        .walk_ack         (walk_ack),
        .walk_rdata       (walk_rdata),
        .walk_berr        (walk_berr),
        .dbg_mmu_walks    (dbg_mmu_walks),
        .dbg_mmu_atc_hits (dbg_mmu_atc_hits),
        .dbg_mmu_faults   (dbg_mmu_faults),
        .dbg_mmu_pflush   (dbg_mmu_pflush),
        .dbg_mmu_ptest    (dbg_mmu_ptest)
    );

    // 64 KB simulated physical RAM for page tables (0x0000_0000 .. 0x0000_FFFF)
    reg [31:0] ram [0:16383];
    assign walk_berr = walk_req && (walk_addr[31:16] != 16'd0);

    reg        walk_pending = 1'b0;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            walk_ack     <= 1'b0;
            walk_rdata   <= 32'd0;
            walk_pending <= 1'b0;
        end else begin
            walk_ack <= 1'b0;
            if (walk_pending) begin
                walk_pending <= 1'b0;
            end else if (walk_req && !walk_berr) begin
                if (walk_we)
                    ram[walk_addr[15:2]] <= walk_wdata;
                else
                    walk_rdata <= ram[walk_addr[15:2]];
                walk_ack     <= 1'b1;
                walk_pending <= 1'b1;
            end
        end
    end

    reg [31:0] last_mmusr = 32'd0;
    reg        got_mmusr  = 1'b0;
    always @(posedge clk) begin
        if (mmusr_we) begin
            last_mmusr <= mmusr_out;
            got_mmusr  <= 1'b1;
        end
    end

    task check_eq;
        input [31:0] got;
        input [31:0] exp;
        input [255:0] label;
        begin
            if (got !== exp) begin
                $display("FAIL [%0s]: got=0x%08x exp=0x%08x", label, got, exp);
                $fatal(1);
            end
        end
    endtask

    task do_access;
        input [31:0] addr;
        input        wr;
        input [2:0]  fc;
        output [31:0] pa;
        output        flt;
        output        ci;
        integer t;
        begin
            @(negedge clk);
            req_valid  = 1'b1;
            req_addr   = addr;
            req_write  = wr;
            req_fc     = fc;
            cpu_clkena = 1'b0;
            t = 0;
            #1;
            while (!mmu_ready && t < 100) begin
                @(posedge clk);
                #1;
                t = t + 1;
            end
            if (!mmu_ready) begin
                $display("FAIL: timeout on access 0x%08x fc=%0d wr=%0d", addr, fc, wr);
                $fatal(1);
            end
            pa  = phys_addr;
            flt = mmu_fault;
            ci  = mmu_ci;
            @(negedge clk);
            cpu_clkena = 1'b1;
            @(posedge clk);
            @(negedge clk);
            req_valid  = 1'b0;
            cpu_clkena = 1'b0;
        end
    endtask

    task do_pflush;
        input [2:0]  op;
        input [31:0] addr;
        input [2:0]  fc_val;
        begin
            @(negedge clk);
            mmu_op      = op;
            mmu_op_addr = addr;
            dfc         = fc_val;
            @(posedge clk);
            @(negedge clk);
            mmu_op      = 3'd0;
            @(posedge clk);
        end
    endtask

    task do_ptest;
        input [2:0]  op;
        input [31:0] addr;
        input [2:0]  fc_val;
        output [31:0] mmusr;
        integer t;
        begin
            got_mmusr = 1'b0;
            @(negedge clk);
            mmu_op      = op;
            mmu_op_addr = addr;
            dfc         = fc_val;
            @(posedge clk);
            @(negedge clk);
            mmu_op      = 3'd0;
            t = 0;
            while (!got_mmusr && t < 100) begin
                @(posedge clk);
                #1;
                t = t + 1;
            end
            if (!got_mmusr) begin
                $display("FAIL: timeout on PTEST 0x%08x fc=%0d", addr, fc_val);
                $fatal(1);
            end
            mmusr = last_mmusr;
            // Wait until idle
            while (mmu_busy) begin
                @(posedge clk);
                #1;
            end
        end
    endtask

    // Memory map for page tables:
    // SRP root table (4K & 8K): 0x1000
    // URP root table (4K):      0x1200
    // L2 pointer table S:       0x2000
    // L2 pointer table U:       0x2200
    // L3 page table S (4K):     0x3000
    // L3 page table S2 (4K):    0x3200 (for LRU / set collision via 0x0001_0xxx, 0x0002_0xxx, 0x0003_0xxx)
    // L3 page table U (4K):     0x3400
    // Indirect target S:        0x4000
    // L3 page table S (8K):     0x5000
    integer i;
    reg [31:0] pa, msr, prev_walks, prev_hits;
    reg flt, ci;

    initial begin
        for (i = 0; i < 16384; i = i + 1)
            ram[i] = 32'd0;

        // Setup 4 KB Supervisor tables (SRP = 0x1000)
        // VA 0x0000_0000..0x01FF_FFFF -> L1[0] -> L2 @ 0x2000 (UDT=11, U=0)
        ram[32'h1000 >> 2] = 32'h0000_2003;
        // L1[1] (VA 0x0200_0000) -> L2 @ 0x2000 with W=1 (cumulative WP!)
        ram[32'h1004 >> 2] = 32'h0000_2007;
        // L1[2] (VA 0x0400_0000) -> Invalid (0x0)
        ram[32'h1008 >> 2] = 32'h0000_0000;
        // L1[3] (VA 0x0600_0000) -> Out-of-range L2 pointer (walk_berr!)
        ram[32'h100C >> 2] = 32'h0040_0003;

        // L2[0] (VA 0x0000_0000..0x0003_FFFF) -> L3 @ 0x3000 (4K)
        ram[32'h2000 >> 2] = 32'h0000_3003;
        // L2[1] (VA 0x0004_0000..0x0007_FFFF) -> L3 @ 0x3200 (4K)
        ram[32'h2004 >> 2] = 32'h0000_3203;

        // L3 @ 0x3000 (4K pages, idx = addr[17:12]):
        // 0x0000_0xxx: PA 0x0012_3000, PDT=01, U=0, M=0, CM=00, S=0, G=0
        ram[(32'h3000 + 0*4)  >> 2] = 32'h0012_3001;
        // 0x0000_1xxx: PA 0x0012_4000, PDT=01, U=1, M=0, CM=10 (CI), S=1, G=1, U1=1, U0=0
        ram[(32'h3000 + 1*4)  >> 2] = 32'h0012_46C9;
        // 0x0000_2xxx: Indirect -> 0x4000
        ram[(32'h3000 + 2*4)  >> 2] = 32'h0000_4002;
        // Indirect target @ 0x4000: PA 0x0012_5000, PDT=01, U=0, M=0, CM=00
        ram[32'h4000 >> 2]          = 32'h0012_5001;
        // 0x0000_3xxx: Double indirect -> 0x4004 -> 0x4008 (invalid!)
        ram[(32'h3000 + 3*4)  >> 2] = 32'h0000_4006;
        ram[32'h4004 >> 2]          = 32'h0000_400A;
        // 0x0000_4xxx: Invalid
        ram[(32'h3000 + 4*4)  >> 2] = 32'h0000_0000;
        // 0x0000_5xxx: WP page (W=1, U=1, M=0)
        ram[(32'h3000 + 5*4)  >> 2] = 32'h0012_600D;
        // 0x0001_0xxx: Same ATC set 0 as 0x0000_0xxx -> PA 0x0021_0000 (U=1, M=1)
        ram[(32'h3000 + 16*4) >> 2] = 32'h0021_0019;
        // 0x0002_0xxx: Same ATC set 0 -> PA 0x0022_0000 (U=1, M=1)
        ram[(32'h3000 + 32*4) >> 2] = 32'h0022_0019;

        // Setup User tables (URP = 0x1200)
        // L1[0] -> L2 @ 0x2200 -> L3 @ 0x3400
        ram[32'h1200 >> 2] = 32'h0000_220B;
        ram[32'h2200 >> 2] = 32'h0000_340B;
        // 0x0000_0xxx (user): PA 0x0030_0000, S=0, U=1, M=1
        ram[(32'h3400 + 0*4) >> 2] = 32'h0030_0019;
        // 0x0000_1xxx (user): PA 0x0030_1000, S=1 (supervisor-only -> fault!)
        ram[(32'h3400 + 1*4) >> 2] = 32'h0030_1099;

        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);

        // 1. Bypass (hw_mmu_en=0)
        hw_mmu_en = 1'b0; tc = 16'h8000;
        req_valid = 1'b1; req_addr = 32'h1234_5678; req_fc = 3'd5;
        #1;
        check_eq(phys_addr, 32'h1234_5678, "bypass_hw_en0_pa");
        check_eq({31'd0, mmu_ready}, 32'd1, "bypass_hw_en0_rdy");
        req_valid = 1'b0;

        hw_mmu_en = 1'b1; tc = 16'h0000;
        srp = 32'h0000_1000; urp = 32'h0000_1200;
        req_valid = 1'b1; req_addr = 32'hDEAD_BEEF;
        #1;
        check_eq(phys_addr, 32'hDEAD_BEEF, "bypass_tc_e0_pa");
        check_eq({31'd0, mmu_ready}, 32'd1, "bypass_tc_e0_rdy");
        req_valid = 1'b0;

        // 2. TTRs (ITT0, DTT0 with W=1, CI=1)
        tc   = 16'h8000; // Enable, 4 KB
        itt0 = 32'h5000_A040; // LA=0x50, mask=0x00, E=1, S=sup(01), CM=10(CI), W=0
        dtt0 = 32'h5000_E044; // LA=0x50, mask=0x00, E=1, S=both(11), CM=10(CI), W=1
        do_access(32'h5000_1234, 1'b0, 3'd6, pa, flt, ci); // inst fetch sup
        check_eq(pa, 32'h5000_1234, "itt0_pa");
        check_eq({31'd0, flt}, 32'd0, "itt0_flt");
        check_eq({31'd0, ci}, 32'd1, "itt0_ci");
        do_access(32'h5000_5678, 1'b1, 3'd5, pa, flt, ci); // data write -> W fault
        check_eq(pa, 32'h5000_5678, "dtt0_wr_pa");
        check_eq({31'd0, flt}, 32'd1, "dtt0_wr_flt");
        check_eq({31'd0, ci}, 32'd1, "dtt0_wr_ci");
        itt0 = 32'd0; dtt0 = 32'd0;

        // 3. 4 KB 3-level walk + U bit writeback (read) + M bit writeback (write)
        do_access(32'h0000_0124, 1'b0, 3'd5, pa, flt, ci);
        check_eq(pa, 32'h0012_3124, "walk4k_s_rd_pa");
        check_eq({31'd0, flt}, 32'd0, "walk4k_s_rd_flt");
        check_eq(ram[32'h1000 >> 2], 32'h0000_200B, "l1_u_set");
        check_eq(ram[32'h2000 >> 2], 32'h0000_300B, "l2_u_set");
        check_eq(ram[32'h3000 >> 2], 32'h0012_3009, "l3_u_set_m0");

        // ATC hit on read
        prev_walks = dbg_mmu_walks;
        prev_hits  = dbg_mmu_atc_hits;
        do_access(32'h0000_0456, 1'b0, 3'd5, pa, flt, ci);
        check_eq(pa, 32'h0012_3456, "atc_hit_pa");
        check_eq(dbg_mmu_walks, prev_walks, "atc_hit_no_walk");
        check_eq(dbg_mmu_atc_hits, prev_hits + 1, "atc_hit_cnt");

        // Write to clean page (M=0 in ATC) triggers walk & sets M=1 in L3
        do_access(32'h0000_0788, 1'b1, 3'd5, pa, flt, ci);
        check_eq(pa, 32'h0012_3788, "walk4k_s_wr_pa");
        check_eq({31'd0, flt}, 32'd0, "walk4k_s_wr_flt");
        check_eq(ram[32'h3000 >> 2], 32'h0012_3019, "l3_m_set");

        // 4. User root table (URP) isolation
        do_access(32'h0000_0200, 1'b0, 3'd1, pa, flt, ci);
        check_eq(pa, 32'h0030_0200, "walk4k_u_pa");
        check_eq({31'd0, flt}, 32'd0, "walk4k_u_flt");

        // 5. S violation (user access to S=1 page)
        do_access(32'h0000_1200, 1'b0, 3'd1, pa, flt, ci);
        check_eq({31'd0, flt}, 32'd1, "s_violation_flt");

        // 6. W violation (L3 W=1 and cumulative L1 W=1) - M must NOT be set
        do_access(32'h0000_5010, 1'b1, 3'd5, pa, flt, ci);
        check_eq({31'd0, flt}, 32'd1, "l3_w_flt");
        check_eq(ram[(32'h3000 + 5*4) >> 2], 32'h0012_600D, "l3_w_no_m");
        do_access(32'h0200_0010, 1'b1, 3'd5, pa, flt, ci);
        check_eq({31'd0, flt}, 32'd1, "l1_cum_w_flt");

        // 7. Indirect descriptor + U/M writeback to target only
        do_access(32'h0000_2345, 1'b1, 3'd5, pa, flt, ci);
        check_eq(pa, 32'h0012_5345, "ind_wr_pa");
        check_eq({31'd0, flt}, 32'd0, "ind_wr_flt");
        check_eq(ram[(32'h3000 + 2*4) >> 2], 32'h0000_4002, "ind_ptr_unchanged");
        check_eq(ram[32'h4000 >> 2], 32'h0012_5019, "ind_tgt_um_set");

        // 8. Double-indirect, invalid, and walk_berr faults
        do_access(32'h0000_3000, 1'b0, 3'd5, pa, flt, ci);
        check_eq({31'd0, flt}, 32'd1, "double_ind_flt");
        do_access(32'h0000_4000, 1'b0, 3'd5, pa, flt, ci);
        check_eq({31'd0, flt}, 32'd1, "l3_invalid_flt");
        do_access(32'h0400_0000, 1'b0, 3'd5, pa, flt, ci);
        check_eq({31'd0, flt}, 32'd1, "l1_invalid_flt");
        do_access(32'h0600_0000, 1'b0, 3'd5, pa, flt, ci);
        check_eq({31'd0, flt}, 32'd1, "walk_berr_flt");

        // 9. ATC LRU eviction test (set 0 already has S:0x0000_0xxx and U:0x0000_0xxx)
        do_pflush(3'b100, 32'd0, 3'd5); // PFLUSHA
        do_access(32'h0000_0000, 1'b0, 3'd5, pa, flt, ci); // fills way 0 (lru=1)
        do_access(32'h0001_0000, 1'b0, 3'd5, pa, flt, ci); // fills way 1 (lru=0)
        do_access(32'h0000_0004, 1'b0, 3'd5, pa, flt, ci); // touches way 0 (lru=1 -> way 1 is LRU)
        prev_walks = dbg_mmu_walks;
        do_access(32'h0002_0000, 1'b0, 3'd5, pa, flt, ci); // evicts way 1 (0x0001_0xxx)
        check_eq(dbg_mmu_walks, prev_walks + 1, "lru_fill_walk");
        prev_hits = dbg_mmu_atc_hits;
        do_access(32'h0000_0008, 1'b0, 3'd5, pa, flt, ci); // must still hit way 0!
        check_eq(dbg_mmu_atc_hits, prev_hits + 1, "lru_kept_way0");
        prev_walks = dbg_mmu_walks;
        do_access(32'h0001_0008, 1'b0, 3'd5, pa, flt, ci); // must miss (evicted)!
        check_eq(dbg_mmu_walks, prev_walks + 1, "lru_evicted_way1");

        // 10. PFLUSH* variants (load non-global 0x0000_0xxx and global 0x0000_1xxx)
        do_pflush(3'b100, 32'd0, 3'd5); // PFLUSHA
        do_access(32'h0000_0000, 1'b0, 3'd5, pa, flt, ci); // G=0
        do_access(32'h0000_1000, 1'b0, 3'd5, pa, flt, ci); // G=1
        check_eq({31'd0, ci}, 32'd1, "page_ci_set");

        // PFLUSHN 0x0000_1000 must preserve G=1 entry
        do_pflush(3'b001, 32'h0000_1000, 3'd5);
        prev_hits = dbg_mmu_atc_hits;
        do_access(32'h0000_1004, 1'b0, 3'd5, pa, flt, ci);
        check_eq(dbg_mmu_atc_hits, prev_hits + 1, "pflushn_kept_global");

        // PFLUSHN 0x0000_0000 must evict G=0 entry
        do_pflush(3'b001, 32'h0000_0000, 3'd5);
        prev_walks = dbg_mmu_walks;
        do_access(32'h0000_0004, 1'b0, 3'd5, pa, flt, ci);
        check_eq(dbg_mmu_walks, prev_walks + 1, "pflushn_evicted_nonglobal");

        // PFLUSHAN must keep G=1 and evict G=0
        do_pflush(3'b011, 32'd0, 3'd5);
        prev_hits = dbg_mmu_atc_hits;
        do_access(32'h0000_1008, 1'b0, 3'd5, pa, flt, ci);
        check_eq(dbg_mmu_atc_hits, prev_hits + 1, "pflushan_kept_global");
        prev_walks = dbg_mmu_walks;
        do_access(32'h0000_0008, 1'b0, 3'd5, pa, flt, ci);
        check_eq(dbg_mmu_walks, prev_walks + 1, "pflushan_evicted_nonglobal");

        // PFLUSH 0x0000_1000 MUST evict G=1 entry
        do_pflush(3'b010, 32'h0000_1000, 3'd5);
        prev_walks = dbg_mmu_walks;
        do_access(32'h0000_100C, 1'b0, 3'd5, pa, flt, ci);
        check_eq(dbg_mmu_walks, prev_walks + 1, "pflush_evicted_global");

        // 11. PTESTR / PTESTW MMUSR checks
        do_ptest(3'b110, 32'h0000_1000, 3'd5, msr);
        // PA=0x0012_4000, B=0, G=1, U1=1, U0=0, S=1, CM=10, M=0, W=0, T=0, R=1 -> 0x0012_46C1
        check_eq(msr, 32'h0012_46C1, "ptestr_g_u1_s_ci_r");
        do_ptest(3'b101, 32'h0000_5000, 3'd5, msr);
        // PA=0x0012_6000, W=1, R=1 -> 0x0012_6005
        check_eq(msr, 32'h0012_6005, "ptestw_wp_r");
        do_ptest(3'b110, 32'h0600_0000, 3'd5, msr);
        // B=1, R=0 -> 0x0000_0800
        check_eq(msr, 32'h0000_0800, "ptestr_berr");
        dtt0 = 32'h7000_E044;
        do_ptest(3'b110, 32'h7000_2000, 3'd5, msr);
        // PA=0x7000_2000, CM=10, W=1, T=1, R=0 -> 0x7000_2046
        check_eq(msr, 32'h7000_2046, "ptestr_ttr");
        dtt0 = 32'd0;

        // 12. 8 KB page walk (TC[14]=1) across both 4 KB halves of one 8 KB page
        tc = 16'hC000;
        do_pflush(3'b100, 32'd0, 3'd5);
        ram[32'h2000 >> 2] = 32'h0000_500B; // L2[0] -> 8K L3 @ 0x5000
        // 8K page 0 (0x0000_0000..0x0000_1FFF) -> PA 0x0018_2000, U=1, M=1, PDT=01
        ram[32'h5000 >> 2] = 32'h0018_2019;
        do_access(32'h0000_0345, 1'b0, 3'd5, pa, flt, ci);
        check_eq(pa, 32'h0018_2345, "walk8k_lo_pa");
        check_eq({31'd0, flt}, 32'd0, "walk8k_lo_flt");
        prev_hits = dbg_mmu_atc_hits;
        do_access(32'h0000_1ABC, 1'b0, 3'd5, pa, flt, ci);
        check_eq(pa, 32'h0018_3ABC, "walk8k_hi_pa");
        check_eq(dbg_mmu_atc_hits, prev_hits + 1, "walk8k_hi_atc_hit");

        $display("PASS: tb_mac_mmu68040 (walks=%0d hits=%0d faults=%0d pflush=%0d ptest=%0d)",
                 dbg_mmu_walks, dbg_mmu_atc_hits, dbg_mmu_faults, dbg_mmu_pflush, dbg_mmu_ptest);
        $finish;
    end
endmodule
