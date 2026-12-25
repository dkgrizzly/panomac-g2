// SPDX-License-Identifier: GPL-3.0-or-later
// PanoMac G2 Hardware MC68040 Table-Walking MMU
// Supports TTRs (ITT0/1, DTT0/1), 32-entry 2-way ATC (16 sets x 2 ways, LRU),
// 3-level MC68040 page table walk (4 KB & 8 KB), indirect descriptors,
// U/M bit writeback, W/S/invalid/walk-BERR faults, PFLUSH*, and PTESTR/W.

`timescale 1ns / 1ps

module mac_mmu68040 (
    input  wire        clk,
    input  wire        rst_n,

    // Enable & MC68040 Control Registers
    input  wire        hw_mmu_en,
    input  wire [15:0] tc,
    input  wire [31:0] urp,
    input  wire [31:0] srp,
    input  wire [31:0] itt0,
    input  wire [31:0] itt1,
    input  wire [31:0] dtt0,
    input  wire [31:0] dtt1,
    input  wire [2:0]  dfc,

    // PFLUSH* / PTEST* Command Pulse (from TG68KdotC_Kernel)
    // 001=PFLUSHN, 010=PFLUSH, 011=PFLUSHAN, 100=PFLUSHA, 101=PTESTW, 110=PTESTR
    input  wire [2:0]  mmu_op,
    input  wire [31:0] mmu_op_addr,

    // CPU Logical Access
    input  wire        req_valid,
    input  wire        req_write,
    input  wire [31:0] req_addr,
    input  wire [2:0]  req_fc,
    input  wire        cpu_clkena,

    // Translated Result
    output wire [31:0] phys_addr,
    output wire        mmu_ready,
    output wire        mmu_busy,
    output wire        mmu_fault,
    output wire        mmu_ci,

    // MMUSR Writeback (to TG68KdotC_Kernel)
    output wire        mmusr_we,
    output wire [31:0] mmusr_out,

    // 32-bit Table-Walk Memory Port (muxed onto L1 cache)
    output reg         walk_req,
    output reg         walk_we,
    output reg  [31:2] walk_addr,
    output reg  [31:0] walk_wdata,
    input  wire        walk_ack,
    input  wire [31:0] walk_rdata,
    input  wire        walk_berr,

    // Debug / Verilator Counters
    output reg  [31:0] dbg_mmu_walks,
    output reg  [31:0] dbg_mmu_atc_hits,
    output reg  [31:0] dbg_mmu_faults,
    output reg  [31:0] dbg_mmu_pflush,
    output reg  [31:0] dbg_mmu_ptest
);

    localparam [2:0]
        OP_NONE     = 3'b000,
        OP_PFLUSHN  = 3'b001,
        OP_PFLUSH   = 3'b010,
        OP_PFLUSHAN = 3'b011,
        OP_PFLUSHA  = 3'b100,
        OP_PTESTW   = 3'b101,
        OP_PTESTR   = 3'b110;

    localparam [3:0]
        ST_IDLE       = 4'd0,
        ST_L1_RD      = 4'd1,
        ST_L1_U_WR    = 4'd2,
        ST_L2_RD      = 4'd3,
        ST_L2_U_WR    = 4'd4,
        ST_L3_RD      = 4'd5,
        ST_IND_RD     = 4'd6,
        ST_L3_UM_WR   = 4'd7,
        ST_PTEST_DONE = 4'd8;

    wire tc_e = tc[15];
    wire tc_p = tc[14]; // 0 = 4 KB, 1 = 8 KB

    // -------------------------------------------------------------------------
    // Transparent Translation Register (TTR) Helper
    // -------------------------------------------------------------------------
    function ttr_match;
        input [31:0] ttr;
        input [31:0] addr;
        input [2:0]  fc;
        reg          en;
        reg          addr_ok;
        reg          sup_ok;
        begin
            en      = ttr[15];
            addr_ok = ((addr[31:24] & ~ttr[23:16]) == (ttr[31:24] & ~ttr[23:16]));
            sup_ok  = ttr[14] || (ttr[13] == fc[2]);
            ttr_match = en && addr_ok && sup_ok;
        end
    endfunction

    wire req_is_inst = (req_fc[1:0] == 2'b10);
    wire req_itt0    = req_is_inst  && ttr_match(itt0, req_addr, req_fc);
    wire req_itt1    = req_is_inst  && !req_itt0 && ttr_match(itt1, req_addr, req_fc);
    wire req_dtt0    = !req_is_inst && ttr_match(dtt0, req_addr, req_fc);
    wire req_dtt1    = !req_is_inst && !req_dtt0 && ttr_match(dtt1, req_addr, req_fc);
    wire req_ttr_hit = req_itt0 || req_itt1 || req_dtt0 || req_dtt1;
    wire [31:0] req_ttr_val = req_itt0 ? itt0 :
                              req_itt1 ? itt1 :
                              req_dtt0 ? dtt0 : dtt1;
    wire req_ttr_ci  = req_ttr_val[6];
    wire req_ttr_w   = !req_is_inst && req_ttr_val[2];

    wire op_is_inst  = (dfc[1:0] == 2'b10);
    wire op_itt0     = op_is_inst  && ttr_match(itt0, mmu_op_addr, dfc);
    wire op_itt1     = op_is_inst  && !op_itt0 && ttr_match(itt1, mmu_op_addr, dfc);
    wire op_dtt0     = !op_is_inst && ttr_match(dtt0, mmu_op_addr, dfc);
    wire op_dtt1     = !op_is_inst && !op_dtt0 && ttr_match(dtt1, mmu_op_addr, dfc);
    wire op_ttr_hit  = op_itt0 || op_itt1 || op_dtt0 || op_dtt1;
    wire [31:0] op_ttr_val = op_itt0 ? itt0 :
                             op_itt1 ? itt1 :
                             op_dtt0 ? dtt0 : dtt1;

    // -------------------------------------------------------------------------
    // 32-Entry 2-Way Set-Associative ATC (16 sets x 2 ways, LRU)
    // -------------------------------------------------------------------------
    reg [15:0] atc_valid0  = 16'd0;
    reg [15:0] atc_valid1  = 16'd0;
    reg [15:0] atc_global0 = 16'd0;
    reg [15:0] atc_global1 = 16'd0;
    reg [15:0] atc_super0  = 16'd0;
    reg [15:0] atc_super1  = 16'd0;
    reg [15:0] atc_sprot0  = 16'd0;
    reg [15:0] atc_sprot1  = 16'd0;
    reg [15:0] atc_wp0     = 16'd0;
    reg [15:0] atc_wp1     = 16'd0;
    reg [15:0] atc_mod0    = 16'd0;
    reg [15:0] atc_mod1    = 16'd0;
    reg [15:0] atc_ci0     = 16'd0;
    reg [15:0] atc_ci1     = 16'd0;
    reg [15:0] atc_lru     = 16'd0; // 0 = replace way 0, 1 = replace way 1

    reg [15:0] atc_vtag0 [0:15];
    reg [15:0] atc_vtag1 [0:15];
    reg [19:0] atc_ppn0  [0:15];
    reg [19:0] atc_ppn1  [0:15];

    integer ai;
    initial begin
        for (ai = 0; ai < 16; ai = ai + 1) begin
            atc_vtag0[ai] = 16'd0;
            atc_vtag1[ai] = 16'd0;
            atc_ppn0[ai]  = 20'd0;
            atc_ppn1[ai]  = 20'd0;
        end
    end

    wire [3:0]  req_idx  = tc_p ? req_addr[16:13] : req_addr[15:12];
    wire [15:0] req_vtag = tc_p ? {1'b0, req_addr[31:17]} : req_addr[31:16];

    wire [3:0]  op_idx   = tc_p ? mmu_op_addr[16:13] : mmu_op_addr[15:12];
    wire [15:0] op_vtag  = tc_p ? {1'b0, mmu_op_addr[31:17]} : mmu_op_addr[31:16];

    wire req_hit0 = atc_valid0[req_idx] && (atc_super0[req_idx] == req_fc[2]) && (atc_vtag0[req_idx] == req_vtag);
    wire req_hit1 = atc_valid1[req_idx] && (atc_super1[req_idx] == req_fc[2]) && (atc_vtag1[req_idx] == req_vtag);
    wire req_atc_hit = req_hit0 || req_hit1;

    wire [19:0] hit_ppn   = req_hit0 ? atc_ppn0[req_idx]   : atc_ppn1[req_idx];
    wire        hit_sprot = req_hit0 ? atc_sprot0[req_idx] : atc_sprot1[req_idx];
    wire        hit_wp    = req_hit0 ? atc_wp0[req_idx]    : atc_wp1[req_idx];
    wire        hit_mod   = req_hit0 ? atc_mod0[req_idx]   : atc_mod1[req_idx];
    wire        hit_ci    = req_hit0 ? atc_ci0[req_idx]    : atc_ci1[req_idx];

    wire hit_prot_fault = (hit_sprot && !req_fc[2]) || (req_write && hit_wp);
    wire hit_need_m_wb  = req_write && !hit_mod && !hit_prot_fault;

    // -------------------------------------------------------------------------
    // Table-Walk FSM State
    // -------------------------------------------------------------------------
    reg [3:0]  st          = ST_IDLE;
    reg        done_r      = 1'b0;
    reg [31:0] done_addr_r = 32'd0;
    reg        done_wr_r   = 1'b0;
    reg [2:0]  done_fc_r   = 3'd0;
    reg [31:0] phys_addr_r = 32'd0;
    reg        mmu_fault_r = 1'b0;
    reg        mmu_ci_r    = 1'b0;

    reg        mmusr_we_r  = 1'b0;
    reg [31:0] mmusr_out_r = 32'd0;

    reg [31:0] lat_addr    = 32'd0;
    reg        lat_write   = 1'b0;
    reg [2:0]  lat_fc      = 3'd0;
    reg        is_ptest    = 1'b0;
    reg        cum_wp      = 1'b0;
    reg [31:0] saved_desc  = 32'd0;

    wire [3:0]  lat_idx  = tc_p ? lat_addr[16:13] : lat_addr[15:12];
    wire [15:0] lat_vtag = tc_p ? {1'b0, lat_addr[31:17]} : lat_addr[31:16];

    wire hit_done = done_r && (done_addr_r == req_addr) && (done_wr_r == req_write) && (done_fc_r == req_fc);
    wire is_pflush_cmd = (mmu_op == OP_PFLUSHN) || (mmu_op == OP_PFLUSH) ||
                         (mmu_op == OP_PFLUSHAN) || (mmu_op == OP_PFLUSHA);
    wire is_ptest_cmd  = (mmu_op == OP_PTESTW)  || (mmu_op == OP_PTESTR);
    wire bypass = (!hw_mmu_en || !tc_e) && (st == ST_IDLE) && !is_pflush_cmd && !is_ptest_cmd && !mmusr_we_r;

    assign phys_addr = bypass ? req_addr : phys_addr_r;
    assign mmu_ready = bypass ? 1'b1 : (hit_done && (st == ST_IDLE) && !is_pflush_cmd && !is_ptest_cmd);
    assign mmu_busy  = (st != ST_IDLE) || is_pflush_cmd || is_ptest_cmd || mmusr_we_r ||
                       (!bypass && req_valid && !hit_done);
    assign mmu_fault = bypass ? 1'b0 : (hit_done && mmu_fault_r);
    assign mmu_ci    = bypass ? 1'b0 : (hit_done && mmu_ci_r);
    assign mmusr_we  = mmusr_we_r;
    assign mmusr_out = mmusr_out_r;

    // ATC fill helper task
    task fill_atc_entry;
        input [3:0]  idx;
        input [15:0] vtag;
        input [19:0] ppn;
        input        super_key;
        input        glob;
        input        sprot;
        input        wp;
        input        mod;
        input        ci;
        reg          use_way1;
        begin
            // Prefer replacing an existing matching entry, then invalid, then LRU
            if (atc_valid0[idx] && (atc_super0[idx] == super_key) && (atc_vtag0[idx] == vtag))
                use_way1 = 1'b0;
            else if (atc_valid1[idx] && (atc_super1[idx] == super_key) && (atc_vtag1[idx] == vtag))
                use_way1 = 1'b1;
            else if (!atc_valid0[idx])
                use_way1 = 1'b0;
            else if (!atc_valid1[idx])
                use_way1 = 1'b1;
            else
                use_way1 = atc_lru[idx];

            if (!use_way1) begin
                atc_valid0[idx]  <= 1'b1;
                atc_global0[idx] <= glob;
                atc_super0[idx]  <= super_key;
                atc_sprot0[idx]  <= sprot;
                atc_wp0[idx]     <= wp;
                atc_mod0[idx]    <= mod;
                atc_ci0[idx]     <= ci;
                atc_vtag0[idx]   <= vtag;
                atc_ppn0[idx]    <= ppn;
                atc_lru[idx]     <= 1'b1;
            end else begin
                atc_valid1[idx]  <= 1'b1;
                atc_global1[idx] <= glob;
                atc_super1[idx]  <= super_key;
                atc_sprot1[idx]  <= sprot;
                atc_wp1[idx]     <= wp;
                atc_mod1[idx]    <= mod;
                atc_ci1[idx]     <= ci;
                atc_vtag1[idx]   <= vtag;
                atc_ppn1[idx]    <= ppn;
                atc_lru[idx]     <= 1'b0;
            end
        end
    endtask

    // Complete a leaf page descriptor (shared by ST_L3_RD and ST_IND_RD)
    task finish_leaf;
        input [31:0] desc;
        input [31:2] desc_addr;
        reg          eff_wp;
        reg          s_bit;
        reg          prot_fault;
        reg          need_u;
        reg          need_m;
        reg [19:0]   pa_page;
        reg [31:0]   pa_full;
        begin
            eff_wp  = cum_wp || desc[2];
            s_bit   = desc[7];
            pa_page = tc_p ? {desc[31:13], 1'b0} : desc[31:12];
            pa_full = tc_p ? {desc[31:13], lat_addr[12:0]} : {desc[31:12], lat_addr[11:0]};

            if (is_ptest) begin
                mmusr_we_r  <= 1'b1;
                mmusr_out_r <= {pa_page, 1'b0, desc[10], desc[9:8], s_bit, desc[6:5], desc[4], 1'b0, eff_wp, 1'b0, 1'b1};
                st          <= ST_PTEST_DONE;
            end else begin
                prot_fault = (s_bit && !lat_fc[2]) || (lat_write && eff_wp);
                if (prot_fault) begin
                    phys_addr_r    <= pa_full;
                    mmu_ci_r       <= desc[6];
                    mmu_fault_r    <= 1'b1;
                    done_r         <= 1'b1;
                    done_addr_r    <= lat_addr;
                    done_wr_r      <= lat_write;
                    done_fc_r      <= lat_fc;
                    dbg_mmu_faults <= dbg_mmu_faults + 32'd1;
                    st             <= ST_IDLE;
                end else begin
                    need_u = !desc[3];
                    need_m = lat_write && !desc[4];
                    fill_atc_entry(lat_idx, lat_vtag, pa_page, lat_fc[2], desc[10], s_bit, eff_wp, desc[4] || lat_write, desc[6]);
                    phys_addr_r <= pa_full;
                    mmu_ci_r    <= desc[6];
                    mmu_fault_r <= 1'b0;
                    if (need_u || need_m) begin
                        walk_req   <= 1'b1;
                        walk_we    <= 1'b1;
                        walk_addr  <= desc_addr;
                        walk_wdata <= desc | (need_u ? 32'h0000_0008 : 32'd0) | (need_m ? 32'h0000_0010 : 32'd0);
                        st         <= ST_L3_UM_WR;
                    end else begin
                        done_r      <= 1'b1;
                        done_addr_r <= lat_addr;
                        done_wr_r   <= lat_write;
                        done_fc_r   <= lat_fc;
                        st          <= ST_IDLE;
                    end
                end
            end
        end
    endtask

    task finish_walk_fault;
        input is_bus_err;
        begin
            if (is_ptest) begin
                mmusr_we_r  <= 1'b1;
                mmusr_out_r <= {20'd0, is_bus_err, 11'd0};
                st          <= ST_PTEST_DONE;
            end else begin
                phys_addr_r    <= lat_addr;
                mmu_ci_r       <= 1'b0;
                mmu_fault_r    <= 1'b1;
                done_r         <= 1'b1;
                done_addr_r    <= lat_addr;
                done_wr_r      <= lat_write;
                done_fc_r      <= lat_fc;
                dbg_mmu_faults <= dbg_mmu_faults + 32'd1;
                st             <= ST_IDLE;
            end
        end
    endtask

    wire op_match0 = atc_valid0[op_idx] && (atc_super0[op_idx] == dfc[2]) && (atc_vtag0[op_idx] == op_vtag);
    wire op_match1 = atc_valid1[op_idx] && (atc_super1[op_idx] == dfc[2]) && (atc_vtag1[op_idx] == op_vtag);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st               <= ST_IDLE;
            done_r           <= 1'b0;
            done_addr_r      <= 32'd0;
            done_wr_r        <= 1'b0;
            done_fc_r        <= 3'd0;
            phys_addr_r      <= 32'd0;
            mmu_fault_r      <= 1'b0;
            mmu_ci_r         <= 1'b0;
            mmusr_we_r       <= 1'b0;
            mmusr_out_r      <= 32'd0;
            walk_req         <= 1'b0;
            walk_we          <= 1'b0;
            walk_addr        <= 30'd0;
            walk_wdata       <= 32'd0;
            lat_addr         <= 32'd0;
            lat_write        <= 1'b0;
            lat_fc           <= 3'd0;
            is_ptest         <= 1'b0;
            cum_wp           <= 1'b0;
            saved_desc       <= 32'd0;
            atc_valid0       <= 16'd0;
            atc_valid1       <= 16'd0;
            atc_global0      <= 16'd0;
            atc_global1      <= 16'd0;
            atc_super0       <= 16'd0;
            atc_super1       <= 16'd0;
            atc_sprot0       <= 16'd0;
            atc_sprot1       <= 16'd0;
            atc_wp0          <= 16'd0;
            atc_wp1          <= 16'd0;
            atc_mod0         <= 16'd0;
            atc_mod1         <= 16'd0;
            atc_ci0          <= 16'd0;
            atc_ci1          <= 16'd0;
            atc_lru          <= 16'd0;
            dbg_mmu_walks    <= 32'd0;
            dbg_mmu_atc_hits <= 32'd0;
            dbg_mmu_faults   <= 32'd0;
            dbg_mmu_pflush   <= 32'd0;
            dbg_mmu_ptest    <= 32'd0;
        end else begin
            mmusr_we_r <= 1'b0;

            if (done_r && (cpu_clkena || !req_valid || (req_addr != done_addr_r) || (req_write != done_wr_r) || (req_fc != done_fc_r))) begin
                done_r      <= 1'b0;
                mmu_fault_r <= 1'b0;
            end

            case (st)
                ST_IDLE: begin
                    walk_req <= 1'b0;
                    walk_we  <= 1'b0;

                    if (is_pflush_cmd) begin
                        done_r         <= 1'b0;
                        dbg_mmu_pflush <= dbg_mmu_pflush + 32'd1;
                        case (mmu_op)
                            OP_PFLUSHA: begin
                                atc_valid0 <= 16'd0;
                                atc_valid1 <= 16'd0;
                            end
                            OP_PFLUSHAN: begin
                                atc_valid0 <= atc_valid0 & atc_global0;
                                atc_valid1 <= atc_valid1 & atc_global1;
                            end
                            OP_PFLUSH: begin
                                if (op_match0) atc_valid0[op_idx] <= 1'b0;
                                if (op_match1) atc_valid1[op_idx] <= 1'b0;
                            end
                            OP_PFLUSHN: begin
                                if (op_match0 && !atc_global0[op_idx]) atc_valid0[op_idx] <= 1'b0;
                                if (op_match1 && !atc_global1[op_idx]) atc_valid1[op_idx] <= 1'b0;
                            end
                            default: ;
                        endcase
                    end else if (is_ptest_cmd) begin
                        done_r        <= 1'b0;
                        dbg_mmu_ptest <= dbg_mmu_ptest + 32'd1;
                        if (op_ttr_hit) begin
                            mmusr_we_r  <= 1'b1;
                            mmusr_out_r <= {mmu_op_addr[31:12], 5'd0, op_ttr_val[6:5], 2'd0, (!op_is_inst && op_ttr_val[2]), 1'b1, 1'b0};
                            st          <= ST_PTEST_DONE;
                        end else begin
                            lat_addr      <= mmu_op_addr;
                            lat_write     <= (mmu_op == OP_PTESTW);
                            lat_fc        <= dfc;
                            is_ptest      <= 1'b1;
                            cum_wp        <= 1'b0;
                            walk_req      <= 1'b1;
                            walk_we       <= 1'b0;
                            walk_addr     <= {(dfc[2] ? srp[31:9] : urp[31:9]), mmu_op_addr[31:25]};
                            dbg_mmu_walks <= dbg_mmu_walks + 32'd1;
                            st            <= ST_L1_RD;
                        end
                    end else if (hw_mmu_en && tc_e && req_valid && !hit_done) begin
                        if (req_ttr_hit) begin
                            phys_addr_r <= req_addr;
                            mmu_ci_r    <= req_ttr_ci;
                            mmu_fault_r <= (req_write && req_ttr_w);
                            done_r      <= 1'b1;
                            done_addr_r <= req_addr;
                            done_wr_r   <= req_write;
                            done_fc_r   <= req_fc;
                            if (req_write && req_ttr_w)
                                dbg_mmu_faults <= dbg_mmu_faults + 32'd1;
                        end else if (req_atc_hit && !hit_need_m_wb) begin
                            phys_addr_r <= tc_p ? {hit_ppn[19:1], req_addr[12:0]} : {hit_ppn, req_addr[11:0]};
                            mmu_ci_r    <= hit_ci;
                            mmu_fault_r <= hit_prot_fault;
                            done_r      <= 1'b1;
                            done_addr_r <= req_addr;
                            done_wr_r   <= req_write;
                            done_fc_r   <= req_fc;
                            atc_lru[req_idx] <= req_hit0 ? 1'b1 : 1'b0;
                            if (hit_prot_fault)
                                dbg_mmu_faults <= dbg_mmu_faults + 32'd1;
                            else
                                dbg_mmu_atc_hits <= dbg_mmu_atc_hits + 32'd1;
                        end else begin
                            lat_addr      <= req_addr;
                            lat_write     <= req_write;
                            lat_fc        <= req_fc;
                            is_ptest      <= 1'b0;
                            cum_wp        <= 1'b0;
                            walk_req      <= 1'b1;
                            walk_we       <= 1'b0;
                            walk_addr     <= {(req_fc[2] ? srp[31:9] : urp[31:9]), req_addr[31:25]};
                            dbg_mmu_walks <= dbg_mmu_walks + 32'd1;
                            st            <= ST_L1_RD;
                        end
                    end
                end

                ST_L1_RD: begin
                    if (walk_berr) begin
                        walk_req <= 1'b0;
                        finish_walk_fault(1'b1);
                    end else if (walk_ack) begin
                        walk_req <= 1'b0;
                        if (walk_rdata[1] == 1'b0) begin
                            finish_walk_fault(1'b0);
                        end else begin
                            saved_desc <= walk_rdata;
                            cum_wp     <= walk_rdata[2];
                            if (!is_ptest && !walk_rdata[3]) begin
                                walk_req   <= 1'b1;
                                walk_we    <= 1'b1;
                                walk_wdata <= walk_rdata | 32'h0000_0008;
                                st         <= ST_L1_U_WR;
                            end else begin
                                walk_req  <= 1'b1;
                                walk_we   <= 1'b0;
                                walk_addr <= {walk_rdata[31:9], lat_addr[24:18]};
                                st        <= ST_L2_RD;
                            end
                        end
                    end
                end

                ST_L1_U_WR: begin
                    if (walk_berr) begin
                        walk_req <= 1'b0;
                        walk_we  <= 1'b0;
                        finish_walk_fault(1'b1);
                    end else if (walk_ack) begin
                        walk_req  <= 1'b1;
                        walk_we   <= 1'b0;
                        walk_addr <= {saved_desc[31:9], lat_addr[24:18]};
                        st        <= ST_L2_RD;
                    end
                end

                ST_L2_RD: begin
                    if (walk_berr) begin
                        walk_req <= 1'b0;
                        finish_walk_fault(1'b1);
                    end else if (walk_ack) begin
                        walk_req <= 1'b0;
                        if (walk_rdata[1] == 1'b0) begin
                            finish_walk_fault(1'b0);
                        end else begin
                            saved_desc <= walk_rdata;
                            cum_wp     <= cum_wp || walk_rdata[2];
                            if (!is_ptest && !walk_rdata[3]) begin
                                walk_req   <= 1'b1;
                                walk_we    <= 1'b1;
                                walk_wdata <= walk_rdata | 32'h0000_0008;
                                st         <= ST_L2_U_WR;
                            end else begin
                                walk_req  <= 1'b1;
                                walk_we   <= 1'b0;
                                walk_addr <= tc_p ? {walk_rdata[31:7], lat_addr[17:13]} : {walk_rdata[31:8], lat_addr[17:12]};
                                st        <= ST_L3_RD;
                            end
                        end
                    end
                end

                ST_L2_U_WR: begin
                    if (walk_berr) begin
                        walk_req <= 1'b0;
                        walk_we  <= 1'b0;
                        finish_walk_fault(1'b1);
                    end else if (walk_ack) begin
                        walk_req  <= 1'b1;
                        walk_we   <= 1'b0;
                        walk_addr <= tc_p ? {saved_desc[31:7], lat_addr[17:13]} : {saved_desc[31:8], lat_addr[17:12]};
                        st        <= ST_L3_RD;
                    end
                end

                ST_L3_RD: begin
                    if (walk_berr) begin
                        walk_req <= 1'b0;
                        finish_walk_fault(1'b1);
                    end else if (walk_ack) begin
                        walk_req <= 1'b0;
                        if (walk_rdata[1:0] == 2'b00) begin
                            finish_walk_fault(1'b0);
                        end else if (walk_rdata[1:0] == 2'b10) begin
                            // Indirect page descriptor (1 level max)
                            walk_req  <= 1'b1;
                            walk_we   <= 1'b0;
                            walk_addr <= walk_rdata[31:2];
                            st        <= ST_IND_RD;
                        end else begin
                            finish_leaf(walk_rdata, walk_addr);
                        end
                    end
                end

                ST_IND_RD: begin
                    if (walk_berr) begin
                        walk_req <= 1'b0;
                        finish_walk_fault(1'b1);
                    end else if (walk_ack) begin
                        walk_req <= 1'b0;
                        if (walk_rdata[0] == 1'b0) begin
                            // Invalid (00) or nested indirect (10)
                            finish_walk_fault(1'b0);
                        end else begin
                            finish_leaf(walk_rdata, walk_addr);
                        end
                    end
                end

                ST_L3_UM_WR: begin
                    if (walk_berr) begin
                        walk_req       <= 1'b0;
                        walk_we        <= 1'b0;
                        mmu_fault_r    <= 1'b1;
                        done_r         <= 1'b1;
                        done_addr_r    <= lat_addr;
                        done_wr_r      <= lat_write;
                        done_fc_r      <= lat_fc;
                        dbg_mmu_faults <= dbg_mmu_faults + 32'd1;
                        st             <= ST_IDLE;
                    end else if (walk_ack) begin
                        walk_req    <= 1'b0;
                        walk_we     <= 1'b0;
                        done_r      <= 1'b1;
                        done_addr_r <= lat_addr;
                        done_wr_r   <= lat_write;
                        done_fc_r   <= lat_fc;
                        st          <= ST_IDLE;
                    end
                end

                ST_PTEST_DONE: begin
                    walk_req <= 1'b0;
                    walk_we  <= 1'b0;
                    is_ptest <= 1'b0;
                    st       <= ST_IDLE;
                end

                default: st <= ST_IDLE;
            endcase
        end
    end

endmodule
