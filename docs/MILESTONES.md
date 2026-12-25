# PanoMac G2 Milestone Roadmap

All milestones are verified in Verilator + Icarus Verilog and synthesized with Xilinx ISE 14.7 (`BOARD=g2b` and `BOARD=g2c`) before hardware deployment.

---

## Status Summary

| Milestone | Scope | Status |
| :--- | :--- | :--- |
| **M0** | Fork, G2 Architecture Docs, Board RTL/UCF, `128 MB` DDR2 (`50/100 MHz`) & `64 KB` 32-bit L1 Cache | **Complete** |
| **M1** | `TG68K.C` 68040 ISA, 68040 MMU Stub, Q800 `VIA1`/`VIA2`/`SCC`/`ESP`/`SWIM2` & `quadra800.rom` Verilator Boot | **Complete** |
| **M2** | Quadra 800 `DAFB` Video, Dual `CH7301C` (`DUAL_HEAD=0|1`) & Slot `$C` `.PanoQD` Blitter -> Happy Mac | **Complete** |
| **M3** | Slot `$E` `.PanoUSB` (ULPI USB 2.0 + DDR2 DMA), `46 MB` RAMDisk, UART KVM & `EASC`/`WM8750` -> System 7.5/8.1 Desktop | **Planned** |
| **M4** | `ETH_MODE=SONIC|NUBUS` (`DP83932` + `88E1119R` 100/1000 & Slot `$B`), Slot `$D` `.PanoFPU` 68040 & ISE Timing Closure | **Planned** |
| **M5** | Stretch Goals: Pipelined Clean-Room 68040 Core, HW Table-Walking MMU, HW FPU & `DUAL_HEAD=1` Extended Desktop | **Stretch Goal** |

---

## M0 — Fork, Docs, G2 Board RTL, `128 MB` DDR2 (`50/100 MHz`) & `64 KB` 32-bit L1 Cache
- Fork `panomac` git history into `~/panologic/panomac-g2`; remove upstream `origin`.
- Update `tools/check_rom.py` for `1 MB` Quadra 800 ROM (`0xF1ACAD13`, CRC32 `0x4E70E3C0`).
- Write `README.md`, `docs/ARCHITECTURE.md`, and `docs/MILESTONES.md`.
- Port G2B/G2C UCF (`constraints/panomac_g2.ucf`) and G2 hardware RTL (`g2_clock_reset.v` with buffered `clk_100_90`, `g2_video_clkgen.v`, `g2_audio_clkgen.v`, `dvi_ch7301_tx.v`, `ulpi_usb_host.v`, `dp_bram_256x32_cdc.v`, `sim/models/ddr2_model.v`).
- Implement `ddr2_ctrl.v` + `ddr2_phy_s6.v` with `MEM_ADDR_W = 27` (`128 MB`), `DDR2_CLK_MHZ = 50 | 100` (`ODDR2`/`IDDR2` `100 MHz` default + `50 MHz` fallback), `BL=4` burst writes/reads, and wide streaming reads.
- Implement `64 KB` 2-way 32-bit L1 cache (`mac_l1_cache.v`, `36 x RAMB16`) + `m68k_bus16_to_32.v` adapter.
- **Verification:** `make test-m0-unit` (`tb_ddr2_ctrl` @ 50 & 100 MHz, `tb_mac_l1_cache`, `check-licenses`, `check-privacy`, `check_rom.py`).

## M1 — 68040 `TG68K.C`, Q800 MMU/I/O & `quadra800.rom` Verilator Boot
- Extend `TG68K.C` with 68040 opcodes (`MOVEC` 040 regs, `CINV*`/`CPUSH*` wired to `mac_l1_cache`, `MOVE16`, `PFLUSH*`/`PTEST`, 68040 exception stack frames, `FSAVE`/`FRESTORE`).
- Build 27-bit `mac_q800_mmu.v` (RAM `64 MB`, ROM `$4080_0000`, Q800 `$50F0_0000` I/O, NuBus slots `$9-$E`, 68040 transparent translation stub).
- Implement full `VIA2` + Q800 IRQ controller, `SCC` (`$50F0_C000`), and safe `ESP` SCSI + `SWIM2` stubs.
- Write `68k` Boot ROM to calibrate DDR2 (`rd_tap`), unpack LZ4HC `quadra800.rom` + `PMDR`, read factory MAC from G2 SPI flash, and jump to ROM reset vector.
- **Verification:** Unpatched `quadra800.rom` passes startup memory/hardware tests and enters Slot Manager in Verilator (`make test-m1-g2`).
  - `boot_g2.hex`: `1588 / 4096` bytes (`38.8%`), `-m68040 -Os`, single-pass checksum + `WLSC` warm-start magic.
  - `tb_tg68k_040`: PASS (`MOVEC`/`CAAR`/CINV/CPUSH/PFLUSH/PTEST/`MOVE16`/Format `$7`/Line-F, `cyc=675`).
  - `tb_mac_q800_m1`: PASS (`mac_q800_mmu`, `mac_via2`, `mac_q800_io_stubs`, 0 warnings).
  - `tb_panomac_g2_m1`: PASS (`CPUFlag=4`, `BoxFlag=0x18`, `MemTop=0x04000000`, `RomBase=0x40800000`, `HWCfg=0xEC00`, `tc_040=0xC000`, `CINV=1`, `CPUSH=1`, `VIA1=1`, `VIA2=1`, `ESP=1`, `ASC=1`, `MachID=1`, `eth_rst_dropped=0`).
  - Observed Quadra 800 NuBus slot scan order: **`$E -> $D -> $C -> $B -> $A`** (descending; `$F9` DAFB is handled separately before standard BERR scan). `.ENET` stays cleanly in **Slot `$B`** with no conflict against `$9` (DAFB) or `$E` (`.PanoUSB`).

## M2 — `DAFB` Video, Mirror Dual-Head & Slot `$C` `.PanoQD` Blitter
- Implemented Quadra 800 `DAFB` (`$F900_0000` 4 MB VRAM / `$F980_0000` regs) in `rtl/video/mac_dafb_video.v` supporting `512x384` doubled, `640x480`, `800x600`, and `1024x768` (`1/2/4/8/16/24 bpp`, AC842 256×24 CLUT, active-low + extended monitor sense, 32-bit longword `rowbytes` stride, solid black outside `vid_de`, Slot `$C` 16×16 HW cursor overlay, 27-bit DDR2 `BL=4` scanline DMA), feeding `DVI0` and mirrored `DVI1` (`DUAL_HEAD=0`).
- Routed DAFB VBL IRQ to `VIA2` Port A bit 6 (Slot `$0`, fixing `dsBadSlotInt` `0x0033`).
- Added 24-bit/32-bit MMU mode switching to `mac_q800_mmu.v` and `panomac_g2_soc.v` (snooping `MMU32Bit` at `0x0CB2`), plus ESP DMA Select opcodes (`0xC1`/`0xC2`/`0xC3`) in `mac_q800_io_stubs.v`.
- Upgraded `mac_blitter.v` (`MEM_ADDR_W=27`, `L1_IDX_W=11`, `status[24]=1`) and Slot `$C` `.PanoQD` (`fw/slotC_qd/qd_accel.c` 24/32-bit DAFB/ROM/RAM translation), packed into `build/q800_sim_flash_m2.bin` via `mk_sim_flash_g2.py --slotC`.
- **Verification:**
  - `make test-dafb-unit` (`tb_mac_dafb_video`): PASS, 0 warnings (`bursts=151205`, sense `0..3`, VBL IRQ, `1/4/8/16/24 bpp`, multi-row `line_buf1` stride, `black_errs=0`, `mirror_errs=0`).
  - `make test-blitter-g2-unit` (`tb_mac_blitter_g2`): PASS, 0 warnings (27-bit VRAM/RAM, `FILL`/`BLIT`/`EXPAND`/`SCALE`/`YUV2RGB`, `inv_pulses=6`, `inv[10]=1`).
  - `make slotC-decl check-decl-roms`: PASS (`20880 bytes`, `dir_rel=0xFFAE84`, `fhCRC=0x8B371396`, 35 Decl ROM files verified).
  - `make test-m2-g2-verilator` (`tb_panomac_g2_m2`): unpatched `quadra800.rom` boots cleanly to the 8bpp `640x480` rounded-corner desktop stipple with arrow cursor and centered blinking `?` floppy icon (`boot_done=1`, `slotc_uart_ok=1`, `slotc_probe=1`, `SYS_SCRATCH=0x504D4331` `'PMC1'`, `CPUFlag=4`, `BoxFlag=0x18`, `MemTop=0x04000000`, `RomBase=0x40800000`, `Ticks=1902`, `V1_irqs=2673`, `V2_irqs=36`, `DAFB depth=3`, `frames=197`, `mirror_errs=0`, `black_errs=0`, `eth_rst_dropped=0`, `center_non_stipple=508`/`511` blinking `?`).

## M3 — `.PanoUSB` (ULPI USB 2.0 + DDR2 DMA), `46 MB` RAMDisk, KVM & `EASC`/`WM8750`
- Relocate `.PanoUSB` to Slot `$E`, add DDR2 `BL=4` DMA to `ulpi_usb_host.v`, support `46 MB` PanoRAM (NuBus SuperSlot + paged window) and DDC2 UART KVM, and implement `EASC`/`ASC` audio driving `WM8750`.
- **Verification:** Boot Macintosh System 7.5.5 and Mac OS 8.1 from USB/RAMDisk to Desktop in Verilator with audio, HID input, and blitter checks passing.

## M4 — Build-Time `ETH_MODE=SONIC|NUBUS`, `.PanoFPU` 68040 & ISE Timing Closure
- Implement Quadra 800 `DP83932` `SONIC` (`$50F0_A000`, `32-bit` DMA, PROM) and Slot `$B` `.ENET` with Marvell `88E1119R` `100/1000` GMII/MII auto-negotiation under `ETH_MODE=SONIC|NUBUS`.
- Upgrade Slot `$D` `.PanoFPU` and `PanoMath` for 68040 Line-F frames.
- Package `pano_ldr` MultiBoot flash images for G2B (`16 MB`) and G2C (`8 MB`) plus optional standalone raw images.
- **Verification:** Full Verilator regression + Xilinx ISE 14.7 `0` timing errors on both `BOARD=g2b` (`XC6SLX150-2`) and `BOARD=g2c` (`XC6SLX100-3`).

## M5 — Stretch Goals
1. **Clean-Room Pipelined 68040 Core:** Native 32-bit core plugging directly into the 32-bit L1 cache bus.
2. **Hardware 68040 Table-Walking MMU:** ATC + page table walker enabling Mac OS Virtual Memory.
3. **Hardware 68040 FPU Core:** Native IEEE extended-precision pipeline replacing Line-F emulation.
4. **Extended Dual-Head Desktop (`DUAL_HEAD=1`):** Independent Slot `$C` framebuffer scanout on `DVI1`.
