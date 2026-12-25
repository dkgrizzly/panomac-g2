// SPDX-License-Identifier: GPL-3.0-or-later
// Unit testbench for ulpi_usb_host 27-bit DDR2 BL=4 DMA, 11-bit L1 snoop invalidation,
// ULPI SCRATCH, IRQ, and USB 2.0 HS chirp + control transfer.

`timescale 1ns / 1ps

module tb_ulpi_usb_dma;
    reg clk_50 = 1'b0;
    reg ulpi_clk = 1'b0;
    reg rst_n = 1'b0;

    always #10 clk_50 = ~clk_50;       // 50 MHz SoC bus
    always #8.333 ulpi_clk = ~ulpi_clk; // 60 MHz ULPI PHY

    // AHB-Lite slave signals
    reg        hsel = 1'b0;
    reg [1:0]  htrans = 2'b00;
    reg        hwrite = 1'b0;
    reg [31:0] haddr = 32'd0;
    reg [31:0] hwdata = 32'd0;
    wire [31:0] hrdata;
    wire       hreadyout;
    wire       hresp;
    wire       usb_irq;

    // L1 Coherence
    wire        wcb_drain_req;
    reg         wcb_busy = 1'b0;
    wire        inv_valid;
    wire [10:0] inv_index;
    reg         inv_busy = 1'b0;

    // 27-bit DDR2 BL=4 DMA
    wire        dma_req;
    wire        dma_we;
    wire        dma_burst;
    wire [26:2] dma_addr;
    wire [31:0] dma_wdata0, dma_wdata1, dma_wdata2, dma_wdata3;
    wire [3:0]  dma_wstrb0, dma_wstrb1, dma_wstrb2, dma_wstrb3;
    reg  [31:0] dma_rdata = 32'd0;
    reg         dma_rvalid = 1'b0;
    reg         dma_ready = 1'b1;

    // ULPI PHY
    wire       ulpi_dir;
    wire       ulpi_nxt;
    wire       ulpi_stp;
    wire [7:0] ulpi_data;
    wire [7:0] phy_data_o;
    wire       usb_rst_n;

    assign ulpi_data = ulpi_dir ? phy_data_o : 8'hzz;

    ulpi_usb_host #(
        .SIM_FAST_CHIRP (1),
        .MEM_ADDR_W     (27)
    ) dut (
        .clk           (clk_50),
        .rst_n         (rst_n),
        .hsel          (hsel),
        .htrans        (htrans),
        .hwrite        (hwrite),
        .haddr         (haddr),
        .hwdata        (hwdata),
        .hready_in     (1'b1),
        .hrdata        (hrdata),
        .hreadyout     (hreadyout),
        .hresp         (hresp),
        .usb_irq       (usb_irq),
        .wcb_drain_req (wcb_drain_req),
        .wcb_busy      (wcb_busy),
        .inv_valid     (inv_valid),
        .inv_index     (inv_index),
        .inv_busy      (inv_busy),
        .dma_req       (dma_req),
        .dma_we        (dma_we),
        .dma_burst     (dma_burst),
        .dma_addr      (dma_addr),
        .dma_wdata0    (dma_wdata0),
        .dma_wdata1    (dma_wdata1),
        .dma_wdata2    (dma_wdata2),
        .dma_wdata3    (dma_wdata3),
        .dma_wstrb0    (dma_wstrb0),
        .dma_wstrb1    (dma_wstrb1),
        .dma_wstrb2    (dma_wstrb2),
        .dma_wstrb3    (dma_wstrb3),
        .dma_rdata     (dma_rdata),
        .dma_rvalid    (dma_rvalid),
        .dma_ready     (dma_ready),
        .ulpi_clk      (ulpi_clk),
        .ulpi_dir      (ulpi_dir),
        .ulpi_nxt      (ulpi_nxt),
        .ulpi_stp      (ulpi_stp),
        .ulpi_data     (ulpi_data),
        .usb_rst_n     (usb_rst_n)
    );

    ulpi_hs_hub_model u_phy (
        .ulpi_clk    (ulpi_clk),
        .rst_n       (usb_rst_n),
        .ulpi_dir    (ulpi_dir),
        .ulpi_nxt    (ulpi_nxt),
        .ulpi_stp    (ulpi_stp),
        .ulpi_data_i (ulpi_data),
        .ulpi_data_o (phy_data_o)
    );

    // Behavioral 27-bit DDR2 sparse storage (TX @ 0x0420_0000, RX @ 0x03E0_4000)
    localparam integer BUF_WORDS = 256;
    reg [31:0] tx_mem [0:BUF_WORDS-1];
    reg [31:0] rx_mem [0:BUF_WORDS-1];

    integer errors = 0;
    integer inv_pulses = 0;
    integer inv_bit10_seen = 0;
    integer wcb_seen = 0;
    integer irq_seen = 0;

    reg [2:0]  mem_st = 3'd0;
    reg [26:2] mem_lat_addr = 25'd0;
    reg        mem_lat_we = 1'b0;
    reg [1:0]  mem_beat = 2'd0;
    reg [31:0] mem_wd [0:3];
    integer    wcb_cnt = 0;

    function [31:0] bswap32;
        input [31:0] v;
        begin
            bswap32 = {v[7:0], v[15:8], v[23:16], v[31:24]};
        end
    endfunction

    always @(posedge clk_50) begin
        if (wcb_drain_req) begin
            wcb_seen = wcb_seen + 1;
            if (wcb_cnt > 0) begin
                wcb_busy <= 1'b1;
                wcb_cnt  <= wcb_cnt - 1;
            end else begin
                wcb_busy <= 1'b0;
            end
        end

        if (inv_valid) begin
            inv_pulses = inv_pulses + 1;
            if (inv_index[10])
                inv_bit10_seen = inv_bit10_seen + 1;
        end

        if (usb_irq)
            irq_seen = irq_seen + 1;

        dma_rvalid <= 1'b0;
        case (mem_st)
            3'd0: begin
                dma_ready <= 1'b1;
                if (dma_req && dma_ready) begin
                    mem_lat_addr <= dma_addr;
                    mem_lat_we   <= dma_we;
                    mem_wd[0]    <= dma_wdata0;
                    mem_wd[1]    <= dma_wdata1;
                    mem_wd[2]    <= dma_wdata2;
                    mem_wd[3]    <= dma_wdata3;
                    dma_ready    <= 1'b0;
                    mem_beat     <= 2'd0;
                    mem_st       <= dma_we ? 3'd2 : 3'd1;
                end
            end
            3'd1: begin // Read burst (4 beats)
                dma_rvalid <= 1'b1;
                if (mem_lat_addr[26:16] == 11'h420)
                    dma_rdata <= tx_mem[(mem_lat_addr[9:2] + mem_beat) & 8'hFF];
                else
                    dma_rdata <= 32'hDEAD_BEEF;
                if (mem_beat == 2'd3) begin
                    dma_ready <= 1'b1;
                    mem_st    <= 3'd0;
                end else begin
                    mem_beat <= mem_beat + 2'd1;
                end
            end
            3'd2: begin // Write burst (4 words committed)
                if (mem_lat_addr[26:16] == 11'h3E0) begin
                    rx_mem[(mem_lat_addr[9:2] + 0) & 8'hFF] <= mem_wd[0];
                    rx_mem[(mem_lat_addr[9:2] + 1) & 8'hFF] <= mem_wd[1];
                    rx_mem[(mem_lat_addr[9:2] + 2) & 8'hFF] <= mem_wd[2];
                    rx_mem[(mem_lat_addr[9:2] + 3) & 8'hFF] <= mem_wd[3];
                end
                dma_ready <= 1'b1;
                mem_st    <= 3'd0;
            end
            default: mem_st <= 3'd0;
        endcase
    end

    task ahb_write;
        input [31:0] addr;
        input [31:0] data;
        begin
            @(posedge clk_50);
            hsel   <= 1'b1;
            htrans <= 2'b10;
            hwrite <= 1'b1;
            haddr  <= addr;
            @(posedge clk_50);
            while (!hreadyout) @(posedge clk_50);
            htrans <= 2'b00;
            hsel   <= 1'b0;
            hwdata <= data;
            @(posedge clk_50);
            while (!hreadyout) @(posedge clk_50);
        end
    endtask

    task ahb_read;
        input  [31:0] addr;
        output [31:0] data;
        begin
            @(posedge clk_50);
            hsel   <= 1'b1;
            htrans <= 2'b10;
            hwrite <= 1'b0;
            haddr  <= addr;
            @(posedge clk_50);
            while (!hreadyout) @(posedge clk_50);
            htrans <= 2'b00;
            hsel   <= 1'b0;
            @(posedge clk_50);
            while (!hreadyout) @(posedge clk_50);
            data = hrdata;
        end
    endtask

    task wait_ulpi_idle;
        reg [31:0] st;
        integer t;
        begin
            st = 32'h1;
            for (t = 0; t < 20000 && st[0]; t = t + 1)
                ahb_read(32'h0000_0008, st);
            if (st[0]) begin
                $display("FAIL: ULPI busy timeout st=%08h", st);
                errors = errors + 1;
            end
        end
    endtask

    task wait_dma_idle;
        reg [31:0] st;
        integer t;
        begin
            st = 32'h1;
            for (t = 0; t < 5000 && st[0]; t = t + 1)
                ahb_read(32'h0000_0024, st);
            if (st[0]) begin
                $display("FAIL: DMA busy timeout st=%08h", st);
                errors = errors + 1;
            end
        end
    endtask

    reg [31:0] val;
    integer i;
    reg [31:0] exp_w;

    initial begin
        for (i = 0; i < BUF_WORDS; i = i + 1) begin
            tx_mem[i] = 32'h1122_3300 + i;
            rx_mem[i] = 32'h0;
        end

        repeat (10) @(posedge clk_50);
        rst_n = 1'b1;
        repeat (10) @(posedge clk_50);

        // 1. Verify ID & SCRATCH
        ahb_read(32'h0000_0000, val);
        if (val !== 32'h554C_5049) begin
            $display("FAIL: ID=%08h expected 554C5049", val);
            errors = errors + 1;
        end
        ahb_write(32'h0000_001C, 32'h504D_3931);
        ahb_read(32'h0000_001C, val);
        if (val !== 32'h504D_3931) begin
            $display("FAIL: SCRATCH=%08h expected 504D3931", val);
            errors = errors + 1;
        end

        // 2. Verify DMA CAP bit
        ahb_read(32'h0000_0024, val);
        if (!val[31]) begin
            $display("FAIL: DMA CAP bit 31 not set (%08h)", val);
            errors = errors + 1;
        end

        // 3. Test 27-bit TX DMA (0x0420_0000, 512 B = 32 bursts, bswap=1) with WCB drain
        wcb_cnt = 3;
        wcb_busy = 1'b1;
        ahb_write(32'h0000_0004, 32'h0000_0041); // phy_rst_n=1, irq_en=1
        ahb_write(32'h0000_0020, 32'h0420_0000);
        ahb_write(32'h0000_0024, (1 << 17) | (1 << 16) | (0 << 8) | 32);
        wait_dma_idle();

        if (wcb_seen == 0) begin
            $display("FAIL: wcb_drain_req never asserted");
            errors = errors + 1;
        end
        if (!usb_irq) begin
            $display("FAIL: usb_irq did not assert after DMA completion (irq_seen=%0d en=%b pend=%b dma_st=%0d rem=%0d)",
                     irq_seen, dut.ctrl_irq_en, dut.irq_pend, dut.dma_state, dut.dma_bursts_rem);
            errors = errors + 1;
        end
        ahb_write(32'h0000_0004, 32'h0000_00C1); // W1C irq_pend
        ahb_read(32'h0000_0004, val);
        if (val[7] || usb_irq) begin
            $display("FAIL: usb_irq did not clear (ctrl=%08h irq=%b)", val, usb_irq);
            errors = errors + 1;
        end

        // Verify TX BRAM words (byte-swapped from 0x0420_0000)
        for (i = 0; i < 128; i = i + 1) begin
            ahb_read(32'h0000_0400 + i * 4, val);
            exp_w = bswap32(tx_mem[i]);
            if (val !== exp_w) begin
                $display("FAIL: TX[%0d]=%08h exp=%08h", i, val, exp_w);
                errors = errors + 1;
                if (errors > 8) $fatal(1, "too many errors");
            end
        end

        // 4. Test TX DMA bswap=0 (16 B = 1 burst at word offset 0x04)
        ahb_write(32'h0000_0020, 32'h0420_0010);
        ahb_write(32'h0000_0024, (0 << 17) | (1 << 16) | (4 << 8) | 1);
        wait_dma_idle();
        ahb_read(32'h0000_0410, val);
        if (val !== tx_mem[4]) begin
            $display("FAIL: TX noswap[4]=%08h exp=%08h", val, tx_mem[4]);
            errors = errors + 1;
        end

        // 5. Release PHY reset, read VID (PHY reg 0 = 0x24), trigger HS chirp, verify RX DMA
        repeat (100) @(posedge ulpi_clk);
        ahb_write(32'h0000_000C, (1 << 14) | (0 << 8)); // read PHY reg 0
        wait_ulpi_idle();
        ahb_read(32'h0000_000C, val);
        if (val[7:0] !== 8'h24) begin
            $display("FAIL: PHY VID_LO=%02h expected 24", val[7:0]);
            errors = errors + 1;
        end

        // Write FuncCtrl=0x50 (reset) then trigger HW chirp
        ahb_write(32'h0000_000C, (6'h04 << 8) | 8'h50);
        wait_ulpi_idle();
        ahb_write(32'h0000_0004, 32'h0000_0061); // phy_rst_n=1, chirp_go=1, irq_en=1
        wait_ulpi_idle();
        ahb_read(32'h0000_0008, val);
        if (!val[7]) begin
            $display("FAIL: HS chirp did not succeed (stat=%08h)", val);
            errors = errors + 1;
        end

        // Populate RX BRAM directly via ULPI GET_DESCRIPTOR(Device) to Hub addr 0
        // SETUP(addr=0, ep=0, 8 bytes): 80 06 00 01 00 00 12 00
        ahb_write(32'h0000_0400, 32'h0100_0680);
        ahb_write(32'h0000_0404, 32'h0012_0000);
        ahb_write(32'h0000_0010, (1 << 23) | (4'hD << 18) | (0 << 11) | (0 << 7) | 8);
        wait_ulpi_idle();
        ahb_read(32'h0000_0008, val);
        if (!val[4] || val[11:8] !== 4'h2) begin
            $display("FAIL: SETUP ACK failed stat=%08h", val);
            errors = errors + 1;
        end
        // IN(addr=0, ep=0, DATA1, send_ack=1) -> 18 bytes Device Descriptor
        ahb_write(32'h0000_0010, (1 << 24) | (1 << 22) | (4'h9 << 18) | (0 << 11) | (0 << 7) | 0);
        wait_ulpi_idle();
        ahb_read(32'h0000_0008, val);
        if (!val[4] || val[18:12] !== 7'd18) begin
            $display("FAIL: IN dev desc failed stat=%08h", val);
            errors = errors + 1;
        end

        // 6. Test 27-bit RX DMA (u_rx_ram -> DDR2 0x03E0_4000, 32 B = 2 bursts, bswap=1)
        // Address 0x03E0_4000 has index[10]=1 (bit 14 = 1)!
        inv_pulses = 0;
        inv_bit10_seen = 0;
        ahb_write(32'h0000_0020, 32'h03E0_4000);
        ahb_write(32'h0000_0024, (1 << 17) | (0 << 16) | (0 << 8) | 2);
        wait_dma_idle();

        if (inv_pulses != 2 || inv_bit10_seen != 2) begin
            $display("FAIL: inv_pulses=%0d bit10=%0d expected 2/2", inv_pulses, inv_bit10_seen);
            errors = errors + 1;
        end
        // Verify swapped big-endian device descriptor in rx_mem[0]: 12 01 00 02
        if (rx_mem[0] !== 32'h1201_0002) begin
            $display("FAIL: RX DMA[0]=%08h expected 12010002", rx_mem[0]);
            errors = errors + 1;
        end

        if (errors == 0) begin
            $display("PASS: tb_ulpi_usb_dma (wcb=%0d inv=%0d inv10=%0d irq=%0d)",
                     wcb_seen, inv_pulses, inv_bit10_seen, irq_seen);
            $finish;
        end else begin
            $fatal(1, "FAIL: tb_ulpi_usb_dma errors=%0d", errors);
        end
    end
endmodule
