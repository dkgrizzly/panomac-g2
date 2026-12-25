// SPDX-License-Identifier: GPL-3.0-or-later
// Verilator Quadra 800 Real-ROM Boot Testbench for PanoMac G2 (M1)
// Boots the unpatched 1 MB Quadra 800 ROM (0xF1ACAD13) via boot_g2.hex,
// logs CPUFlag, MemTop, BoxFlag, NuBus slot scan order, VIA1/VIA2 IRQs,
// and detects stalls or unexpected faults.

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
constexpr uint32_t kUartBitTicks = 434u; // 50 MHz / 115200 baud (DEFAULT_BAUD_DIV=433)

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
                    if (++bit_idx == 8) {
                        st = STOP_BIT;
                    }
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

} // namespace

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    const char *flash_path = (argc > 1) ? argv[1] : "build/q800_sim_flash.bin";
    uint64_t max_cycles = (argc > 2) ? std::strtoull(argv[2], nullptr, 0) : 250000000ULL;

    Vpanomac_g2_sim_top top;
    SpiFlashModel flash(flash_path);
    UartRx uart;
    std::vector<uint32_t> ddr2(kDdr2Words, 0);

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
    top.mon_sense_mode = 0;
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
    bool seen_wlsc_chk = false;
    bool log_next_wlsc_rd = false;
    bool seen_startinit = false;
    bool seen_cpuflag = false;
    bool seen_boxflag = false;
    bool seen_memtop = false;
    bool seen_rombase = false;
    bool seen_ticks = false;
    bool seen_via1_io = false;
    bool seen_via2_io = false;
    bool seen_dafb_io = false;
    bool seen_esp_io = false;
    bool seen_asc_io = false;
    bool seen_mach_id = false;
    bool seen_cinv = false;
    bool seen_cpush = false;
    bool eth_rst_dropped = false;

    uint32_t last_ticks = 0;
    uint32_t berr_cnt = 0;
    uint32_t via1_edges = 0, via2_edges = 0;
    uint8_t prev_berr = 0, prev_v1 = 0, prev_v2 = 0;
    uint32_t prev_fetch_addr = 0;
    uint32_t last_data_addr = 0;

    std::vector<uint8_t> slot_order;
    std::set<uint8_t> slot_seen;
    std::set<uint32_t> slot_addr_seen;
    std::set<uint32_t> berr_seen;

    BusRec ring[64] = {};
    size_t ring_idx = 0;
    uint32_t last_progress_pc = 0;
    uint32_t last_progress_data = 0;
    uint64_t last_progress_cyc = 0;
    uint64_t rom_entry_cyc = 0;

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
                if (top.ddr2_rd_tap < 2 || top.ddr2_rd_tap > 6) {
                    val ^= 0xA5A5A5A5u;
                }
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

        top.clk_50 = 1;
        top.pix_clk = (cyc & 1ULL) ? 0 : 1;
        top.pix_clk_90 = ((cyc >> 1) & 1ULL) ? 1 : 0;
        top.spi_miso = flash.step(top.spi_cs_n, top.spi_clk, top.spi_mosi);
        top.eval();

        if (!top.eth_rst_n && cyc > 10) {
            eth_rst_dropped = true;
        }

        uart.step(top.uart_txd);

        uint32_t addr = top.dbg_addr;
        uint8_t st = top.dbg_busstate;
        if (st != 1u) {
            if (st != 0u || addr != prev_fetch_addr) {
                ring[ring_idx % 64] = {cyc, addr, top.dbg_cpu_wdata, st, top.dbg_cpu_nwr, top.dbg_berr};
                ring_idx++;
                if (st == 0u) prev_fetch_addr = addr;
                else          last_data_addr = addr;
            }
        }

        if (top.dbg_c040_cache_op & 4u) {
            if (top.dbg_c040_cache_op & 2u) {
                if (!seen_cpush) {
                    seen_cpush = true;
                    std::printf("[M1] CPUSH* observed at cyc=%llu addr=0x%08X\n",
                                static_cast<unsigned long long>(cyc), addr);
                    std::fflush(stdout);
                }
            } else {
                if (!seen_cinv) {
                    seen_cinv = true;
                    std::printf("[M1] CINV* observed at cyc=%llu addr=0x%08X\n",
                                static_cast<unsigned long long>(cyc), addr);
                    std::fflush(stdout);
                }
            }
        }

        if (top.dbg_berr && !prev_berr) {
            berr_cnt++;
            if (berr_seen.size() < 32 && berr_seen.insert(addr).second) {
                std::printf("[M1] BERR #%u at addr=0x%08X (cyc=%llu)\n",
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
            std::printf("[M1] Boot stub complete: rom_wp=1, boot_ovl=0, scratch=0x%08X (cyc=%llu)\n",
                        top.dbg_sys_scratch, static_cast<unsigned long long>(cyc));
            std::fflush(stdout);
        }

        if (cyc > 0 && (cyc % 5000000ULL) == 0ULL) {
            std::printf("[M1] Heartbeat cyc=%lluM pc=0x%08X st=%u berr=%u\n",
                        static_cast<unsigned long long>(cyc / 1000000ULL), addr, st, berr_cnt);
            std::fflush(stdout);
        }

        if (seen_boot_done && !seen_rom_entry && st == 0u && addr >= 0x40800028u && addr <= 0x40800040u) {
            seen_rom_entry = true;
            rom_entry_cyc = cyc;
            std::printf("[M1] Entered Quadra 800 ROM at 0x%08X (cyc=%llu)\n",
                        addr, static_cast<unsigned long long>(cyc));
            std::fflush(stdout);
        }

        if (seen_rom_entry && st != 1u) {
            if (!seen_wlsc_chk && st == 0u && addr == 0x4084733Cu) {
                seen_wlsc_chk = true;
                log_next_wlsc_rd = true;
            } else if (log_next_wlsc_rd && st == 2u) {
                log_next_wlsc_rd = false;
                std::printf("[M1] WLSC check data read at 0x%08X (cyc=%llu)\n",
                            addr, static_cast<unsigned long long>(cyc));
                std::fflush(stdout);
            }
            if (!seen_startinit && st == 0u && addr >= 0x40800164u && addr <= 0x40800180u) {
                seen_startinit = true;
                std::printf("[M1] Entered StartInit low-mem setup at 0x%08X (cyc=%llu)\n",
                            addr, static_cast<unsigned long long>(cyc));
                std::fflush(stdout);
            }
            if (!seen_mach_id && addr >= 0x5FFFFFF0u && addr <= 0x5FFFFFFFu) {
                seen_mach_id = true;
                std::printf("[M1] Machine ID probe at 0x%08X (cyc=%llu)\n",
                            addr, static_cast<unsigned long long>(cyc));
                std::fflush(stdout);
            }
            if (!seen_via1_io && addr >= 0x50F00000u && addr < 0x50F02000u) {
                seen_via1_io = true;
                std::printf("[M1] First VIA1 access at 0x%08X (cyc=%llu)\n",
                            addr, static_cast<unsigned long long>(cyc));
                std::fflush(stdout);
            }
            if (!seen_via2_io && addr >= 0x50F02000u && addr < 0x50F04000u) {
                seen_via2_io = true;
                std::printf("[M1] First VIA2 access at 0x%08X (cyc=%llu)\n",
                            addr, static_cast<unsigned long long>(cyc));
                std::fflush(stdout);
            }
            if (!seen_esp_io && addr >= 0x50F10000u && addr < 0x50F12000u) {
                seen_esp_io = true;
                std::printf("[M1] First ESP SCSI access at 0x%08X (cyc=%llu)\n",
                            addr, static_cast<unsigned long long>(cyc));
                std::fflush(stdout);
            }
            if (!seen_asc_io && addr >= 0x50F14000u && addr < 0x50F16000u) {
                seen_asc_io = true;
                std::printf("[M1] First ASC access at 0x%08X (cyc=%llu)\n",
                            addr, static_cast<unsigned long long>(cyc));
                std::fflush(stdout);
            }
            if (!seen_dafb_io && addr >= 0xF9800000u && addr < 0xFA000000u) {
                seen_dafb_io = true;
                std::printf("[M1] First DAFB reg access at 0x%08X (cyc=%llu)\n",
                            addr, static_cast<unsigned long long>(cyc));
                std::fflush(stdout);
            }
            if (top.dbg_slot_probe) {
                uint8_t slot = static_cast<uint8_t>((addr >> 24) & 0x0Fu);
                if (slot_seen.insert(slot).second) {
                    slot_order.push_back(slot);
                    std::printf("[M1] NuBus slot $%X first probed at 0x%08X (cyc=%llu)\n",
                                slot, addr, static_cast<unsigned long long>(cyc));
                    std::fflush(stdout);
                }
                if (slot_addr_seen.size() < 40 && slot_addr_seen.insert(addr & 0xFFFF0000u).second) {
                    std::printf("[M1] Slot region access 0x%08X (cyc=%llu)\n",
                                addr, static_cast<unsigned long long>(cyc));
                    std::fflush(stdout);
                }
            }
        }

        // Poll Mac low-memory globals periodically once StartInit runs
        if (seen_rom_entry && (cyc & 0x3FFFFULL) == 0ULL) {
            if (seen_startinit) {
                uint8_t cpuflag = read_be8(ddr2, 0x012Fu);
                uint8_t boxflag = read_be8(ddr2, 0x0CB3u);
                uint32_t memtop = read_be32(ddr2, 0x0108u);
                uint32_t rombase = read_be32(ddr2, 0x02AEu);
                uint32_t ticks = read_be32(ddr2, 0x016Au);
                if (!seen_cpuflag && cpuflag != 0) {
                    seen_cpuflag = true;
                    std::printf("[M1] LowMem CPUFlag=0x%02X at cyc=%llu\n",
                                cpuflag, static_cast<unsigned long long>(cyc));
                    std::fflush(stdout);
                }
                if (!seen_boxflag && boxflag != 0) {
                    seen_boxflag = true;
                    std::printf("[M1] LowMem BoxFlag=0x%02X at cyc=%llu\n",
                                boxflag, static_cast<unsigned long long>(cyc));
                    std::fflush(stdout);
                }
                if (!seen_memtop && memtop != 0) {
                    seen_memtop = true;
                    std::printf("[M1] LowMem MemTop=0x%08X at cyc=%llu\n",
                                memtop, static_cast<unsigned long long>(cyc));
                    std::fflush(stdout);
                }
                if (!seen_rombase && rombase != 0) {
                    seen_rombase = true;
                    std::printf("[M1] LowMem RomBase=0x%08X at cyc=%llu\n",
                                rombase, static_cast<unsigned long long>(cyc));
                    std::fflush(stdout);
                }
                if (ticks != last_ticks && ticks >= 2u && !seen_ticks) {
                    seen_ticks = true;
                    std::printf("[M1] LowMem Ticks=%u at cyc=%llu (V1_irqs=%u V2_irqs=%u)\n",
                                ticks, static_cast<unsigned long long>(cyc), via1_edges, via2_edges);
                    std::fflush(stdout);
                }
                last_ticks = ticks;
            }

            // Stall detection: neither PC (256 B) nor data address (4 KB) moved for 20M cycles
            if (seen_rom_entry && (cyc - rom_entry_cyc) > 1000000ULL) {
                if ((prev_fetch_addr & ~0xFFu) != (last_progress_pc & ~0xFFu) ||
                    (last_data_addr & ~0xFFFu) != (last_progress_data & ~0xFFFu)) {
                    last_progress_pc = prev_fetch_addr;
                    last_progress_data = last_data_addr;
                    last_progress_cyc = cyc;
                } else if ((cyc - last_progress_cyc) >= 20000000ULL) {
                    std::printf("[M1] STALL/IDLE detected near PC=0x%08X data=0x%08X for 20M cycles (cyc=%llu, tc=0x%04X, ipl=%u, v1=%u, v2=%u)\n",
                                prev_fetch_addr, last_data_addr, static_cast<unsigned long long>(cyc),
                                top.dbg_tc_040, top.dbg_ipl, top.dbg_via1_irq, top.dbg_via2_irq);
                    std::fflush(stdout);
                    break;
                }
            }

            if (seen_startinit && seen_cpuflag && seen_memtop && seen_ticks && !slot_order.empty()) {
                std::printf("[M1] Boot milestones complete at cyc=%llu!\n",
                            static_cast<unsigned long long>(cyc));
                std::fflush(stdout);
                break;
            }
        }

        top.mem_rvalid = next_rvalid;
        top.mem_rdata = next_rdata;
        top.mem_ready = next_ready;

        top.clk_50 = 0;
        top.pix_clk_90 = (cyc & 1ULL) ? 0 : 1;
        top.eval();
    }

    uint8_t final_cpuflag = read_be8(ddr2, 0x012Fu);
    uint8_t final_boxflag = read_be8(ddr2, 0x0CB3u);
    uint32_t final_memtop = read_be32(ddr2, 0x0108u);
    uint32_t final_rombase = read_be32(ddr2, 0x02AEu);
    uint32_t final_ticks = read_be32(ddr2, 0x016Au);
    uint16_t final_hwcfg = static_cast<uint16_t>((read_be8(ddr2, 0x0B22u) << 8) | read_be8(ddr2, 0x0B23u));

    std::printf("\n=== PanoMac G2 M1 Summary ===\n");
    std::printf("  boot_done=%d rom_entry=%d startinit=%d scratch=0x%08X tc_040=0x%04X\n",
                seen_boot_done, seen_rom_entry, seen_startinit, top.dbg_sys_scratch, top.dbg_tc_040);
    std::printf("  CPUFlag=%u BoxFlag=0x%02X MemTop=0x%08X RomBase=0x%08X HWCfg=0x%04X Ticks=%u\n",
                final_cpuflag, final_boxflag, final_memtop, final_rombase, final_hwcfg, final_ticks);
    std::printf("  VIA1=%d VIA2=%d DAFB=%d ESP=%d ASC=%d MachID=%d CINV=%d CPUSH=%d\n",
                seen_via1_io, seen_via2_io, seen_dafb_io, seen_esp_io, seen_asc_io,
                seen_mach_id, seen_cinv, seen_cpush);
    std::printf("  BERR_cnt=%u V1_irqs=%u V2_irqs=%u eth_rst_dropped=%d\n",
                berr_cnt, via1_edges, via2_edges, eth_rst_dropped);
    std::printf("  Slot scan order:");
    for (uint8_t s : slot_order) std::printf(" $%X", s);
    std::printf("\n  Last PC=0x%08X\n", prev_fetch_addr);

    bool ok = seen_boot_done && seen_rom_entry && seen_startinit && !eth_rst_dropped &&
              (final_cpuflag == 4u) && (final_memtop == 0x04000000u) &&
              seen_via1_io && seen_via2_io;
    if (!ok) {
        std::printf("  Last 40 bus transactions:\n");
        size_t start = (ring_idx > 40) ? (ring_idx - 40) : 0;
        for (size_t i = start; i < ring_idx; i++) {
            const auto &r = ring[i % 64];
            std::printf("    cyc=%llu st=%u nwr=%u a=0x%08X w=0x%04X berr=%u\n",
                        static_cast<unsigned long long>(r.cyc), r.st, r.nwr, r.addr, r.wdata, r.berr);
        }
        std::printf("FAIL: tb_panomac_g2_m1\n");
        return 1;
    }

    std::printf("PASS: tb_panomac_g2_m1 (Quadra 800 68040 boot, CPUFlag=4, MemTop=64MB)\n");
    return 0;
}
