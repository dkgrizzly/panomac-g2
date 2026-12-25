// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Quadra 800 Full 6522 VIA2 ($50F0_2000 - $50F0_3FFF)
// Replaces Mac IIci RBV for Quadra 800. Routes active-low slot IRQs ($E..$9) on Port A,
// ASC IRQ, ESP SCSI IRQ/DRQ, and BufB[2] _PowerOff, outputting IPL Level 2 via2_irq.

`timescale 1ns / 1ps

module mac_via2 #(
    parameter integer CPU_CLK_MHZ = 50
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        req_valid,
    input  wire        req_write,
    input  wire [12:0] addr,
    input  wire        we_hi,
    input  wire        we_lo,
    input  wire [15:0] wdata,
    output reg         req_ack,
    output reg  [15:0] rdata,

    input  wire [6:0]  slot_irq_n,    // Active-low: [6]=$0/DAFB, [5]=$E, [4]=$D, [3]=$C, [2]=$B, [1]=$A, [0]=$9
    input  wire        asc_irq,       // Active-high from mac_asc
    input  wire        esp_irq,       // Active-high from ESP SCSI
    input  wire        esp_drq,       // Active-high from ESP SCSI

    output wire        power_off,
    output wire        via2_irq
);

    // E-clock prescaler (~781.25 kHz)
    localparam [6:0] E_DIV = (CPU_CLK_MHZ >= 48) ? 7'd63 :
                             (CPU_CLK_MHZ >= 38) ? 7'd49 : 7'd31;

    reg [6:0]  e_cnt = 7'd0;
    wire       e_tick = (e_cnt == E_DIV);

    reg [7:0]  out_b = 8'hFF;
    reg [7:0]  out_a = 8'hFF;
    reg [7:0]  dir_b = 8'h00;
    reg [7:0]  dir_a = 8'h00;

    reg [15:0] t1c = 16'hFFFF;
    reg [15:0] t1l = 16'hFFFF;
    reg        t1_active = 1'b0;
    reg [15:0] t2c = 16'hFFFF;
    reg [7:0]  t2l = 8'hFF;
    reg        t2_active = 1'b0;

    reg [7:0]  sr  = 8'h00;
    reg [7:0]  acr = 8'h00;
    reg [7:0]  pcr = 8'h00;
    reg [6:0]  ifr = 7'd0;
    reg [6:0]  ier = 7'd0;

    wire any_slot_irq = (slot_irq_n != 7'b1111111);
    reg  prev_slot_irq = 1'b0;
    reg  prev_asc_irq  = 1'b0;
    reg  prev_esp_irq  = 1'b0;
    reg  prev_esp_drq  = 1'b0;

    // Quadra 800 VIA2 Port A: [6]=$0/DAFB, [5:0]=NuBus slots ($E..$9), [7]=1
    wire [7:0] in_a = {1'b1, slot_irq_n};
    wire [7:0] in_b = 8'hFF;
    wire [7:0] rd_a = (out_a & dir_a) | (in_a & ~dir_a);
    wire [7:0] rd_b = (out_b & dir_b) | (in_b & ~dir_b);

    // Live level OR latched IFR bits so Q800 slot/ASC/SCSI IRQs remain reliable
    wire [6:0] ifr_live = {
        ifr[6],
        ifr[5],
        ifr[4] | asc_irq,
        ifr[3] | esp_irq,
        ifr[2],
        ifr[1] | any_slot_irq,
        ifr[0] | esp_drq
    };

    wire irq_out = |(ifr_live & ier);
    assign via2_irq  = irq_out;
    assign power_off = ~out_b[2] & dir_b[2];

    wire [3:0] reg_sel = addr[12:9];
    wire       wr_en   = we_hi | we_lo;
    wire [7:0] wr_byte = we_hi ? wdata[15:8] : wdata[7:0];

    reg [7:0] read_val;
    always @(*) begin
        case (reg_sel)
            4'h0:    read_val = rd_b;
            4'h1:    read_val = rd_a;
            4'h2:    read_val = dir_b;
            4'h3:    read_val = dir_a;
            4'h4:    read_val = t1c[7:0];
            4'h5:    read_val = t1c[15:8];
            4'h6:    read_val = t1l[7:0];
            4'h7:    read_val = t1l[15:8];
            4'h8:    read_val = t2c[7:0];
            4'h9:    read_val = t2c[15:8];
            4'hA:    read_val = sr;
            4'hB:    read_val = acr;
            4'hC:    read_val = pcr;
            4'hD:    read_val = {irq_out, ifr_live};
            4'hE:    read_val = {1'b1, ier};
            default: read_val = rd_a;
        endcase
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            e_cnt         <= 7'd0;
            out_b         <= 8'hFF;
            out_a         <= 8'hFF;
            dir_b         <= 8'h00;
            dir_a         <= 8'h00;
            t1c           <= 16'hFFFF;
            t1l           <= 16'hFFFF;
            t1_active     <= 1'b0;
            t2c           <= 16'hFFFF;
            t2l           <= 8'hFF;
            t2_active     <= 1'b0;
            sr            <= 8'h00;
            acr           <= 8'h00;
            pcr           <= 8'h00;
            ifr           <= 7'd0;
            ier           <= 7'd0;
            prev_slot_irq <= 1'b0;
            prev_asc_irq  <= 1'b0;
            prev_esp_irq  <= 1'b0;
            prev_esp_drq  <= 1'b0;
            req_ack       <= 1'b0;
            rdata         <= 16'd0;
        end else begin
            req_ack       <= 1'b0;
            prev_slot_irq <= any_slot_irq;
            prev_asc_irq  <= asc_irq;
            prev_esp_irq  <= esp_irq;
            prev_esp_drq  <= esp_drq;

            if (any_slot_irq && !prev_slot_irq) ifr[1] <= 1'b1; // CA1 = slot IRQ
            if (asc_irq && !prev_asc_irq)       ifr[4] <= 1'b1; // CB1 = ASC IRQ
            if (esp_irq && !prev_esp_irq)       ifr[3] <= 1'b1; // CB2 = ESP IRQ
            if (esp_drq && !prev_esp_drq)       ifr[0] <= 1'b1; // CA2 = ESP DRQ

            if (e_tick) begin
                e_cnt <= 7'd0;
                if (t1_active) begin
                    if (t1c == 16'd0) begin
                        ifr[6] <= 1'b1;
                        t1c    <= t1l;
                        if (!acr[6])
                            t1_active <= 1'b0;
                    end else begin
                        t1c <= t1c - 16'd1;
                    end
                end
                if (t2_active && !acr[5]) begin
                    if (t2c == 16'd0) begin
                        ifr[5]    <= 1'b1;
                        t2_active <= 1'b0;
                    end else begin
                        t2c <= t2c - 16'd1;
                    end
                end
            end else begin
                e_cnt <= e_cnt + 7'd1;
            end

            if (req_valid && !req_ack) begin
                req_ack <= 1'b1;
                rdata   <= {read_val, read_val};
                if (!req_write) begin
                    if (reg_sel == 4'h4)      ifr[6] <= 1'b0;
                    else if (reg_sel == 4'h8) ifr[5] <= 1'b0;
                    else if (reg_sel == 4'h1) ifr[1] <= 1'b0;
                    else if (reg_sel == 4'h0) ifr[4:3] <= 2'b00;
                end else if (wr_en) begin
                    case (reg_sel)
                        4'h0: begin out_b <= wr_byte; ifr[4:3] <= 2'b00; end
                        4'h1: begin out_a <= wr_byte; ifr[1]   <= 1'b0;  end
                        4'h2: dir_b <= wr_byte;
                        4'h3: dir_a <= wr_byte;
                        4'h4: t1l[7:0] <= wr_byte;
                        4'h5: begin
                            t1l[15:8] <= wr_byte;
                            t1c       <= {wr_byte, t1l[7:0]};
                            t1_active <= 1'b1;
                            ifr[6]    <= 1'b0;
                        end
                        4'h6: t1l[7:0]  <= wr_byte;
                        4'h7: begin t1l[15:8] <= wr_byte; ifr[6] <= 1'b0; end
                        4'h8: t2l <= wr_byte;
                        4'h9: begin
                            t2c       <= {wr_byte, t2l};
                            t2_active <= 1'b1;
                            ifr[5]    <= 1'b0;
                        end
                        4'hA: sr  <= wr_byte;
                        4'hB: acr <= wr_byte;
                        4'hC: pcr <= wr_byte;
                        4'hD: ifr <= ifr & ~wr_byte[6:0];
                        4'hE: begin
                            if (wr_byte[7]) ier <= ier | wr_byte[6:0];
                            else            ier <= ier & ~wr_byte[6:0];
                        end
                        default: out_a <= wr_byte;
                    endcase
                end
            end
        end
    end

endmodule
