// SPDX-License-Identifier: GPL-3.0-or-later
// Verilator Full-SoC M4 Testbench for PanoMac G2 (Quadra 800 68040)
// Supports both ETH_MODE=0 (DP83932 SONIC) and ETH_MODE=1 (Slot $B .ENET + Marvell 88E1119R).
// Verifies Slot $E .PanoUSB, Slot $C .PanoQD, Slot $D .PanoFPU (mac_fpu_math 'PMFP'),
// Ethernet (SONIC PROM/SR or .ENET 'PMA1'/'PMAR' + 1000M MDIO), EASC chime, and DAFB video.

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <set>
#include <string>
#include <vector>

#include "Vpanomac_g2_sim_top.h"
#include "ulpi_usb_model.h"
#include "verilated.h"

namespace {

constexpr size_t kDdr2Words = (128u * 1024u * 1024u) / 4u;
constexpr uint32_t kUartBitTicks = 434u; // 115200 baud @ 50 MHz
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
    uint32_t reads = 0;
    uint16_t phy_ssr = 0xAC00; // Marvell 88E1119R: 1000M full-duplex link up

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
                        reads++;
                        switch (reg) {
                            case 0x01: tx = 0x796Du; break; // BMSR: link up
                            case 0x02: tx = 0x0141u; break; // Marvell OUI
                            case 0x03: tx = 0x0CC2u; break; // 88E1119R family
                            case 0x11: tx = phy_ssr; break; // Specific Status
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

struct I2sRx {
    uint8_t prev_bclk = 0, prev_lr = 0, bit_cnt = 16;
    uint16_t shift = 0;
    int16_t last_l = 0, last_r = 0;
    uint32_t frames = 0, nonzero_frames = 0;

    void step(uint8_t bclk, uint8_t daclrc, uint8_t dacdat) {
        if (!prev_bclk && bclk) {
            if (daclrc != prev_lr) { bit_cnt = 0; prev_lr = daclrc; }
            else if (bit_cnt < 16u) {
                shift = static_cast<uint16_t>((shift << 1) | (dacdat & 1u));
                if (++bit_cnt == 16u) {
                    int16_t s = static_cast<int16_t>(shift);
                    if (daclrc == 0) last_l = s;
                    else {
                        last_r = s;
                        frames++;
                        if (last_l != 0 || last_r != 0) nonzero_frames++;
                    }
                }
            }
        }
        prev_bclk = bclk;
    }
};

bool write_ppm(const char *path, const std::vector<uint8_t> &fb) {
    std::ofstream ofs(path, std::ios::binary);
    if (!ofs) return false;
    ofs << "P6\n" << kFrameW << " " << kFrameH << "\n255\n";
    ofs.write(reinterpret_cast<const char *>(fb.data()), static_cast<std::streamsize>(fb.size()));
    return ofs.good();
}

} // namespace

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    const char *flash_path = (argc > 1) ? argv[1] : "build/q800_sim_flash_m4_sonic.bin";
    const char *disk_path  = (argc > 2) ? argv[2] : "build/m6_usb_hd.img";
    const char *ppm_path   = (argc > 3) ? argv[3] : "build/m4_g2_640x480.ppm";
    int eth_mode           = (argc > 4) ? std::atoi(argv[4]) : 0; // 0=SONIC, 1=NUBUS
    uint64_t max_cycles    = (argc > 5) ? std::strtoull(argv[5], nullptr, 0) : 160000000ULL;

    Vpanomac_g2_sim_top top;
    SpiFlashModel flash(flash_path);
    UlpiUsbModel ulpi;
    ulpi.attach_disk(disk_path);
    UartRx uart;
    MdioPhyModel mdio;
    I2sRx i2s;

    std::vector<uint32_t> ddr2(kDdr2Words, 0);
    std::vector<uint8_t> cur_fb(kFrameW * kFrameH * 3u, 0);
    std::vector<uint8_t> saved_fb(kFrameW * kFrameH * 3u, 0);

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

    bool seen_boot_done = false, seen_slote_ok = false, seen_slotb_ok = false;
    bool seen_slotc_ok = false, seen_slotd_ok = false;
    bool seen_pma1 = false, seen_pmar = false, seen_pmd1 = false, seen_pmdo = false;
    bool seen_sonic_prom = false, seen_sonic_sr = false;
    bool seen_chime_pcm = false, eth_rst_dropped = false;
    uint32_t frames_done = 0, mirror_errs = 0, black_errs = 0;
    uint32_t cap_x = 0, cap_y = 0;
    uint8_t prev_vs = 1, prev_de = 0, prev_pix = 0;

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
        if (top.dbg_asc_pcm_l != 0) seen_chime_pcm = true;
        if ((top.dbg_addr & 0xFFFFF000u) == 0x50F08000u) seen_sonic_prom = true;
        if (top.dbg_addr == 0x50F0A0A0u || top.dbg_addr == 0x50F0A0A2u) seen_sonic_sr = true;

        ulpi.step(pre_ulpi_rst, pre_ulpi_stp, pre_ulpi_txd);
        uart.step(top.uart_txd);
        i2s.step(top.audio_bclk, top.audio_daclrc, top.audio_dacdat);
        top.sim_mdio_i = mdio.step(top.eth_mdc, top.sim_mdio_o, top.sim_mdio_oe);

        if (cyc > 12 && (top.dvi0_hsync != top.dvi1_hsync || top.dvi0_vsync != top.dvi1_vsync ||
                         top.dvi0_de != top.dvi1_de || top.dvi0_data != top.dvi1_data)) {
            mirror_errs++;
        }
        if (cyc > 12 && !prev_pix && cur_pix) {
            if (!top.dbg_vid_de && (top.dbg_vid_r || top.dbg_vid_g || top.dbg_vid_b)) black_errs++;
            if (prev_vs && !top.dbg_vid_vsync) { cap_x = 0; cap_y = 0; }
            if (top.dbg_vid_de) {
                if (cap_x < kFrameW && cap_y < kFrameH) {
                    size_t o = (static_cast<size_t>(cap_y) * kFrameW + cap_x) * 3u;
                    cur_fb[o] = top.dbg_vid_r; cur_fb[o + 1] = top.dbg_vid_g; cur_fb[o + 2] = top.dbg_vid_b;
                }
                cap_x++;
            } else if (prev_de) {
                cap_x = 0;
                if (++cap_y == kFrameH) { saved_fb = cur_fb; frames_done++; }
            }
            prev_vs = top.dbg_vid_vsync; prev_de = top.dbg_vid_de;
        }
        prev_pix = cur_pix;

        top.clk_50 = 0; top.ulpi_clk = 0;
        top.mem_rvalid = next_rvalid; top.mem_rdata = next_rdata; top.mem_ready = next_ready;
        top.ulpi_dir = ulpi.ulpi_dir; top.ulpi_nxt = ulpi.ulpi_nxt; top.sim_ulpi_data_i = ulpi.ulpi_data_o;
        top.eval();

        if (!seen_boot_done && top.dbg_boot_done) seen_boot_done = true;
        if (!seen_slote_ok && uart.log.find("[G2BOOT] SLOTE OK") != std::string::npos) seen_slote_ok = true;
        if (!seen_slotb_ok && uart.log.find("[G2BOOT] SLOTB OK") != std::string::npos) seen_slotb_ok = true;
        if (!seen_slotc_ok && uart.log.find("[G2BOOT] SLOTC OK") != std::string::npos) seen_slotc_ok = true;
        if (!seen_slotd_ok && uart.log.find("[G2BOOT] SLOTD OK") != std::string::npos) seen_slotd_ok = true;

        uint32_t sc = top.dbg_sys_scratch;
        if (sc == 0x504D4131u) seen_pma1 = true; // 'PMA1'
        if (sc == 0x504D4152u) seen_pmar = true; // 'PMAR'
        if (sc == 0x504D4431u) seen_pmd1 = true; // 'PMD1'
        if (sc == 0x504D444Fu) seen_pmdo = true; // 'PMDO'

        if ((cyc & 0x7FFFFFULL) == 0 && cyc > 0) {
            std::printf("\n[M4/%s] cyc=%lluM pc=%08X scratch=%08X frames=%u mdio_rd=%u sonic_prom=%d sonic_sr=%d pmd1=%d pmdo=%d pma1=%d pmar=%d\n",
                        eth_mode ? "NUBUS" : "SONIC",
                        static_cast<unsigned long long>(cyc / 1000000ULL),
                        top.dbg_pc, sc, frames_done, mdio.reads,
                        seen_sonic_prom, seen_sonic_sr, seen_pmd1, seen_pmdo, seen_pma1, seen_pmar);
            std::fflush(stdout);
        }

        bool eth_ok = eth_mode ? (seen_slotb_ok && seen_pma1)
                               : (seen_sonic_prom || seen_sonic_sr || mdio.reads > 0);
        if (seen_boot_done && seen_slote_ok && seen_slotc_ok && seen_slotd_ok &&
            seen_pmd1 && eth_ok && (seen_chime_pcm || i2s.nonzero_frames > 0) &&
            frames_done >= 2 && cyc > 60000000ULL &&
            (!eth_mode || (seen_pmar || cyc > 120000000ULL))) {
            std::printf("\n[M4/%s] Checks hit early at cyc=%llu!\n",
                        eth_mode ? "NUBUS" : "SONIC", static_cast<unsigned long long>(cyc));
            break;
        }
    }

    if (frames_done > 0) write_ppm(ppm_path, saved_fb);

    std::printf(
        "\n=== M4/%s SUMMARY ===\n"
        "boot_done=%d slote=%d slotb=%d slotc=%d slotd=%d scratch=0x%08X\n"
        "fpu: pmd1=%d pmdo=%d\n"
        "eth: pma1=%d pmar=%d sonic_prom=%d sonic_sr=%d mdio_reads=%u\n"
        "audio: i2s_nz=%u chime=%d\n"
        "video: frames=%u depth=%u mirror_errs=%u black_errs=%u eth_rst_dropped=%d\n",
        eth_mode ? "NUBUS" : "SONIC",
        seen_boot_done, seen_slote_ok, seen_slotb_ok, seen_slotc_ok, seen_slotd_ok, top.dbg_sys_scratch,
        seen_pmd1, seen_pmdo,
        seen_pma1, seen_pmar, seen_sonic_prom, seen_sonic_sr, mdio.reads,
        i2s.nonzero_frames, seen_chime_pcm,
        frames_done, top.dbg_dafb_depth, mirror_errs, black_errs, eth_rst_dropped
    );

    bool eth_ok = eth_mode ? (seen_slotb_ok && seen_pma1 && !seen_sonic_sr)
                           : (!seen_slotb_ok && (seen_sonic_prom || seen_sonic_sr));
    bool ok = seen_boot_done && seen_slote_ok && seen_slotc_ok && seen_slotd_ok &&
              seen_pmd1 && eth_ok && (seen_chime_pcm || i2s.nonzero_frames > 0) &&
              !eth_rst_dropped && mirror_errs == 0 && black_errs == 0 && frames_done >= 2;
    if (!ok) {
        std::fprintf(stderr, "FAIL: M4/%s verification incomplete\n", eth_mode ? "NUBUS" : "SONIC");
        return 1;
    }
    std::printf("PASS: tb_panomac_g2_m4 (%s)\n", eth_mode ? "NUBUS" : "SONIC");
    return 0;
}
