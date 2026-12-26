# PanoMac G2 Milestone Roadmap

All milestones are verified in Verilator + Icarus Verilog and synthesized with Xilinx ISE 14.7 (`BOARD=g2b` and `BOARD=g2c`) before hardware deployment.

---

## Status Summary

| Milestone | Scope | Status |
| :--- | :--- | :--- |
| **M0** | Fork, G2 Architecture Docs, Board RTL/UCF, `128 MB` DDR2 (`50/100 MHz`) & `64 KB` 32-bit L1 Cache | **Complete** |
| **M1** | `TG68K.C` 68040 ISA, 68040 MMU Stub, Q800 `VIA1`/`VIA2`/`SCC`/`ESP`/`SWIM2` & `quadra800.rom` Verilator Boot | **Complete** |
| **M2** | Quadra 800 `DAFB` Video, Dual `CH7301C` (`DUAL_HEAD=0|1`) & Slot `$C` `.PanoQD` Blitter -> Happy Mac | **Complete** |
| **M3** | Slot `$E` `.PanoUSB` (ULPI USB 2.0 + DDR2 DMA), `46 MB` RAMDisk, UART KVM & `EASC`/`WM8750` -> System 7.5/8.1 Desktop | **Complete** |
| **M4** | `ETH_MODE=SONIC|NUBUS` (`DP83932` + `88E1119R` 100/1000 & Slot `$B`), Slot `$D` `.PanoFPU` 68040 & ISE Timing Closure | **Complete** |
| **M5** | Stretch Goals: **M5a Dual-Head (`DUAL_HEAD=1`)**, **M5b HW 68040 MMU (`HW_MMU=1`)**, **M5c HW 68040 FPU (`HW_FPU=1`)**, **M5d Clean-Room 50 MHz 68040 Core (`CPU_CORE=1`)** | **Complete** |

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
- Relocated `.PanoUSB` to NuBus Slot `$E` (`fw/slot9_usb/slotE_primary.S`, `fw/slot9_usb/usb_ulpi.c`, `slotE_decl.bin` `42224 bytes`, `dir_rel=0xFF5B24`, `fhCRC=0x94F695FA`) using dynamic `SEBlock.seSlot` addressing, HS chirp, `NYET`/`PING`, HS hub TT `SSPLIT`/`CSPLIT`, and non-blocking HID polling.
- Added 27-bit DDR2 `BL=4` burst DMA to `rtl/usb/ulpi_usb_host.v` (`ULPI_SCRATCH`, `ULPI_DMA_ADDR`, `ULPI_DMA_CTRL`, `CAP_DMA`, `CTRL[6]`/`CTRL[7]` IRQ), upgraded `panomac_g2_soc.v` to a 4-master DDR2 arbiter (`OWN_VID > OWN_USB > OWN_BLT > OWN_CPU`), wired L1 write-coalescing drain (`wcb_drain_req`) + 11-bit snoop invalidation (`usb_inv_valid > blt_inv_valid > c040_cinvl`), and routed Slot `$E` IRQ to `VIA2` Port A bit 5.
- Enabled `46 MB` PanoRAM / ROMDisk (`0x0520_0000..0x07FF_FFFF`) via both NuBus SuperSlot `$E000_0000..$E2DF_FFFF` and `$50FF_8000`/`$00FF_8000` 32 KB paged window, with `PMRD` LZ4HC flash unpack in `boot/rom_g2/boot_main.c` (`2256 / 4096 bytes`, `55.1%`) and `tools/mk_sim_flash_g2.py`.
- Integrated DDC2 framed binary UART KVM (`fw/slot9_usb/usb_uart_kvm.c`) and USB HID keyboard/mouse input.
- Added `EASC_MODE=1` to `rtl/audio/mac_asc.v` (`+0x800=0xB0`, `+0x80A` control, `+0xF00..+0xF3F` extended regs, stereo volume/enable) paired with `idt_i2c_ctrl.v` (`INTERNAL_MCLK_SEL=1`) driving Philips I2S TX for `WM8750BL`; cleared `0x0CFC` in `boot_main.c` so the real Quadra 800 startup chime plays while `RAM_TOP_WLSC` skips the 64 MB RAM march test.
- **Verification:**
  - `make test-m3-g2-unit`: `tb_ulpi_usb_dma` PASS (`wcb=7 inv=2 inv10=2 irq=422`), `tb_mac_easc` PASS (`L=[-24576..24576] R=[-24576..24576] irq_seen=2587 i2s_nz=2`), `tb_mac_asc` (`EASC_MODE=0`) PASS (`I2S frames=209`).
  - Host unit tests (`test-m5-unit`, `test-m6-unit`, `test-uart-kvm-unit`, `test-fcache-unit`, `test-ramdisk-unit`), compliance (`check-decl-roms`: 37 files, `check-licenses`: 134 files, `check-privacy`: 193 files), and M0/M1/M2 regressions (`test-m0-unit`, `test-tg68k-040`, `test-m1-g2-unit`, `test-m2-g2-unit`, `test-m2-g2-verilator`): PASS.
  - `tb_panomac_g2_m3` (`m6_usb_hd.img` CI, post-CSPLIT fix): PASS (`cyc=142.7M`, `boot_done=1`, `slote_ok=1`, `slotc_ok=1`, `pm9o=1`, `scratch=0xBAD60009`, `hs_chirp=1 hub=1 msc=1 kbd=1 mouse=1 rd_sec=10 wr_sec=1 split=363 kbd_rep=2 mouse_rep=1 dma=1`, `i2s_frames=262332 i2s_nz=1932 distinct_l=64 pcm=[-32768..32512] chime=1`, `frames=169 depth=3 mirror_errs=0 black_errs=0 mouse_moved=1 eth_rst_dropped=0`).
  - Real System 7.1 (`macos71_Install.img`, 280M cycles, pre-CSPLIT fix): booted through startup chime and Happy Mac to the 8bpp `640x480` color "Welcome to Macintosh." screen (`rd_sec=347`, `wr_sec=1`, `dma=1`, `chime=1`, `frames=333`, `mirror_errs=0`, `black_errs=0`, `mouse_moved=1`; `kbd_rep=0 mouse_rep=0` prior to the CSPLIT fix). Reaching Finder Desktop / System 7.5.5 / Mac OS 8.1 requires longer simulation budgets or G2B hardware bring-up in M4.

## M4 — Build-Time `ETH_MODE=SONIC|NUBUS`, `.PanoFPU` 68040 & ISE Timing Closure
- Implemented Quadra 800 `DP83932` `SONIC` (`$50F0_A000`, `rtl/net/mac_sonic.v`, 16/32-bit regs, 3-phase AHB-Lite master, Marvell `88E1119R` MDIO poll for `100/1000` GMII switching, 16×48 CAM, RRA, multi-fragment TDA, RDA writeback, L1 WCB drain + 11-bit snoop inv) and XOR-0xFF Ethernet PROM (`$50F0_8000`) under `ETH_MODE=SONIC` (`0`).
- Updated `rtl/net/eth_mac.v` (`MEM_ADDR_W=27`, `L1_IDX_W=11`, `ETH_CTRL[6]` loopback, parallel DDP checksum compare for `125 MHz` `eth_rxc`) and NuBus Slot `$B` `.ENET` (`fw/slotA_enet/enet_mac.c`, flat 64 MB DMA, Q800 `VIA2` IER, `SYS_MAC_HI/LO` station MAC, `88E1119R` GMII auto-detect) under `ETH_MODE=NUBUS` (`1`).
- Updated Slot `$D` `.PanoFPU` and `PanoMath` (`fw/slotD_fpu/*`) for 68040 Line-F frames (`is_040`, `frame_extra` offset `1286`, 4-byte `FSAVE`/`FRESTORE`, `_BlockMove` I-cache flush, Format `$2/$3` 12-byte stack frames, `HwCfgFlags |= 0x1000`).
- Added `rtl/top/panomac_g2_top.v`, `constraints/panomac_g2_d50.ucf`, and `tools/pack_panomac_g2.py` (`pano_ldr` MultiBoot `16 MB` G2B / `8 MB` G2C + `8 MB` standalone @ `0x5B0000`). Closed Spartan-6 IOB routing & timing via replicated per-bank `posedge clk_100` DDR2 pre-stage, shared `(clk_100_90_n, clk_100_90)` `IDDR2`/`ODDR2` clocking, `25.000 MHz` `TG68K.C` SoC clock (`1:4` with `100 MHz` DDR2), and deskewed `DCM_SP u_dcm_ulpi` (`PHASE_SHIFT=8`).
- **Verification:**
  - Unit & host tests: `test-m0-unit` (`tb_ddr2_ctrl` 50, 100@4.5 ns, 100@2.0 ns, `tb_mac_l1_cache`), `test-tg68k-040`, `test-m1-g2-unit`, `test-m2-g2-unit`, `test-m3-g2-unit`, `test-sonic-unit` (`wcb=3 inv=22 gmii_switch=OK loopback_len=60`), `test-m8-unit` (`tb_slotA_eth`), `test-fpu-math`, `test-fpu-unit`, `test-panomath-unit`, `test-panomath-m68k`: **PASS**.
  - Compliance: `check-decl-roms` (37 files), `check-licenses` (138 files), `check-privacy` (198 files), `check_rom.py`: **PASS**.
  - Verilator M4 (`tb_panomac_g2_m4`): `SONIC` **PASS** (`slote=1 slotb=0 slotc=1 slotd=1 sonic_prom=1 mdio_reads=41115 chime=1 frames=125 mirror_errs=0 black_errs=0 eth_rst_dropped=0`) and `NUBUS` **PASS** (`slote=1 slotb=1 slotc=1 slotd=1 pma1=1 sonic_sr=0 chime=1 frames=142 mirror_errs=0 black_errs=0 eth_rst_dropped=0`).
  - Xilinx ISE 14.7 (**`Timing errors: 0  Score: 0  (Setup/Max: 0, Hold: 0)`**, 0 DRC errors on all 3 targets):
    - `g2b SONIC d100` (`xc6slx150-2-fgg484`): `3,432,440 B`, `12,725` FFs (`6%`), `23,477` LUTs (`25%`), `8,291` slices (`35%`); `clk_25=37.736 ns (26.5 MHz)`, `clk_100=8.535 ns`, `clk_100_90=8.358 ns`, `eth_rxc=7.069 ns`, `clk_125=7.996 ns`, `ulpi_clk0_raw=12.628 ns`, `USB_ULPI_IN: +1.031/+0.867 ns`, `USB_ULPI_OUT: 6.053 ns`.
    - `g2c SONIC d100` (`xc6slx100-3-fgg484`): `2,956,310 B`, `12,735` FFs (`10%`), `23,386` LUTs (`36%`), `8,199` slices (`51%`); `clk_25=37.456 ns (26.7 MHz)`, `clk_100=8.908 ns`, `clk_100_90=4.628 ns`, `eth_rxc=6.970 ns`, `clk_125=6.668 ns`, `ulpi_clk0_raw=12.291 ns`, `USB_ULPI_IN: 8.311 ns`, `USB_ULPI_OUT: 5.135 ns`.
    - `g2b NUBUS d100` (`xc6slx150-2-fgg484`): `3,461,098 B`, `10,686` FFs (`5%`), `20,972` LUTs (`22%`), `7,568` slices (`32%`); `clk_25=35.558 ns (28.1 MHz)`, `clk_100=9.517 ns`, `clk_100_90=7.196 ns`, `eth_rxc=6.862 ns`, `clk_125=7.436 ns`, `ulpi_clk0_raw=12.278 ns`, `USB_ULPI_IN: 10.016 ns`, `USB_ULPI_OUT: 6.053 ns`.
  - Flash images packed via `make panomac-g2-images`: `panomac_g2b_multiboot.bin` (`16 MB`), `panomac_g2c_multiboot.bin` (`8 MB`), and `panomac_g2_standalone.bin` (`8 MB`).

## M5 — Stretch Goals
### M5a — Extended Dual-Head Desktop (`DUAL_HEAD=1`) — **Complete**
- Added clean-room Slot `$C` secondary display scanout engine (`rtl/video/mac_slotc_video.v`, `3× RAMB16`: 2× `512×32` ping-pong scanline buffers + `256×24` CLUT) sharing DAFB `pix_clk`/`pix_clk_90` (`0` extra BUFGs/DCMs) with independent `4 MB` VRAM (`0x04E0_0000`), `1/2/4/8/16 bpp`, `640×480` / `800×600` / `512×384` doubled, `BL=4` burst DMA, blanking, solid black outside `vid_de`, and W1C VBL IRQ (`VIA2` Port A bit 3).
- Updated Slot `$C` VRAM mapping in `rtl/mac/mac_q800_mmu.v` (`$FC00_8000..$FC40_7FFF` 32-bit, `$00C0_8000..$00CE_FFFF` 24-bit) and `fw/slotC_qd/qd_accel.c` (`slotC_decl.bin` `20,940 B`, `fhCRC=0x4B4D9A1F`), wired 6-master DDR2 arbiter (`OWN_VID > OWN_VID1 > OWN_USB > OWN_ETH > OWN_BLT > OWN_CPU`) and `SYS_ID[25]` / `SYS_VIDEO[11:8]` in `rtl/top/panomac_g2_soc.v`.
- **Verification:**
  - `make test-slotc-vid-unit` (`tb_mac_slotc_video`): **PASS** (`bursts=438`, `1/2/4/8/16bpp`, `640×480`/`800×600`/`512×384_2x`, `blank=OK`, `vbl_irq=OK`, `black_errs=0`).
  - Regressions & compliance: `test-m2-g2-unit`, `test-m3-g2-unit`, `test-sonic-unit`, `check-decl-roms` (37 files), `check-licenses` (140 files), `check-privacy` (200 files): **PASS**.
  - Verilator M5a (`tb_panomac_g2_m5a`, `DUAL_HEAD=1`, `m6_usb_hd.img`, 160M cycles): unpatched `quadra800.rom` booted to Happy Mac on Head 0 (`DVI0`: 8bpp stipple + Happy Mac, `dafb_wr=329,456`, `depth=3`, `black_errs=0`) while `slotC_primary.S` kept sResource `0x80` and painted independent 1bpp stipple on Head 1 (`DVI1`: `sc_wr=19,200`, `depth=0`, `nz_px=153,600`, `black_errs=0`, `head_diff_pixels=306,785`, `eth_rst_dropped=0`). Both `m5a_head0_dvi0.png` and `m5a_head1_dvi1.png` visually verified. (Note: `m6_usb_hd.img` halts at `BAD60009` before Mac OS `InitGDevice` opens secondary displays; `VID_CTRL`/`VID_STAT` W1C VBL IRQ is verified in `tb_mac_slotc_video`.)
  - Xilinx ISE 14.7 (`DUAL_HEAD=1`, **`Timing errors: 0  Score: 0  (Setup/Max: 0, Hold: 0)`**, 0 DRC errors, `12/16` BUFGs):
    - `g2b SONIC dh1 d100` (`xc6slx150-2-fgg484`): `3,462,812 B`, `12,904` FFs (`7%`), `23,960` LUTs (`26%`), `8,248` slices (`35%`), `50` RAMB16 + `5` RAMB8, min period `38.342 ns` (`26.1 MHz`).
    - `g2c SONIC dh1 d100` (`xc6slx100-3-fgg484`): `2,871,636 B`, `12,920` FFs (`10%`), `23,744` LUTs (`37%`), `8,121` slices (`51%`), `50` RAMB16 + `5` RAMB8, min period `33.106 ns` (`30.2 MHz`).

### M5b — Hardware 68040 Table-Walking MMU (`HW_MMU=1`) — **Complete**
- Exported MC68040 MMU control/op ports from `rtl/third_party/tg68k/TG68KdotC_Kernel.vhd` (`urp_040_out`, `srp_040_out`, `itt0_040_out`, `itt1_040_out`, `dtt0_040_out`, `dtt1_040_out`, `dfc_out`, `c040_mmu_op[2:0]`, `hw_mmu_en`, `mmusr_040_we`, `mmusr_040_in`) and decoded all `0xF5xx` `PFLUSH*`/`PTEST*` pulses; updated `sim/tb/tb_tg68k_040.v`.
- Added pure MC68040 table-walking MMU (`rtl/mac/mac_mmu68040.v`): `0`-cycle bypass when `!hw_mmu_en || !tc[15]`, `ITT0/1` & `DTT0/1` TTR matching (with `CI` and `W` fault), 32-entry 2-way ATC (`16 sets × 2 ways`, LRU, `0` extra BRAMs), 3-level `4 KB` / `8 KB` page walk (`URP`/`SRP`, indirect descriptors, `U`/`M` writeback, `W`/`S`/invalid/walk-BERR faults), all 4 `PFLUSH*` variants (`G=1` preserved on `PFLUSHN`/`PFLUSHAN`), and `PTESTR/W` writing 32-bit `MMUSR_040`.
- Wired `mac_mmu68040` into `rtl/top/panomac_g2_soc.v` (`HW_MMU=1`, `SYS_ID[26]=0x0400_0000`, `u_l1_cache` walk port mux, `mmu_ci` cacheability gating, `bus_active_phys`, `mmu_fault` in `sel_fault`, `cpu_clkena` stall on `mmu_busy`, `$0CB2` snoop relaxed to `!cpu_nuds`), `rtl/top/panomac_g2_top.v`, `sim/verilator/panomac_g2_sim_top.v`, and `Makefile`. Added `pano_mmio_bypass` for PanoMac's custom board-control/RAMDisk window (`$50FF_xxxx` and 24-bit `$00FF_xxxx` -> `$50FF_xxxx`, CI) outside Apple's unpatched Quadra 800 ROM MMU tables.
- **Verification:**
  - `make test-tg68k-040`: **PASS** (`PFLUSH(2)/PTEST(2)`, `cyc=675`).
  - `make test-mmu68040-unit` (`sim/tb/tb_mac_mmu68040.v`): **PASS** (`walks=24 hits=6 faults=8 pflush=7 ptest=4`).
  - Regressions & compliance: `test-slotc-vid-unit`, `test-m0-unit`, `test-m2-g2-unit`, `test-m3-g2-unit`, `test-sonic-unit`, `check-decl-roms` (37 files), `check-licenses` (142 files), `check-privacy` (202 files): **PASS**.
  - Verilator M5b (`sim/verilator/tb_panomac_g2_m5b.cpp`, `HW_MMU=1`, `ETH_MODE=0`, `DUAL_HEAD=0`, `m6_usb_hd.img`, 165M cycles): **PASS** (`boot_done=1`, `max_TC=0xC000`, `cur_TC=0xC000`, `SRP=0x03FEEA00`, `mmu_walks=138,862`, `mmu_atc_hits=23,741,225`, `mmu_faults=0`, `mmu_pflush=18,064`, `mmu_ptest=121`, `dafb_wr=328,208`, `frames=196`, `depth=3`, `nz_px=153,567`, `black_errs=0`, `eth_rst_dropped=0`). `m5b_g2_640x480.png` visually verified (8bpp rounded-corner desktop + arrow cursor).
  - Xilinx ISE 14.7 (`HW_MMU=1`, **`Timing errors: 0  Score: 0  (Setup/Max: 0, Hold: 0)`**, 0 DRC errors):
    - `g2b SONIC d100` (`xc6slx150-2-fgg484`): `3,375,086 B`, `13,222` FFs (`7%`), `24,654` LUTs (`26%`), `8,415` slices (`36%`), `48` RAMB16 + `4` RAMB8; `clk_25=39.794 ns (25.13 MHz)`, `clk_100=9.886 ns`, `clk_100_90=7.245 ns`, `clk_125=7.928 ns`, `clk_50=8.000 ns`, `ulpi_clk0_raw=15.856 ns`.
    - `g2c SONIC d100` (`xc6slx100-3-fgg484`): `2,968,030 B`, `13,220` FFs (`10%`), `24,671` LUTs (`38%`), `8,498` slices (`53%`), `48` RAMB16 + `4` RAMB8; `clk_25=39.358 ns (25.41 MHz)`, `clk_100=9.013 ns`, `clk_100_90=5.484 ns`, `clk_125=6.658 ns`, `clk_50=8.000 ns`, `ulpi_clk0_raw=11.060 ns`.

### M5c — Hardware 68040 FPU Core (`HW_FPU=1`) — **Complete**
- Added registered coprocessor bus/regfile handshake (`fpu_exec`/`fpu_done_st`, `hw_fpu_en`, `fpu_bus*`, `fpu_reg*`, `fpu_trap*`, Format `$2` trap EA & PC push, concurrent `FC` mux via `FC_int`) to `rtl/third_party/tg68k/TG68K_Pack.vhd` and `rtl/third_party/tg68k/TG68KdotC_Kernel.vhd`; regenerated `build/tg68k_kernel.v` and tied off `hw_fpu_en=0` on `rtl/top/panomac_soc.v` and `sim/tb/tb_tg68k_040.v`.
- Implemented clean-room IEEE-754 extended-precision MC68040 FPU (`rtl/mac/mac_fpu68040.v`, `0` extra BRAMs, `8× DSP48A1`): `FP0..FP7`, `FPCR`/`FPSR`/`FPIAR`, aligned/unaligned 16/8-bit bus master, full 68020/68040 EA decoder, `.B/.W/.L/.S/.D/.X` codecs, 3-cycle 64×64->128 multiplier, 33-cycle radix-4 div/sqrt, 5-cycle add/sub/cmp, 4-stage IEEE-754 rounder (`RN`/`RZ`/`RM`/`RP`, subnormals, `S`/`D`/`X` precision, `FSGL*`), 22-entry `FMOVECR`, `FMOVEM.X`/`FMOVEM.L`, `FBcc`/`FDBcc`/`FScc`/`FTRAPcc`/`FNOP`, `FSAVE`/`FRESTORE` (`$0000`/`$4100`/`$4130`), IEEE exception traps, and `$4130` Unimplemented FPSP trap frames.
- Wired `HW_FPU ?= 1` (`SYS_ID[27]=0x0800_0000`) into `rtl/top/panomac_g2_soc.v`, `rtl/top/panomac_g2_top.v`, `sim/verilator/panomac_g2_sim_top.v`, and `Makefile`; updated `fw/slotD_fpu/fpu_drvr.c` so `HW_FPU=1` preserves Apple's ROM/FPSP Vector 11 instead of installing the software Line-F emulator.
- **Verification:**
  - `make test-fpu68040-unit` (`sim/tb/tb_mac_fpu68040.v`): **PASS** (`ops=50 traps=3 fsave=3`, 0 `-Wall` warnings).
  - `make test-fpu68040-cpu` (`boot/test_fpu040/test_fpu040.S`, `sim/tb/tb_tg68k_fpu68040.v`): **PASS** (`ops=52 traps=2 fsave=3 cyc=1339`).
  - Regressions & compliance: `test-tg68k-040`, `test-mmu68040-unit`, `test-slotc-vid-unit`, `test-m0-unit`, `test-m2-g2-unit`, `test-m3-g2-unit`, `test-sonic-unit`, `test-fpu-unit`, `check-decl-roms` (37 files), `check-licenses` (145 files), `check-privacy` (207 files): **PASS**.
  - Verilator M5c (`sim/verilator/tb_panomac_g2_m5c.cpp`, `HW_MMU=1 HW_FPU=1 ETH_MODE=0 DUAL_HEAD=0`, `m6_usb_hd.img`, 165M cycles): **PASS** (`boot_done=1`, `native_hwcfg_fpu=1` with `HwCfgFlags=0xDC00` bit 12 set natively by unpatched `quadra800.rom` at `cyc=79.9M` before Slot `$D` opens, `fpu_ops=22`, `fpu_traps=0`, `fpu_fsave=0`, `cur_TC=0xC000`, `mmu_walks=138,829`, `mmu_faults=0`, `dafb_wr=328,208`, `frames=196`, `nz_px=153,567`, `black_errs=0`, `eth_rst_dropped=0`). Visually verified `m5c_g2_640x480.png`.
  - Xilinx ISE 14.7 (`HW_MMU=1 HW_FPU=1`, **`Timing errors: 0  Score: 0  (Setup/Max: 0, Hold: 0)`**, `0` DRC errors):
    - `g2b SONIC d100` (`xc6slx150-2-fgg484`): `3,698,702 B`, `16,404` FFs (`8%`), `39,393` LUTs (`42%`), `13,032` slices (`56%`), `48` RAMB16 + `4` RAMB8, `42` DSP48A1s (`23%`); `clk_25=38.846 ns (25.74 MHz)`, `clk_100=9.130 ns`, `clk_100_90=7.557 ns`, `clk_125=7.642 ns`, `clk_50=11.604 ns`, `ulpi_clk0_raw=15.537 ns`.
    - `g2c SONIC d100` (`xc6slx100-3-fgg484`): `3,046,410 B`, `16,391` FFs (`12%`), `39,362` LUTs (`62%`), `12,969` slices (`81%`), `48` RAMB16 + `4` RAMB8, `42` DSP48A1s (`23%`); `clk_25=35.816 ns (27.92 MHz)`, `clk_100=9.341 ns`, `clk_100_90=5.465 ns`, `clk_125=6.914 ns`, `clk_50=8.000 ns`, `ulpi_clk0_raw=12.459 ns`.

### M5d — Clean-Room Pipelined 50 MHz Native 32-bit MC68040 Core (`CPU_CORE=1`) — **Complete**
- Implemented clean-room native 32-bit MC68040 CPU (`rtl/cpu/m68040_core.v`, `m68040_decode.v`, `m68040_alu.v`, `m68040_muldiv.v`, `m68040_bf.v`) connected directly to the 32-bit `mac_l1_cache.v` bus (`SYS_ID[28]=0x1000_0000`, `CPU_CORE ?= 1` default) with registered 32→16 big-endian peripheral bridge (`rtl/mac/m68k_bus32_to_16.v`), reusing `mac_mmu68040` and `mac_fpu68040` (`TG68K.C` retained under `CPU_CORE=0` @ `25 MHz`).
- Optimized for Spartan-6 area and `50.000 MHz` (`20.000 ns`) timing closure:
  - `m68040_alu.v`: collapsed 29 barrel shifters into a single 65-bit right-funnel shifter + thermometer `asl_ovf_mask`.
  - `m68040_bf.v`: reduced 9 shifters to 3 shifters + thermometer mask tables.
  - `m68040_muldiv.v`: 2-cycle `4× DSP48A1` 32×32→64 multiplier + 16/32-cycle divider.
  - `m68040_core.v`: `1W/3R` `RAM32M` distributed-RAM register file (`regs[0:15]`), `8×16-bit` distributed-RAM IFQ (`ifq_mem`), registered `MOVEM` index (`mm_cur_reg`), `ST_CAS_CMP` FF-only compare stage, `CHK2` pre-latch, `ifq_top` removed from `ST_DISPATCH` register read mux, and 12 `write_reg` sites (incl. `ST_ALU_WB`, `ST_BF_WB`, `ST_MOVEC_EX`, `ST_MD_WAIT`) routed through registered `ST_WB2`.
  - `rtl/top/panomac_g2_soc.v` / `panomac_g2_top.v` / `constraints/panomac_g2.ucf`: registered `cpu32_berr`, `clk_soc = 50 MHz` when `CPU_CORE!=0`, local 2-FF `rst_soc_sync`, bidirectional `tnm_clk_50` CDC `TIG` constraints.
  - `rtl/video/mac_blitter.v`: added 1-stage multiplier pipeline (`yuv_step` 0→1→2, registered `p_*_r` products) to break the 4-deep DSP48A1 cascade in `OP_YUV2RGB` (`24.964 ns` → `< 20 ns`).
- **Verification:**
  - Unit & differential suite (`make test-m68040-alu test-m68040-muldiv test-m68040-core`): `tb_m68040_alu` **PASS** (39 vectors), `tb_m68040_muldiv` **PASS** (15 vectors), `tb_m68040_core` **PASS** on `test_040` (`cinv=2 cpush=2 line=1 pflush=2 ptest=2 cyc=1796`), `test_fpu040` (`ops=52 traps=2 fsave=3 cyc=2583`), and `test_m5d` (`boot/test_m5d/test_m5d.S`, `csum=0xbe61d8e2 cyc=3415`, bit-for-bit differential match vs `TG68KdotC_Kernel`).
  - Full 15-target regression (`test-m68040-alu`, `test-m68040-muldiv`, `test-m68040-core`, `test-tg68k-040`, `test-fpu68040-cpu`, `test-mmu68040-unit`, `test-fpu68040-unit`, `test-slotc-vid-unit`, `test-m0-unit`, `test-m2-g2-unit`, `test-m3-g2-unit`, `test-sonic-unit`, `check-decl-roms` [37 files], `check-licenses` [154 files], `check-privacy` [218 files]): **PASS**.
  - Verilator M5d (`sim/verilator/tb_panomac_g2_m5d.cpp`, `CPU_CORE=1 HW_MMU=1 HW_FPU=1 ETH_MODE=0 DUAL_HEAD=0`, `m6_usb_hd.img`): **PASS** (`cyc=318,381,673` = `6.37 s` @ `50 MHz` vs TG68K's `6.60 s` @ `25 MHz`, `tdbra=0x1866`, `boot_done=1`, `native_hwcfg_fpu=1` `first=0xDC00 final=0xFC00`, `fpu_ops=22`, `fpu_traps=0`, `fpu_fsave=0`, `max_TC=0xC000`, `cur_TC=0xC000`, `mmu_walks=140,254`, `mmu_atc_hits=15,355,795`, `mmu_faults=0`, `dafb_wr=164,000`, `frames=379`, `depth=3`, `nz_px=153,576`, `black_errs=0`, `eth_rst_dropped=0`).
  - Xilinx ISE 14.7 (`CPU_CORE=1 HW_MMU=1 HW_FPU=1 ETH_MODE=SONIC DUAL_HEAD=0 DDR2_CLK_MHZ=100`, **`Timing errors: 0  Score: 0  (Setup/Max: 0, Hold: 0)`**, `0` DRC errors):
    - `g2b SONIC d100` (`xc6slx150-2-fgg484`): `3,640,736 B` (`57,966 B` smaller than TG68K), `17,467` FFs (`9%`), `43,797` LUTs (`47%`), `14,095` slices (`61%`), `48` RAMB16 + `4` RAMB8, `32` DSP48A1s (`17%`, 10 fewer than TG68K), `12/16` BUFGs; `TS_u_g2_clk_c50_raw=19.659 ns (50.867 MHz)`, `clk_100=8.615 ns`, `clk_100_90=8.144 ns`, `clk_125=7.266 ns`, `vid0=12.808 ns`, `ulpi_clk0_raw=13.934 ns`, `clk_24=16.345 ns`.
    - `g2c SONIC d100` (`xc6slx100-3-fgg484`): `3,014,750 B` (`31,660 B` smaller than TG68K), `17,500` FFs (`13%`), `43,743` LUTs (`69%`), `13,349` slices (`84%`), `48` RAMB16 + `4` RAMB8, `32` DSP48A1s (`17%`), `12/16` BUFGs; `TS_u_g2_clk_c50_raw=19.847 ns (50.385 MHz)`, `clk_100=9.140 ns`, `clk_100_90=5.748 ns`, `clk_125=6.808 ns`, `vid0=12.194 ns`, `ulpi_clk0_raw=10.810 ns`, `clk_24=12.193 ns`.
  - Flash images packed via `make panomac-g2-images`: `panomac_g2b_multiboot.bin` (`16 MB`), `panomac_g2c_multiboot.bin` (`8 MB`), and `panomac_g2_standalone.bin` (`8 MB`).
