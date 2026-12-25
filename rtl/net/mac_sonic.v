// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-Room Quadra 800 DP83932 SONIC Ethernet Controller ($50F0_A000)
// Connects to eth_mac (SUPPORT_GMII=1) via internal AHB-Lite master and to
// 128 MB DDR2 via 32-bit DMA master with L1 WCB drain and snoop invalidation.

`timescale 1ns / 1ps

module mac_sonic #(
    parameter integer MEM_ADDR_W    = 27,
    parameter integer L1_IDX_W      = 11,
    parameter integer SIM_FAST_TICK = 0,
    parameter integer CPU_CLK_MHZ   = 50,
    parameter [4:0]   PHY_ADDR      = 5'd0
) (
    input  wire                  clk,
    input  wire                  rst_n,

    // 68040 CPU Slave ($50F0_A000, addr[7:2] = DP83932 register 0x00..0x3F)
    input  wire                  req_valid,
    input  wire                  req_write,
    input  wire [7:0]            addr,
    input  wire                  cpu_longword,
    input  wire                  we_hi,
    input  wire                  we_lo,
    input  wire [15:0]           wdata,
    output reg                   req_ack,
    output reg  [15:0]           rdata,

    // CPU Interrupt (IPL Level 3 on Quadra 800)
    output wire                  sonic_irq,

    // Internal AHB-Lite Master -> eth_mac
    output reg                   ahb_hsel,
    output reg  [1:0]            ahb_htrans,
    output reg                   ahb_hwrite,
    output reg  [31:0]           ahb_haddr,
    output reg  [31:0]           ahb_hwdata,
    input  wire [31:0]           ahb_hrdata,
    input  wire                  ahb_hreadyout,

    // L1 Cache Coherence
    output wire                  wcb_drain_req,
    input  wire                  wcb_busy,
    output reg                   inv_valid,
    output reg  [L1_IDX_W-1:0]   inv_index,
    input  wire                  inv_busy,

    // DDR2 Single-Word 32-bit DMA Master
    output reg                   dma_req,
    output reg                   dma_we,
    output wire                  dma_burst,
    output reg  [MEM_ADDR_W-1:2] dma_addr,
    output reg  [31:0]           dma_wdata,
    output reg  [3:0]            dma_wstrb,
    input  wire [31:0]           dma_rdata,
    input  wire                  dma_rvalid,
    input  wire                  dma_ready
);

    assign dma_burst = 1'b0;

    // -------------------------------------------------------------------------
    // DP83932 Register File (0x00..0x3F)
    // -------------------------------------------------------------------------
    reg [15:0] reg_cr     = 16'h0094; // RST=1, RXDIS=1, HTX=1
    reg [15:0] reg_dcr    = 16'h0020; // DW=1 (32-bit descriptors default)
    reg [15:0] reg_rcr    = 16'h0000;
    reg [15:0] reg_tcr    = 16'h0000;
    reg [15:0] reg_imr    = 16'h0000;
    reg [15:0] reg_isr    = 16'h0000;
    reg [15:0] reg_utda   = 16'h0000;
    reg [15:0] reg_ctda   = 16'h0000;
    reg [15:0] reg_tps    = 16'h0000;
    reg [15:0] reg_tfc    = 16'h0000;
    reg [15:0] reg_tsa0   = 16'h0000;
    reg [15:0] reg_tsa1   = 16'h0000;
    reg [15:0] reg_tfs    = 16'h0000;
    reg [15:0] reg_urda   = 16'h0000;
    reg [15:0] reg_crda   = 16'h0000;
    reg [15:0] reg_crba0  = 16'h0000;
    reg [15:0] reg_crba1  = 16'h0000;
    reg [15:0] reg_rbwc0  = 16'h0000;
    reg [15:0] reg_rbwc1  = 16'h0000;
    reg [15:0] reg_eobc   = 16'h02F8;
    reg [15:0] reg_urra   = 16'h0000;
    reg [15:0] reg_rsa    = 16'h0000;
    reg [15:0] reg_rea    = 16'h0000;
    reg [15:0] reg_rrp    = 16'h0000;
    reg [15:0] reg_rwp    = 16'h0000;
    reg [15:0] reg_trba0  = 16'h0000;
    reg [15:0] reg_trba1  = 16'h0000;
    reg [15:0] reg_tbwc0  = 16'h0000;
    reg [15:0] reg_tbwc1  = 16'h0000;
    reg [15:0] reg_addr0  = 16'h0000;
    reg [15:0] reg_addr1  = 16'h0000;
    reg [15:0] reg_llfa   = 16'h0000;
    reg [15:0] reg_ttda   = 16'h0000;
    reg [15:0] reg_cep    = 16'h0000;
    reg [15:0] reg_cap2   = 16'h0000;
    reg [15:0] reg_cap1   = 16'h0000;
    reg [15:0] reg_cap0   = 16'h0000;
    reg [15:0] reg_ce     = 16'h0000;
    reg [15:0] reg_cdp    = 16'h0000;
    reg [15:0] reg_cdc    = 16'h0000;
    reg [15:0] reg_wt0    = 16'h0000;
    reg [15:0] reg_wt1    = 16'h0000;
    reg [15:0] reg_rsc    = 16'h0000;
    reg [15:0] reg_crct   = 16'h0000;
    reg [15:0] reg_faet   = 16'h0000;
    reg [15:0] reg_mpt    = 16'h0000;
    reg [15:0] reg_mdt    = 16'h0000;
    reg [15:0] reg_dcr2   = 16'h0000;

    // 16 x 48-bit CAM table (stored as {cap2[15:0], cap1[15:0], cap0[15:0]})
    reg [47:0] cam_entries [0:15];
    integer ci;
    initial begin
        for (ci = 0; ci < 16; ci = ci + 1)
            cam_entries[ci] = 48'd0;
    end

    // ISR bit positions (DP83932)
    localparam integer
        ISR_RBE   = 5,
        ISR_TXDN  = 9,
        ISR_PKTRX = 10,
        ISR_PINT  = 11,
        ISR_LCD   = 12;

    assign sonic_irq = |(reg_isr & reg_imr);

    // Register decode
    wire [5:0] reg_idx = addr[7:2];
    reg [15:0] reg_rd_val;
    always @(*) begin
        case (reg_idx)
            6'h00:   reg_rd_val = reg_cr;
            6'h01:   reg_rd_val = reg_dcr;
            6'h02:   reg_rd_val = reg_rcr;
            6'h03:   reg_rd_val = reg_tcr;
            6'h04:   reg_rd_val = reg_imr;
            6'h05:   reg_rd_val = reg_isr;
            6'h06:   reg_rd_val = reg_utda;
            6'h07:   reg_rd_val = reg_ctda;
            6'h08:   reg_rd_val = reg_tps;
            6'h09:   reg_rd_val = reg_tfc;
            6'h0A:   reg_rd_val = reg_tsa0;
            6'h0B:   reg_rd_val = reg_tsa1;
            6'h0C:   reg_rd_val = reg_tfs;
            6'h0D:   reg_rd_val = reg_urda;
            6'h0E:   reg_rd_val = reg_crda;
            6'h0F:   reg_rd_val = reg_crba0;
            6'h10:   reg_rd_val = reg_crba1;
            6'h11:   reg_rd_val = reg_rbwc0;
            6'h12:   reg_rd_val = reg_rbwc1;
            6'h13:   reg_rd_val = reg_eobc;
            6'h14:   reg_rd_val = reg_urra;
            6'h15:   reg_rd_val = reg_rsa;
            6'h16:   reg_rd_val = reg_rea;
            6'h17:   reg_rd_val = reg_rrp;
            6'h18:   reg_rd_val = reg_rwp;
            6'h19:   reg_rd_val = reg_trba0;
            6'h1A:   reg_rd_val = reg_trba1;
            6'h1B:   reg_rd_val = reg_tbwc0;
            6'h1C:   reg_rd_val = reg_tbwc1;
            6'h1D:   reg_rd_val = reg_addr0;
            6'h1E:   reg_rd_val = reg_addr1;
            6'h1F:   reg_rd_val = reg_llfa;
            6'h20:   reg_rd_val = reg_ttda;
            6'h21:   reg_rd_val = reg_cep;
            6'h22:   reg_rd_val = reg_cap2;
            6'h23:   reg_rd_val = reg_cap1;
            6'h24:   reg_rd_val = reg_cap0;
            6'h25:   reg_rd_val = reg_ce;
            6'h26:   reg_rd_val = reg_cdp;
            6'h27:   reg_rd_val = reg_cdc;
            6'h28:   reg_rd_val = 16'h0004; // DP83932 silicon revision
            6'h29:   reg_rd_val = reg_wt0;
            6'h2A:   reg_rd_val = reg_wt1;
            6'h2B:   reg_rd_val = reg_rsc;
            6'h2C:   reg_rd_val = reg_crct;
            6'h2D:   reg_rd_val = reg_faet;
            6'h2E:   reg_rd_val = reg_mpt;
            6'h2F:   reg_rd_val = reg_mdt;
            6'h3F:   reg_rd_val = reg_dcr2;
            default: reg_rd_val = 16'h0000;
        endcase
    end

    // Descriptor width helper (DCR[5] = DW: 1=32-bit 4B stride, 0=16-bit 2B stride)
    wire dw32 = reg_dcr[5];
    wire [31:0] field_step = dw32 ? 32'd4 : 32'd2;

    // -------------------------------------------------------------------------
    // Main FSM States (DMA + AHB Master + MDIO Auto-Negotiation)
    // -------------------------------------------------------------------------
    localparam [4:0]
        ST_IDLE        = 5'd0,
        ST_WCB_WAIT    = 5'd1,
        ST_AHB_START   = 5'd2,
        ST_AHB_DATA    = 5'd3,
        ST_MEM_RD_REQ  = 5'd4,
        ST_MEM_RD_WAIT = 5'd5,
        ST_MEM_WR_REQ  = 5'd6,
        ST_MEM_WR_INV  = 5'd7,
        ST_CAM_NEXT    = 5'd8,
        ST_CAM_STORE   = 5'd9,
        ST_RRA_NEXT    = 5'd10,
        ST_TX_HDR_NEXT = 5'd11,
        ST_TX_FRAG_HDR = 5'd12,
        ST_TX_DATA_RD  = 5'd13,
        ST_TX_DATA_WR  = 5'd14,
        ST_TX_PUSH     = 5'd15,
        ST_TX_STATUS   = 5'd16,
        ST_TX_LINK     = 5'd17,
        ST_RX_INFO     = 5'd18,
        ST_RX_READ_W   = 5'd19,
        ST_RX_WRITE_W  = 5'd20,
        ST_RX_RDA_WR   = 5'd21,
        ST_RX_RDA_LINK = 5'd22,
        ST_RX_POP      = 5'd23,
        ST_MDIO_CMD    = 5'd24,
        ST_MDIO_WAIT   = 5'd25,
        ST_CTRL_SYNC   = 5'd26,
        ST_RX_CHK_STAT = 5'd27,
        ST_AHB_CAP     = 5'd28;

    reg [4:0]  state     = ST_IDLE;
    reg [4:0]  ret_state = ST_IDLE;

    // AHB sub-transaction parameters
    reg        ahb_op_wr    = 1'b0;
    reg [11:0] ahb_op_addr  = 12'd0;
    reg [31:0] ahb_op_wdata = 32'd0;
    reg [31:0] ahb_last_rd  = 32'd0;

    // Memory sub-transaction parameters
    reg [31:0] mem_op_addr  = 32'd0;
    reg [31:0] mem_op_wdata = 32'd0;
    reg [3:0]  mem_op_wstrb = 4'hF;
    reg [15:0] mem_last_h16 = 16'd0;
    reg [31:0] mem_last_w32 = 32'd0;

    // Control sync & MDIO polling state
    localparam integer MDIO_POLL_PERIOD = (SIM_FAST_TICK != 0) ? 16'd400 : 20'd50000;
    reg [19:0] poll_cnt      = 20'd0;
    reg        poll_due      = 1'b0;
    reg        cur_mac_en    = 1'b0;
    reg        cur_gmii_en   = 1'b0;
    reg        cur_lb_en     = 1'b0;
    reg        mdio_gmii_en  = 1'b0;
    reg        mdio_step     = 1'b0; // 0=BMSR(reg1), 1=Marvell SSR(reg 0x11)
    reg        mdio_link_up  = 1'b0;

    wire desired_lb_en   = (reg_rcr[10:9] != 2'b00);
    wire desired_mac_en  = !reg_cr[7]; // !CR.RST
    wire desired_gmii_en = mdio_gmii_en;

    // CAM / RRA / TX / RX working registers
    reg [31:0] work_ptr      = 32'd0;
    reg [15:0] work_cnt      = 16'd0;
    reg [3:0]  work_sub      = 4'd0;
    reg [3:0]  cam_ep_r      = 4'd0;
    reg [15:0] cam_cap0_r    = 16'd0;
    reg [15:0] cam_cap1_r    = 16'd0;
    reg [15:0] cam_cap2_r    = 16'd0;

    reg [15:0] tx_cfg_r      = 16'd0;
    reg [15:0] tx_pkt_sz_r   = 16'd0;
    reg [15:0] tx_frag_cnt_r = 16'd0;
    reg [15:0] tx_frag_idx_r = 16'd0;
    reg [31:0] tx_frag_ptr_r = 32'd0;
    reg [15:0] tx_frag_sz_r  = 16'd0;
    reg [10:0] tx_buf_off_r  = 11'd0;
    reg [10:0] tx_buf_rem_r  = 11'd0;
    reg [31:0] tx_tda_base_r = 32'd0;
    reg [31:0] tx_link_ptr_r = 32'd0;
    reg [31:0] tx_word_acc   = 32'd0;
    reg [1:0]  tx_byte_lane  = 2'd0;
    reg        tx_need_push  = 1'b0;

    reg [10:0] rx_flen_r     = 11'd0;
    reg [10:0] rx_words_r    = 11'd0;
    reg [10:0] rx_widx_r     = 11'd0;
    reg [31:0] rx_dst_ptr_r  = 32'd0;
    reg [31:0] rx_base_ptr_r = 32'd0;
    reg [47:0] rx_dmac_r     = 48'd0; // {dmac5,dmac4,dmac3,dmac2,dmac1,dmac0}
    reg        rx_accept_r   = 1'b0;
    reg        rx_is_bc_r    = 1'b0;
    reg        rx_is_mc_r    = 1'b0;
    reg [15:0] rx_stat_r     = 16'd0;
    reg [7:0]  rx_seq_r      = 8'd0;
    reg        rx_check_due  = 1'b0;
    reg [9:0]  rx_poll_cnt   = 10'd0;

    assign wcb_drain_req = (state == ST_WCB_WAIT);

    // CAM address matcher: mac = {b5,b4,b3,b2,b1,b0}
    function cam_match_fn;
        input [47:0] mac;
        integer k;
        begin
            cam_match_fn = 1'b0;
            for (k = 0; k < 16; k = k + 1) begin
                if (reg_ce[k] && (cam_entries[k] == mac))
                    cam_match_fn = 1'b1;
            end
        end
    endfunction

    // Helper: write 16-bit value into DDR2 byte offset using strobe mask
    wire [31:0] mem_h16_wdata = mem_op_addr[1] ? {16'd0, mem_op_wdata[15:0]} : {mem_op_wdata[15:0], 16'd0};
    wire [3:0]  mem_h16_wstrb = mem_op_addr[1] ? 4'b0011 : 4'b1100;

    // -------------------------------------------------------------------------
    // Register Write + Main State Machine
    // -------------------------------------------------------------------------
    wire cpu_wr_go = req_valid && req_write && !req_ack && (!cpu_longword || addr[1]);
    wire cpu_rd_go = req_valid && !req_write && !req_ack;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            req_ack       <= 1'b0;
            rdata         <= 16'd0;
            reg_cr        <= 16'h0094;
            reg_dcr       <= 16'h0020;
            reg_rcr       <= 16'h0000;
            reg_tcr       <= 16'h0000;
            reg_imr       <= 16'h0000;
            reg_isr       <= 16'h0000;
            reg_utda      <= 16'h0000;
            reg_ctda      <= 16'h0000;
            reg_tps       <= 16'h0000;
            reg_tfc       <= 16'h0000;
            reg_tsa0      <= 16'h0000;
            reg_tsa1      <= 16'h0000;
            reg_tfs       <= 16'h0000;
            reg_urda      <= 16'h0000;
            reg_crda      <= 16'h0000;
            reg_crba0     <= 16'h0000;
            reg_crba1     <= 16'h0000;
            reg_rbwc0     <= 16'h0000;
            reg_rbwc1     <= 16'h0000;
            reg_eobc      <= 16'h02F8;
            reg_urra      <= 16'h0000;
            reg_rsa       <= 16'h0000;
            reg_rea       <= 16'h0000;
            reg_rrp       <= 16'h0000;
            reg_rwp       <= 16'h0000;
            reg_trba0     <= 16'h0000;
            reg_trba1     <= 16'h0000;
            reg_tbwc0     <= 16'h0000;
            reg_tbwc1     <= 16'h0000;
            reg_addr0     <= 16'h0000;
            reg_addr1     <= 16'h0000;
            reg_llfa      <= 16'h0000;
            reg_ttda      <= 16'h0000;
            reg_cep       <= 16'h0000;
            reg_cap2      <= 16'h0000;
            reg_cap1      <= 16'h0000;
            reg_cap0      <= 16'h0000;
            reg_ce        <= 16'h0000;
            reg_cdp       <= 16'h0000;
            reg_cdc       <= 16'h0000;
            reg_wt0       <= 16'h0000;
            reg_wt1       <= 16'h0000;
            reg_rsc       <= 16'h0000;
            reg_crct      <= 16'h0000;
            reg_faet      <= 16'h0000;
            reg_mpt       <= 16'h0000;
            reg_mdt       <= 16'h0000;
            reg_dcr2      <= 16'h0000;

            state         <= ST_IDLE;
            ret_state     <= ST_IDLE;
            ahb_hsel      <= 1'b0;
            ahb_htrans    <= 2'b00;
            ahb_hwrite    <= 1'b0;
            ahb_haddr     <= 32'd0;
            ahb_hwdata    <= 32'd0;
            ahb_last_rd   <= 32'd0;
            inv_valid     <= 1'b0;
            inv_index     <= {L1_IDX_W{1'b0}};
            dma_req       <= 1'b0;
            dma_we        <= 1'b0;
            dma_addr      <= {(MEM_ADDR_W-2){1'b0}};
            dma_wdata     <= 32'd0;
            dma_wstrb     <= 4'hF;
            poll_cnt      <= 20'd0;
            poll_due      <= 1'b1;
            rx_poll_cnt   <= 10'd0;
            rx_check_due  <= 1'b0;
            cur_mac_en    <= 1'b0;
            cur_gmii_en   <= 1'b0;
            cur_lb_en     <= 1'b0;
            mdio_gmii_en  <= 1'b0;
            mdio_step     <= 1'b0;
            mdio_link_up  <= 1'b0;
            rx_seq_r      <= 8'd0;
        end else begin
            req_ack   <= 1'b0;
            inv_valid <= 1'b0;

            // Periodic MDIO poll & RX poll timers
            if (poll_cnt >= MDIO_POLL_PERIOD) begin
                poll_cnt <= 20'd0;
                poll_due <= 1'b1;
            end else begin
                poll_cnt <= poll_cnt + 20'd1;
            end

            if (rx_poll_cnt >= (SIM_FAST_TICK != 0 ? 10'd16 : 10'd128)) begin
                rx_poll_cnt  <= 10'd0;
                rx_check_due <= 1'b1;
            end else begin
                rx_poll_cnt <= rx_poll_cnt + 10'd1;
            end

            // CPU register access
            if (req_valid && !req_ack) begin
                req_ack <= 1'b1;
                if (cpu_rd_go) begin
                    rdata <= (cpu_longword && !addr[1]) ? 16'h0000 : reg_rd_val;
                end else if (cpu_wr_go) begin
                    case (reg_idx)
                        6'h00: begin // CR
                            if (wdata[7]) begin
                                // Software reset: RST=1, RXDIS=1, clear commands
                                reg_cr <= 16'h0094;
                            end else begin
                                reg_cr[9] <= wdata[9]; // LCAM
                                reg_cr[8] <= wdata[8]; // RRRA
                                reg_cr[7] <= 1'b0;     // RST cleared
                                reg_cr[1] <= wdata[1]; // TXP
                                if (wdata[4]) reg_cr[4:3] <= 2'b10; // RXDIS
                                else if (wdata[3]) reg_cr[4:3] <= 2'b01; // RXEN
                                if (wdata[0]) reg_cr[0] <= 1'b1; // HTX
                                else if (wdata[2]) reg_cr[0] <= 1'b0; // STP clears HTX
                                if (wdata[2]) reg_cr[2] <= 1'b1;
                                else reg_cr[2] <= 1'b0;
                                reg_cr[6:5] <= wdata[6:5];
                            end
                        end
                        6'h01: reg_dcr   <= wdata;
                        6'h02: reg_rcr   <= wdata;
                        6'h03: reg_tcr   <= wdata;
                        6'h04: reg_imr   <= wdata;
                        6'h05: reg_isr   <= reg_isr & ~wdata; // W1C
                        6'h06: reg_utda  <= wdata;
                        6'h07: reg_ctda  <= wdata;
                        6'h08: reg_tps   <= wdata;
                        6'h09: reg_tfc   <= wdata;
                        6'h0A: reg_tsa0  <= wdata;
                        6'h0B: reg_tsa1  <= wdata;
                        6'h0C: reg_tfs   <= wdata;
                        6'h0D: reg_urda  <= wdata;
                        6'h0E: reg_crda  <= wdata;
                        6'h0F: reg_crba0 <= wdata;
                        6'h10: reg_crba1 <= wdata;
                        6'h11: reg_rbwc0 <= wdata;
                        6'h12: reg_rbwc1 <= wdata;
                        6'h13: reg_eobc  <= wdata;
                        6'h14: reg_urra  <= wdata;
                        6'h15: reg_rsa   <= wdata;
                        6'h16: reg_rea   <= wdata;
                        6'h17: reg_rrp   <= wdata;
                        6'h18: reg_rwp   <= wdata;
                        6'h19: reg_trba0 <= wdata;
                        6'h1A: reg_trba1 <= wdata;
                        6'h1B: reg_tbwc0 <= wdata;
                        6'h1C: reg_tbwc1 <= wdata;
                        6'h1D: reg_addr0 <= wdata;
                        6'h1E: reg_addr1 <= wdata;
                        6'h1F: reg_llfa  <= wdata;
                        6'h20: reg_ttda  <= wdata;
                        6'h21: reg_cep   <= wdata;
                        6'h22: reg_cap2  <= wdata;
                        6'h23: reg_cap1  <= wdata;
                        6'h24: reg_cap0  <= wdata;
                        6'h25: reg_ce    <= wdata;
                        6'h26: reg_cdp   <= wdata;
                        6'h27: reg_cdc   <= wdata;
                        6'h29: reg_wt0   <= wdata;
                        6'h2A: reg_wt1   <= wdata;
                        6'h2B: reg_rsc   <= wdata;
                        6'h2C: reg_crct  <= wdata;
                        6'h2D: reg_faet  <= wdata;
                        6'h2E: reg_mpt   <= wdata;
                        6'h2F: reg_mdt   <= wdata;
                        6'h3F: reg_dcr2  <= wdata;
                        default: ;
                    endcase
                end
            end

            // Main Engine FSM
            case (state)
                ST_IDLE: begin
                    ahb_hsel   <= 1'b0;
                    ahb_htrans <= 2'b00;
                    dma_req    <= 1'b0;

                    if (desired_mac_en != cur_mac_en || desired_gmii_en != cur_gmii_en || desired_lb_en != cur_lb_en) begin
                        ahb_op_wr    <= 1'b1;
                        ahb_op_addr  <= 12'h000; // ETH_CTRL
                        ahb_op_wdata <= {25'd0, desired_lb_en, 1'b1 /*BE_BUF*/, desired_gmii_en, 2'b00,
                                         desired_mac_en, desired_mac_en};
                        cur_mac_en   <= desired_mac_en;
                        cur_gmii_en  <= desired_gmii_en;
                        cur_lb_en    <= desired_lb_en;
                        ret_state    <= ST_IDLE;
                        state        <= ST_AHB_START;
                    end else if (reg_cr[9] && !reg_cr[7]) begin
                        // CR.LCAM: Load CAM from {URRA, CDP}
                        work_ptr  <= {reg_urra, reg_cdp};
                        work_cnt  <= reg_cdc;
                        work_sub  <= 4'd0;
                        ret_state <= ST_CAM_NEXT;
                        state     <= ST_WCB_WAIT;
                    end else if (reg_cr[8] && !reg_cr[7]) begin
                        // CR.RRRA: Read Receive Resource Area entry at {URRA, RRP}
                        work_ptr  <= {reg_urra, reg_rrp};
                        work_sub  <= 4'd0;
                        ret_state <= ST_RRA_NEXT;
                        state     <= ST_WCB_WAIT;
                    end else if (reg_cr[1] && !reg_cr[7]) begin
                        // CR.TXP: Walk TDA chain at {UTDA, CTDA}
                        tx_tda_base_r <= {reg_utda, reg_ctda};
                        work_ptr      <= {reg_utda, reg_ctda};
                        work_sub      <= 4'd0;
                        ret_state     <= ST_TX_HDR_NEXT;
                        state         <= ST_WCB_WAIT;
                    end else if (reg_cr[3] && !reg_cr[7] && rx_check_due &&
                                 ({reg_rbwc1, reg_rbwc0} != 32'd0)) begin
                        rx_check_due <= 1'b0;
                        ahb_op_wr    <= 1'b0;
                        ahb_op_addr  <= 12'h004; // ETH_STATUS
                        ret_state    <= ST_RX_CHK_STAT;
                        state        <= ST_AHB_START;
                    end else if (poll_due) begin
                        poll_due     <= 1'b0;
                        ahb_op_wr    <= 1'b1;
                        ahb_op_addr  <= 12'h014; // ETH_MDIO_CMD
                        ahb_op_wdata <= {21'd0, 1'b1 /*READ*/, PHY_ADDR,
                                         mdio_step ? 5'h11 : 5'h01};
                        ret_state    <= ST_MDIO_CMD;
                        state        <= ST_AHB_START;
                    end
                end

                ST_WCB_WAIT: begin
                    if (!wcb_busy)
                        state <= ret_state;
                end

                // Generic AHB-Lite single-word helper (address phase -> data phase -> capture)
                ST_AHB_START: begin
                    ahb_hsel   <= 1'b1;
                    ahb_htrans <= 2'b10; // NONSEQ
                    ahb_hwrite <= ahb_op_wr;
                    ahb_haddr  <= {20'd0, ahb_op_addr};
                    ahb_hwdata <= ahb_op_wdata;
                    state      <= ST_AHB_DATA;
                end
                ST_AHB_DATA: begin
                    if (ahb_hreadyout) begin
                        ahb_hsel   <= 1'b0;
                        ahb_htrans <= 2'b00;
                        state      <= ST_AHB_CAP;
                    end
                end
                ST_AHB_CAP: begin
                    if (ahb_hreadyout) begin
                        ahb_last_rd <= ahb_hrdata;
                        state       <= ret_state;
                    end
                end

                // Generic DDR2 32-bit single-word read helper
                ST_MEM_RD_REQ: begin
                    if (dma_ready) begin
                        if (!dma_req) begin
                            dma_req   <= 1'b1;
                            dma_we    <= 1'b0;
                            dma_addr  <= mem_op_addr[MEM_ADDR_W-1:2];
                            dma_wstrb <= 4'hF;
                        end else begin
                            dma_req <= 1'b0;
                            state   <= ST_MEM_RD_WAIT;
                        end
                    end
                end
                ST_MEM_RD_WAIT: begin
                    if (dma_rvalid) begin
                        mem_last_w32 <= dma_rdata;
                        mem_last_h16 <= mem_op_addr[1] ? dma_rdata[15:0] : dma_rdata[31:16];
                        state        <= ret_state;
                    end
                end

                // Generic DDR2 single-word write + L1 snoop invalidation helper
                ST_MEM_WR_REQ: begin
                    if (dma_ready) begin
                        if (!dma_req) begin
                            dma_req   <= 1'b1;
                            dma_we    <= 1'b1;
                            dma_addr  <= mem_op_addr[MEM_ADDR_W-1:2];
                            dma_wdata <= mem_op_wdata;
                            dma_wstrb <= mem_op_wstrb;
                        end else begin
                            dma_req   <= 1'b0;
                            inv_valid <= 1'b1;
                            inv_index <= mem_op_addr[L1_IDX_W+3:4];
                            state     <= ST_MEM_WR_INV;
                        end
                    end
                end
                ST_MEM_WR_INV: begin
                    if (!inv_busy)
                        state <= ret_state;
                end

                // -------------------------------------------------------------
                // CAM Load (CR.LCAM)
                // -------------------------------------------------------------
                ST_CAM_NEXT: begin
                    if (work_cnt == 16'd0) begin
                        // Final word = CAM Enable (CE)
                        mem_op_addr <= work_ptr;
                        ret_state   <= ST_CAM_STORE;
                        work_sub    <= 4'd4;
                        state       <= ST_MEM_RD_REQ;
                    end else begin
                        mem_op_addr <= work_ptr;
                        work_ptr    <= work_ptr + field_step;
                        ret_state   <= ST_CAM_STORE;
                        state       <= ST_MEM_RD_REQ;
                    end
                end
                ST_CAM_STORE: begin
                    case (work_sub)
                        4'd0: begin cam_ep_r <= mem_last_h16[3:0]; reg_cep <= mem_last_h16; work_sub <= 4'd1; state <= ST_CAM_NEXT; end
                        4'd1: begin cam_cap0_r <= mem_last_h16; reg_cap0 <= mem_last_h16; work_sub <= 4'd2; state <= ST_CAM_NEXT; end
                        4'd2: begin cam_cap1_r <= mem_last_h16; reg_cap1 <= mem_last_h16; work_sub <= 4'd3; state <= ST_CAM_NEXT; end
                        4'd3: begin
                            cam_cap2_r <= mem_last_h16;
                            reg_cap2   <= mem_last_h16;
                            cam_entries[cam_ep_r] <= {mem_last_h16, cam_cap1_r, cam_cap0_r};
                            work_cnt <= work_cnt - 16'd1;
                            work_sub <= 4'd0;
                            state    <= ST_CAM_NEXT;
                        end
                        default: begin
                            reg_ce       <= mem_last_h16;
                            reg_cr[9]    <= 1'b0; // clear LCAM
                            reg_isr[ISR_LCD] <= 1'b1;
                            state        <= ST_IDLE;
                        end
                    endcase
                end

                // -------------------------------------------------------------
                // RRA Read (CR.RRRA)
                // -------------------------------------------------------------
                ST_RRA_NEXT: begin
                    case (work_sub)
                        4'd0: begin mem_op_addr <= work_ptr; work_ptr <= work_ptr + field_step; work_sub <= 4'd1; ret_state <= ST_RRA_NEXT; state <= ST_MEM_RD_REQ; end
                        4'd1: begin reg_crba0 <= mem_last_h16; mem_op_addr <= work_ptr; work_ptr <= work_ptr + field_step; work_sub <= 4'd2; ret_state <= ST_RRA_NEXT; state <= ST_MEM_RD_REQ; end
                        4'd2: begin reg_crba1 <= mem_last_h16; mem_op_addr <= work_ptr; work_ptr <= work_ptr + field_step; work_sub <= 4'd3; ret_state <= ST_RRA_NEXT; state <= ST_MEM_RD_REQ; end
                        4'd3: begin reg_rbwc0 <= mem_last_h16; mem_op_addr <= work_ptr; work_ptr <= work_ptr + field_step; work_sub <= 4'd4; ret_state <= ST_RRA_NEXT; state <= ST_MEM_RD_REQ; end
                        default: begin
                            reg_rbwc1 <= mem_last_h16;
                            reg_cr[8] <= 1'b0; // clear RRRA
                            if ((reg_rrp + (dw32 ? 16'd16 : 16'd8)) >= reg_rea && reg_rea != 16'd0)
                                reg_rrp <= reg_rsa;
                            else
                                reg_rrp <= reg_rrp + (dw32 ? 16'd16 : 16'd8);
                            if (reg_rrp == reg_rwp)
                                reg_isr[ISR_RBE] <= 1'b1;
                            state <= ST_IDLE;
                        end
                    endcase
                end

                // -------------------------------------------------------------
                // TX Descriptor Walk & Fragment Gather (CR.TXP)
                // -------------------------------------------------------------
                ST_TX_HDR_NEXT: begin
                    case (work_sub)
                        4'd0: begin
                            // Skip status word [0], read config [1]
                            mem_op_addr <= tx_tda_base_r + field_step;
                            work_sub    <= 4'd1;
                            ret_state   <= ST_TX_HDR_NEXT;
                            state       <= ST_MEM_RD_REQ;
                        end
                        4'd1: begin
                            tx_cfg_r    <= mem_last_h16;
                            mem_op_addr <= tx_tda_base_r + (field_step << 1);
                            work_sub    <= 4'd2;
                            ret_state   <= ST_TX_HDR_NEXT;
                            state       <= ST_MEM_RD_REQ;
                        end
                        4'd2: begin
                            tx_pkt_sz_r <= mem_last_h16;
                            reg_tps     <= mem_last_h16;
                            mem_op_addr <= tx_tda_base_r + (field_step * 32'd3);
                            work_sub    <= 4'd3;
                            ret_state   <= ST_TX_HDR_NEXT;
                            state       <= ST_MEM_RD_REQ;
                        end
                        default: begin
                            tx_frag_cnt_r <= (mem_last_h16 == 16'd0) ? 16'd1 :
                                             (mem_last_h16 > 16'd8)  ? 16'd8 : mem_last_h16;
                            reg_tfc       <= mem_last_h16;
                            tx_frag_idx_r <= 16'd0;
                            tx_buf_off_r  <= 11'd0;
                            tx_word_acc   <= 32'd0;
                            tx_byte_lane  <= 2'd0;
                            work_ptr      <= tx_tda_base_r + (field_step << 2);
                            work_sub      <= 4'd0;
                            state         <= ST_TX_FRAG_HDR;
                        end
                    endcase
                end

                ST_TX_FRAG_HDR: begin
                    case (work_sub)
                        4'd0: begin mem_op_addr <= work_ptr; work_ptr <= work_ptr + field_step; work_sub <= 4'd1; ret_state <= ST_TX_FRAG_HDR; state <= ST_MEM_RD_REQ; end
                        4'd1: begin tx_frag_ptr_r[15:0] <= mem_last_h16; mem_op_addr <= work_ptr; work_ptr <= work_ptr + field_step; work_sub <= 4'd2; ret_state <= ST_TX_FRAG_HDR; state <= ST_MEM_RD_REQ; end
                        4'd2: begin tx_frag_ptr_r[31:16] <= mem_last_h16; mem_op_addr <= work_ptr; work_ptr <= work_ptr + field_step; work_sub <= 4'd3; ret_state <= ST_TX_FRAG_HDR; state <= ST_MEM_RD_REQ; end
                        default: begin
                            tx_frag_sz_r <= mem_last_h16;
                            tx_buf_rem_r <= mem_last_h16[10:0];
                            state        <= ST_TX_DATA_RD;
                        end
                    endcase
                end

                ST_TX_DATA_RD: begin
                    if (tx_buf_rem_r == 11'd0) begin
                        if ((tx_frag_idx_r + 16'd1) < tx_frag_cnt_r) begin
                            tx_frag_idx_r <= tx_frag_idx_r + 16'd1;
                            work_sub      <= 4'd0;
                            state         <= ST_TX_FRAG_HDR;
                        end else begin
                            // Flush partial word if any, then push
                            if (tx_byte_lane != 2'd0) begin
                                ahb_op_wr    <= 1'b1;
                                ahb_op_addr  <= {1'b1, tx_buf_off_r[10:2], 2'b00};
                                ahb_op_wdata <= tx_word_acc;
                                tx_byte_lane <= 2'd0;
                                ret_state    <= ST_TX_PUSH;
                                state        <= ST_AHB_START;
                            end else begin
                                state <= ST_TX_PUSH;
                            end
                        end
                    end else begin
                        mem_op_addr <= tx_frag_ptr_r;
                        ret_state   <= ST_TX_DATA_WR;
                        state       <= ST_MEM_RD_REQ;
                    end
                end

                ST_TX_DATA_WR: begin
                    // Extract big-endian byte at tx_frag_ptr_r[1:0]
                    case (tx_frag_ptr_r[1:0])
                        2'd0: begin
                            case (tx_byte_lane)
                                2'd0: tx_word_acc[31:24] <= mem_last_w32[31:24];
                                2'd1: tx_word_acc[23:16] <= mem_last_w32[31:24];
                                2'd2: tx_word_acc[15:8]  <= mem_last_w32[31:24];
                                default: tx_word_acc[7:0] <= mem_last_w32[31:24];
                            endcase
                        end
                        2'd1: begin
                            case (tx_byte_lane)
                                2'd0: tx_word_acc[31:24] <= mem_last_w32[23:16];
                                2'd1: tx_word_acc[23:16] <= mem_last_w32[23:16];
                                2'd2: tx_word_acc[15:8]  <= mem_last_w32[23:16];
                                default: tx_word_acc[7:0] <= mem_last_w32[23:16];
                            endcase
                        end
                        2'd2: begin
                            case (tx_byte_lane)
                                2'd0: tx_word_acc[31:24] <= mem_last_w32[15:8];
                                2'd1: tx_word_acc[23:16] <= mem_last_w32[15:8];
                                2'd2: tx_word_acc[15:8]  <= mem_last_w32[15:8];
                                default: tx_word_acc[7:0] <= mem_last_w32[15:8];
                            endcase
                        end
                        default: begin
                            case (tx_byte_lane)
                                2'd0: tx_word_acc[31:24] <= mem_last_w32[7:0];
                                2'd1: tx_word_acc[23:16] <= mem_last_w32[7:0];
                                2'd2: tx_word_acc[15:8]  <= mem_last_w32[7:0];
                                default: tx_word_acc[7:0] <= mem_last_w32[7:0];
                            endcase
                        end
                    endcase

                    tx_frag_ptr_r <= tx_frag_ptr_r + 32'd1;
                    tx_buf_rem_r  <= tx_buf_rem_r - 11'd1;
                    if (tx_byte_lane == 2'd3) begin
                        ahb_op_wr    <= 1'b1;
                        ahb_op_addr  <= {1'b1, tx_buf_off_r[10:2], 2'b00};
                        case (tx_frag_ptr_r[1:0])
                            2'd0: ahb_op_wdata <= {tx_word_acc[31:8], mem_last_w32[31:24]};
                            2'd1: ahb_op_wdata <= {tx_word_acc[31:8], mem_last_w32[23:16]};
                            2'd2: ahb_op_wdata <= {tx_word_acc[31:8], mem_last_w32[15:8]};
                            default: ahb_op_wdata <= {tx_word_acc[31:8], mem_last_w32[7:0]};
                        endcase
                        tx_buf_off_r <= tx_buf_off_r + 11'd4;
                        tx_byte_lane <= 2'd0;
                        tx_word_acc  <= 32'd0;
                        ret_state    <= ST_TX_DATA_RD;
                        state        <= ST_AHB_START;
                    end else begin
                        tx_byte_lane <= tx_byte_lane + 2'd1;
                        state        <= ST_TX_DATA_RD;
                    end
                end

                ST_TX_PUSH: begin
                    ahb_op_wr    <= 1'b1;
                    ahb_op_addr  <= 12'h010; // ETH_TX_PUSH
                    ahb_op_wdata <= {21'd0, (tx_pkt_sz_r[10:0] < 11'd60) ? 11'd60 : tx_pkt_sz_r[10:0]};
                    ret_state    <= ST_TX_STATUS;
                    state        <= ST_AHB_START;
                end

                ST_TX_STATUS: begin
                    // Write PTX=1 (0x0001) to TDA.status
                    mem_op_addr  <= tx_tda_base_r;
                    mem_op_wdata <= mem_tda_status_word(tx_tda_base_r[1]);
                    mem_op_wstrb <= tx_tda_base_r[1] ? 4'b0011 : 4'b1100;
                    reg_tcr      <= 16'h0001; // PTX
                    if (tx_cfg_r[15])
                        reg_isr[ISR_PINT] <= 1'b1;
                    work_sub     <= 4'd0;
                    ret_state    <= ST_TX_LINK;
                    state        <= ST_MEM_WR_REQ;
                end

                ST_TX_LINK: begin
                    // Read TDA.link at work_ptr
                    mem_op_addr <= work_ptr;
                    ret_state   <= ST_TX_LINK + 5'd0; // handled inline below
                    if (!work_sub[0]) begin
                        work_sub <= 4'd1;
                        state    <= ST_MEM_RD_REQ;
                    end else begin
                        work_sub <= 4'd0;
                        if (mem_last_h16[0]) begin
                            // EOL
                            reg_cr[1]         <= 1'b0; // clear TXP
                            reg_isr[ISR_TXDN] <= 1'b1;
                            state             <= ST_IDLE;
                        end else begin
                            tx_tda_base_r <= {reg_utda, mem_last_h16 & 16'hFFFE};
                            reg_ctda      <= mem_last_h16 & 16'hFFFE;
                            state         <= ST_TX_HDR_NEXT;
                        end
                    end
                end

                // -------------------------------------------------------------
                // RX Frame Check, Filter, DMA & RDA Writeback
                // -------------------------------------------------------------
                ST_RX_CHK_STAT: begin
                    if (ahb_last_rd[0]) begin // RX_AVAIL
                        ahb_op_wr   <= 1'b0;
                        ahb_op_addr <= 12'h008; // ETH_RX_INFO
                        ret_state   <= ST_RX_INFO;
                        state       <= ST_AHB_START;
                    end else begin
                        state <= ST_IDLE;
                    end
                end

                ST_RX_INFO: begin
                    rx_flen_r     <= ahb_last_rd[10:0];
                    rx_words_r    <= (ahb_last_rd[10:0] + 11'd3) >> 2;
                    rx_widx_r     <= 11'd0;
                    rx_dst_ptr_r  <= {reg_crba1, reg_crba0};
                    rx_base_ptr_r <= {reg_crba1, reg_crba0};
                    rx_accept_r   <= 1'b0;
                    rx_is_bc_r    <= 1'b0;
                    rx_is_mc_r    <= 1'b0;
                    state         <= ST_RX_READ_W;
                end

                ST_RX_READ_W: begin
                    if (rx_widx_r >= rx_words_r) begin
                        if (rx_accept_r) begin
                            work_sub <= 4'd0;
                            state    <= ST_RX_RDA_WR;
                        end else begin
                            state <= ST_RX_POP;
                        end
                    end else begin
                        ahb_op_wr   <= 1'b0;
                        ahb_op_addr <= {1'b1, rx_widx_r[8:0], 2'b00};
                        ret_state   <= ST_RX_WRITE_W;
                        state       <= ST_AHB_START;
                    end
                end

                ST_RX_WRITE_W: begin
                    if (rx_widx_r == 11'd0) begin
                        // Big-endian word 0: {dmac0, dmac1, dmac2, dmac3}
                        rx_dmac_r[31:0] <= {ahb_last_rd[7:0], ahb_last_rd[15:8],
                                            ahb_last_rd[23:16], ahb_last_rd[31:24]};
                    end else if (rx_widx_r == 11'd1) begin
                        // Big-endian word 1: {dmac4, dmac5, smac0, smac1}
                        begin : rx_flt_blk
                            reg [47:0] dmac;
                            reg        is_bc, is_mc, cam_ok;
                            dmac   = {ahb_last_rd[23:16], ahb_last_rd[31:24], rx_dmac_r[31:0]};
                            is_bc  = (dmac == 48'hFFFF_FFFF_FFFF);
                            is_mc  = dmac[0] && !is_bc;
                            cam_ok = cam_match_fn(dmac);
                            rx_is_bc_r  <= is_bc;
                            rx_is_mc_r  <= is_mc;
                            rx_accept_r <= reg_rcr[13] /*PRO*/ ||
                                           (reg_rcr[12] /*BRD*/ && is_bc) ||
                                           (reg_rcr[11] /*AMC*/ && is_mc) ||
                                           cam_ok;
                            rx_stat_r   <= 16'h0001 | (is_bc ? 16'h0002 : 16'h0000) | (is_mc ? 16'h0004 : 16'h0000);
                        end
                    end

                    mem_op_addr  <= rx_dst_ptr_r;
                    mem_op_wdata <= ahb_last_rd;
                    mem_op_wstrb <= 4'hF;
                    rx_dst_ptr_r <= rx_dst_ptr_r + 32'd4;
                    rx_widx_r    <= rx_widx_r + 11'd1;
                    ret_state    <= ST_RX_READ_W;
                    state        <= ST_MEM_WR_REQ;
                end

                ST_RX_RDA_WR: begin
                    case (work_sub)
                        4'd0: begin // status
                            mem_op_addr  <= {reg_urda, reg_crda};
                            mem_op_wdata <= rx_addr_w16({reg_urda, reg_crda}, rx_stat_r);
                            mem_op_wstrb <= reg_crda[1] ? 4'b0011 : 4'b1100;
                            work_sub     <= 4'd1;
                            ret_state    <= ST_RX_RDA_WR;
                            state        <= ST_MEM_WR_REQ;
                        end
                        4'd1: begin // byte_count
                            mem_op_addr  <= {reg_urda, reg_crda} + field_step;
                            mem_op_wdata <= rx_addr_w16({reg_urda, reg_crda} + field_step, {5'd0, rx_flen_r});
                            mem_op_wstrb <= mem_bit1({reg_urda, reg_crda} + field_step) ? 4'b0011 : 4'b1100;
                            work_sub     <= 4'd2;
                            ret_state    <= ST_RX_RDA_WR;
                            state        <= ST_MEM_WR_REQ;
                        end
                        4'd2: begin // pkt_ptr_lo
                            mem_op_addr  <= {reg_urda, reg_crda} + (field_step << 1);
                            mem_op_wdata <= rx_addr_w16({reg_urda, reg_crda} + (field_step << 1), rx_base_ptr_r[15:0]);
                            mem_op_wstrb <= mem_bit1({reg_urda, reg_crda} + (field_step << 1)) ? 4'b0011 : 4'b1100;
                            work_sub     <= 4'd3;
                            ret_state    <= ST_RX_RDA_WR;
                            state        <= ST_MEM_WR_REQ;
                        end
                        4'd3: begin // pkt_ptr_hi
                            mem_op_addr  <= {reg_urda, reg_crda} + (field_step * 32'd3);
                            mem_op_wdata <= rx_addr_w16({reg_urda, reg_crda} + (field_step * 32'd3), rx_base_ptr_r[31:16]);
                            mem_op_wstrb <= mem_bit1({reg_urda, reg_crda} + (field_step * 32'd3)) ? 4'b0011 : 4'b1100;
                            work_sub     <= 4'd4;
                            ret_state    <= ST_RX_RDA_WR;
                            state        <= ST_MEM_WR_REQ;
                        end
                        4'd4: begin // seq_no
                            mem_op_addr  <= {reg_urda, reg_crda} + (field_step << 2);
                            mem_op_wdata <= rx_addr_w16({reg_urda, reg_crda} + (field_step << 2), {8'd0, rx_seq_r});
                            mem_op_wstrb <= mem_bit1({reg_urda, reg_crda} + (field_step << 2)) ? 4'b0011 : 4'b1100;
                            rx_seq_r     <= rx_seq_r + 8'd1;
                            reg_rsc      <= {8'd0, rx_seq_r};
                            work_sub     <= 4'd5;
                            ret_state    <= ST_RX_RDA_WR;
                            state        <= ST_MEM_WR_REQ;
                        end
                        4'd5: begin // in_use = 0
                            mem_op_addr  <= {reg_urda, reg_crda} + (field_step * 32'd6);
                            mem_op_wdata <= 32'd0;
                            mem_op_wstrb <= mem_bit1({reg_urda, reg_crda} + (field_step * 32'd6)) ? 4'b0011 : 4'b1100;
                            work_sub     <= 4'd0;
                            ret_state    <= ST_RX_RDA_LINK;
                            state        <= ST_MEM_WR_REQ;
                        end
                        default: state <= ST_RX_RDA_LINK;
                    endcase
                end

                ST_RX_RDA_LINK: begin
                    if (!work_sub[0]) begin
                        mem_op_addr <= {reg_urda, reg_crda} + (field_step * 32'd5);
                        work_sub    <= 4'd1;
                        ret_state   <= ST_RX_RDA_LINK;
                        state       <= ST_MEM_RD_REQ;
                    end else begin
                        work_sub          <= 4'd0;
                        reg_crda          <= mem_last_h16 & 16'hFFFE;
                        reg_isr[ISR_PKTRX]<= 1'b1;
                        state             <= ST_RX_POP;
                    end
                end

                ST_RX_POP: begin
                    ahb_op_wr    <= 1'b1;
                    ahb_op_addr  <= 12'h00C; // ETH_RX_POP
                    ahb_op_wdata <= 32'd1;
                    ret_state    <= ST_IDLE;
                    state        <= ST_AHB_START;
                end

                // -------------------------------------------------------------
                // MDIO Auto-Negotiation Poll (Marvell 88E1119R 100/1000M)
                // -------------------------------------------------------------
                ST_MDIO_CMD: begin
                    ahb_op_wr   <= 1'b0;
                    ahb_op_addr <= 12'h018; // ETH_MDIO_DATA
                    ret_state   <= ST_MDIO_WAIT;
                    state       <= ST_AHB_START;
                end
                ST_MDIO_WAIT: begin
                    if (ahb_last_rd[16]) begin
                        // Busy -> poll again
                        state <= ST_MDIO_CMD;
                    end else begin
                        if (!mdio_step) begin
                            mdio_link_up <= ahb_last_rd[2]; // BMSR.LINK
                            mdio_step    <= 1'b1;
                            if (!ahb_last_rd[2])
                                mdio_gmii_en <= 1'b0;
                        end else begin
                            // Marvell 88E1119R Reg 0x11: [15:14]==10 -> 1000M, [10]==1 -> link up
                            mdio_step    <= 1'b0;
                            mdio_gmii_en <= (ahb_last_rd[15:14] == 2'b10) && ahb_last_rd[10];
                        end
                        state <= ST_IDLE;
                    end
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

    function [31:0] mem_tda_status_word;
        input bit1;
        begin
            mem_tda_status_word = bit1 ? 32'h0000_0001 : 32'h0001_0000;
        end
    endfunction

    function [31:0] rx_addr_w16;
        input [31:0] a;
        input [15:0] v;
        begin
            rx_addr_w16 = a[1] ? {16'd0, v} : {v, 16'd0};
        end
    endfunction

    function mem_bit1;
        input [31:0] a;
        begin
            mem_bit1 = a[1];
        end
    endfunction

endmodule
