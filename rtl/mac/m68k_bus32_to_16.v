// SPDX-License-Identifier: GPL-3.0-or-later
// Registered 32-bit big-endian to 16-bit peripheral bus adapter for m68040_core.
// Splits 32-bit non-DDR2 peripheral accesses into 1 or 2 16-bit big-endian cycles
// and asserts a 1-cycle registered req_ack with assembled req_rdata in ST_DONE.

`timescale 1ns / 1ps

module m68k_bus32_to_16 (
    input  wire        clk,
    input  wire        rst_n,

    // 32-bit CPU/SoC side
    input  wire        req_valid,
    input  wire        req_write,
    input  wire [31:0] req_addr,
    input  wire [3:0]  req_strb,
    input  wire [31:0] req_wdata,
    output reg         req_ack   = 1'b0,
    output reg  [31:0] req_rdata = 32'd0,

    // 16-bit peripheral side
    output reg         p16_valid = 1'b0,
    output reg         p16_write = 1'b0,
    output reg  [31:0] p16_addr  = 32'd0,
    output reg         p16_nuds  = 1'b1,
    output reg         p16_nlds  = 1'b1,
    output reg  [15:0] p16_wdata = 16'd0,
    input  wire        p16_ack,
    input  wire [15:0] p16_rdata
);

    localparam [1:0]
        ST_IDLE = 2'd0,
        ST_HI   = 2'd1,
        ST_LO   = 2'd2,
        ST_DONE = 2'd3;

    reg [1:0]  st         = ST_IDLE;
    reg [31:0] addr_r     = 32'd0;
    reg        wr_r       = 1'b0;
    reg [3:0]  strb_r     = 4'd0;
    reg [31:0] wdata_r    = 32'd0;
    reg [15:0] rd_hi_r    = 16'd0;
    reg        need_lo_r  = 1'b0;

    wire [3:0] eff_strb = (!req_write && (req_strb == 4'b0000)) ? 4'b1111 : req_strb;
    wire       need_hi  = |eff_strb[3:2];
    wire       need_lo  = |eff_strb[1:0];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st        <= ST_IDLE;
            req_ack   <= 1'b0;
            req_rdata <= 32'd0;
            p16_valid <= 1'b0;
            p16_write <= 1'b0;
            p16_addr  <= 32'd0;
            p16_nuds  <= 1'b1;
            p16_nlds  <= 1'b1;
            p16_wdata <= 16'd0;
            addr_r    <= 32'd0;
            wr_r      <= 1'b0;
            strb_r    <= 4'd0;
            wdata_r   <= 32'd0;
            rd_hi_r   <= 16'd0;
            need_lo_r <= 1'b0;
        end else begin
            req_ack <= 1'b0;

            case (st)
                ST_IDLE: begin
                    p16_valid <= 1'b0;
                    p16_nuds  <= 1'b1;
                    p16_nlds  <= 1'b1;
                    if (req_valid) begin
                        addr_r    <= req_addr;
                        wr_r      <= req_write;
                        strb_r    <= eff_strb;
                        wdata_r   <= req_wdata;
                        need_lo_r <= need_lo;
                        if (need_hi) begin
                            p16_valid <= 1'b1;
                            p16_write <= req_write;
                            p16_addr  <= {req_addr[31:2], 2'b00};
                            p16_nuds  <= ~eff_strb[3];
                            p16_nlds  <= ~eff_strb[2];
                            p16_wdata <= req_wdata[31:16];
                            st        <= ST_HI;
                        end else if (need_lo) begin
                            p16_valid <= 1'b1;
                            p16_write <= req_write;
                            p16_addr  <= {req_addr[31:2], 2'b10};
                            p16_nuds  <= ~eff_strb[1];
                            p16_nlds  <= ~eff_strb[0];
                            p16_wdata <= req_wdata[15:0];
                            rd_hi_r   <= 16'd0;
                            st        <= ST_LO;
                        end else begin
                            req_rdata <= 32'd0;
                            req_ack   <= 1'b1;
                            st        <= ST_DONE;
                        end
                    end
                end

                ST_HI: begin
                    if (p16_ack) begin
                        if (need_lo_r) begin
                            rd_hi_r   <= p16_rdata;
                            p16_valid <= 1'b1;
                            p16_write <= wr_r;
                            p16_addr  <= {addr_r[31:2], 2'b10};
                            p16_nuds  <= ~strb_r[1];
                            p16_nlds  <= ~strb_r[0];
                            p16_wdata <= wdata_r[15:0];
                            st        <= ST_LO;
                        end else begin
                            p16_valid <= 1'b0;
                            p16_nuds  <= 1'b1;
                            p16_nlds  <= 1'b1;
                            req_rdata <= {p16_rdata, 16'd0};
                            req_ack   <= 1'b1;
                            st        <= ST_DONE;
                        end
                    end
                end

                ST_LO: begin
                    if (p16_ack) begin
                        p16_valid <= 1'b0;
                        p16_nuds  <= 1'b1;
                        p16_nlds  <= 1'b1;
                        req_rdata <= {rd_hi_r, p16_rdata};
                        req_ack   <= 1'b1;
                        st        <= ST_DONE;
                    end
                end

                ST_DONE: begin
                    p16_valid <= 1'b0;
                    p16_nuds  <= 1'b1;
                    p16_nlds  <= 1'b1;
                    st        <= ST_IDLE;
                end
            endcase
        end
    end

endmodule
