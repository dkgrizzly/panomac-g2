// SPDX-License-Identifier: GPL-3.0-or-later
// Verilator Full-SoC M5d Testbench for PanoMac G2
// (CPU_CORE=1 @ 50 MHz, HW_MMU=1, HW_FPU=1, ETH_MODE=0, DUAL_HEAD=0)
// Verifies unpatched quadra800.rom boots cleanly on the clean-room native 32-bit
// MC68040 core with hardware MMU + hardware FPU and reaches Happy Mac / desktop.

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <string>
#include <vector>

#include "Vpanomac_g2_sim_top.h"
#include "ulpi_usb_model.h"
#include "verilated.h"

namespace {

constexpr size_t kDdr2Words = (128u * 1024u * 1024u) / 4u;
constexpr uint32_t kUartBitTicks = 434u; // 50 MHz / 115200 baud
constexpr int kFrameW = 640;
constexpr int kFrameH = 480;

struct SpiFlashModel {
    std::vector<uint8_t> mem;
    uint8_t prev_cs_n = 1, prev_clk = 0;
    uint32_t bit_pos = 0, addr = 0;
    uint8_t cmd = 0, tx_byte = 0xFF;

    explicit SpiFlashModel(const char *path) {
        std::ifstream ifs(path, std::ios::binary);
        if (!ifs) {
            std::fprintf(stderr, "ERROR: cannot open SPI flash image %s\n", path);
            std::exit(2);
        }
        ifs.seekg(0, std::ios::end);
        std::streamoff sz = ifs.tellg();
        ifs.seekg(0, std::ios::beg);
        mem.assign((sz > 0) ? static_cast<size_t>(sz) : (2u * 1024u * 1024u), 0xFF);
        if (sz > 0) ifs.read(reinterpret_cast<char *>(mem.data()), sz);
    }

    uint8_t step(uint8_t cs_n, uint8_t sclk, uint8_t mosi) {
        if (cs_n) {
            prev_cs_n = 1; prev_clk = sclk; bit_pos = 0; cmd = 0; addr = 0; tx_byte = 0xFF;
            return 1;
        }
        if (prev_cs_n && !cs_n) { bit_pos = 0; cmd = 0; addr = 0; tx_byte = 0xFF; }
        if (!prev_clk && sclk) {
            if (bit_pos < 8) cmd = static_cast<uint8_t>((cmd << 1) | (mosi & 1u));
            else if (bit_pos < 32) addr = ((addr << 1) | (mosi & 1u)) & 0x00FFFFFFu;
            bit_pos++;
        } else if (prev_clk && !sclk) {
            if (bit_pos >= 32 && (bit_pos % 8u) == 0u && cmd == 0x03) {
                tx_byte = (addr < mem.size()) ? mem[addr] : 0xFFu;
                addr = (addr + 1u) & 0x00FFFFFFu;
            } else {
                tx_byte = static_cast<uint8_t>((tx_byte << 1) | 1u);
            }
        }
        prev_cs_n = cs_n; prev_clk = sclk;
        return (bit_pos >= 32 && cmd == 0x03) ? ((tx_byte >> 7) & 1u) : 1u;
    }
};

struct UartRx {
    enum State { IDLE, START_WAIT, DATA_BITS, STOP_BIT };
    State st = IDLE;
    uint32_t cnt = 0;
    uint8_t bit_idx = 0, shift = 0;
    std::string log;

    void step(uint8_t txd) {
        switch (st) {
            case IDLE:
                if (txd == 0) { st = START_WAIT; cnt = kUartBitTicks + (kUartBitTicks / 2u); bit_idx = 0; shift = 0; }
                break;
            case START_WAIT:
                if (--cnt == 0) { shift |= static_cast<uint8_t>((txd & 1u) << bit_idx++); cnt = kUartBitTicks; st = DATA_BITS; }
                break;
            case DATA_BITS:
                if (--cnt == 0) {
                    shift |= static_cast<uint8_t>((txd & 1u) << bit_idx++);
                    if (bit_idx == 8) st = STOP_BIT;
                    cnt = kUartBitTicks;
                }
                break;
            case STOP_BIT:
                if (--cnt == 0) {
                    char ch = static_cast<char>(shift);
                    log.push_back(ch);
                    std::putchar(ch);
                    std::fflush(stdout);
                    st = IDLE;
                }
                break;
        }
    }
};

struct MdioPhyModel {
    uint8_t prev_mdc = 0;
    bool in_frame = false;
    uint32_t bits = 0, sh = 0;
    uint16_t tx = 0;
    bool drv = false;
    uint8_t out = 1;

    uint8_t step(uint8_t mdc, uint8_t mdio_o, uint8_t mdio_oe) {
        uint8_t line = mdio_oe ? mdio_o : (drv ? out : 1u);
        if (!prev_mdc && mdc) {
            if (!in_frame) {
                if (line == 0) { in_frame = true; bits = 1; sh = 0; drv = false; }
            } else {
                sh = (sh << 1) | (line & 1u);
                if (bits == 13) {
                    uint8_t op = (sh >> 10) & 3u;
                    uint8_t reg = ((sh & 0xFu) << 1) | (line & 1u);
                    if (op == 2u) {
                        switch (reg) {
                            case 0x01: tx = 0x796Du; break;
                            case 0x02: tx = 0x0141u; break;
                            case 0x03: tx = 0x0CC2u; break;
                            case 0x11: tx = 0xAC00u; break;
                            default:   tx = 0x0000u; break;
                        }
                        drv = true; out = 0;
                    }
                } else if (bits >= 15 && bits <= 30) {
                    out = (tx >> (15 - (bits - 15))) & 1u;
                } else if (bits >= 31) {
                    drv = false; out = 1; in_frame = false;
                }
                bits++;
            }
        }
        prev_mdc = mdc;
        return drv ? out : 1u;
    }
};

struct FrameCap {
    std::vector<uint8_t> cur;
    std::vector<uint8_t> saved;
    uint32_t x = 0, y = 0, frames = 0, black_errs = 0;
    uint8_t prev_vs = 1, prev_de = 0;

    FrameCap() : cur(kFrameW * kFrameH * 3u, 0), saved(kFrameW * kFrameH * 3u, 0) {}

    void step(uint8_t de, uint8_t vs, uint8_t r, uint8_t g, uint8_t b) {
        if (!de && (r != 0 || g != 0 || b != 0)) black_errs++;
        if (prev_vs && !vs) {
            if (y >= 400) {
                saved = cur;
                frames++;
            }
            x = 0; y = 0;
        }
        if (de) {
            if (x < static_cast<uint32_t>(kFrameW) && y < static_cast<uint32_t>(kFrameH)) {
                size_t idx = (y * kFrameW + x) * 3u;
                cur[idx] = r; cur[idx + 1] = g; cur[idx + 2] = b;
            }
            x++;
        } else if (prev_de) {
            x = 0; y++;
        }
        prev_vs = vs; prev_de = de;
    }

    uint32_t nonzero_pixels() const {
        uint32_t nz = 0;
        for (size_t i = 0; i < saved.size(); i += 3)
            if (saved[i] || saved[i + 1] || saved[i + 2]) nz++;
        return nz;
    }
};

void write_ppm(const char *path, const std::vector<uint8_t> &rgb) {
    FILE *fp = std::fopen(path, "wb");
    if (!fp) return;
    std::fprintf(fp, "P6\n%d %d\n255\n", kFrameW, kFrameH);
    std::fwrite(rgb.data(), 1, rgb.size(), fp);
    std::fclose(fp);
}

} // namespace

int main(int argc, char **argv) {
    if (argc < 4) {
        std::fprintf(stderr, "Usage: %s <flash.bin> <usb_hd.img> <out.ppm> [max_cycles]\n", argv[0]);
        return 2;
    }
    Verilated::commandArgs(argc, argv);
    const char *flash_path = argv[1];
    const char *img_path   = argv[2];
    const char *ppm_path   = argv[3];
    uint64_t max_cycles    = (argc >= 5) ? std::strtoull(argv[4], nullptr, 0) : 380000000ULL;

    SpiFlashModel flash(flash_path);
    UlpiUsbModel ulpi;
    ulpi.attach_disk(img_path);
    Vpanomac_g2_sim_top top;
    UartRx uart;
    MdioPhyModel mdio;
    FrameCap cap;

    std::vector<uint32_t> ddr2(kDdr2Words, 0);

    bool mem_busy = false, mem_we = false, mem_burst = false;
    uint32_t mem_waddr = 0, mem_wdata[4] = {0};
    uint8_t mem_wstrb[4] = {0};
    int wait_cycles = 0, burst_idx = 0;

    top.clk_50 = 0; top.pix_clk = 0; top.pix_clk_90 = 0; top.ulpi_clk = 0;
    top.mon_sense_mode = 0; top.rst_n = 0; top.ddr2_init_done = 0;
    top.mem_rdata = 0; top.mem_rvalid = 0; top.mem_ready = 0;
    top.button = 0; top.uart_rxd = 1; top.spi_miso = 1;
    top.ulpi_dir = 0; top.ulpi_nxt = 0; top.sim_ulpi_data_i = 0;
    top.audio_mclk_in = 0; top.sim_audio_scl_i = 1; top.sim_audio_sda_i = 1;
    top.sim_enc_scl_i = 1; top.sim_enc_sda_i = 1; top.sim_vga_scl_i = 1; top.sim_vga_sda_i = 1;
    top.sim_mdio_i = 1; top.eth_int_n = 1; top.eth_rxc = 0; top.eth_txc = 0;
    top.eth_gtx_clk_in = 0; top.eth_rxd = 0; top.eth_rxdv = 0; top.eth_rxer = 0;
    top.eth_col = 0; top.eth_crs = 0;
    top.eval();

    bool seen_boot_done = false, eth_rst_dropped = false;
    bool seen_slotd_open = false, native_hwcfg_fpu = false;
    uint32_t dafb_vram_writes = 0;
    uint16_t max_tc = 0, first_hwcfg_fpu_val = 0;
    uint8_t prev_pix = 0;
    uint64_t done_cyc = 0;

    for (uint64_t cyc = 0; cyc < max_cycles; cyc++) {
        if (cyc == 10) top.rst_n = 1;
        top.ddr2_init_done = (cyc >= 25) ? 1 : 0;

        uint8_t next_rvalid = 0, next_ready = top.ddr2_init_done ? 1 : 0;
        uint32_t next_rdata = 0;

        if (!mem_busy) {
            if (top.ddr2_init_done && top.mem_req && top.mem_ready) {
                mem_busy = true; mem_we = (top.mem_we != 0); mem_burst = (top.mem_burst != 0);
                mem_waddr = top.mem_addr;
                mem_wdata[0] = top.mem_wdata;  mem_wdata[1] = top.mem_wdata1;
                mem_wdata[2] = top.mem_wdata2; mem_wdata[3] = top.mem_wdata3;
                mem_wstrb[0] = top.mem_wstrb;  mem_wstrb[1] = top.mem_wstrb1;
                mem_wstrb[2] = top.mem_wstrb2; mem_wstrb[3] = top.mem_wstrb3;
                wait_cycles = (top.ddr2_rd_tap == 4u) ? 0 : (mem_we ? 1 : 2);
                burst_idx = 0; next_ready = 0;
            }
        } else {
            next_ready = 0;
            if (wait_cycles > 0) wait_cycles--;
            else if (mem_we) {
                uint32_t beats = mem_burst ? 4u : 1u;
                for (uint32_t b = 0; b < beats; b++) {
                    uint32_t widx = mem_burst ? ((mem_waddr & ~3u) | b) : mem_waddr;
                    uint32_t baddr = widx << 2;
                    if (baddr >= 0x04A00000u && baddr < 0x04E00000u) dafb_vram_writes++;
                    uint32_t nxt = ddr2[widx % kDdr2Words];
                    if (mem_wstrb[b] & 0x1) nxt = (nxt & 0xFFFFFF00u) | (mem_wdata[b] & 0x000000FFu);
                    if (mem_wstrb[b] & 0x2) nxt = (nxt & 0xFFFF00FFu) | (mem_wdata[b] & 0x0000FF00u);
                    if (mem_wstrb[b] & 0x4) nxt = (nxt & 0xFF00FFFFu) | (mem_wdata[b] & 0x00FF0000u);
                    if (mem_wstrb[b] & 0x8) nxt = (nxt & 0x00FFFFFFu) | (mem_wdata[b] & 0xFF000000u);
                    ddr2[widx % kDdr2Words] = nxt;
                }
                mem_busy = false; next_ready = 1;
            } else {
                uint32_t ridx = mem_burst ? ((mem_waddr & ~3u) | ((mem_waddr + static_cast<uint32_t>(burst_idx)) & 3u)) : mem_waddr;
                uint32_t val = ddr2[ridx % kDdr2Words];
                if (top.ddr2_rd_tap < 2 || top.ddr2_rd_tap > 6) val ^= 0xA5A5A5A5u;
                next_rvalid = 1; next_rdata = val;
                if (!mem_burst || burst_idx == 3) { mem_busy = false; next_ready = 1; }
                else burst_idx++;
            }
        }

        uint8_t pre_ulpi_rst = top.ulpi_rst_n, pre_ulpi_stp = top.ulpi_stp, pre_ulpi_txd = top.sim_ulpi_data_o;
        uint8_t cur_pix = (cyc & 1ULL) ? 0 : 1;

        top.clk_50 = 1; top.pix_clk = cur_pix;
        top.pix_clk_90 = ((cyc >> 1) & 1ULL) ? 1 : 0;
        top.ulpi_clk = 1;
        top.eth_rxc = cur_pix; top.eth_txc = cur_pix; top.eth_gtx_clk_in = cur_pix;
        top.spi_miso = flash.step(top.spi_cs_n, top.spi_clk, top.spi_mosi);
        top.eval();

        if (!top.eth_rst_n && cyc > 10) eth_rst_dropped = true;
        if (top.dbg_tc_040 > max_tc) max_tc = top.dbg_tc_040;
        if (top.dbg_sys_scratch == 0x504D444Fu) seen_slotd_open = true;

        if (seen_boot_done && !seen_slotd_open && !native_hwcfg_fpu) {
            uint16_t hwcfg = static_cast<uint16_t>(ddr2[0x0B20u >> 2] & 0xFFFFu);
            if (hwcfg & 0x1000u) {
                native_hwcfg_fpu = true;
                first_hwcfg_fpu_val = hwcfg;
                std::printf("\n[M5d-FPU] HwCfgFlags=0x%04X (bit 12 set NATIVELY by quadra800.rom!) at cyc=%llu fpu_ops=%u\n",
                            hwcfg, static_cast<unsigned long long>(cyc), top.dbg_fpu_ops);
                std::fflush(stdout);
            }
        }

        ulpi.step(pre_ulpi_rst, pre_ulpi_stp, pre_ulpi_txd);
        uart.step(top.uart_txd);
        top.sim_mdio_i = mdio.step(top.eth_mdc, top.sim_mdio_o, top.sim_mdio_oe);

        if (cyc > 12 && !prev_pix && cur_pix)
            cap.step(top.dbg_vid_de, top.dbg_vid_vsync, top.dbg_vid_r, top.dbg_vid_g, top.dbg_vid_b);
        prev_pix = cur_pix;

        top.clk_50 = 0; top.ulpi_clk = 0;
        top.mem_rvalid = next_rvalid; top.mem_rdata = next_rdata; top.mem_ready = next_ready;
        top.ulpi_dir = ulpi.ulpi_dir; top.ulpi_nxt = ulpi.ulpi_nxt; top.sim_ulpi_data_i = ulpi.ulpi_data_o;
        top.eval();

        if (!seen_boot_done && top.dbg_boot_done) seen_boot_done = true;

        if ((cyc & 0xFFFFFFULL) == 0 && cyc > 0) {
            uint16_t tdbra = static_cast<uint16_t>(ddr2[0x0D00u >> 2] >> 16);
            std::printf("\n[M5d] cyc=%lluM pc=%08X tdbra=0x%04X fpu_ops=%u traps=%u fsave=%u walks=%u flt=%u dafb_wr=%u f=%u\n",
                        static_cast<unsigned long long>(cyc / 1000000ULL),
                        top.dbg_pc, tdbra, top.dbg_fpu_ops, top.dbg_fpu_traps, top.dbg_fpu_fsave,
                        top.dbg_mmu_walks, top.dbg_mmu_faults, dafb_vram_writes, cap.frames);
            std::fflush(stdout);
        }

        done_cyc = cyc;
        if (seen_boot_done && native_hwcfg_fpu && (max_tc & 0x8000u) &&
            top.dbg_fpu_ops > 0 && top.dbg_mmu_walks > 0 &&
            dafb_vram_writes >= 164000 && top.dbg_dafb_depth == 3 &&
            cap.frames >= 4 && cyc > 165000000ULL) {
            std::printf("\n[M5d] Happy Mac + Native HW FPU + HW MMU satisfied early at cyc=%llu!\n",
                        static_cast<unsigned long long>(cyc));
            break;
        }
    }

    if (cap.frames > 0) write_ppm(ppm_path, cap.saved);
    uint32_t nz = cap.nonzero_pixels();
    uint16_t final_hwcfg = static_cast<uint16_t>(ddr2[0x0B20u >> 2] & 0xFFFFu);

    std::printf(
        "\n=== M5d CPU_CORE=1 (50 MHz) HW_MMU=1 HW_FPU=1 SUMMARY ===\n"
        "cyc=%llu boot_done=%d native_hwcfg_fpu=%d (first=0x%04X final=0x%04X)\n"
        "fpu_ops=%u fpu_traps=%u fpu_fsave=%u\n"
        "max_TC=0x%04X cur_TC=0x%04X mmu_walks=%u mmu_atc_hits=%u mmu_faults=%u\n"
        "dafb_wr=%u frames=%u depth=%u nz_px=%u black_errs=%u eth_rst_dropped=%d\n",
        static_cast<unsigned long long>(done_cyc),
        seen_boot_done, native_hwcfg_fpu, first_hwcfg_fpu_val, final_hwcfg,
        top.dbg_fpu_ops, top.dbg_fpu_traps, top.dbg_fpu_fsave,
        max_tc, top.dbg_tc_040, top.dbg_mmu_walks, top.dbg_mmu_atc_hits, top.dbg_mmu_faults,
        dafb_vram_writes, cap.frames, top.dbg_dafb_depth, nz, cap.black_errs, eth_rst_dropped);

    // Note: native 32-bit m68040_core issues 1 DDR2 beat per longword (~164K writes),
    // half the beat count of 16-bit TG68K (~328K writes) for the exact same desktop fill.
    bool pass = seen_boot_done && native_hwcfg_fpu && (max_tc & 0x8000u) &&
                (top.dbg_fpu_ops > 0) && (top.dbg_mmu_walks > 0) &&
                (top.dbg_mmu_faults == 0) && (dafb_vram_writes >= 160000) &&
                (top.dbg_dafb_depth == 3) && (cap.frames >= 2) &&
                (cap.black_errs == 0) && !eth_rst_dropped;

    if (!pass) {
        std::fprintf(stderr, "FAIL: M5d assertions failed.\n");
        return 1;
    }
    std::printf("PASS: M5d full-SoC clean-room m68040_core (50 MHz) boot!\n");
    return 0;
}
