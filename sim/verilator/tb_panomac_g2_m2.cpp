// SPDX-License-Identifier: GPL-3.0-or-later
// Verilator Quadra 800 M2 Verification Testbench for PanoMac G2
// Boots the unpatched 1 MB Quadra 800 ROM (0xF1ACAD13) + Slot $C .PanoQD Decl ROM,
// verifies CPUFlag=4, BoxFlag=0x18, MemTop=64MB, SYS_SCRATCH='PMC1', DAFB VBL IRQs
// via VIA2, bit-exact DVI0==DVI1 mirroring, solid black outside DE, and captures
// a live 640x480 RGB frame to PPM.

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <set>
#include <string>
#include <vector>

#include "Vpanomac_g2_sim_top.h"
#include "verilated.h"

namespace {

constexpr size_t kDdr2Words = (128u * 1024u * 1024u) / 4u;
constexpr size_t kSpiBytes = 2u * 1024u * 1024u;
constexpr uint32_t kUartBitTicks = 434u; // 50 MHz / 115200 baud
constexpr uint32_t kFrameW = 640u;
constexpr uint32_t kFrameH = 480u;

struct SpiFlashModel {
    std::vector<uint8_t> mem;
    uint8_t prev_cs_n = 1;
    uint8_t prev_clk = 0;
    uint32_t bit_pos = 0;
    uint8_t cmd = 0;
    uint32_t addr = 0;
    uint8_t tx_byte = 0xFF;

    explicit SpiFlashModel(const char *path) : mem(kSpiBytes, 0xFF) {
        std::ifstream ifs(path, std::ios::binary);
        if (!ifs) {
            std::fprintf(stderr, "ERROR: cannot open SPI flash image %s\n", path);
            std::exit(2);
        }
        ifs.read(reinterpret_cast<char *>(mem.data()), static_cast<std::streamsize>(mem.size()));
    }

    uint8_t step(uint8_t cs_n, uint8_t sclk, uint8_t mosi) {
        if (cs_n) {
            prev_cs_n = 1;
            prev_clk = sclk;
            bit_pos = 0;
            cmd = 0;
            addr = 0;
            tx_byte = 0xFF;
            return 1;
        }
        if (prev_cs_n && !cs_n) {
            bit_pos = 0;
            cmd = 0;
            addr = 0;
            tx_byte = 0xFF;
        }
        if (!prev_clk && sclk) {
            if (bit_pos < 8) {
                cmd = static_cast<uint8_t>((cmd << 1) | (mosi & 1u));
            } else if (bit_pos < 32) {
                addr = ((addr << 1) | (mosi & 1u)) & 0x00FFFFFFu;
            }
            bit_pos++;
        } else if (prev_clk && !sclk) {
            if (bit_pos >= 32 && (bit_pos % 8u) == 0u && cmd == 0x03) {
                tx_byte = mem[addr % kSpiBytes];
                addr = (addr + 1u) & 0x00FFFFFFu;
            } else {
                tx_byte = static_cast<uint8_t>((tx_byte << 1) | 1u);
            }
        }
        prev_cs_n = cs_n;
        prev_clk = sclk;
        return (bit_pos >= 32 && cmd == 0x03) ? ((tx_byte >> 7) & 1u) : 1u;
    }
};

struct UartRx {
    enum State { IDLE, START_WAIT, DATA_BITS, STOP_BIT };
    State st = IDLE;
    uint32_t cnt = 0;
    uint8_t bit_idx = 0;
    uint8_t shift = 0;
    std::string log;

    void step(uint8_t txd) {
        switch (st) {
            case IDLE:
                if (txd == 0) {
                    st = START_WAIT;
                    cnt = kUartBitTicks + (kUartBitTicks / 2u);
                    bit_idx = 0;
                    shift = 0;
                }
                break;
            case START_WAIT:
                if (--cnt == 0) {
                    shift |= static_cast<uint8_t>((txd & 1u) << bit_idx);
                    bit_idx++;
                    cnt = kUartBitTicks;
                    st = DATA_BITS;
                }
                break;
            case DATA_BITS:
                if (--cnt == 0) {
                    shift |= static_cast<uint8_t>((txd & 1u) << bit_idx);
                    if (++bit_idx == 8) st = STOP_BIT;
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

struct BusRec {
    uint64_t cyc;
    uint32_t addr;
    uint16_t wdata;
    uint8_t st;
    uint8_t nwr;
    uint8_t berr;
};

struct FrameStats {
    uint32_t active_pixels = 0;
    size_t distinct_colors = 0;
    uint32_t non_white = 0;
    uint32_t min_x = kFrameW, max_x = 0, min_y = kFrameH, max_y = 0;
    uint32_t center_non_stipple = 0;
    uint32_t border_stipple_err = 0;
};

static uint32_t read_be32(const std::vector<uint32_t> &mem, uint32_t addr) {
    uint32_t idx = (addr >> 2) % kDdr2Words;
    if ((addr & 3u) == 0u) return mem[idx];
    uint32_t hi = mem[idx];
    uint32_t lo = mem[(idx + 1u) % kDdr2Words];
    uint32_t sh = (addr & 3u) * 8u;
    return (hi << sh) | (lo >> (32u - sh));
}

static uint8_t read_be8(const std::vector<uint32_t> &mem, uint32_t addr) {
    uint32_t w = mem[(addr >> 2) % kDdr2Words];
    return static_cast<uint8_t>(w >> (24u - (addr & 3u) * 8u));
}

static FrameStats analyze_frame(const std::vector<uint8_t> &fb) {
    FrameStats s;
    std::set<uint32_t> colors;
    uint32_t m0 = 0, m1 = 0, bm0 = 0, bm1 = 0;
    for (uint32_t y = 0; y < kFrameH; y++) {
        for (uint32_t x = 0; x < kFrameW; x++) {
            size_t o = (static_cast<size_t>(y) * kFrameW + x) * 3u;
            uint8_t r = fb[o], g = fb[o + 1], b = fb[o + 2];
            uint32_t rgb = (static_cast<uint32_t>(r) << 16) |
                           (static_cast<uint32_t>(g) << 8) | b;
            colors.insert(rgb);
            s.active_pixels++;
            if (rgb != 0xFFFFFFu) {
                s.non_white++;
                if (x < s.min_x) s.min_x = x;
                if (x > s.max_x) s.max_x = x;
                if (y < s.min_y) s.min_y = y;
                if (y > s.max_y) s.max_y = y;
            }
            if (x >= 64 && x < 128 && y >= 64 && y < 128) {
                bool is_black = (rgb == 0x000000u);
                if (is_black != (((x + y) & 1u) != 0u)) bm0++;
                if (is_black != (((x + y + 1u) & 1u) != 0u)) bm1++;
            }
            if (x >= 280 && x < 360 && y >= 200 && y < 280) {
                bool is_black = (rgb == 0x000000u);
                if (is_black != (((x + y) & 1u) != 0u)) m0++;
                if (is_black != (((x + y + 1u) & 1u) != 0u)) m1++;
            }
        }
    }
    s.border_stipple_err = std::min(bm0, bm1);
    s.center_non_stipple = std::min(m0, m1);
    s.distinct_colors = colors.size();
    return s;
}

static bool write_ppm(const char *path, const std::vector<uint8_t> &fb) {
    std::ofstream ofs(path, std::ios::binary);
    if (!ofs) return false;
    ofs << "P6\n" << kFrameW << " " << kFrameH << "\n255\n";
    ofs.write(reinterpret_cast<const char *>(fb.data()), static_cast<std::streamsize>(fb.size()));
    return ofs.good();
}

} // namespace

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    const char *flash_path = (argc > 1) ? argv[1] : "build/q800_sim_flash_m2.bin";
    const char *ppm_path   = (argc > 2) ? argv[2] : "build/m2_g2_640x480.ppm";
    uint64_t max_cycles    = (argc > 3) ? std::strtoull(argv[3], nullptr, 0) : 300000000ULL;

    Vpanomac_g2_sim_top top;
    SpiFlashModel flash(flash_path);
    UartRx uart;
    std::vector<uint32_t> ddr2(kDdr2Words, 0);
    std::vector<uint8_t> cur_fb(kFrameW * kFrameH * 3u, 0);
    std::vector<uint8_t> saved_fb(kFrameW * kFrameH * 3u, 0);

    bool mem_busy = false;
    bool mem_we = false;
    bool mem_burst = false;
    uint32_t mem_waddr = 0;
    uint32_t mem_wdata[4] = {0, 0, 0, 0};
    uint8_t mem_wstrb[4] = {0, 0, 0, 0};
    int wait_cycles = 0;
    int burst_idx = 0;

    top.clk_50 = 0;
    top.pix_clk = 0;
    top.pix_clk_90 = 0;
    top.mon_sense_mode = 0; // Apple 13" 640x480
    top.rst_n = 0;
    top.ddr2_init_done = 0;
    top.mem_rdata = 0;
    top.mem_rvalid = 0;
    top.mem_ready = 0;
    top.button = 0;
    top.uart_rxd = 1;
    top.spi_miso = 1;
    top.ulpi_clk = 0;
    top.ulpi_dir = 0;
    top.ulpi_nxt = 0;
    top.sim_ulpi_data_i = 0;
    top.audio_mclk_in = 0;
    top.sim_audio_scl_i = 1;
    top.sim_audio_sda_i = 1;
    top.sim_enc_scl_i = 1;
    top.sim_enc_sda_i = 1;
    top.sim_vga_scl_i = 1;
    top.sim_vga_sda_i = 1;
    top.sim_mdio_i = 1;
    top.eth_int_n = 1;
    top.eth_rxc = 0;
    top.eth_txc = 0;
    top.eth_gtx_clk_in = 0;
    top.eth_rxd = 0;
    top.eth_rxdv = 0;
    top.eth_rxer = 0;
    top.eth_col = 0;
    top.eth_crs = 0;
    top.eval();

    bool seen_boot_done = false;
    bool seen_rom_entry = false;
    bool seen_startinit = false;
    bool seen_cpuflag = false;
    bool seen_boxflag = false;
    bool seen_memtop = false;
    bool seen_rombase = false;
    bool seen_ticks = false;
    bool seen_slotc_probe = false;
    bool seen_pmc1 = false;
    bool eth_rst_dropped = false;

    uint32_t via1_edges = 0, via2_edges = 0;
    uint8_t prev_v1 = 0, prev_v2 = 0, prev_berr = 0;
    uint32_t berr_cnt = 0;
    uint32_t dafb_log_cnt = 0;
    uint32_t via2_log_cnt = 0;
    uint32_t zero_pc_streak = 0;
    bool hit_wild_pc = false;
    uint32_t mirror_errs = 0;
    uint32_t black_errs = 0;
    uint32_t last_ticks = 0;
    uint32_t prev_fetch_addr = 0;
    uint32_t last_data_addr = 0;
    uint32_t last_progress_pc = 0;
    uint32_t last_progress_data = 0;
    uint32_t last_progress_ticks = 0;
    uint64_t last_progress_cyc = 0;
    uint64_t rom_entry_cyc = 0;
    uint32_t last_dafb_key = 0xFFFFFFFFu;

    uint8_t prev_vs = 1, prev_de = 0, prev_pix = 0;
    uint32_t cap_x = 0, cap_y = 0;
    uint32_t frames_done = 0;
    bool milestones_hit = false;
    uint32_t milestones_frame = 0;
    FrameStats saved_stats;

    std::vector<uint8_t> slot_order;
    std::set<uint8_t> slot_seen;
    std::set<uint32_t> berr_seen;
    BusRec ring[128] = {};
    size_t ring_idx = 0;

    auto check_video_outputs = [&](bool on_pix_rise) {
        if (top.dvi0_hsync != top.dvi1_hsync ||
            top.dvi0_vsync != top.dvi1_vsync ||
            top.dvi0_de != top.dvi1_de ||
            top.dvi0_data != top.dvi1_data) {
            mirror_errs++;
        }
        if (on_pix_rise) {
            if (!top.dbg_vid_de && (top.dbg_vid_r != 0 || top.dbg_vid_g != 0 || top.dbg_vid_b != 0)) {
                black_errs++;
            }
            if (prev_vs && !top.dbg_vid_vsync) {
                cap_x = 0;
                cap_y = 0;
            }
            if (top.dbg_vid_de) {
                if (cap_x < kFrameW && cap_y < kFrameH) {
                    size_t o = (static_cast<size_t>(cap_y) * kFrameW + cap_x) * 3u;
                    cur_fb[o]     = top.dbg_vid_r;
                    cur_fb[o + 1] = top.dbg_vid_g;
                    cur_fb[o + 2] = top.dbg_vid_b;
                }
                cap_x++;
            } else if (prev_de) {
                cap_x = 0;
                cap_y++;
                if (cap_y == kFrameH) {
                    saved_fb = cur_fb;
                    saved_stats = analyze_frame(saved_fb);
                    frames_done++;
                    if (milestones_hit) {
                        std::printf("[M2] Captured frame #%u (depth=%u, distinct=%zu, non_white=%u, border_err=%u, center_non_stipple=%u)\n",
                                    frames_done, top.dbg_dafb_depth, saved_stats.distinct_colors,
                                    saved_stats.non_white, saved_stats.border_stipple_err,
                                    saved_stats.center_non_stipple);
                        std::fflush(stdout);
                    }
                }
            }
            prev_vs = top.dbg_vid_vsync;
            prev_de = top.dbg_vid_de;
        }
    };

    for (uint64_t cyc = 0; cyc < max_cycles; cyc++) {
        if (cyc == 10) top.rst_n = 1;
        top.ddr2_init_done = (cyc >= 25) ? 1 : 0;

        uint8_t next_rvalid = 0;
        uint32_t next_rdata = 0;
        uint8_t next_ready = top.ddr2_init_done ? 1 : 0;

        if (!mem_busy) {
            if (top.ddr2_init_done && top.mem_req && top.mem_ready) {
                mem_busy = true;
                mem_we = (top.mem_we != 0);
                mem_burst = (top.mem_burst != 0);
                mem_waddr = top.mem_addr;
                mem_wdata[0] = top.mem_wdata;
                mem_wdata[1] = top.mem_wdata1;
                mem_wdata[2] = top.mem_wdata2;
                mem_wdata[3] = top.mem_wdata3;
                mem_wstrb[0] = top.mem_wstrb;
                mem_wstrb[1] = top.mem_wstrb1;
                mem_wstrb[2] = top.mem_wstrb2;
                mem_wstrb[3] = top.mem_wstrb3;
                wait_cycles = (top.ddr2_rd_tap == 4u) ? 0 : (mem_we ? 1 : 2);
                burst_idx = 0;
                next_ready = 0;
            }
        } else {
            next_ready = 0;
            if (wait_cycles > 0) {
                wait_cycles--;
            } else if (mem_we) {
                uint32_t beats = mem_burst ? 4u : 1u;
                for (uint32_t b = 0; b < beats; b++) {
                    uint32_t widx = mem_burst ? ((mem_waddr & ~3u) | b) : mem_waddr;
                    uint32_t cur = ddr2[widx % kDdr2Words];
                    uint32_t nxt = cur;
                    if (mem_wstrb[b] & 0x1) nxt = (nxt & 0xFFFFFF00u) | (mem_wdata[b] & 0x000000FFu);
                    if (mem_wstrb[b] & 0x2) nxt = (nxt & 0xFFFF00FFu) | (mem_wdata[b] & 0x0000FF00u);
                    if (mem_wstrb[b] & 0x4) nxt = (nxt & 0xFF00FFFFu) | (mem_wdata[b] & 0x00FF0000u);
                    if (mem_wstrb[b] & 0x8) nxt = (nxt & 0x00FFFFFFu) | (mem_wdata[b] & 0xFF000000u);
                    ddr2[widx % kDdr2Words] = nxt;
                }
                mem_busy = false;
                next_ready = 1;
            } else {
                uint32_t ridx = mem_burst ? ((mem_waddr & ~3u) | ((mem_waddr + static_cast<uint32_t>(burst_idx)) & 3u))
                                          : mem_waddr;
                uint32_t val = ddr2[ridx % kDdr2Words];
                if (top.ddr2_rd_tap < 2 || top.ddr2_rd_tap > 6) val ^= 0xA5A5A5A5u;
                next_rvalid = 1;
                next_rdata = val;
                if (!mem_burst || burst_idx == 3) {
                    mem_busy = false;
                    next_ready = 1;
                } else {
                    burst_idx++;
                }
            }
        }

        uint8_t cur_pix = (cyc & 1ULL) ? 0 : 1;
        top.clk_50 = 1;
        top.pix_clk = cur_pix;
        top.pix_clk_90 = ((cyc >> 1) & 1ULL) ? 1 : 0;
        top.spi_miso = flash.step(top.spi_cs_n, top.spi_clk, top.spi_mosi);
        top.eval();

        if (cyc > 12) {
            bool on_rise = (!prev_pix && cur_pix);
            check_video_outputs(on_rise);
        }
        prev_pix = cur_pix;

        if (!top.eth_rst_n && cyc > 10) eth_rst_dropped = true;
        uart.step(top.uart_txd);

        uint32_t addr = top.dbg_addr;
        uint8_t st = top.dbg_busstate;
        if (st != 1u) {
            if (st != 0u || addr != prev_fetch_addr) {
                ring[ring_idx % 128] = {cyc, addr, top.dbg_cpu_wdata, st, top.dbg_cpu_nwr, top.dbg_berr};
                ring_idx++;
                if (st == 0u) prev_fetch_addr = addr;
                else          last_data_addr = addr;
            }
            if (seen_rom_entry && st == 0u) {
                bool is_ram_pc = (addr >= 0x00100000u && addr < 0x00800000u) ||
                                 (addr >= 0x00800000u && addr < 0x04000000u && read_be8(ddr2, 0x0CB2u) != 0u);
                if (is_ram_pc && read_be32(ddr2, addr) == 0u) {
                    if (++zero_pc_streak == 8u) {
                        std::printf("[M2] WILD PC in zeroed RAM at 0x%08X (cyc=%llu)\n",
                                    addr, static_cast<unsigned long long>(cyc));
                        std::fflush(stdout);
                        hit_wild_pc = true;
                        break;
                    }
                } else {
                    zero_pc_streak = 0u;
                }
            }
            if (seen_rom_entry && !top.dbg_cpu_nwr && addr >= 0x50F02000u && addr < 0x50F04000u && via2_log_cnt < 32u) {
                via2_log_cnt++;
                std::printf("[M2] VIA2 WR 0x%08X w=0x%04X (cyc=%llu)\n",
                            addr, top.dbg_cpu_wdata, static_cast<unsigned long long>(cyc));
                std::fflush(stdout);
            }
            if (seen_rom_entry && !top.dbg_cpu_nwr && addr >= 0xF9800000u && addr < 0xF9801000u && dafb_log_cnt < 256) {
                uint32_t off = addr & 0xFFCu;
                if (off <= 0x24u || off == 0x104u || off == 0x10Cu || off == 0x200u || off == 0x220u) {
                    uint32_t key = (addr & 0xFFFu) | (static_cast<uint32_t>(top.dbg_cpu_wdata) << 16);
                    if (key != last_dafb_key) {
                        last_dafb_key = key;
                        dafb_log_cnt++;
                        std::printf("[M2] DAFB WR 0x%08X w=0x%04X (cyc=%llu)\n",
                                    addr, top.dbg_cpu_wdata,
                                    static_cast<unsigned long long>(cyc));
                        std::fflush(stdout);
                    }
                }
            }
        }

        if (top.dbg_berr && !prev_berr) {
            berr_cnt++;
            if (berr_seen.size() < 32u && berr_seen.insert(addr).second) {
                std::printf("[M2] BERR #%u at 0x%08X (cyc=%llu)\n",
                            berr_cnt, addr, static_cast<unsigned long long>(cyc));
                std::fflush(stdout);
            }
        }
        prev_berr = top.dbg_berr;
        if (top.dbg_via1_irq && !prev_v1) via1_edges++;
        if (top.dbg_via2_irq && !prev_v2) via2_edges++;
        prev_v1 = top.dbg_via1_irq;
        prev_v2 = top.dbg_via2_irq;

        if (!seen_boot_done && top.dbg_boot_done) {
            seen_boot_done = true;
            std::printf("[M2] Boot complete: rom_wp=1, boot_ovl=0, scratch=0x%08X (cyc=%llu)\n",
                        top.dbg_sys_scratch, static_cast<unsigned long long>(cyc));
            std::fflush(stdout);
        }
        if (!seen_pmc1 && top.dbg_sys_scratch == 0x504D4331u) {
            seen_pmc1 = true;
            std::printf("[M2] SYS_SCRATCH == 'PMC1' (Slot $C .PanoQD PrimaryInit ran!) at cyc=%llu\n",
                        static_cast<unsigned long long>(cyc));
            std::fflush(stdout);
        }
        if (seen_boot_done && !seen_rom_entry && st == 0u && addr >= 0x40800028u && addr <= 0x40800040u) {
            seen_rom_entry = true;
            rom_entry_cyc = cyc;
            std::printf("[M2] Entered Quadra 800 ROM at 0x%08X (cyc=%llu)\n",
                        addr, static_cast<unsigned long long>(cyc));
            std::fflush(stdout);
        }
        if (seen_rom_entry && st != 1u) {
            if (!seen_startinit && st == 0u && addr >= 0x40800164u && addr <= 0x40800180u) {
                seen_startinit = true;
                std::printf("[M2] Entered StartInit at 0x%08X (cyc=%llu)\n",
                            addr, static_cast<unsigned long long>(cyc));
                std::fflush(stdout);
            }
            if (top.dbg_slot_probe) {
                uint8_t slot = (addr >= 0xF0000000u)
                                   ? static_cast<uint8_t>((addr >> 24) & 0x0Fu)
                                   : static_cast<uint8_t>((addr >> 20) & 0x0Fu);
                if (slot_seen.insert(slot).second) {
                    slot_order.push_back(slot);
                    std::printf("[M2] NuBus slot $%X first probed at 0x%08X (cyc=%llu)\n",
                                slot, addr, static_cast<unsigned long long>(cyc));
                    std::fflush(stdout);
                }
                if (slot == 0x0Cu && !seen_slotc_probe) {
                    seen_slotc_probe = true;
                    std::printf("[M2] Slot $C probed at 0x%08X (cyc=%llu)\n",
                                addr, static_cast<unsigned long long>(cyc));
                    std::fflush(stdout);
                }
            }
        }

        if (cyc > 0 && (cyc % 5000000ULL) == 0ULL) {
            std::printf("[M2] Heartbeat cyc=%lluM pc=0x%08X frames=%u v1=%u v2=%u scratch=0x%08X\n",
                        static_cast<unsigned long long>(cyc / 1000000ULL), prev_fetch_addr,
                        frames_done, via1_edges, via2_edges, top.dbg_sys_scratch);
            std::fflush(stdout);
        }

        if (seen_rom_entry && (cyc & 0x3FFFFULL) == 0ULL) {
            if (seen_startinit) {
                uint8_t cpuflag = read_be8(ddr2, 0x012Fu);
                uint8_t boxflag = read_be8(ddr2, 0x0CB3u);
                uint32_t memtop = read_be32(ddr2, 0x0108u);
                uint32_t rombase = read_be32(ddr2, 0x02AEu);
                uint32_t ticks = read_be32(ddr2, 0x016Au);
                if (!seen_cpuflag && cpuflag != 0) {
                    seen_cpuflag = true;
                    std::printf("[M2] CPUFlag=%u at cyc=%llu\n", cpuflag, static_cast<unsigned long long>(cyc));
                }
                if (!seen_boxflag && boxflag != 0) {
                    seen_boxflag = true;
                    std::printf("[M2] BoxFlag=0x%02X at cyc=%llu\n", boxflag, static_cast<unsigned long long>(cyc));
                }
                if (!seen_memtop && memtop != 0) {
                    seen_memtop = true;
                    std::printf("[M2] MemTop=0x%08X at cyc=%llu\n", memtop, static_cast<unsigned long long>(cyc));
                }
                if (!seen_rombase && rombase != 0) {
                    seen_rombase = true;
                    std::printf("[M2] RomBase=0x%08X at cyc=%llu\n", rombase, static_cast<unsigned long long>(cyc));
                }
                if (!seen_ticks && ticks >= 2u && ticks != last_ticks) {
                    seen_ticks = true;
                    std::printf("[M2] Ticks=%u at cyc=%llu (V1=%u V2=%u)\n",
                                ticks, static_cast<unsigned long long>(cyc), via1_edges, via2_edges);
                }
                last_ticks = ticks;

                if (!milestones_hit && seen_boot_done && cpuflag == 4u && boxflag == 0x18u &&
                    memtop == 0x04000000u && seen_pmc1 && via2_edges > 0u && ticks >= 2u) {
                    milestones_hit = true;
                    milestones_frame = frames_done;
                    std::printf("[M2] Milestones hit at cyc=%llu (frames=%u); waiting for frame capture...\n",
                                static_cast<unsigned long long>(cyc), frames_done);
                    std::fflush(stdout);
                }
            }

            if (milestones_hit) {
                if (frames_done >= milestones_frame + 1u &&
                    saved_stats.distinct_colors >= 2u &&
                    saved_stats.border_stipple_err == 0u &&
                    saved_stats.center_non_stipple >= 150u &&
                    saved_stats.center_non_stipple <= 2500u) {
                    break;
                }
                if (frames_done >= milestones_frame + 35u) {
                    break;
                }
            }

            if (seen_rom_entry && (cyc - rom_entry_cyc) > 1000000ULL) {
                uint32_t cur_ticks = read_be32(ddr2, 0x016Au);
                if ((prev_fetch_addr & ~0xFFu) != (last_progress_pc & ~0xFFu) ||
                    (last_data_addr & ~0xFFFu) != (last_progress_data & ~0xFFFu)) {
                    last_progress_pc = prev_fetch_addr;
                    last_progress_data = last_data_addr;
                    last_progress_ticks = cur_ticks;
                    last_progress_cyc = cyc;
                } else {
                    uint64_t stall_limit = (cur_ticks != last_progress_ticks) ? 80000000ULL : 20000000ULL;
                    if ((cyc - last_progress_cyc) >= stall_limit && !milestones_hit) {
                        std::printf("[M2] STALL detected near PC=0x%08X data=0x%08X (cyc=%llu, Ticks=%u, V1=%u, V2=%u, scratch=0x%08X)\n",
                                    prev_fetch_addr, last_data_addr, static_cast<unsigned long long>(cyc),
                                    cur_ticks, via1_edges, via2_edges, top.dbg_sys_scratch);
                        std::fflush(stdout);
                        break;
                    }
                }
            }
        }

        top.mem_rvalid = next_rvalid;
        top.mem_rdata = next_rdata;
        top.mem_ready = next_ready;

        top.clk_50 = 0;
        top.pix_clk_90 = (cyc & 1ULL) ? 0 : 1;
        top.eval();
    }

    if (frames_done > 0) {
        if (!write_ppm(ppm_path, saved_fb)) {
            std::fprintf(stderr, "ERROR: failed to write %s\n", ppm_path);
            return 2;
        }
    }

    uint8_t final_cpuflag = read_be8(ddr2, 0x012Fu);
    uint8_t final_boxflag = read_be8(ddr2, 0x0CB3u);
    uint32_t final_memtop = read_be32(ddr2, 0x0108u);
    uint32_t final_rombase = read_be32(ddr2, 0x02AEu);
    uint32_t final_ticks = read_be32(ddr2, 0x016Au);
    bool slotc_uart_ok = (uart.log.find("SLOTC OK") != std::string::npos);

    std::printf("\n=== PanoMac G2 M2 Summary ===\n");
    std::printf("  boot_done=%d slotc_uart_ok=%d slotc_probe=%d scratch=0x%08X\n",
                seen_boot_done, slotc_uart_ok, seen_slotc_probe, top.dbg_sys_scratch);
    std::printf("  CPUFlag=%u BoxFlag=0x%02X MemTop=0x%08X RomBase=0x%08X Ticks=%u\n",
                final_cpuflag, final_boxflag, final_memtop, final_rombase, final_ticks);
    std::printf("  V1_irqs=%u V2_irqs=%u BERR=%u eth_rst_dropped=%d\n",
                via1_edges, via2_edges, berr_cnt, eth_rst_dropped);
    std::printf("  Slot scan order:");
    for (uint8_t s : slot_order) std::printf(" $%X", s);
    std::printf("\n  DAFB depth=%u frames=%u mirror_errs=%u black_errs=%u\n",
                top.dbg_dafb_depth, frames_done, mirror_errs, black_errs);
    std::printf("  Frame stats: active=%u distinct=%zu non_white=%u bbox=(%u,%u)-(%u,%u) border_err=%u center_non_stipple=%u\n",
                saved_stats.active_pixels, saved_stats.distinct_colors, saved_stats.non_white,
                saved_stats.min_x, saved_stats.min_y, saved_stats.max_x, saved_stats.max_y,
                saved_stats.border_stipple_err, saved_stats.center_non_stipple);

    bool ok = !hit_wild_pc && seen_boot_done && !eth_rst_dropped &&
              (final_cpuflag == 4u) && (final_boxflag == 0x18u) &&
              (final_memtop == 0x04000000u) && (top.dbg_sys_scratch == 0x504D4331u) &&
              (via2_edges > 0u) && (final_ticks >= 2u) &&
              (mirror_errs == 0u) && (black_errs == 0u) &&
              (frames_done >= 1u) && (saved_stats.distinct_colors >= 2u) &&
              (saved_stats.border_stipple_err == 0u) && (saved_stats.center_non_stipple >= 150u);

    if (!ok) {
        std::printf("  MMU32Bit(0x0CB2)=0x%02X\n", read_be8(ddr2, 0x0CB2u));
        std::printf("  Vectors: BusErr=0x%08X AddrErr=0x%08X Illegal=0x%08X LineA=0x%08X LineF=0x%08X L1=0x%08X L2=0x%08X\n",
                    read_be32(ddr2, 0x0008u), read_be32(ddr2, 0x000Cu), read_be32(ddr2, 0x0010u),
                    read_be32(ddr2, 0x0028u), read_be32(ddr2, 0x002Cu),
                    read_be32(ddr2, 0x0064u), read_be32(ddr2, 0x0068u));
        std::printf("  Last 128 bus transactions:\n");
        size_t start = (ring_idx > 128) ? (ring_idx - 128) : 0;
        for (size_t i = start; i < ring_idx; i++) {
            const auto &r = ring[i % 128];
            std::printf("    cyc=%llu st=%u nwr=%u a=0x%08X w=0x%04X berr=%u\n",
                        static_cast<unsigned long long>(r.cyc), r.st, r.nwr, r.addr, r.wdata, r.berr);
        }
        std::printf("FAIL: tb_panomac_g2_m2\n");
        return 1;
    }

    std::printf("PASS: tb_panomac_g2_m2 (saved %s)\n", ppm_path);
    return 0;
}
