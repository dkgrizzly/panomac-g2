// SPDX-License-Identifier: GPL-3.0-or-later
// Unit Testbench for Quadra 800 DP83932 SONIC + 27-bit eth_mac (GMII/MII + Loopback)

`timescale 1ns / 1ps

module tb_mac_sonic;

    reg clk = 1'b0;
    always #10 clk = ~clk; // 50 MHz

    reg eth_clk = 1'b0;
    always #4 eth_clk = ~eth_clk; // 125 MHz

    reg rst_n = 1'b0;

    // CPU slave interface
    reg         req_valid = 1'b0;
    reg         req_write = 1'b0;
    reg  [7:0]  addr      = 8'd0;
    reg         cpu_lw    = 1'b0;
    reg  [15:0] wdata     = 16'd0;
    wire        req_ack;
    wire [15:0] rdata;
    wire        sonic_irq;

    // Internal AHB master <-> eth_mac
    wire        ahb_hsel, ahb_hwrite, ahb_hreadyout, ahb_hresp;
    wire [1:0]  ahb_htrans;
    wire [31:0] ahb_haddr, ahb_hwdata, ahb_hrdata;
    wire        eth_irq_unused;

    // L1 coherence
    wire        wcb_drain_req;
    wire        inv_valid;
    wire [10:0] inv_index;
    integer     wcb_seen = 0;
    integer     inv_seen = 0;

    // DDR2 DMA
    wire        dma_req, dma_we, dma_burst;
    wire [26:2] dma_addr;
    wire [31:0] dma_wdata;
    wire [3:0]  dma_wstrb;
    reg  [31:0] dma_rdata = 32'd0;
    reg         dma_rvalid = 1'b0;
    reg         dma_ready = 1'b1;

    // Simple 16 KB simulated DDR2 @ 0x0460_0000
    reg [31:0] mem [0:4095];
    localparam [26:2] MEM_BASE = 25'h1180000; // 0x0460_0000 >> 2

    always @(posedge clk) begin
        if (wcb_drain_req) wcb_seen <= wcb_seen + 1;
        if (inv_valid)     inv_seen <= inv_seen + 1;
        dma_rvalid <= 1'b0;
        if (dma_req && dma_ready) begin
            if (dma_we) begin
                if (dma_wstrb[3]) mem[dma_addr - MEM_BASE][31:24] <= dma_wdata[31:24];
                if (dma_wstrb[2]) mem[dma_addr - MEM_BASE][23:16] <= dma_wdata[23:16];
                if (dma_wstrb[1]) mem[dma_addr - MEM_BASE][15:8]  <= dma_wdata[15:8];
                if (dma_wstrb[0]) mem[dma_addr - MEM_BASE][7:0]   <= dma_wdata[7:0];
            end else begin
                dma_rdata  <= mem[dma_addr - MEM_BASE];
                dma_rvalid <= 1'b1;
            end
        end
    end

    // Lightweight Marvell 88E1119R MDIO slave responder
    wire eth_mdc, eth_mdio;
    pullup (eth_mdio);
    reg  mdio_drv = 1'b0, mdio_out = 1'b1;
    assign eth_mdio = mdio_drv ? mdio_out : 1'bz;
    reg [15:0] phy_ssr = 16'hAC00; // 1000M FD link up initially

    reg prev_mdc = 1'b0;
    reg [5:0] mdio_bits = 6'd0;
    reg [31:0] mdio_sh = 32'd0;
    reg [15:0] mdio_tx = 16'd0;
    reg        mdio_in_frame = 1'b0;
    always @(posedge clk) begin
        prev_mdc <= eth_mdc;
        if (!prev_mdc && eth_mdc) begin
            if (!mdio_in_frame) begin
                if (eth_mdio === 1'b0) begin
                    mdio_in_frame <= 1'b1;
                    mdio_bits     <= 6'd1;
                    mdio_sh       <= 32'd0;
                    mdio_drv      <= 1'b0;
                end
            end else begin
                mdio_sh <= {mdio_sh[30:0], (eth_mdio === 1'b1)};
                mdio_bits <= mdio_bits + 6'd1;
                if (mdio_bits == 6'd13) begin
                    // Clause 22: entering on bit_idx=18 (REG[0]); sh[10:9]=OP, sh[3:0]=REG[4:1]
                    if (mdio_sh[10:9] == 2'b10) begin
                        case ({mdio_sh[3:0], (eth_mdio === 1'b1)})
                            5'h01:   mdio_tx <= 16'h796D; // BMSR link up
                            5'h02:   mdio_tx <= 16'h0141; // Marvell OUI
                            5'h11:   mdio_tx <= phy_ssr;  // Specific Status
                            default: mdio_tx <= 16'h0000;
                        endcase
                        mdio_drv <= 1'b1;
                        mdio_out <= 1'b0; // TA 0
                    end
                end else if (mdio_bits >= 6'd15 && mdio_bits <= 6'd30) begin
                    mdio_out <= mdio_tx[15 - (mdio_bits - 6'd15)];
                end else if (mdio_bits >= 6'd31) begin
                    mdio_drv      <= 1'b0;
                    mdio_in_frame <= 1'b0;
                end
            end
        end
    end

    wire       eth_txen, eth_txer, eth_gtx_out;
    wire [3:0] eth_txd, eth_txd_hi;
    wire       em_wcb_unused, em_inv_req_unused, em_dma_req_unused, em_dma_we_unused, em_dma_burst_unused;
    wire [10:0] em_inv_idx_unused;
    wire [26:2] em_dma_addr_unused;
    wire [31:0] em_w0, em_w1, em_w2, em_w3;

    eth_mac #(
        .CLK_MHZ      (50),
        .SUPPORT_GMII (1),
        .RX_RING_BITS (2),
        .TX_RING_BITS (0),
        .MEM_ADDR_W   (27),
        .L1_IDX_W     (11)
    ) u_eth_mac (
        .clk             (clk),
        .rst_n           (rst_n),
        .hsel            (ahb_hsel),
        .htrans          (ahb_htrans),
        .hwrite          (ahb_hwrite),
        .haddr           (ahb_haddr),
        .hwdata          (ahb_hwdata),
        .hready_in       (ahb_hreadyout),
        .hrdata          (ahb_hrdata),
        .hreadyout       (ahb_hreadyout),
        .hresp           (ahb_hresp),
        .eth_irq         (eth_irq_unused),
        .eth_mdio        (eth_mdio),
        .eth_mdc         (eth_mdc),
        .eth_rxd         (4'd0),
        .eth_rxd_hi      (4'd0),
        .eth_rxdv        (1'b0),
        .eth_rxc         (eth_clk),
        .eth_rxer        (1'b0),
        .eth_txer        (eth_txer),
        .eth_txc         (eth_clk),
        .eth_txen        (eth_txen),
        .eth_txd         (eth_txd),
        .eth_txd_hi      (eth_txd_hi),
        .eth_gtx_clk_in  (eth_clk),
        .eth_gtx_clk_out (eth_gtx_out),
        .eth_col         (1'b0),
        .eth_crs         (1'b0),
        .eth_int_n       (1'b1),
        .eth_link        (1'b1),
        .vram_32k        (5'd0),
        .mmu_active      (1'b0),
        .mmu_32bit       (1'b1),
        .wcb_drain_req   (em_wcb_unused),
        .wcb_busy        (1'b0),
        .inv_req         (em_inv_req_unused),
        .inv_index       (em_inv_idx_unused),
        .inv_ack         (1'b1),
        .inv_busy        (1'b0),
        .dma_req         (em_dma_req_unused),
        .dma_we          (em_dma_we_unused),
        .dma_burst       (em_dma_burst_unused),
        .dma_addr        (em_dma_addr_unused),
        .dma_wdata0      (em_w0),
        .dma_wdata1      (em_w1),
        .dma_wdata2      (em_w2),
        .dma_wdata3      (em_w3),
        .dma_rdata       (32'd0),
        .dma_rvalid      (1'b0),
        .dma_ack         (1'b0),
        .dma_done        (1'b0)
    );

    mac_sonic #(
        .MEM_ADDR_W    (27),
        .L1_IDX_W      (11),
        .SIM_FAST_TICK (1),
        .CPU_CLK_MHZ   (50),
        .PHY_ADDR      (5'd0)
    ) u_sonic (
        .clk           (clk),
        .rst_n         (rst_n),
        .req_valid     (req_valid),
        .req_write     (req_write),
        .addr          (addr),
        .cpu_longword  (cpu_lw),
        .we_hi         (1'b1),
        .we_lo         (1'b1),
        .wdata         (wdata),
        .req_ack       (req_ack),
        .rdata         (rdata),
        .sonic_irq     (sonic_irq),
        .ahb_hsel      (ahb_hsel),
        .ahb_htrans    (ahb_htrans),
        .ahb_hwrite    (ahb_hwrite),
        .ahb_haddr     (ahb_haddr),
        .ahb_hwdata    (ahb_hwdata),
        .ahb_hrdata    (ahb_hrdata),
        .ahb_hreadyout (ahb_hreadyout),
        .wcb_drain_req (wcb_drain_req),
        .wcb_busy      (1'b0),
        .inv_valid     (inv_valid),
        .inv_index     (inv_index),
        .inv_busy      (1'b0),
        .dma_req       (dma_req),
        .dma_we        (dma_we),
        .dma_burst     (dma_burst),
        .dma_addr      (dma_addr),
        .dma_wdata     (dma_wdata),
        .dma_wstrb     (dma_wstrb),
        .dma_rdata     (dma_rdata),
        .dma_rvalid    (dma_rvalid),
        .dma_ready     (dma_ready)
    );

    task sonic_wr(input [5:0] regno, input [15:0] val);
        begin
            @(posedge clk);
            req_valid <= 1'b1;
            req_write <= 1'b1;
            addr      <= {regno, 2'b00};
            cpu_lw    <= 1'b0;
            wdata     <= val;
            wait (req_ack);
            @(posedge clk);
            req_valid <= 1'b0;
            req_write <= 1'b0;
        end
    endtask

    task sonic_rd(input [5:0] regno, output [15:0] val);
        begin
            @(posedge clk);
            req_valid <= 1'b1;
            req_write <= 1'b0;
            addr      <= {regno, 2'b00};
            cpu_lw    <= 1'b0;
            wait (req_ack);
            val = rdata;
            @(posedge clk);
            req_valid <= 1'b0;
        end
    endtask

    integer i, t;
    reg [15:0] rv;

    initial begin
        for (i = 0; i < 4096; i = i + 1) mem[i] = 32'd0;

        // Place descriptors in DDR2 @ 0x0460_0000 (32-bit mode: DCR[5]=1)
        // +0x0000: CAM (1 entry: ep=0, MAC 02:50:4D:00:00:02)
        mem[0] = 32'h0000_0000; // ep = 0
        mem[1] = 32'h5002_0000; // cap0 = {mac1=0x50, mac0=0x02}
        mem[2] = 32'h004D_0000; // cap1 = {mac3=0x00, mac2=0x4D}
        mem[3] = 32'h0200_0000; // cap2 = {mac5=0x02, mac4=0x00}
        mem[4] = 32'h0001_0000; // CE = 0x0001

        // +0x0100 (word 0x40): RRA (pkt buf at 0x0460_1000, size 0x0600 bytes)
        mem[64] = 32'h1000_0000; // ptr_lo
        mem[65] = 32'h0460_0000; // ptr_hi
        mem[66] = 32'h0300_0000; // wc_lo (words)
        mem[67] = 32'h0000_0000; // wc_hi

        // +0x0200 (word 0x80): RDA
        mem[128] = 32'h0000_0000; // status
        mem[133] = 32'h0201_0000; // link (EOL)
        mem[134] = 32'hFFFF_0000; // in_use

        // +0x0300 (word 0xC0): TDA (2 fragments totaling 60 bytes)
        mem[192] = 32'h0000_0000; // status
        mem[193] = 32'h8000_0000; // config (PINT=1)
        mem[194] = 32'h003C_0000; // pkt_size = 60
        mem[195] = 32'h0002_0000; // frag_count = 2
        mem[196] = 32'h0400_0000; // f0 ptr_lo -> 0x0460_0400
        mem[197] = 32'h0460_0000; // f0 ptr_hi
        mem[198] = 32'h000E_0000; // f0 size = 14
        mem[199] = 32'h0420_0000; // f1 ptr_lo -> 0x0460_0420
        mem[200] = 32'h0460_0000; // f1 ptr_hi
        mem[201] = 32'h002E_0000; // f1 size = 46
        mem[202] = 32'h0301_0000; // link (EOL)

        // +0x0400 (word 0x100): Fragment 0 (14B Eth hdr: dst=src=02:50:4D:00:00:02, etype=0x9000)
        mem[256] = 32'h0250_4D00;
        mem[257] = 32'h0002_0250;
        mem[258] = 32'h4D00_0002;
        mem[259] = 32'h9000_0000;

        // +0x0420 (word 0x108): Fragment 1 (46B payload starting with "SONIC!")
        mem[264] = 32'h534F_4E49; // "SONI"
        mem[265] = 32'h4321_5A5A; // "C!ZZ"

        repeat (10) @(posedge clk);
        rst_n = 1'b1;
        repeat (10) @(posedge clk);

        // 1. Check DP83932 silicon rev == 0x0004
        sonic_rd(6'h28, rv);
        if (rv !== 16'h0004) begin
            $display("FAIL: SR=%04X expected 0004", rv);
            $fatal(1);
        end

        // 2. Enable 1000M GMII auto-negotiation via MDIO poll (phy_ssr = 0xAC00)
        repeat (12000) @(posedge clk);
        if (!u_eth_mac.ctrl_gmii_en) begin
            $display("FAIL: MDIO 1000M did not enable ctrl_gmii_en (mdio_gmii=%b link=%b step=%b state=%0d mdio_rdata=%04X last_rd=%08X drv=%b)",
                     u_sonic.mdio_gmii_en, u_sonic.mdio_link_up, u_sonic.mdio_step, u_sonic.state,
                     u_eth_mac.mdio_rdata, u_sonic.ahb_last_rd, mdio_drv);
            $fatal(1);
        end

        // 3. Configure SONIC with RCR.LB=01 (MAC loopback), IMR=0x1E20, release RST
        sonic_wr(6'h01, 16'h0020); // DCR: DW=1
        sonic_wr(6'h02, 16'h0200); // RCR: LB=01 (internal MAC loopback)
        sonic_wr(6'h04, 16'h1E20); // IMR: LCD|PINT|PKTRX|TXDN|RBE
        sonic_wr(6'h14, 16'h0460); // URRA
        sonic_wr(6'h26, 16'h0000); // CDP
        sonic_wr(6'h27, 16'h0001); // CDC = 1
        sonic_wr(6'h0D, 16'h0460); // URDA
        sonic_wr(6'h0E, 16'h0200); // CRDA
        sonic_wr(6'h06, 16'h0460); // UTDA
        sonic_wr(6'h07, 16'h0300); // CTDA
        sonic_wr(6'h15, 16'h0100); // RSA
        sonic_wr(6'h16, 16'h0110); // REA
        sonic_wr(6'h17, 16'h0100); // RRP
        sonic_wr(6'h18, 16'h0110); // RWP

        // Release RST and enable RX
        sonic_wr(6'h00, 16'h0008); // RXEN=1, RST=0
        repeat (40) @(posedge clk);

        // 4. Load CAM
        sonic_wr(6'h00, 16'h0208); // LCAM=1, RXEN=1
        for (t = 0; t < 2000; t = t + 1) begin
            sonic_rd(6'h05, rv);
            if (rv[12]) t = 9999;
        end
        if (!rv[12] || !sonic_irq) begin
            $display("FAIL: LCAM did not complete (ISR=%04X irq=%b)", rv, sonic_irq);
            $fatal(1);
        end
        sonic_wr(6'h05, 16'h1000); // W1C LCD

        // 5. Read RRA (wait for CR.RRRA bit 8 to clear)
        sonic_wr(6'h00, 16'h0108); // RRRA=1, RXEN=1
        for (t = 0; t < 4000; t = t + 1) begin
            sonic_rd(6'h00, rv);
            if (!rv[8]) t = 9999;
        end
        sonic_rd(6'h0F, rv);
        if (rv !== 16'h1000) begin
            $display("FAIL: RRRA CRBA0=%04X expected 1000", rv);
            $fatal(1);
        end

        // 6. Trigger 2-fragment TX -> loopback -> RX CAM match -> RDA writeback
        sonic_wr(6'h00, 16'h000A); // TXP=1, RXEN=1
        for (t = 0; t < 6000; t = t + 1) begin
            sonic_rd(6'h05, rv);
            if (rv[9] && rv[10]) t = 9999;
        end
        if (!(rv[9] && rv[10] && rv[11])) begin
            $display("FAIL: TX/RX loopback ISR=%04X (expected TXDN|PKTRX|PINT)", rv);
            $fatal(1);
        end
        if (mem[192][31:16] !== 16'h0001) begin
            $display("FAIL: TDA.status=%04X expected 0001", mem[192][31:16]);
            $fatal(1);
        end
        if (mem[128][31:16] !== 16'h0001 || mem[129][31:16] !== 16'h003C || mem[134][31:16] !== 16'h0000) begin
            $display("FAIL: RDA status=%04X len=%04X in_use=%04X",
                     mem[128][31:16], mem[129][31:16], mem[134][31:16]);
            $fatal(1);
        end
        if (mem[1024] !== 32'h0250_4D00 || mem[1027] !== 32'h9000_534F || mem[1028] !== 32'h4E49_4321) begin
            $display("FAIL: RX payload mismatch: w0=%08X w3=%08X w4=%08X", mem[1024], mem[1027], mem[1028]);
            $fatal(1);
        end

        // 7. Verify MDIO switch 1000M -> 100M clears ctrl_gmii_en
        phy_ssr = 16'h6C00; // 100M FD link up
        repeat (12000) @(posedge clk);
        if (u_eth_mac.ctrl_gmii_en) begin
            $display("FAIL: MDIO 100M did not clear ctrl_gmii_en");
            $fatal(1);
        end

        $display("PASS: tb_mac_sonic (wcb=%0d inv=%0d gmii_switch=OK loopback_len=60)", wcb_seen, inv_seen);
        $finish;
    end

endmodule
