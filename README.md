# PanoMac G2

**PanoMac G2** turns a **Pano Logic G2 Rev B** (`XC6SLX150-2FGG484`, `16 MB` SPI flash) or **G2 Rev C** (`XC6SLX100-3FGG484`, `8 MB` SPI flash) zero client into a **68040 Macintosh Quadra 800** (`128 MB` DDR2). It runs unpatched Quadra 800 ROM (`F1ACAD13`) software in **Verilator** first and builds Spartan-6 bitstreams compatible with `pano_ldr` MultiBoot.

> **Status:** Active early bring-up (M0 complete). Live G2C hardware is not available and G2B hardware is offline, so all milestones are verified rigorously in Verilator + Icarus Verilog and Xilinx ISE 14.7 Spartan-6 builds before on-hardware testing.

## Target Architecture

- **CPU & Cache:** Phase 1 extends `TG68K.C` with **68040 ISA** instructions (`MOVEC`, `CINV*`/`CPUSH*`, `MOVE16`, `PFLUSH*`/`PTEST`, 68040 exception frames), backed by a **64 KB 2-way L1 cache** (`36 × RAMB16`, native 32-bit CPU bus behind a thin `16->32` adapter for `TG68K.C`), a 32-bit identity/transparent-translation 68040 MMU stub, and Slot `$D` `.PanoFPU` / `PanoMath` upgraded for 68040 Line-F frames. Stretch goals replace `TG68K.C` with a clean-room pipelined 68040 core, full table-walking MMU, and hardware FPU.
- **128 MB Dual-Bank Lockstep DDR2 (`MEM_ADDR_W = 27`):** `2 × MT47H32M16NF-25E` (`64 MB` RAM, `1 MB` ROM, `1 MB` Decl ROMs, `8 MB` USB/ENET buffers, `8 MB` framebuffer VRAM, `46 MB` RAMDisk), supporting `DDR2_CLK_MHZ = 100` (`ODDR2`/`IDDR2`, `800 MB/s` peak, default) and `DDR2_CLK_MHZ = 50` (proven `panobsd` fallback).
- **Quadra 800 I/O & Video:** Full `VIA1` + `VIA2` (replacing RBV), **DAFB** (`$F900_0000` / `$F980_0000`) driving dual `CH7301C` transmitters (`DVI0` + mirror-only `DVI1` when `DUAL_HEAD=0`; independent Slot `$C` video when `DUAL_HEAD=1`), Slot `$C` `.PanoQD` 2D blitter, `EASC`/`ASC` audio to `WM8750`, AppleTalk-safe `SCC`, stubbed `ESP` SCSI and `SWIM2`, and DDC2 debug UART + KVM (`AA21`/`AB19`).
- **USB & Ethernet:** Slot `$E` `.PanoUSB` driving G2's clean-room USB 2.0 `USB3300` ULPI + `USB2514` hub core with DDR2 DMA; build-time `ETH_MODE=SONIC|NUBUS` selecting onboard Quadra 800 `DP83932` SONIC (`$50F0_A000`) or NuBus Slot `$B` `.ENET` over Marvell `88E1119R` (`100/1000` Mbps GMII/MII auto-negotiation, factory MAC read from SPI flash, holding `eth_rst_n` `R11` continuously HIGH).

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [docs/MILESTONES.md](docs/MILESTONES.md) for the memory map, build flags, and milestone roadmap.

## Build Options

| Flag | Values | Default | Description |
| :--- | :--- | :--- | :--- |
| `BOARD` | `g2b`, `g2c` | `g2b` | `XC6SLX150-2FGG484` (`16 MB` flash) vs `XC6SLX100-3FGG484` (`8 MB` flash) |
| `ETH_MODE` | `SONIC`, `NUBUS` | `SONIC` | Onboard Quadra 800 `SONIC` (`$50F0_A000`) vs Slot `$B` `.ENET` (stubs `SONIC`) |
| `DUAL_HEAD` | `0`, `1` | `0` | `0` = `DVI1` mirrors DAFB; `1` = independent Slot `$C` video on `DVI1` |
| `DDR2_CLK_MHZ` | `100`, `50` | `100` | `100 MHz` `ODDR2`/`IDDR2` PHY vs `50 MHz` `panobsd` fallback PHY |

## Quick Checks (M0)

Place your `1 MB` Quadra 800 ROM at `build/quadra800.rom` (expected Apple checksum `0xF1ACAD13`, CRC32 `0x4E70E3C0`), then run:

```sh
make test-m0-unit
```

## License

GNU General Public License v3.0 or later (`GPL-3.0-or-later`). See [LICENSE](LICENSE). `TG68K.C` is copyright Tobias Gubener (`GPL-3.0-or-later`); see [rtl/third_party/tg68k/UPSTREAM.md](rtl/third_party/tg68k/UPSTREAM.md).
