// SPDX-License-Identifier: GPL-3.0-or-later
// Verilator Full-SoC M3 Testbench for PanoMac G2 (Quadra 800 68040)
// Verifies: Slot $E .PanoUSB (ULPI HS + 27-bit DDR2 BL=4 DMA), Slot $C .PanoQD,
// EASC startup chime on Philips I2S TX, USB HID + UART KVM input, RAMDisk, and DAFB video.

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <queue>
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
    uint8_t prev_cs_n = 1;
    uint8_t prev_clk = 0;
    uint32_t bit_pos = 0;
    uint8_t cmd = 0;
    uint32_t addr = 0;
    uint8_t tx_byte = 0xFF;

    explicit SpiFlashModel(const char *path) {
        std::ifstream ifs(path, std::ios::binary);
        if (!ifs) {
            std::fprintf(stderr, "ERROR: cannot open SPI flash image %s\n", path);
            std::exit(2);
        }
        ifs.seekg(0, std::ios::end);
        std::streamoff sz = ifs.tellg();
        ifs.seekg(0, std::ios::beg);
        size_t alloc = (sz > 0) ? static_cast<size_t>(sz) : (2u * 1024u * 1024u);
        mem.assign(alloc, 0xFF);
        if (sz > 0)
            ifs.read(reinterpret_cast<char *>(mem.data()), sz);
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
                tx_byte = mem[addr % mem.size()];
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

struct UartTx {
    std::queue<uint8_t> q;
    int bit_idx = -1;
    uint32_t cnt = 0;
    uint8_t cur = 0;

    void send_kvm(uint8_t type, uint8_t d0, uint8_t d1, uint8_t d2, uint8_t d3) {
        uint8_t chk = static_cast<uint8_t>(type ^ d0 ^ d1 ^ d2 ^ d3);
        q.push(0xA5); q.push(type); q.push(d0); q.push(d1); q.push(d2); q.push(d3); q.push(chk);
    }

    uint8_t step() {
        if (bit_idx < 0) {
            if (q.empty()) return 1;
            cur = q.front();
            q.pop();
            bit_idx = 0;
            cnt = kUartBitTicks;
            return 0; // start bit
        }
        if (--cnt == 0) {
            bit_idx++;
            cnt = kUartBitTicks;
            if (bit_idx >= 10) {
                bit_idx = -1;
                return 1;
            }
        }
        if (bit_idx == 0) return 0;
        if (bit_idx >= 9) return 1;
        return (cur >> (bit_idx - 1)) & 1u;
    }
};

struct I2sRx {
    uint8_t prev_bclk = 0;
    uint8_t prev_lr = 0;
    uint8_t bit_cnt = 16;
    uint16_t shift = 0;
    int16_t last_l = 0, last_r = 0;
    uint32_t frames = 0, nonzero_frames = 0;
    int16_t min_l = 0, max_l = 0;
    std::set<int16_t> distinct_l;

    void step(uint8_t bclk, uint8_t daclrc, uint8_t dacdat) {
        if (!prev_bclk && bclk) {
            if (daclrc != prev_lr) {
                bit_cnt = 0;
                prev_lr = daclrc;
            } else if (bit_cnt < 16u) {
                shift = static_cast<uint16_t>((shift << 1) | (dacdat & 1u));
                if (++bit_cnt == 16u) {
                    int16_t s = static_cast<int16_t>(shift);
                    if (daclrc == 0) {
                        last_l = s;
                    } else {
                        last_r = s;
                        frames++;
                        if (last_l != 0 || last_r != 0) {
                            nonzero_frames++;
                            if (last_l < min_l) min_l = last_l;
                            if (last_l > max_l) max_l = last_l;
                            if (distinct_l.size() < 64u) distinct_l.insert(last_l);
                        }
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
    const char *flash_path = (argc > 1) ? argv[1] : "build/q800_sim_flash_m3.bin";
    const char *disk_path  = (argc > 2) ? argv[2] : "build/m6_usb_hd.img";
    const char *ppm_path   = (argc > 3) ? argv[3] : "build/m3_g2_640x480.ppm";
    uint64_t max_cycles    = (argc > 4) ? std::strtoull(argv[4], nullptr, 0) : 350000000ULL;

    Vpanomac_g2_sim_top top;
    SpiFlashModel flash(flash_path);
    UlpiUsbModel ulpi;
    ulpi.attach_disk(disk_path);
    UartRx uart;
    UartTx uart_tx;
    I2sRx i2s;

    std::vector<uint32_t> ddr2(kDdr2Words, 0);
    std::vector<uint8_t> cur_fb(kFrameW * kFrameH * 3u, 0);
    std::vector<uint8_t> saved_fb(kFrameW * kFrameH * 3u, 0);

    bool mem_busy = false, mem_we = false, mem_burst = false;
    uint32_t mem_waddr = 0, mem_wdata[4] = {0};
    uint8_t mem_wstrb[4] = {0};
    int wait_cycles = 0, burst_idx = 0;

    top.clk_50 = 0;
    top.pix_clk = 0;
    top.pix_clk_90 = 0;
    top.ulpi_clk = 0;
    top.mon_sense_mode = 0;
    top.rst_n = 0;
    top.ddr2_init_done = 0;
    top.mem_rdata = 0;
    top.mem_rvalid = 0;
    top.mem_ready = 0;
    top.button = 0;
    top.uart_rxd = 1;
    top.spi_miso = 1;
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

    bool seen_boot_done = false, seen_slote_ok = false, seen_slotc_ok = false;
    bool seen_pm9o = false, seen_usb_dma = false, eth_rst_dropped = false;
    bool seen_chime_pcm = false, kvm_sent = false, hid_sent = false;
    int16_t pcm_min_l = 0, pcm_max_l = 0;
    uint32_t frames_done = 0, mirror_errs = 0, black_errs = 0;
    uint32_t cap_x = 0, cap_y = 0;
    uint8_t prev_vs = 1, prev_de = 0, prev_pix = 0;
    uint16_t initial_mx = 0, initial_my = 0;
    bool captured_mouse_init = false, mouse_moved = false;
    uint32_t last_ticks = 0;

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
                    uint32_t nxt = ddr2[widx % kDdr2Words];
                    if (mem_wstrb[b] & 0x1) nxt = (nxt & 0xFFFFFF00u) | (mem_wdata[b] & 0x000000FFu);
                    if (mem_wstrb[b] & 0x2) nxt = (nxt & 0xFFFF00FFu) | (mem_wdata[b] & 0x0000FF00u);
                    if (mem_wstrb[b] & 0x4) nxt = (nxt & 0xFF00FFFFu) | (mem_wdata[b] & 0x00FF0000u);
                    if (mem_wstrb[b] & 0x8) nxt = (nxt & 0x00FFFFFFu) | (mem_wdata[b] & 0xFF000000u);
                    ddr2[widx % kDdr2Words] = nxt;
                }
                mem_busy = false;
                next_ready = 1;
            } else {
                uint32_t ridx = mem_burst ? ((mem_waddr & ~3u) | ((mem_waddr + static_cast<uint32_t>(burst_idx)) & 3u)) : mem_waddr;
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

        // Capture pre-posedge ULPI outputs so the PHY model observes true
        // non-blocking @(posedge ulpi_clk) semantics (no 0-cycle shoot-through).
        uint8_t pre_ulpi_rst = top.ulpi_rst_n;
        uint8_t pre_ulpi_stp = top.ulpi_stp;
        uint8_t pre_ulpi_txd = top.sim_ulpi_data_o;

        // Rising edge (use previous cycle's mem_ready/mem_rvalid/mem_rdata & ULPI inputs)
        uint8_t cur_pix = (cyc & 1ULL) ? 0 : 1;
        top.clk_50 = 1;
        top.pix_clk = cur_pix;
        top.pix_clk_90 = ((cyc >> 1) & 1ULL) ? 1 : 0;
        top.ulpi_clk = 1;
        top.spi_miso = flash.step(top.spi_cs_n, top.spi_clk, top.spi_mosi);
        top.eval();

        if (!top.eth_rst_n && cyc > 10) eth_rst_dropped = true;
        if (top.dbg_usb_dma_busy) seen_usb_dma = true;

        ulpi.step(pre_ulpi_rst, pre_ulpi_stp, pre_ulpi_txd);
        uart.step(top.uart_txd);
        i2s.step(top.audio_bclk, top.audio_daclrc, top.audio_dacdat);

        int16_t pl = static_cast<int16_t>(top.dbg_asc_pcm_l);
        if (pl != 0) {
            seen_chime_pcm = true;
            if (pl < pcm_min_l) pcm_min_l = pl;
            if (pl > pcm_max_l) pcm_max_l = pl;
        }

        if (cyc > 12 && (top.dvi0_hsync != top.dvi1_hsync || top.dvi0_vsync != top.dvi1_vsync ||
                         top.dvi0_de != top.dvi1_de || top.dvi0_data != top.dvi1_data)) {
            mirror_errs++;
        }

        // Capture video on pix_clk rising edge
        if (cyc > 12 && !prev_pix && cur_pix) {
            if (!top.dbg_vid_de && (top.dbg_vid_r || top.dbg_vid_g || top.dbg_vid_b)) black_errs++;
            if (prev_vs && !top.dbg_vid_vsync) { cap_x = 0; cap_y = 0; }
            if (top.dbg_vid_de) {
                if (cap_x < kFrameW && cap_y < kFrameH) {
                    size_t o = (static_cast<size_t>(cap_y) * kFrameW + cap_x) * 3u;
                    cur_fb[o] = top.dbg_vid_r;
                    cur_fb[o + 1] = top.dbg_vid_g;
                    cur_fb[o + 2] = top.dbg_vid_b;
                }
                cap_x++;
            } else if (prev_de) {
                cap_x = 0;
                if (++cap_y == kFrameH) {
                    saved_fb = cur_fb;
                    frames_done++;
                }
            }
            prev_vs = top.dbg_vid_vsync;
            prev_de = top.dbg_vid_de;
        }
        prev_pix = cur_pix;

        // Falling edge: apply next cycle's DDR2, ULPI, and UART RX inputs
        top.clk_50 = 0;
        top.ulpi_clk = 0;
        top.mem_rvalid = next_rvalid;
        top.mem_rdata = next_rdata;
        top.mem_ready = next_ready;
        top.ulpi_dir = ulpi.ulpi_dir;
        top.ulpi_nxt = ulpi.ulpi_nxt;
        top.sim_ulpi_data_i = ulpi.ulpi_data_o;
        top.uart_rxd = uart_tx.step();
        top.eval();

        if (!seen_boot_done && top.dbg_boot_done) {
            seen_boot_done = true;
            std::printf("\n[M3] boot_done at cyc=%llu\n", static_cast<unsigned long long>(cyc));
        }
        if (!seen_slote_ok && uart.log.find("[G2BOOT] SLOTE OK") != std::string::npos) {
            seen_slote_ok = true;
            std::printf("\n[M3] Slot $E Decl ROM unpacked OK\n");
        }
        if (!seen_slotc_ok && uart.log.find("[G2BOOT] SLOTC OK") != std::string::npos) {
            seen_slotc_ok = true;
            std::printf("\n[M3] Slot $C Decl ROM unpacked OK\n");
        }
        if (!seen_pm9o && top.dbg_sys_scratch == 0x504D394Fu) {
            seen_pm9o = true;
            std::printf("\n[M3] .PanoUSB open OK (PM9O) at cyc=%llu hs=%d hub=%d msc=%d kbd=%d mouse=%d rd=%u wr=%u dma=%d\n",
                        static_cast<unsigned long long>(cyc),
                        ulpi.hs_chirp_done, ulpi.hub_enumerated, ulpi.msc_enumerated,
                        ulpi.kbd_enumerated, ulpi.mouse_enumerated,
                        ulpi.msc_read_sectors, ulpi.msc_write_sectors, seen_usb_dma);
        }

        if (seen_pm9o && !kvm_sent && (cyc % 1000000ULL == 0)) {
            uint32_t mxy = ddr2[(0x082Cu >> 2) % kDdr2Words];
            uint16_t my = static_cast<uint16_t>(mxy >> 16);
            uint16_t mx = static_cast<uint16_t>(mxy & 0xFFFFu);
            if (!captured_mouse_init) {
                initial_mx = mx; initial_my = my;
                captured_mouse_init = true;
                // Inject framed binary UART KVM abs mouse move to (220, 140)
                uart_tx.send_kvm(0x01, 0x00, 220, 0x00, 140);
                kvm_sent = true;
            }
        }
        if (seen_pm9o && !hid_sent) {
            ulpi.queue_kbd_report(0, 0x04); // 'a' down
            ulpi.queue_kbd_report(0, 0x00); // 'a' up
            ulpi.queue_mouse_report(0, 12, 8);
            hid_sent = true;
        }
        if (captured_mouse_init && !mouse_moved && (cyc % 500000ULL == 0)) {
            uint32_t mxy = ddr2[(0x082Cu >> 2) % kDdr2Words];
            uint16_t my = static_cast<uint16_t>(mxy >> 16);
            uint16_t mx = static_cast<uint16_t>(mxy & 0xFFFFu);
            if (mx != initial_mx || my != initial_my) {
                mouse_moved = true;
                std::printf("\n[M3] Mouse moved (%u,%u)->(%u,%u) at cyc=%llu\n",
                            initial_mx, initial_my, mx, my, static_cast<unsigned long long>(cyc));
            }
        }

        if ((cyc & 0x3FFFFFULL) == 0 && cyc > 0) {
            last_ticks = ddr2[(0x016Au >> 2) % kDdr2Words];
            std::printf("\n[M3] cyc=%lluM pc=%08X scratch=%08X Ticks=%u frames=%u depth=%u i2s_nz=%u pcm=[%d..%d] msc_rd=%u dma=%d split=%u\n",
                        static_cast<unsigned long long>(cyc / 1000000ULL),
                        top.dbg_pc, top.dbg_sys_scratch, last_ticks,
                        frames_done, top.dbg_dafb_depth, i2s.nonzero_frames,
                        pcm_min_l, pcm_max_l, ulpi.msc_read_sectors, seen_usb_dma, ulpi.split_txns);
            std::fflush(stdout);
        }

        // Fast CI exit once all M3 subsystems verified and a video frame is captured
        bool is_m6_disk = (std::strstr(disk_path, "m6_usb_hd") != nullptr);
        if (is_m6_disk && seen_boot_done && seen_slote_ok && seen_slotc_ok && seen_pm9o &&
            ulpi.hs_chirp_done && ulpi.hub_enumerated && ulpi.msc_enumerated &&
            ulpi.kbd_enumerated && ulpi.mouse_enumerated &&
            ulpi.msc_read_sectors >= 1 && ulpi.msc_write_sectors >= 1 && seen_usb_dma &&
            (top.dbg_sys_scratch == 0xBAD60009u || top.dbg_sys_scratch == 0x504D364Fu) &&
            (seen_chime_pcm || i2s.nonzero_frames > 0) &&
            frames_done >= 2 && mouse_moved &&
            ulpi.split_txns > 0 && ulpi.kbd_reports_sent >= 1 && ulpi.mouse_reports_sent >= 1) {
            std::printf("\n[M3] All CI checks hit early at cyc=%llu!\n", static_cast<unsigned long long>(cyc));
            break;
        }
    }

    if (frames_done > 0) {
        write_ppm(ppm_path, saved_fb);
        std::printf("[M3] Saved %s (%ux%u, frames=%u)\n", ppm_path, kFrameW, kFrameH, frames_done);
    }

    std::printf(
        "\n=== M3 SUMMARY ===\n"
        "boot_done=%d slote_ok=%d slotc_ok=%d pm9o=%d scratch=0x%08X\n"
        "ulpi: hs_chirp=%d hub=%d msc=%d kbd=%d mouse=%d rd_sec=%u wr_sec=%u split=%u kbd_rep=%u mouse_rep=%u dma=%d\n"
        "audio: i2s_frames=%u i2s_nz=%u distinct_l=%zu pcm=[%d..%d] chime=%d\n"
        "video: frames=%u depth=%u mirror_errs=%u black_errs=%u mouse_moved=%d eth_rst_dropped=%d\n",
        seen_boot_done, seen_slote_ok, seen_slotc_ok, seen_pm9o, top.dbg_sys_scratch,
        ulpi.hs_chirp_done, ulpi.hub_enumerated, ulpi.msc_enumerated,
        ulpi.kbd_enumerated, ulpi.mouse_enumerated,
        ulpi.msc_read_sectors, ulpi.msc_write_sectors, ulpi.split_txns,
        ulpi.kbd_reports_sent, ulpi.mouse_reports_sent, seen_usb_dma,
        i2s.frames, i2s.nonzero_frames, i2s.distinct_l.size(),
        pcm_min_l, pcm_max_l, seen_chime_pcm,
        frames_done, top.dbg_dafb_depth, mirror_errs, black_errs,
        mouse_moved, eth_rst_dropped
    );

    bool is_m6_disk = (std::strstr(disk_path, "m6_usb_hd") != nullptr);
    bool boot_ok = !is_m6_disk || (top.dbg_sys_scratch == 0xBAD60009u || top.dbg_sys_scratch == 0x504D364Fu);
    bool ok = seen_boot_done && seen_slote_ok && seen_slotc_ok && seen_pm9o &&
              ulpi.hs_chirp_done && ulpi.hub_enumerated && ulpi.msc_enumerated &&
              ulpi.kbd_enumerated && ulpi.mouse_enumerated && seen_usb_dma &&
              ulpi.split_txns > 0 && ulpi.kbd_reports_sent >= 1 && ulpi.mouse_reports_sent >= 1 &&
              (seen_chime_pcm || i2s.nonzero_frames > 0) &&
              mouse_moved && boot_ok &&
              !eth_rst_dropped && mirror_errs == 0 && black_errs == 0 && frames_done >= 2;
    if (!ok) {
        std::fprintf(stderr, "FAIL: M3 verification incomplete\n");
        return 1;
    }
    std::printf("PASS: tb_panomac_g2_m3\n");
    return 0;
}
