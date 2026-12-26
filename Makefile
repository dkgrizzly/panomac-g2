# SPDX-License-Identifier: GPL-3.0-or-later
# PanoMac — Top-Level Build & Verification Makefile

SHELL := /bin/bash

G1_PART      := xc3s1600e-5-fg320
ISE_SETTINGS ?= /opt/Xilinx/14.7/ISE_DS/settings64.sh
IVERILOG     ?= iverilog
VVP          ?= vvp
VERILATOR    ?= verilator
GHDL         ?= ghdl
PYTHON       ?= python3
M68K_PREFIX  ?= m68k-linux-gnu-
M68K_AS      := $(M68K_PREFIX)as
M68K_CC      := $(M68K_PREFIX)gcc
M68K_LD      := $(M68K_PREFIX)ld
M68K_OBJCOPY := $(M68K_PREFIX)objcopy
M68K_SIZE    := $(M68K_PREFIX)size
BUILD_DIR    := build
MAC_ROM      ?= $(BUILD_DIR)/mac_iici.rom
UART_DEBUG   ?= 1

TG68K_VHDL_SRCS := \
	rtl/third_party/tg68k/TG68K_Pack.vhd \
	rtl/third_party/tg68k/TG68K_ALU.vhd \
	rtl/third_party/tg68k/TG68KdotC_Kernel.vhd

PANOMAC_M1_VERILOG := \
	rtl/top/panomac_soc.v \
	rtl/mac/mac_mmu_addr.v \
	rtl/mac/mac_pmmu_stub.v \
	rtl/mac/mac_l1_cache.v \
	rtl/mac/m68k_ahb_bridge.v \
	rtl/mac/mac_via1.v \
	rtl/mac/mac_rtc_pram.v \
	rtl/mac/mac_rbv.v \
	rtl/mac/mac_io_stubs.v \
	rtl/video/dp_bram_512x32.v \
	rtl/video/mac_rbv_video.v \
	rtl/video/mac_blitter.v \
	rtl/periph/gpio_ctrl.v \
	rtl/periph/uart_dbg.v \
	rtl/periph/mac_fpu_math.v \
	rtl/mem/spi_master.v \
	rtl/audio/idt_i2c_ctrl.v \
	rtl/audio/mac_asc.v \
	rtl/usb/isp1760_bridge.v \
	rtl/net/dp_bram_8x32.v \
	rtl/net/eth_crc32.v \
	rtl/net/eth_crc32_8b.v \
	rtl/net/eth_mdio.v \
	rtl/net/eth_mac.v

.PHONY: help check-rom check-licenses check-privacy check-decl-roms test-smoke smoke-g1-bit tg68k-xst-check \
        test-ddr2-unit test-l1-cache-unit test-m0-unit \
        boot-g2 test-tg68k-040 test-m1-g2-unit test-m1-g2-verilator test-m1-g2 \
        test-dafb-unit test-blitter-g2-unit test-m2-g2-unit test-m2-g2-verilator test-m2-g2 \
        test-fpu68040-unit test-fpu68040-cpu test-m5c-g2-verilator test-m5c-g2 \
        tg68k-verilog boot-rom slot9-decl slotA-decl slotC-decl slotD-decl slotE-decl \
        test-m1-unit test-m2-unit test-m3-unit test-lpddr-unit test-m4-unit test-m5-unit test-m6-unit test-m7-unit test-m8-unit test-blitter-unit test-fpu-math \
        test-m1-verilator test-m2-verilator test-m3-verilator test-m4-verilator test-m5-verilator test-m6-verilator test-m7-verilator test-m8-verilator test-blitter-verilator \
        panomac-m1-xst-check panomac-m2-xst-check panomac-m3-xst-check panomac-m3-par-check \
        panomac-m4-xst-check panomac-m5-xst-check panomac-m6-xst-check panomac-m7-xst-check panomac-m8-xst-check \
        panomac-g1-bit spi-over-jtag-g1-bit panomac-g1-images test-romdisk-verilator \
        panomac-cdev panomath-cdev test-cdev-unit test-panomath-unit test-panomath-m68k clean

help:
	@echo "PanoMac Targets:"
	@echo "  make check-rom          - Verify build/mac_iici.rom (512 KB, warn on checksum mismatch)"
	@echo "  make test-smoke         - Run Icarus Verilog smoke testbench"
	@echo "  make test-m1-unit       - Run M1 Icarus unit tests (L1 cache, MMU, PMMU stub)"
	@echo "  make test-m2-unit       - Run M2 Icarus unit tests (VIA1, RTC/PRAM, RBV, SCC)"
	@echo "  make test-m3-unit       - Run M3 Icarus unit tests (RBV video, Ariel CLUT, 1/4/8bpp)"
	@echo "  make test-m4-unit       - Run M4 Icarus unit tests (NuBus Slot 9 ISP1760 bridge)"
	@echo "  make test-m5-unit       - Run M5 host unit tests (USB HID parser & Mac keymap)"
	@echo "  make test-m6-unit       - Run M6 host unit tests (USB BOT/APM/SCSI TIB)"
	@echo "  make test-m7-unit       - Run M7 Icarus unit tests (ASC wavetable/FIFO/I2S)"
	@echo "  make test-m8-unit       - Run M8 Icarus unit tests (NuBus Slot A eth_mac bridge/loopback)"
	@echo "  make test-m1-verilator  - Run M1 full-SoC Verilator test with 68k boot stub"
	@echo "  make test-m2-verilator  - Run M2 unpatched Mac IIci ROM boot in Verilator"
	@echo "  make test-m3-verilator  - Capture M3 640x480 & 512x384@1024x768 frames in Verilator"
	@echo "  make test-m4-verilator  - Verify Slot 9 Decl ROM & .PanoUSB9 open in Verilator"
	@echo "  make test-m5-verilator  - Verify USB hub + HID keyboard/mouse in Verilator"
	@echo "  make test-m6-verilator  - Boot USB BOT HD + UFI floppy + _SCSIDispatch in Verilator"
	@echo "  make test-m7-verilator  - Verify Mac IIci startup chime on I2S pins in Verilator"
	@echo "  make test-m8-verilator  - Verify Slot A .ENET Decl ROM & MII loopback in Verilator"
	@echo "  make check-licenses     - Verify SPDX GPL-3.0-or-later headers"
	@echo "  make check-privacy      - Verify no private LAN IPs or hardware MACs"
	@echo "  make check-decl-roms    - Verify Decl ROMs do not hardcode NuBus slot bases"
	@echo "  make smoke-g1-bit       - Build G1 XC3S1600E smoke bitstream via ISE XST"
	@echo "  make tg68k-xst-check    - Verify TG68K.C 68020 synthesis via ISE XST"
	@echo "  make panomac-m3-xst-check - Verify M3 SoC synthesis + BRAM count via ISE XST"
	@echo "  make panomac-m3-par-check - Run ISE XST->MAP->PAR->TRCE timing closure for M3"
	@echo "  make panomac-m4-xst-check - Verify M4 SoC + Slot 9 USB synthesis via ISE XST"
	@echo "  make panomac-m5-xst-check - Verify M5 SoC synthesis + BRAM count via ISE XST"
	@echo "  make panomac-m6-xst-check  - Verify M6 SoC synthesis + BRAM count via ISE XST"
	@echo "  make panomac-g1-bit        - Build full Panologic G1 bitstream + compressed .bin"
	@echo "  make spi-over-jtag-g1-bit  - Build XC3S1600E SPI-over-JTAG bridge bitstream"
	@echo "  make panomac-g1-images     - Pack 1 MB & 4 MB (macrd/macrd7) SPI flash images"
	@echo "  make panomac-cdev          - Build build/mactools/*.{bin,hqx} & panomac_tools.dsk"
	@echo "  make test-cdev-unit        - Verify PanoMac Control Panel resource/HFS packaging"
	@echo "  make test-romdisk-verilator - Verify PMRD ROM disk boot in Verilator"
	@echo "  make clean                 - Remove build artifacts"

$(BUILD_DIR):
	@mkdir -p $(BUILD_DIR)/xst/projnav.tmp

check-rom:
	$(PYTHON) tools/check_rom.py $(MAC_ROM)

check-licenses:
	$(PYTHON) tools/check_licenses.py

check-privacy:
	$(PYTHON) tools/check_privacy.py

check-decl-roms:
	$(PYTHON) tools/check_decl_roms.py

test-smoke: $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_smoke.vvp \
		rtl/top/smoke_top.v sim/tb/tb_smoke.v
	$(VVP) $(BUILD_DIR)/tb_smoke.vvp

smoke-g1-bit: $(BUILD_DIR)
	@mkdir -p $(BUILD_DIR)/xst/projnav.tmp
	@printf "verilog work \"../rtl/top/smoke_top.v\"\n" > $(BUILD_DIR)/smoke_g1.prj
	@printf "set -tmpdir \"xst/projnav.tmp\"\nset -xsthdpdir \"xst\"\nrun -ifn smoke_g1.prj -ifmt mixed -ofn smoke_g1 -ofmt NGC -p $(G1_PART) -top smoke_top -opt_mode Speed -opt_level 1 -use_new_parser yes\n" > $(BUILD_DIR)/smoke_g1.xst
	set -e; source "$(ISE_SETTINGS)" >/dev/null 2>&1; \
	cd $(BUILD_DIR) && \
	xst -ifn smoke_g1.xst -ofn smoke_g1.syr && \
	ngdbuild -p $(G1_PART) -uc ../constraints/smoke_g1.ucf smoke_g1.ngc smoke_g1.ngd && \
	map -p $(G1_PART) -pr b -w -o smoke_g1_map.ncd smoke_g1.ngd smoke_g1.pcf && \
	par -w smoke_g1_map.ncd smoke_g1.ncd smoke_g1.pcf && \
	trce -v 3 -s 5 -n 3 -fastpaths smoke_g1.ncd smoke_g1.pcf -o smoke_g1.twr && \
	bitgen -w -g Binary:Yes -g StartupClk:Cclk -g Compress smoke_g1.ncd smoke_g1.bit smoke_g1.pcf && \
	$(PYTHON) ../tools/bit2bin.py smoke_g1.bit -o smoke_g1.bin && \
	bitgen -w -g StartupClk:JtagClk smoke_g1.ncd smoke_g1_jtag.bit smoke_g1.pcf
	@ls -lh $(BUILD_DIR)/smoke_g1.bit $(BUILD_DIR)/smoke_g1.bin $(BUILD_DIR)/smoke_g1_jtag.bit
	@grep -E "Timing errors:|0 errors" $(BUILD_DIR)/smoke_g1.twr | head -n 5 || true

tg68k-xst-check: $(BUILD_DIR)
	@mkdir -p $(BUILD_DIR)/xst/projnav.tmp
	@rm -f $(BUILD_DIR)/tg68k.prj $(BUILD_DIR)/tg68k_xst.xst
	@for f in $(TG68K_VHDL_SRCS); do echo "vhdl work \"../$$f\"" >> $(BUILD_DIR)/tg68k.prj; done
	@printf "set -tmpdir \"xst/projnav.tmp\"\nset -xsthdpdir \"xst\"\nrun -ifn tg68k.prj -ifmt mixed -ofn tg68k_xst -ofmt NGC -p $(G1_PART) -top TG68KdotC_Kernel -opt_mode Speed -opt_level 1 -use_new_parser yes -fsm_extract NO -iobuf NO -generics {SR_Read=1 VBR_Stackframe=1 extAddr_Mode=1 MUL_Mode=1 DIV_Mode=1 BitField=1 BarrelShifter=1 MUL_Hardware=1}\n" > $(BUILD_DIR)/tg68k_xst.xst
	set -e; source "$(ISE_SETTINGS)" >/dev/null 2>&1; \
	cd $(BUILD_DIR) && \
	xst -ifn tg68k_xst.xst -ofn tg68k_xst.syr
	@grep -E "ERROR|Number of Slices|Number of Slice Flip Flops|Number of 4 input LUTs|Number of MULT18X18SIOs|Maximum Frequency" $(BUILD_DIR)/tg68k_xst.syr || true

$(BUILD_DIR)/tg68k_kernel.v: $(BUILD_DIR) $(TG68K_VHDL_SRCS)
	$(GHDL) synth --std=93 --ieee=synopsys -fexplicit -frelaxed --latches --out=verilog \
		-gSR_Read=1 -gVBR_Stackframe=1 -gextAddr_Mode=1 -gMUL_Mode=1 -gDIV_Mode=1 \
		-gBitField=1 -gBarrelShifter=1 -gMUL_Hardware=1 \
		$(TG68K_VHDL_SRCS) -e TG68KdotC_Kernel > $@

tg68k-verilog: $(BUILD_DIR)/tg68k_kernel.v

$(BUILD_DIR)/boot.elf: $(BUILD_DIR) boot/rom/boot.ld boot/rom/start.S boot/rom/lz4_dec.c boot/rom/boot_main.c
	$(M68K_CC) -m68020 -Os -ffreestanding -nostdlib -fno-builtin -fno-pic -fomit-frame-pointer \
		-DPANOMAC_UART_DEBUG=$(UART_DEBUG) -Wall -Wextra -Werror -Wl,-T,boot/rom/boot.ld \
		boot/rom/start.S boot/rom/lz4_dec.c boot/rom/boot_main.c -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/boot.hex: $(BUILD_DIR)/boot.elf tools/bin2hex32.py
	$(M68K_OBJCOPY) -O binary $< $(BUILD_DIR)/boot.bin
	$(PYTHON) tools/bin2hex32.py $(BUILD_DIR)/boot.bin -o $@ --words 1024 --big-endian

boot-rom: $(BUILD_DIR)/boot.hex

$(BUILD_DIR)/m1_sim_flash.bin: $(BUILD_DIR) boot/test_m1/test_m1.ld boot/test_m1/test_m1.S tools/mk_sim_flash.py
	$(M68K_CC) -m68020 -Os -ffreestanding -nostdlib -fno-builtin -fno-pic \
		-Wl,-T,boot/test_m1/test_m1.ld boot/test_m1/test_m1.S -o $(BUILD_DIR)/test_m1.elf
	$(M68K_OBJCOPY) -O binary $(BUILD_DIR)/test_m1.elf $(BUILD_DIR)/test_m1.bin
	$(PYTHON) tools/mk_sim_flash.py $(BUILD_DIR)/test_m1.bin -o $@

test-m1-unit: $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_l1_cache.vvp \
		rtl/mac/mac_l1_cache.v sim/tb/tb_mac_l1_cache.v
	$(VVP) $(BUILD_DIR)/tb_mac_l1_cache.vvp
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_mmu_pmmu.vvp \
		rtl/mac/mac_mmu_addr.v rtl/mac/mac_pmmu_stub.v sim/tb/tb_mac_mmu_pmmu.v
	$(VVP) $(BUILD_DIR)/tb_mac_mmu_pmmu.vvp

test-m1-verilator: boot-rom $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/m1_sim_flash.bin sim/verilator/panomac_sim_top.v sim/verilator/tb_panomac_m1.cpp
	@mkdir -p $(BUILD_DIR)/obj_m1
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O2" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot.hex"' \
		--top-module panomac_sim_top -Mdir $(BUILD_DIR)/obj_m1 \
		sim/verilator/panomac_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_M1_VERILOG) \
		sim/verilator/tb_panomac_m1.cpp
	$(BUILD_DIR)/obj_m1/Vpanomac_sim_top $(BUILD_DIR)/m1_sim_flash.bin

test-m2-unit: $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_via_rbv.vvp \
		rtl/mac/mac_rtc_pram.v rtl/mac/mac_via1.v rtl/mac/mac_rbv.v rtl/mac/mac_io_stubs.v sim/tb/tb_mac_via_rbv.v
	$(VVP) $(BUILD_DIR)/tb_mac_via_rbv.vvp

$(BUILD_DIR)/mac_iici_flash.bin: $(BUILD_DIR) $(MAC_ROM) tools/mk_sim_flash.py
	$(PYTHON) tools/check_rom.py $(MAC_ROM)
	$(PYTHON) tools/mk_sim_flash.py $(MAC_ROM) -o $@

test-m2-verilator: boot-rom $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/mac_iici_flash.bin sim/verilator/panomac_sim_top.v sim/verilator/tb_panomac_m2.cpp
	@mkdir -p $(BUILD_DIR)/obj_m2
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot.hex"' \
		--top-module panomac_sim_top -Mdir $(BUILD_DIR)/obj_m2 \
		sim/verilator/panomac_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_M1_VERILOG) \
		sim/verilator/tb_panomac_m2.cpp
	$(BUILD_DIR)/obj_m2/Vpanomac_sim_top $(BUILD_DIR)/mac_iici_flash.bin

panomac-m1-xst-check: boot-rom
	@mkdir -p $(BUILD_DIR)/xst/projnav.tmp
	@rm -f $(BUILD_DIR)/panomac_m1.prj $(BUILD_DIR)/panomac_m1.xst
	@for f in $(TG68K_VHDL_SRCS); do echo "vhdl work \"../$$f\"" >> $(BUILD_DIR)/panomac_m1.prj; done
	@echo "verilog work \"../rtl/top/clock_reset_gen.v\"" >> $(BUILD_DIR)/panomac_m1.prj
	@echo "verilog work \"../rtl/mem/lpddr_ctrl.v\"" >> $(BUILD_DIR)/panomac_m1.prj
	@echo "verilog work \"../rtl/mem/lpddr_phy_s3e.v\"" >> $(BUILD_DIR)/panomac_m1.prj
	@for f in $(PANOMAC_M1_VERILOG); do echo "verilog work \"../$$f\"" >> $(BUILD_DIR)/panomac_m1.prj; done
	@echo "verilog work \"../rtl/top/panomac_g1_top.v\"" >> $(BUILD_DIR)/panomac_m1.prj
	@printf "set -tmpdir \"xst/projnav.tmp\"\nset -xsthdpdir \"xst\"\nrun -ifn panomac_m1.prj -ifmt mixed -ofn panomac_m1 -ofmt NGC -p $(G1_PART) -top panomac_g1_top -opt_mode Speed -opt_level 1 -use_new_parser yes -fsm_extract NO\n" > $(BUILD_DIR)/panomac_m1.xst
	set -e; source "$(ISE_SETTINGS)" >/dev/null 2>&1; \
	cd $(BUILD_DIR) && \
	xst -ifn panomac_m1.xst -ofn panomac_m1.syr
	@grep -E "ERROR|Number of Slices|Number of Slice Flip Flops|Number of 4 input LUTs|Number of RAMB16s|Number of MULT18X18SIOs|Maximum Frequency" $(BUILD_DIR)/panomac_m1.syr || true

panomac-m2-xst-check: panomac-m1-xst-check

test-m3-unit: $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_rbv_video.vvp \
		rtl/video/dp_bram_512x32.v rtl/video/mac_rbv_video.v sim/tb/tb_mac_rbv_video.v
	$(VVP) $(BUILD_DIR)/tb_mac_rbv_video.vvp

test-lpddr-unit: $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_lpddr_vid_burst.vvp \
		rtl/mem/lpddr_ctrl.v rtl/mem/lpddr_phy_s3e.v sim/tb/tb_lpddr_vid_burst.v
	$(VVP) $(BUILD_DIR)/tb_lpddr_vid_burst.vvp

$(BUILD_DIR)/mac_iici_flash_512.bin: $(BUILD_DIR) $(MAC_ROM) tools/mk_sim_flash.py
	$(PYTHON) tools/check_rom.py $(MAC_ROM)
	$(PYTHON) tools/mk_sim_flash.py $(MAC_ROM) --mon-sense 2 -o $@

test-m3-verilator: boot-rom $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/mac_iici_flash.bin $(BUILD_DIR)/mac_iici_flash_512.bin sim/verilator/panomac_sim_top.v sim/verilator/tb_panomac_m3.cpp
	@mkdir -p $(BUILD_DIR)/obj_m3
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot.hex"' \
		--top-module panomac_sim_top -Mdir $(BUILD_DIR)/obj_m3 \
		sim/verilator/panomac_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_M1_VERILOG) \
		sim/verilator/tb_panomac_m3.cpp
	$(BUILD_DIR)/obj_m3/Vpanomac_sim_top $(BUILD_DIR)/mac_iici_flash.bin 640 $(BUILD_DIR)/m3_640x480.ppm
	$(BUILD_DIR)/obj_m3/Vpanomac_sim_top $(BUILD_DIR)/mac_iici_flash_512.bin 512 $(BUILD_DIR)/m3_1024x768.ppm

panomac-m3-xst-check: panomac-m1-xst-check

panomac-m3-par-check: panomac-m3-xst-check constraints/panomac_m3.ucf
	set -e; source "$(ISE_SETTINGS)" >/dev/null 2>&1; \
	cd $(BUILD_DIR) && \
	ngdbuild -p $(G1_PART) -uc ../constraints/panomac_m3.ucf panomac_m1.ngc panomac_m3.ngd && \
	map -p $(G1_PART) -pr b -w -o panomac_m3_map.ncd panomac_m3.ngd panomac_m3.pcf && \
	par -w panomac_m3_map.ncd panomac_m3.ncd panomac_m3.pcf && \
	trce -v 3 -s 5 -n 5 -fastpaths panomac_m3.ncd panomac_m3.pcf -o panomac_m3.twr
	@grep -E "Timing errors:|0 errors" $(BUILD_DIR)/panomac_m3.twr | head -n 10 || true

$(BUILD_DIR)/slot9_primary.bin: $(BUILD_DIR) fw/slot9_usb/slot9_primary.S
	$(M68K_AS) -m68020 fw/slot9_usb/slot9_primary.S -o $(BUILD_DIR)/slot9_primary.o
	$(M68K_OBJCOPY) -O binary -j .text $(BUILD_DIR)/slot9_primary.o $@

$(BUILD_DIR)/slot9_secondary.bin: $(BUILD_DIR) fw/slot9_usb/slot9_secondary.S
	$(M68K_AS) -m68020 fw/slot9_usb/slot9_secondary.S -o $(BUILD_DIR)/slot9_secondary.o
	$(M68K_OBJCOPY) -O binary -j .text $(BUILD_DIR)/slot9_secondary.o $@

SLOT9_DRVR_SRCS := \
	fw/slot9_usb/slot9_drvr.S \
	fw/slot9_usb/usb_isp1760.c \
	fw/slot9_usb/usb_hid.c \
	fw/slot9_usb/usb_msc.c \
	fw/slot9_usb/usb_scsi_shim.c \
	fw/slot9_usb/usb_floppy_cache.c \
	fw/slot9_usb/usb_ramdisk.c \
	fw/slot9_usb/usb_uart_kvm.c \
	fw/slot9_usb/usb_mac_shim.c

SLOT9_DRVR_OBJS := \
	$(BUILD_DIR)/slot9_drvr_s.o \
	$(BUILD_DIR)/slot9_usb_isp1760.o \
	$(BUILD_DIR)/slot9_usb_hid.o \
	$(BUILD_DIR)/slot9_usb_msc.o \
	$(BUILD_DIR)/slot9_usb_scsi_shim.o \
	$(BUILD_DIR)/slot9_usb_floppy_cache.o \
	$(BUILD_DIR)/slot9_usb_ramdisk.o \
	$(BUILD_DIR)/slot9_usb_uart_kvm.o \
	$(BUILD_DIR)/slot9_usb_mac_shim.o

SLOT9_DRVR_CFLAGS := -m68020 -Os -mpcrel -ffreestanding -nostdlib -fno-builtin \
	-fno-jump-tables -fno-merge-constants -fomit-frame-pointer \
	-ffunction-sections -fdata-sections --param=min-pagesize=0 \
	-I$(BUILD_DIR) -DPANOMAC_UART_DEBUG=$(UART_DEBUG) -Wall -Wextra -Werror

$(BUILD_DIR)/panoram_disk_icon.h: fw/icons/panomac_disk_icn1.pnm tools/pnm2icn.py | $(BUILD_DIR)
	$(PYTHON) tools/pnm2icn.py $< --c-header $@ --prefix panoram_disk

$(BUILD_DIR)/slot9_drvr_s.o: fw/slot9_usb/slot9_drvr.S | $(BUILD_DIR)
	$(M68K_CC) $(SLOT9_DRVR_CFLAGS) -c $< -o $@

$(BUILD_DIR)/slot9_usb_ramdisk.o: $(BUILD_DIR)/panoram_disk_icon.h

$(BUILD_DIR)/slot9_usb_%.o: fw/slot9_usb/usb_%.c fw/common/panomac_dbg.h fw/slot9_usb/usb9_state.h fw/slot9_usb/usb_hid.h fw/slot9_usb/usb_msc.h fw/slot9_usb/usb_floppy_cache.h fw/slot9_usb/usb_ramdisk.h | $(BUILD_DIR)
	$(M68K_CC) $(SLOT9_DRVR_CFLAGS) -c $< -o $@

$(BUILD_DIR)/slot9_drvr.elf: $(SLOT9_DRVR_OBJS) fw/slot9_usb/slot9_drvr.ld
	$(M68K_CC) -m68020 -nostdlib -Wl,-T,fw/slot9_usb/slot9_drvr.ld -Wl,--gc-sections $(SLOT9_DRVR_OBJS) -lgcc -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/slot9_drvr.bin: $(BUILD_DIR)/slot9_drvr.elf
	$(M68K_OBJCOPY) -O binary -j .text $< $@

$(BUILD_DIR)/slot9_bootrec.bin: $(BUILD_DIR) fw/slot9_usb/slot9_bootrec.S
	$(M68K_AS) -m68020 fw/slot9_usb/slot9_bootrec.S -o $(BUILD_DIR)/slot9_bootrec.o
	$(M68K_OBJCOPY) -O binary -j .text $(BUILD_DIR)/slot9_bootrec.o $@

$(BUILD_DIR)/slot9_decl.bin: $(BUILD_DIR)/slot9_primary.bin $(BUILD_DIR)/slot9_secondary.bin $(BUILD_DIR)/slot9_drvr.bin $(BUILD_DIR)/slot9_bootrec.bin tools/mk_decl_rom.py
	$(PYTHON) tools/mk_decl_rom.py \
		--primary $(BUILD_DIR)/slot9_primary.bin \
		--secondary $(BUILD_DIR)/slot9_secondary.bin \
		--driver $(BUILD_DIR)/slot9_drvr.bin \
		--bootrec $(BUILD_DIR)/slot9_bootrec.bin \
		-o $@

slot9-decl: $(BUILD_DIR)/slot9_decl.bin

$(BUILD_DIR)/slotE_primary.bin: $(BUILD_DIR) fw/slot9_usb/slotE_primary.S
	$(M68K_AS) -m68020 fw/slot9_usb/slotE_primary.S -o $(BUILD_DIR)/slotE_primary.o
	$(M68K_OBJCOPY) -O binary -j .text $(BUILD_DIR)/slotE_primary.o $@

SLOTE_DRVR_OBJS := \
	$(BUILD_DIR)/slotE_drvr_s.o \
	$(BUILD_DIR)/slotE_usb_ulpi.o \
	$(BUILD_DIR)/slotE_usb_hid.o \
	$(BUILD_DIR)/slotE_usb_msc.o \
	$(BUILD_DIR)/slotE_usb_scsi_shim.o \
	$(BUILD_DIR)/slotE_usb_floppy_cache.o \
	$(BUILD_DIR)/slotE_usb_ramdisk.o \
	$(BUILD_DIR)/slotE_usb_uart_kvm.o \
	$(BUILD_DIR)/slotE_usb_mac_shim.o

SLOTE_DRVR_CFLAGS := $(SLOT9_DRVR_CFLAGS) -DPANOMAC_G2=1

$(BUILD_DIR)/slotE_drvr_s.o: fw/slot9_usb/slot9_drvr.S | $(BUILD_DIR)
	$(M68K_CC) $(SLOTE_DRVR_CFLAGS) -c $< -o $@

$(BUILD_DIR)/slotE_usb_ramdisk.o: $(BUILD_DIR)/panoram_disk_icon.h

$(BUILD_DIR)/slotE_usb_%.o: fw/slot9_usb/usb_%.c fw/common/panomac_dbg.h fw/slot9_usb/usb9_state.h fw/slot9_usb/usb_hid.h fw/slot9_usb/usb_msc.h fw/slot9_usb/usb_floppy_cache.h fw/slot9_usb/usb_ramdisk.h | $(BUILD_DIR)
	$(M68K_CC) $(SLOTE_DRVR_CFLAGS) -c $< -o $@

$(BUILD_DIR)/slotE_drvr.elf: $(SLOTE_DRVR_OBJS) fw/slot9_usb/slot9_drvr.ld
	$(M68K_CC) -m68020 -nostdlib -Wl,-T,fw/slot9_usb/slot9_drvr.ld -Wl,--gc-sections $(SLOTE_DRVR_OBJS) -lgcc -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/slotE_drvr.bin: $(BUILD_DIR)/slotE_drvr.elf
	$(M68K_OBJCOPY) -O binary -j .text $< $@

$(BUILD_DIR)/slotE_decl.bin: $(BUILD_DIR)/slotE_primary.bin $(BUILD_DIR)/slot9_secondary.bin $(BUILD_DIR)/slotE_drvr.bin $(BUILD_DIR)/slot9_bootrec.bin tools/mk_decl_rom.py
	$(PYTHON) tools/mk_decl_rom.py \
		--board-name "PanoLogic G2 ULPI USB Host" \
		--board-id 0xE100 \
		--part PANO-G2-USB \
		--func-name PanoUSB \
		--primary $(BUILD_DIR)/slotE_primary.bin \
		--secondary $(BUILD_DIR)/slot9_secondary.bin \
		--driver $(BUILD_DIR)/slotE_drvr.bin \
		--bootrec $(BUILD_DIR)/slot9_bootrec.bin \
		-o $@

slotE-decl: $(BUILD_DIR)/slotE_decl.bin

$(BUILD_DIR)/mac_iici_flash_m4.bin: $(BUILD_DIR) $(MAC_ROM) $(BUILD_DIR)/slot9_decl.bin tools/mk_sim_flash.py
	$(PYTHON) tools/check_rom.py $(MAC_ROM)
	$(PYTHON) tools/mk_sim_flash.py $(MAC_ROM) --slot9 $(BUILD_DIR)/slot9_decl.bin -o $@

test-m4-unit: $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_slot9_usb.vvp \
		rtl/mac/m68k_ahb_bridge.v rtl/usb/isp1760_bridge.v sim/tb/tb_slot9_usb.v
	$(VVP) $(BUILD_DIR)/tb_slot9_usb.vvp

test-m4-verilator: boot-rom $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/mac_iici_flash_m4.bin sim/verilator/panomac_sim_top.v sim/verilator/tb_panomac_m4.cpp
	@mkdir -p $(BUILD_DIR)/obj_m4
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot.hex"' \
		--top-module panomac_sim_top -Mdir $(BUILD_DIR)/obj_m4 \
		sim/verilator/panomac_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_M1_VERILOG) \
		sim/verilator/tb_panomac_m4.cpp
	$(BUILD_DIR)/obj_m4/Vpanomac_sim_top $(BUILD_DIR)/mac_iici_flash_m4.bin

panomac-m4-xst-check: panomac-m1-xst-check

test-m5-unit: $(BUILD_DIR) sim/host/test_usb_hid.c fw/slot9_usb/usb_hid.c fw/slot9_usb/usb_hid.h fw/slot9_usb/usb9_state.h
	gcc -O2 -Wall -Wextra -Werror sim/host/test_usb_hid.c fw/slot9_usb/usb_hid.c -o $(BUILD_DIR)/test_usb_hid
	$(BUILD_DIR)/test_usb_hid

test-uart-kvm-unit: $(BUILD_DIR) sim/host/test_uart_kvm.c fw/slot9_usb/usb_uart_kvm.c fw/slot9_usb/usb_hid.c fw/slot9_usb/usb_hid.h fw/slot9_usb/usb9_state.h
	gcc -O2 -DHOST_UNIT_TEST -Wall -Wextra -Werror sim/host/test_uart_kvm.c fw/slot9_usb/usb_uart_kvm.c fw/slot9_usb/usb_hid.c -o $(BUILD_DIR)/test_uart_kvm
	$(BUILD_DIR)/test_uart_kvm

test-fpu-unit: $(BUILD_DIR) sim/host/test_fpu_emu.c fw/slotD_fpu/fpu_emu.c fw/slotD_fpu/fpu_emu.h fw/common/fp_math.c fw/common/fp_math.h
	gcc -O2 -DHOST_UNIT_TEST -Wall -Wextra -Werror sim/host/test_fpu_emu.c fw/slotD_fpu/fpu_emu.c fw/common/fp_math.c -lm -o $(BUILD_DIR)/test_fpu_emu
	$(BUILD_DIR)/test_fpu_emu

test-panomath-unit: $(BUILD_DIR) sim/host/test_panomath.c fw/cdev_panomath/sane_engine.c fw/cdev_panomath/panomath_state.h fw/common/fp_math.c fw/common/fp_math.h
	gcc -O2 -DHOST_UNIT_TEST -Wall -Wextra -Werror sim/host/test_panomath.c fw/cdev_panomath/sane_engine.c fw/common/fp_math.c -lm -o $(BUILD_DIR)/test_panomath
	$(BUILD_DIR)/test_panomath

test-panomath-m68k: $(BUILD_DIR) sim/host/test_panomath_m68k.c fw/cdev_panomath/sane_traps.S fw/cdev_panomath/sane_engine.c fw/cdev_panomath/panomath_state.h fw/common/fp_math.c fw/common/fp_math.h
	$(M68K_CC) -O2 -m68020 -static -DHOST_UNIT_TEST -DM68K_QEMU_TEST -Wall -Wextra -Werror sim/host/test_panomath_m68k.c fw/cdev_panomath/sane_traps.S fw/cdev_panomath/sane_engine.c fw/common/fp_math.c -o $(BUILD_DIR)/test_panomath_m68k
	qemu-m68k $(BUILD_DIR)/test_panomath_m68k

test-fcache-unit: $(BUILD_DIR) sim/host/test_floppy_cache.c fw/slot9_usb/usb_floppy_cache.c fw/slot9_usb/usb_floppy_cache.h fw/slot9_usb/usb9_state.h
	gcc -O2 -DHOST_UNIT_TEST -Wall -Wextra -Werror sim/host/test_floppy_cache.c fw/slot9_usb/usb_floppy_cache.c -o $(BUILD_DIR)/test_floppy_cache
	$(BUILD_DIR)/test_floppy_cache

test-ramdisk-unit: $(BUILD_DIR) sim/host/test_ramdisk.c fw/common/hfs_fmt.c fw/common/hfs_fmt.h fw/slot9_usb/usb_ramdisk.c fw/slot9_usb/usb_ramdisk.h fw/slot9_usb/usb9_state.h
	gcc -O2 -DHOST_UNIT_TEST -Wall -Wextra -Werror sim/host/test_ramdisk.c fw/common/hfs_fmt.c fw/slot9_usb/usb_ramdisk.c -o $(BUILD_DIR)/test_ramdisk
	$(BUILD_DIR)/test_ramdisk

test-m5-verilator: boot-rom $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/mac_iici_flash_m4.bin sim/verilator/panomac_sim_top.v sim/verilator/tb_panomac_m5.cpp
	@mkdir -p $(BUILD_DIR)/obj_m5
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot.hex"' \
		--top-module panomac_sim_top -Mdir $(BUILD_DIR)/obj_m5 \
		sim/verilator/panomac_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_M1_VERILOG) \
		sim/verilator/tb_panomac_m5.cpp
	$(BUILD_DIR)/obj_m5/Vpanomac_sim_top $(BUILD_DIR)/mac_iici_flash_m4.bin

panomac-m5-xst-check: panomac-m1-xst-check

$(BUILD_DIR)/m6_bootblock.bin: $(BUILD_DIR) fw/test_m6/m6_bootblock.S
	$(M68K_AS) -m68020 fw/test_m6/m6_bootblock.S -o $(BUILD_DIR)/m6_bootblock.o
	$(M68K_OBJCOPY) -O binary -j .text $(BUILD_DIR)/m6_bootblock.o $@

$(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/m6_usb_floppy.img: $(BUILD_DIR)/m6_bootblock.bin tools/mk_mac_boot_disk.py
	$(PYTHON) tools/mk_mac_boot_disk.py \
		--bootblock $(BUILD_DIR)/m6_bootblock.bin \
		--hd-out $(BUILD_DIR)/m6_usb_hd.img \
		--floppy-out $(BUILD_DIR)/m6_usb_floppy.img

test-m6-unit: $(BUILD_DIR) sim/host/test_usb_msc.c fw/slot9_usb/usb_msc.c fw/slot9_usb/usb_msc.h fw/slot9_usb/usb9_state.h
	gcc -O2 -DHOST_UNIT_TEST -Wall -Wextra -Werror sim/host/test_usb_msc.c fw/slot9_usb/usb_msc.c -o $(BUILD_DIR)/test_usb_msc
	$(BUILD_DIR)/test_usb_msc

test-m6-verilator: boot-rom $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/mac_iici_flash_m4.bin $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/m6_usb_floppy.img sim/verilator/panomac_sim_top.v sim/verilator/tb_panomac_m6.cpp
	@mkdir -p $(BUILD_DIR)/obj_m6
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot.hex"' \
		--top-module panomac_sim_top -Mdir $(BUILD_DIR)/obj_m6 \
		sim/verilator/panomac_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_M1_VERILOG) \
		sim/verilator/tb_panomac_m6.cpp
	$(BUILD_DIR)/obj_m6/Vpanomac_sim_top $(BUILD_DIR)/mac_iici_flash_m4.bin $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/m6_usb_floppy.img

panomac-m6-xst-check: panomac-m1-xst-check

test-m7-unit: $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_asc.vvp \
		rtl/audio/mac_asc.v sim/tb/tb_mac_asc.v
	$(VVP) $(BUILD_DIR)/tb_mac_asc.vvp

test-m7-verilator: boot-rom $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/mac_iici_flash.bin sim/verilator/panomac_sim_top.v sim/verilator/tb_panomac_m7.cpp
	@mkdir -p $(BUILD_DIR)/obj_m7
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot.hex"' \
		--top-module panomac_sim_top -Mdir $(BUILD_DIR)/obj_m7 \
		sim/verilator/panomac_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_M1_VERILOG) \
		sim/verilator/tb_panomac_m7.cpp
	$(BUILD_DIR)/obj_m7/Vpanomac_sim_top $(BUILD_DIR)/mac_iici_flash.bin

panomac-m7-xst-check: panomac-m1-xst-check

$(BUILD_DIR)/slotA_primary.bin: $(BUILD_DIR) fw/slotA_enet/slotA_primary.S
	$(M68K_AS) -m68020 fw/slotA_enet/slotA_primary.S -o $(BUILD_DIR)/slotA_primary.o
	$(M68K_OBJCOPY) -O binary -j .text $(BUILD_DIR)/slotA_primary.o $@

$(BUILD_DIR)/slotA_secondary.bin: $(BUILD_DIR) fw/slotA_enet/slotA_secondary.S
	$(M68K_AS) -m68020 fw/slotA_enet/slotA_secondary.S -o $(BUILD_DIR)/slotA_secondary.o
	$(M68K_OBJCOPY) -O binary -j .text $(BUILD_DIR)/slotA_secondary.o $@

SLOTA_DRVR_SRCS := \
	fw/slotA_enet/slotA_drvr.S \
	fw/slotA_enet/enet_mac.c

$(BUILD_DIR)/slotA_drvr.elf: $(BUILD_DIR) $(SLOTA_DRVR_SRCS) fw/common/panomac_dbg.h fw/slotA_enet/enet_state.h fw/slotA_enet/slotA_drvr.ld
	$(M68K_CC) -m68020 -Os -mpcrel -ffreestanding -nostdlib -fno-builtin \
		-fno-jump-tables -fomit-frame-pointer --param=min-pagesize=0 \
		-DPANOMAC_UART_DEBUG=$(UART_DEBUG) -Wall -Wextra -Werror \
		-Wl,-T,fw/slotA_enet/slotA_drvr.ld $(SLOTA_DRVR_SRCS) -lgcc -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/slotA_drvr.bin: $(BUILD_DIR)/slotA_drvr.elf
	$(M68K_OBJCOPY) -O binary -j .text $< $@

$(BUILD_DIR)/slotA_decl.bin: $(BUILD_DIR)/slotA_primary.bin $(BUILD_DIR)/slotA_secondary.bin $(BUILD_DIR)/slotA_drvr.bin tools/mk_decl_rom.py
	$(PYTHON) tools/mk_decl_rom.py \
		--board-name "PanoLogic G1 NuBus Ethernet" \
		--board-id 0xA100 \
		--part PANO-G1-ENET \
		--func-name ENET \
		--cat 0x0004 \
		--ctype 0x0001 \
		--drsw 0x0001 \
		--drhw 0x0101 \
		--flags 0x0004 \
		--minor-len 0x10000 \
		--primary $(BUILD_DIR)/slotA_primary.bin \
		--secondary $(BUILD_DIR)/slotA_secondary.bin \
		--driver $(BUILD_DIR)/slotA_drvr.bin \
		-o $@

slotA-decl: $(BUILD_DIR)/slotA_decl.bin

$(BUILD_DIR)/slotB_drvr.elf: $(BUILD_DIR) $(SLOTA_DRVR_SRCS) fw/common/panomac_dbg.h fw/slotA_enet/enet_state.h fw/slotA_enet/slotA_drvr.ld
	$(M68K_CC) -m68020 -Os -mpcrel -ffreestanding -nostdlib -fno-builtin \
		-fno-jump-tables -fomit-frame-pointer --param=min-pagesize=0 \
		-DPANOMAC_UART_DEBUG=$(UART_DEBUG) -DPANOMAC_G2=1 -Wall -Wextra -Werror \
		-Wl,-T,fw/slotA_enet/slotA_drvr.ld $(SLOTA_DRVR_SRCS) -lgcc -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/slotB_drvr.bin: $(BUILD_DIR)/slotB_drvr.elf
	$(M68K_OBJCOPY) -O binary -j .text $< $@

$(BUILD_DIR)/slotB_decl.bin: $(BUILD_DIR)/slotA_primary.bin $(BUILD_DIR)/slotA_secondary.bin $(BUILD_DIR)/slotB_drvr.bin tools/mk_decl_rom.py
	$(PYTHON) tools/mk_decl_rom.py \
		--board-name "PanoLogic G2 Gigabit Ethernet" \
		--board-id 0xB100 \
		--part PANO-G2-ENET \
		--func-name ENET \
		--cat 0x0004 \
		--ctype 0x0001 \
		--drsw 0x0001 \
		--drhw 0x0101 \
		--flags 0x0004 \
		--minor-len 0x10000 \
		--primary $(BUILD_DIR)/slotA_primary.bin \
		--secondary $(BUILD_DIR)/slotA_secondary.bin \
		--driver $(BUILD_DIR)/slotB_drvr.bin \
		-o $@

slotB-decl: $(BUILD_DIR)/slotB_decl.bin

$(BUILD_DIR)/slotC_primary.bin: $(BUILD_DIR) fw/slotC_qd/slotC_primary.S
	$(M68K_AS) -m68020 fw/slotC_qd/slotC_primary.S -o $(BUILD_DIR)/slotC_primary.o
	$(M68K_OBJCOPY) -O binary -j .text $(BUILD_DIR)/slotC_primary.o $@

$(BUILD_DIR)/slotC_secondary.bin: $(BUILD_DIR) fw/slotC_qd/slotC_secondary.S
	$(M68K_AS) -m68020 fw/slotC_qd/slotC_secondary.S -o $(BUILD_DIR)/slotC_secondary.o
	$(M68K_OBJCOPY) -O binary -j .text $(BUILD_DIR)/slotC_secondary.o $@

SLOTC_DRVR_SRCS := \
	fw/slotC_qd/slotC_drvr.S \
	fw/slotC_qd/qd_accel.c

$(BUILD_DIR)/slotC_drvr.elf: $(BUILD_DIR) $(SLOTC_DRVR_SRCS) fw/slotC_qd/qd_state.h fw/slotC_qd/slotC_drvr.ld
	$(M68K_CC) -m68020 -Os -mpcrel -ffreestanding -nostdlib -fno-builtin \
		-fno-jump-tables -fomit-frame-pointer --param=min-pagesize=0 \
		-Wall -Wextra -Werror \
		-Wl,-T,fw/slotC_qd/slotC_drvr.ld $(SLOTC_DRVR_SRCS) -lgcc -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/slotC_drvr.bin: $(BUILD_DIR)/slotC_drvr.elf
	$(M68K_OBJCOPY) -O binary -j .text $< $@

SLOTC_VID_SRCS := \
	fw/slotC_qd/slotC_vid_drvr.S \
	fw/slotC_qd/vid_drvr.c

$(BUILD_DIR)/slotC_vid_drvr.elf: $(BUILD_DIR) $(SLOTC_VID_SRCS) fw/slotC_qd/slotC_vid_drvr.ld
	$(M68K_CC) -m68020 -Os -mpcrel -ffreestanding -nostdlib -fno-builtin \
		-fno-jump-tables -fomit-frame-pointer --param=min-pagesize=0 \
		-Wall -Wextra -Werror \
		-Wl,-T,fw/slotC_qd/slotC_vid_drvr.ld $(SLOTC_VID_SRCS) -lgcc -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/slotC_vid_drvr.bin: $(BUILD_DIR)/slotC_vid_drvr.elf
	$(M68K_OBJCOPY) -O binary -j .text $< $@

$(BUILD_DIR)/slotC_decl.bin: $(BUILD_DIR)/slotC_primary.bin $(BUILD_DIR)/slotC_secondary.bin $(BUILD_DIR)/slotC_drvr.bin $(BUILD_DIR)/slotC_vid_drvr.bin tools/mk_decl_rom.py
	$(PYTHON) tools/mk_decl_rom.py \
		--board-name "PanoLogic G1 QuickDraw Blitter" \
		--board-id 0xC100 \
		--part PANO-G1-QD \
		--func-name PanoQD \
		--cat 0x0001 \
		--ctype 0x0000 \
		--drsw 0x0102 \
		--drhw 0x0102 \
		--flags 0x0006 \
		--minor-len 0x10000 \
		--primary $(BUILD_DIR)/slotC_primary.bin \
		--secondary $(BUILD_DIR)/slotC_secondary.bin \
		--driver $(BUILD_DIR)/slotC_drvr.bin \
		--vid-driver $(BUILD_DIR)/slotC_vid_drvr.bin \
		-o $@

slotC-decl: $(BUILD_DIR)/slotC_decl.bin

$(BUILD_DIR)/slotD_primary.bin: $(BUILD_DIR) fw/slotD_fpu/slotD_primary.S
	$(M68K_AS) -m68020 fw/slotD_fpu/slotD_primary.S -o $(BUILD_DIR)/slotD_primary.o
	$(M68K_OBJCOPY) -O binary -j .text $(BUILD_DIR)/slotD_primary.o $@

$(BUILD_DIR)/slotD_secondary.bin: $(BUILD_DIR) fw/slotD_fpu/slotD_secondary.S
	$(M68K_AS) -m68020 fw/slotD_fpu/slotD_secondary.S -o $(BUILD_DIR)/slotD_secondary.o
	$(M68K_OBJCOPY) -O binary -j .text $(BUILD_DIR)/slotD_secondary.o $@

SLOTD_DRVR_OBJS := \
	$(BUILD_DIR)/slotD_drvr_s.o \
	$(BUILD_DIR)/slotD_fpu_drvr.o \
	$(BUILD_DIR)/slotD_fpu_emu.o \
	$(BUILD_DIR)/slotD_fp_math.o

SLOTD_DRVR_EMU_CFLAGS := $(patsubst -Os,-O2,$(SLOT9_DRVR_CFLAGS))

$(BUILD_DIR)/slotD_drvr_s.o: fw/slotD_fpu/slotD_drvr.S | $(BUILD_DIR)
	$(M68K_CC) $(SLOT9_DRVR_CFLAGS) -c $< -o $@

$(BUILD_DIR)/slotD_fpu_drvr.o: fw/slotD_fpu/fpu_drvr.c fw/slotD_fpu/fpu_emu.h fw/common/fp_math.h | $(BUILD_DIR)
	$(M68K_CC) $(SLOT9_DRVR_CFLAGS) -c $< -o $@

$(BUILD_DIR)/slotD_fpu_emu.o: fw/slotD_fpu/fpu_emu.c fw/slotD_fpu/fpu_emu.h fw/common/fp_math.h | $(BUILD_DIR)
	$(M68K_CC) $(SLOT9_DRVR_CFLAGS) -c $< -o $@

$(BUILD_DIR)/slotD_fp_math.o: fw/common/fp_math.c fw/common/fp_math.h | $(BUILD_DIR)
	$(M68K_CC) $(SLOT9_DRVR_CFLAGS) -c $< -o $@

$(BUILD_DIR)/slotD_drvr.elf: $(SLOTD_DRVR_OBJS) fw/slotD_fpu/slotD_drvr.ld
	$(M68K_CC) -m68020 -nostdlib -Wl,-T,fw/slotD_fpu/slotD_drvr.ld -Wl,--gc-sections $(SLOTD_DRVR_OBJS) -lgcc -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/slotD_drvr.bin: $(BUILD_DIR)/slotD_drvr.elf
	$(M68K_OBJCOPY) -O binary -j .text $< $@

$(BUILD_DIR)/slotD_decl.bin: $(BUILD_DIR)/slotD_primary.bin $(BUILD_DIR)/slotD_secondary.bin $(BUILD_DIR)/slotD_drvr.bin tools/mk_decl_rom.py
	$(PYTHON) tools/mk_decl_rom.py \
		--board-name "PanoLogic G1 NuBus FPU" \
		--board-id 0xD100 \
		--part PANO-G1-FPU \
		--func-name PanoFPU \
		--cat 0x0001 \
		--ctype 0x0000 \
		--drsw 0x0103 \
		--drhw 0x0103 \
		--flags 0x0006 \
		--minor-len 0x10000 \
		--primary $(BUILD_DIR)/slotD_primary.bin \
		--secondary $(BUILD_DIR)/slotD_secondary.bin \
		--driver $(BUILD_DIR)/slotD_drvr.bin \
		-o $@

slotD-decl: $(BUILD_DIR)/slotD_decl.bin

$(BUILD_DIR)/m8_bootblock.bin: $(BUILD_DIR) fw/test_m8/m8_bootblock.S
	$(M68K_AS) -m68020 fw/test_m8/m8_bootblock.S -o $(BUILD_DIR)/m8_bootblock.o
	$(M68K_OBJCOPY) -O binary -j .text $(BUILD_DIR)/m8_bootblock.o $@

$(BUILD_DIR)/mac_iici_flash_m8.bin: $(BUILD_DIR) $(MAC_ROM) $(BUILD_DIR)/slot9_decl.bin $(BUILD_DIR)/slotA_decl.bin $(BUILD_DIR)/m8_bootblock.bin tools/pack_panomac.py
	$(PYTHON) tools/check_rom.py $(MAC_ROM)
	$(PYTHON) -c "import struct; d=bytearray(65536); bb=open('$(BUILD_DIR)/m8_bootblock.bin','rb').read(); assert len(bb)<=1024; d[:len(bb)]=bb; struct.pack_into('>HI',d,1024,0x4244,0); open('$(BUILD_DIR)/m8_test.img','wb').write(d)"
	dd if=/dev/zero of=$(BUILD_DIR)/dummy_bit.bin bs=1024 count=4 status=none
	$(PYTHON) tools/pack_panomac.py --bit $(BUILD_DIR)/dummy_bit.bin --rom $(MAC_ROM) \
		--slot9 $(BUILD_DIR)/slot9_decl.bin --slotA $(BUILD_DIR)/slotA_decl.bin --romdisk $(BUILD_DIR)/m8_test.img --pad-4mb -o $@

test-fpu-math: $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_fpu_math.vvp \
		rtl/periph/mac_fpu_math.v sim/tb/tb_mac_fpu_math.v
	$(VVP) $(BUILD_DIR)/tb_mac_fpu_math.vvp

test-blitter-unit: $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_blitter.vvp \
		rtl/video/mac_blitter.v sim/tb/tb_mac_blitter.v
	$(VVP) $(BUILD_DIR)/tb_mac_blitter.vvp

test-m8-unit: $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_slotA_eth.vvp \
		rtl/mac/m68k_ahb_bridge.v rtl/net/dp_bram_8x32.v rtl/net/eth_crc32.v \
		rtl/net/eth_crc32_8b.v rtl/net/eth_mdio.v rtl/net/eth_mac.v sim/tb/tb_slotA_eth.v
	$(VVP) $(BUILD_DIR)/tb_slotA_eth.vvp

$(BUILD_DIR)/blt_bootblock.bin: $(BUILD_DIR) fw/test_blitter/blt_bootblock.S
	$(M68K_AS) -m68020 fw/test_blitter/blt_bootblock.S -o $(BUILD_DIR)/blt_bootblock.o
	$(M68K_OBJCOPY) -O binary -j .text $(BUILD_DIR)/blt_bootblock.o $@

$(BUILD_DIR)/mac_iici_flash_blitter.bin: $(BUILD_DIR) $(MAC_ROM) $(BUILD_DIR)/slot9_decl.bin $(BUILD_DIR)/slotA_decl.bin $(BUILD_DIR)/slotC_decl.bin $(BUILD_DIR)/slotD_decl.bin $(BUILD_DIR)/blt_bootblock.bin tools/pack_panomac.py
	$(PYTHON) tools/check_rom.py $(MAC_ROM)
	$(PYTHON) -c "import struct; d=bytearray(65536); bb=open('$(BUILD_DIR)/blt_bootblock.bin','rb').read(); assert len(bb)<=1024; d[:len(bb)]=bb; struct.pack_into('>HI',d,1024,0x4244,0); open('$(BUILD_DIR)/blt_test.img','wb').write(d)"
	dd if=/dev/zero of=$(BUILD_DIR)/dummy_bit.bin bs=1024 count=4 status=none
	$(PYTHON) tools/pack_panomac.py --bit $(BUILD_DIR)/dummy_bit.bin --rom $(MAC_ROM) \
		--slot9 $(BUILD_DIR)/slot9_decl.bin --slotA $(BUILD_DIR)/slotA_decl.bin --slotC $(BUILD_DIR)/slotC_decl.bin --slotD $(BUILD_DIR)/slotD_decl.bin \
		--romdisk $(BUILD_DIR)/blt_test.img --pad-4mb -o $@

$(BUILD_DIR)/mac_iici_flash_sc512.bin: $(BUILD_DIR) $(MAC_ROM) $(BUILD_DIR)/slotC_decl.bin tools/mk_sim_flash.py
	$(PYTHON) tools/check_rom.py $(MAC_ROM)
	$(PYTHON) tools/mk_sim_flash.py $(MAC_ROM) --mon-sense 12 --slotC $(BUILD_DIR)/slotC_decl.bin -o $@

$(BUILD_DIR)/mac_iici_flash_sc640.bin: $(BUILD_DIR) $(MAC_ROM) $(BUILD_DIR)/slotC_decl.bin tools/mk_sim_flash.py
	$(PYTHON) tools/check_rom.py $(MAC_ROM)
	$(PYTHON) tools/mk_sim_flash.py $(MAC_ROM) --mon-sense 10 --slotC $(BUILD_DIR)/slotC_decl.bin -o $@

$(BUILD_DIR)/mac_iici_flash_sc800.bin: $(BUILD_DIR) $(MAC_ROM) $(BUILD_DIR)/slotC_decl.bin tools/mk_sim_flash.py
	$(PYTHON) tools/check_rom.py $(MAC_ROM)
	$(PYTHON) tools/mk_sim_flash.py $(MAC_ROM) --mon-sense 11 --slotC $(BUILD_DIR)/slotC_decl.bin -o $@

test-slotc-video-verilator: boot-rom $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/mac_iici_flash_sc512.bin $(BUILD_DIR)/mac_iici_flash_sc640.bin $(BUILD_DIR)/mac_iici_flash_sc800.bin sim/verilator/panomac_sim_top.v sim/verilator/tb_panomac_slotc_video.cpp
	@mkdir -p $(BUILD_DIR)/obj_scvid
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot.hex"' \
		--top-module panomac_sim_top -Mdir $(BUILD_DIR)/obj_scvid \
		sim/verilator/panomac_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_M1_VERILOG) \
		sim/verilator/tb_panomac_slotc_video.cpp
	$(BUILD_DIR)/obj_scvid/Vpanomac_sim_top $(BUILD_DIR)/mac_iici_flash_sc640.bin 640 $(BUILD_DIR)/sc_640x480.ppm
	$(BUILD_DIR)/obj_scvid/Vpanomac_sim_top $(BUILD_DIR)/mac_iici_flash_sc800.bin 800 $(BUILD_DIR)/sc_800x600.ppm
	$(BUILD_DIR)/obj_scvid/Vpanomac_sim_top $(BUILD_DIR)/mac_iici_flash_sc512.bin 512 $(BUILD_DIR)/sc_512x384.ppm

test-blitter-verilator: boot-rom $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/mac_iici_flash_blitter.bin sim/verilator/panomac_sim_top.v sim/verilator/tb_panomac_blitter.cpp
	@mkdir -p $(BUILD_DIR)/obj_blt
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot.hex"' \
		--top-module panomac_sim_top -Mdir $(BUILD_DIR)/obj_blt \
		sim/verilator/panomac_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_M1_VERILOG) \
		sim/verilator/tb_panomac_blitter.cpp
	$(BUILD_DIR)/obj_blt/Vpanomac_sim_top $(BUILD_DIR)/mac_iici_flash_blitter.bin

test-m8-verilator: boot-rom $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/mac_iici_flash_m8.bin sim/verilator/panomac_sim_top.v sim/verilator/tb_panomac_m8.cpp
	@mkdir -p $(BUILD_DIR)/obj_m8
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot.hex"' \
		--top-module panomac_sim_top -Mdir $(BUILD_DIR)/obj_m8 \
		sim/verilator/panomac_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_M1_VERILOG) \
		sim/verilator/tb_panomac_m8.cpp
	$(BUILD_DIR)/obj_m8/Vpanomac_sim_top $(BUILD_DIR)/mac_iici_flash_m8.bin

panomac-m8-xst-check: panomac-m1-xst-check

panomac-g1-bit: boot-rom constraints/panomac_g1.ucf
	@mkdir -p $(BUILD_DIR)/xst/projnav.tmp
	@rm -f $(BUILD_DIR)/panomac_g1.prj $(BUILD_DIR)/panomac_g1.xst
	@for f in $(TG68K_VHDL_SRCS); do echo "vhdl work \"../$$f\"" >> $(BUILD_DIR)/panomac_g1.prj; done
	@echo "verilog work \"../rtl/top/clock_reset_gen.v\"" >> $(BUILD_DIR)/panomac_g1.prj
	@echo "verilog work \"../rtl/mem/lpddr_ctrl.v\"" >> $(BUILD_DIR)/panomac_g1.prj
	@echo "verilog work \"../rtl/mem/lpddr_phy_s3e.v\"" >> $(BUILD_DIR)/panomac_g1.prj
	@for f in $(PANOMAC_M1_VERILOG); do echo "verilog work \"../$$f\"" >> $(BUILD_DIR)/panomac_g1.prj; done
	@echo "verilog work \"../rtl/top/panomac_g1_top.v\"" >> $(BUILD_DIR)/panomac_g1.prj
	@printf "set -tmpdir \"xst/projnav.tmp\"\nset -xsthdpdir \"xst\"\nrun -ifn panomac_g1.prj -ifmt mixed -ofn panomac_g1 -ofmt NGC -p $(G1_PART) -top panomac_g1_top -opt_mode Speed -opt_level 2 -use_new_parser yes -fsm_extract NO\n" > $(BUILD_DIR)/panomac_g1.xst
	set -e; source "$(ISE_SETTINGS)" >/dev/null 2>&1; \
	cd $(BUILD_DIR) && \
	xst -ifn panomac_g1.xst -ofn panomac_g1.syr && \
	ngdbuild -p $(G1_PART) -uc ../constraints/panomac_g1.ucf panomac_g1.ngc panomac_g1.ngd && \
	map -p $(G1_PART) -timing -ol high -pr b -w -o panomac_g1_map.ncd panomac_g1.ngd panomac_g1.pcf && \
	par -ol high -w panomac_g1_map.ncd panomac_g1.ncd panomac_g1.pcf && \
	trce -v 3 -s 5 -n 5 -fastpaths panomac_g1.ncd panomac_g1.pcf -o panomac_g1.twr && \
	bitgen -w -g Binary:Yes -g StartupClk:Cclk panomac_g1.ncd panomac_g1.bit panomac_g1.pcf && \
	$(PYTHON) ../tools/bit2bin.py panomac_g1.bit -o panomac_g1.bin && \
	bitgen -w -g StartupClk:JtagClk panomac_g1.ncd panomac_g1_jtag.bit panomac_g1.pcf
	@ls -lh $(BUILD_DIR)/panomac_g1.bit $(BUILD_DIR)/panomac_g1.bin $(BUILD_DIR)/panomac_g1_jtag.bit
	@grep -E "Timing errors:|0 errors" $(BUILD_DIR)/panomac_g1.twr | head -n 10 || true

spi-over-jtag-g1-bit: $(BUILD_DIR) rtl/top/spi_over_jtag_g1.v constraints/spi_over_jtag_g1.ucf
	@mkdir -p $(BUILD_DIR)/xst/projnav.tmp
	@printf "verilog work \"../rtl/top/spi_over_jtag_g1.v\"\n" > $(BUILD_DIR)/spi_over_jtag_g1.prj
	@printf "set -tmpdir \"xst/projnav.tmp\"\nset -xsthdpdir \"xst\"\nrun -ifn spi_over_jtag_g1.prj -ifmt mixed -ofn spi_over_jtag_g1 -ofmt NGC -p $(G1_PART) -top spi_over_jtag_g1 -opt_mode Speed -opt_level 1 -use_new_parser yes\n" > $(BUILD_DIR)/spi_over_jtag_g1.xst
	set -e; source "$(ISE_SETTINGS)" >/dev/null 2>&1; \
	cd $(BUILD_DIR) && \
	xst -ifn spi_over_jtag_g1.xst -ofn spi_over_jtag_g1.syr && \
	ngdbuild -p $(G1_PART) -uc ../constraints/spi_over_jtag_g1.ucf spi_over_jtag_g1.ngc spi_over_jtag_g1.ngd && \
	map -p $(G1_PART) -pr b -w -o spi_over_jtag_g1_map.ncd spi_over_jtag_g1.ngd spi_over_jtag_g1.pcf && \
	par -w spi_over_jtag_g1_map.ncd spi_over_jtag_g1.ncd spi_over_jtag_g1.pcf && \
	bitgen -w -g StartupClk:JtagClk spi_over_jtag_g1.ncd spi_over_jtag_g1.bit spi_over_jtag_g1.pcf
	@ls -lh $(BUILD_DIR)/spi_over_jtag_g1.bit

panomac-g1-images: $(BUILD_DIR)/panomac_g1.bin $(MAC_ROM) $(BUILD_DIR)/slot9_decl.bin $(BUILD_DIR)/slotA_decl.bin $(BUILD_DIR)/slotC_decl.bin $(BUILD_DIR)/slotD_decl.bin tools/pack_panomac.py
	$(PYTHON) tools/check_rom.py $(MAC_ROM)
	$(PYTHON) tools/pack_panomac.py --bit $(BUILD_DIR)/panomac_g1.bin --rom $(MAC_ROM) \
		--slot9 $(BUILD_DIR)/slot9_decl.bin --slotA $(BUILD_DIR)/slotA_decl.bin --slotC $(BUILD_DIR)/slotC_decl.bin --slotD $(BUILD_DIR)/slotD_decl.bin -o $(BUILD_DIR)/panomac_g1_base.bin
	@if [ -f $(BUILD_DIR)/macrd.dsk ]; then \
		$(PYTHON) tools/pack_panomac.py --bit $(BUILD_DIR)/panomac_g1.bin --rom $(MAC_ROM) \
			--slot9 $(BUILD_DIR)/slot9_decl.bin --slotA $(BUILD_DIR)/slotA_decl.bin --slotC $(BUILD_DIR)/slotC_decl.bin --slotD $(BUILD_DIR)/slotD_decl.bin --romdisk $(BUILD_DIR)/macrd.dsk -o $(BUILD_DIR)/panomac_g1_macrd.bin; \
	fi
	@if [ -f $(BUILD_DIR)/macrd6.dsk ]; then \
		$(PYTHON) tools/pack_panomac.py --bit $(BUILD_DIR)/panomac_g1.bin --rom $(MAC_ROM) \
			--slot9 $(BUILD_DIR)/slot9_decl.bin --slotA $(BUILD_DIR)/slotA_decl.bin --slotC $(BUILD_DIR)/slotC_decl.bin --slotD $(BUILD_DIR)/slotD_decl.bin --romdisk $(BUILD_DIR)/macrd6.dsk -o $(BUILD_DIR)/panomac_g1_macrd6.bin; \
	fi
	@if [ -f $(BUILD_DIR)/macrd7.dsk ]; then \
		$(PYTHON) tools/pack_panomac.py --bit $(BUILD_DIR)/panomac_g1.bin --rom $(MAC_ROM) \
			--slot9 $(BUILD_DIR)/slot9_decl.bin --slotA $(BUILD_DIR)/slotA_decl.bin --slotC $(BUILD_DIR)/slotC_decl.bin --slotD $(BUILD_DIR)/slotD_decl.bin --romdisk $(BUILD_DIR)/macrd7.dsk -o $(BUILD_DIR)/panomac_g1_macrd7.bin; \
	fi

$(BUILD_DIR)/panoram_init.elf: $(BUILD_DIR) fw/init_panoram/init.ld fw/init_panoram/init_entry.S fw/init_panoram/init_main.c fw/common/hfs_fmt.c fw/common/hfs_fmt.h fw/common/mac_rd_client.h
	$(M68K_CC) -m68020 -Os -mpcrel -ffreestanding -nostdlib -fno-builtin \
		-fno-jump-tables -fomit-frame-pointer --param=min-pagesize=0 \
		-Wall -Wextra -Werror \
		-Wl,-T,fw/init_panoram/init.ld fw/init_panoram/init_entry.S fw/init_panoram/init_main.c fw/common/hfs_fmt.c -lgcc -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/panoram_init.bin: $(BUILD_DIR)/panoram_init.elf
	$(M68K_OBJCOPY) -O binary -j .text $< $@

panoram-init: $(BUILD_DIR)/panoram_init.bin

$(BUILD_DIR)/panomac_cdev.elf: $(BUILD_DIR) fw/cdev_panomac/cdev.ld fw/cdev_panomac/cdev_entry.S fw/cdev_panomac/cdev_main.c fw/cdev_panomac/panomac_ui.c fw/cdev_panomac/panomac_ui.h fw/common/hfs_fmt.c fw/common/hfs_fmt.h fw/common/mac_rd_client.h
	$(M68K_CC) -m68020 -Os -mpcrel -ffreestanding -nostdlib -fno-builtin \
		-fno-jump-tables -fomit-frame-pointer --param=min-pagesize=0 \
		-Wall -Wextra -Werror \
		-Wl,-T,fw/cdev_panomac/cdev.ld fw/cdev_panomac/cdev_entry.S fw/cdev_panomac/cdev_main.c fw/cdev_panomac/panomac_ui.c fw/common/hfs_fmt.c -lgcc -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/panomac_cdev.bin: $(BUILD_DIR)/panomac_cdev.elf
	$(M68K_OBJCOPY) -O binary -j .text $< $@

$(BUILD_DIR)/panomac_app.elf: $(BUILD_DIR) fw/cdev_panomac/app.ld fw/cdev_panomac/app_entry.S fw/cdev_panomac/app_main.c fw/cdev_panomac/panomac_ui.c fw/cdev_panomac/panomac_ui.h fw/common/hfs_fmt.c fw/common/hfs_fmt.h fw/common/mac_rd_client.h
	$(M68K_CC) -m68020 -Os -mpcrel -ffreestanding -nostdlib -fno-builtin \
		-fno-jump-tables -fomit-frame-pointer --param=min-pagesize=0 \
		-Wall -Wextra -Werror \
		-Wl,-T,fw/cdev_panomac/app.ld fw/cdev_panomac/app_entry.S fw/cdev_panomac/app_main.c fw/cdev_panomac/panomac_ui.c fw/common/hfs_fmt.c -lgcc -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/panomac_app.bin: $(BUILD_DIR)/panomac_app.elf
	$(M68K_OBJCOPY) -O binary -j .text $< $@

CDEV_ICONS := \
	fw/icons/panomac_cdev_icn1.pnm fw/icons/panomac_cdev_icn4.pnm fw/icons/panomac_cdev_icn8.pnm \
	fw/icons/panomac_app_icn1.pnm fw/icons/panomac_app_icn4.pnm fw/icons/panomac_app_icn8.pnm \
	fw/icons/panoram_init_icn1.pnm fw/icons/panoram_init_icn4.pnm fw/icons/panoram_init_icn8.pnm \
	fw/icons/panomath_cdev_icn1.pnm fw/icons/panomath_cdev_icn4.pnm fw/icons/panomath_cdev_icn8.pnm

PMTH_ENGINE_CFLAGS := -m68020 -O2 -mpcrel -ffreestanding -nostdlib -fno-builtin \
	-fno-jump-tables -fno-merge-constants -fomit-frame-pointer \
	-ffunction-sections -fdata-sections --param=min-pagesize=0 \
	-Wall -Wextra -Werror

PMTH_ENGINE_OBJS := \
	$(BUILD_DIR)/pmth_sane_traps.o \
	$(BUILD_DIR)/pmth_sane_engine.o \
	$(BUILD_DIR)/pmth_fp_math.o

$(BUILD_DIR)/pmth_sane_traps.o: fw/cdev_panomath/sane_traps.S | $(BUILD_DIR)
	$(M68K_CC) $(PMTH_ENGINE_CFLAGS) -c $< -o $@

$(BUILD_DIR)/pmth_sane_engine.o: fw/cdev_panomath/sane_engine.c fw/cdev_panomath/panomath_state.h fw/common/fp_math.h | $(BUILD_DIR)
	$(M68K_CC) $(PMTH_ENGINE_CFLAGS) -c $< -o $@

$(BUILD_DIR)/pmth_fp_math.o: fw/common/fp_math.c fw/common/fp_math.h | $(BUILD_DIR)
	$(M68K_CC) $(PMTH_ENGINE_CFLAGS) -c $< -o $@

$(BUILD_DIR)/panomath_engine.elf: $(PMTH_ENGINE_OBJS) fw/cdev_panomath/pmth.ld
	$(M68K_CC) -m68020 -nostdlib -Wl,-T,fw/cdev_panomath/pmth.ld -Wl,--gc-sections \
		$(PMTH_ENGINE_OBJS) -lgcc -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/panomath_engine.bin: $(BUILD_DIR)/panomath_engine.elf
	$(M68K_OBJCOPY) -O binary -j .text $< $@

$(BUILD_DIR)/panomath_init.elf: $(BUILD_DIR) fw/cdev_panomath/init.ld fw/cdev_panomath/init_entry.S fw/cdev_panomath/panomath_init.c fw/cdev_panomath/panomath_state.h fw/common/fp_math.h fw/common/mac_rd_client.h
	$(M68K_CC) -m68020 -Os -mpcrel -ffreestanding -nostdlib -fno-builtin \
		-fno-jump-tables -fomit-frame-pointer --param=min-pagesize=0 \
		-Wall -Wextra -Werror \
		-Wl,-T,fw/cdev_panomath/init.ld fw/cdev_panomath/init_entry.S fw/cdev_panomath/panomath_init.c -lgcc -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/panomath_init.bin: $(BUILD_DIR)/panomath_init.elf
	$(M68K_OBJCOPY) -O binary -j .text $< $@

$(BUILD_DIR)/panomath_cdev.elf: $(BUILD_DIR) fw/cdev_panomath/cdev.ld fw/cdev_panomath/cdev_entry.S fw/cdev_panomath/panomath_cdev.c fw/cdev_panomath/panomath_state.h fw/common/mac_rd_client.h
	$(M68K_CC) -m68020 -Os -mpcrel -ffreestanding -nostdlib -fno-builtin \
		-fno-jump-tables -fomit-frame-pointer --param=min-pagesize=0 \
		-Wall -Wextra -Werror \
		-Wl,-T,fw/cdev_panomath/cdev.ld fw/cdev_panomath/cdev_entry.S fw/cdev_panomath/panomath_cdev.c -lgcc -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/panomath_cdev.bin: $(BUILD_DIR)/panomath_cdev.elf
	$(M68K_OBJCOPY) -O binary -j .text $< $@

panomath-cdev: $(BUILD_DIR)/panomath_cdev.bin $(BUILD_DIR)/panomath_init.bin $(BUILD_DIR)/panomath_engine.bin

panomac-cdev: $(BUILD_DIR)/panomac_cdev.bin $(BUILD_DIR)/panomac_app.bin $(BUILD_DIR)/panoram_init.bin $(BUILD_DIR)/panomath_cdev.bin $(BUILD_DIR)/panomath_init.bin $(BUILD_DIR)/panomath_engine.bin $(CDEV_ICONS) tools/pnm2icn.py tools/mk_cdev_pkg.py
	$(PYTHON) tools/mk_cdev_pkg.py --cdev-bin $(BUILD_DIR)/panomac_cdev.bin \
		--macbin-out $(BUILD_DIR)/mactools/PanoMac.cdev.bin \
		--cdev-hqx-out $(BUILD_DIR)/mactools/PanoMac.cdev.hqx \
		--app-bin $(BUILD_DIR)/panomac_app.bin \
		--app-macbin-out $(BUILD_DIR)/mactools/PanoMacApp.bin \
		--app-hqx-out $(BUILD_DIR)/mactools/PanoMacApp.hqx \
		--init-bin $(BUILD_DIR)/panoram_init.bin \
		--init-macbin-out $(BUILD_DIR)/mactools/PanoRAM.bin \
		--init-hqx-out $(BUILD_DIR)/mactools/PanoRAM.hqx \
		--math-cdev-bin $(BUILD_DIR)/panomath_cdev.bin \
		--math-init-bin $(BUILD_DIR)/panomath_init.bin \
		--math-engine-bin $(BUILD_DIR)/panomath_engine.bin \
		--math-icon-base fw/icons/panomath_cdev \
		--math-macbin-out $(BUILD_DIR)/mactools/PanoMath.bin \
		--math-hqx-out $(BUILD_DIR)/mactools/PanoMath.hqx \
		--cdev-icon-base fw/icons/panomac_cdev \
		--app-icon-base fw/icons/panomac_app \
		--init-icon-base fw/icons/panoram_init \
		--dsk-out $(BUILD_DIR)/panomac_tools.dsk

test-cdev-unit: panomac-cdev
	$(PYTHON) tools/pnm2icn.py --self-test
	$(PYTHON) tools/mk_cdev_pkg.py --self-test

$(BUILD_DIR)/rd_bootblock.bin: $(BUILD_DIR) fw/test_romdisk/rd_bootblock.S
	$(M68K_AS) -m68020 fw/test_romdisk/rd_bootblock.S -o $(BUILD_DIR)/rd_bootblock.o
	$(M68K_OBJCOPY) -O binary -j .text $(BUILD_DIR)/rd_bootblock.o $@

$(BUILD_DIR)/mac_iici_flash_romdisk.bin: $(BUILD_DIR) $(MAC_ROM) $(BUILD_DIR)/slot9_decl.bin $(BUILD_DIR)/rd_bootblock.bin tools/pack_panomac.py
	$(PYTHON) -c "import struct; d=bytearray(65536); bb=open('$(BUILD_DIR)/rd_bootblock.bin','rb').read(); assert len(bb)<=1024; d[:len(bb)]=bb; struct.pack_into('>HI',d,1024,0x4244,0); open('$(BUILD_DIR)/rd_test.img','wb').write(d)"
	dd if=/dev/zero of=$(BUILD_DIR)/dummy_bit.bin bs=1024 count=4 status=none
	$(PYTHON) tools/pack_panomac.py --bit $(BUILD_DIR)/dummy_bit.bin --rom $(MAC_ROM) \
		--slot9 $(BUILD_DIR)/slot9_decl.bin --romdisk $(BUILD_DIR)/rd_test.img --pad-4mb -o $@

test-romdisk-verilator: boot-rom $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/mac_iici_flash_romdisk.bin sim/verilator/panomac_sim_top.v sim/verilator/tb_panomac_romdisk.cpp
	@mkdir -p $(BUILD_DIR)/obj_romdisk
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot.hex"' \
		--top-module panomac_sim_top -Mdir $(BUILD_DIR)/obj_romdisk \
		sim/verilator/panomac_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_M1_VERILOG) \
		sim/verilator/tb_panomac_romdisk.cpp
	$(BUILD_DIR)/obj_romdisk/Vpanomac_sim_top $(BUILD_DIR)/mac_iici_flash_romdisk.bin

QUADRA_ROM := $(BUILD_DIR)/quadra800.rom

test-ddr2-unit: | $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -Ptb_ddr2_ctrl.DDR2_CLK_MHZ=50 -Ptb_ddr2_ctrl.RD_TAP_VAL=4 -Ptb_ddr2_ctrl.RD_DELAY_NS=4.5 \
		-o $(BUILD_DIR)/tb_ddr2_50.vvp \
		rtl/mem/ddr2_phy_s6.v rtl/mem/ddr2_ctrl.v sim/models/ddr2_model.v sim/tb/tb_ddr2_ctrl.v
	$(VVP) $(BUILD_DIR)/tb_ddr2_50.vvp
	$(IVERILOG) -g2012 -DSIMULATION -Wall -Ptb_ddr2_ctrl.DDR2_CLK_MHZ=100 -Ptb_ddr2_ctrl.RD_TAP_VAL=5 -Ptb_ddr2_ctrl.RD_DELAY_NS=4.5 \
		-o $(BUILD_DIR)/tb_ddr2_100_45.vvp \
		rtl/mem/ddr2_phy_s6.v rtl/mem/ddr2_ctrl.v sim/models/ddr2_model.v sim/tb/tb_ddr2_ctrl.v
	$(VVP) $(BUILD_DIR)/tb_ddr2_100_45.vvp
	$(IVERILOG) -g2012 -DSIMULATION -Wall -Ptb_ddr2_ctrl.DDR2_CLK_MHZ=100 -Ptb_ddr2_ctrl.RD_TAP_VAL=1 -Ptb_ddr2_ctrl.RD_DELAY_NS=2.0 \
		-o $(BUILD_DIR)/tb_ddr2_100_20.vvp \
		rtl/mem/ddr2_phy_s6.v rtl/mem/ddr2_ctrl.v sim/models/ddr2_model.v sim/tb/tb_ddr2_ctrl.v
	$(VVP) $(BUILD_DIR)/tb_ddr2_100_20.vvp

test-l1-cache-unit: | $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_l1_cache.vvp \
		rtl/mac/mac_l1_cache.v rtl/mac/m68k_bus16_to_32.v sim/tb/tb_mac_l1_cache.v
	$(VVP) $(BUILD_DIR)/tb_mac_l1_cache.vvp

test-m0-unit: test-ddr2-unit test-l1-cache-unit check-licenses check-privacy
	$(PYTHON) tools/check_rom.py $(QUADRA_ROM)

PANOMAC_G2_M1_VERILOG := \
	rtl/top/panomac_g2_soc.v \
	rtl/mac/m68k_bus16_to_32.v \
	rtl/mac/m68k_bus32_to_16.v \
	rtl/cpu/m68040_alu.v \
	rtl/cpu/m68040_muldiv.v \
	rtl/cpu/m68040_bf.v \
	rtl/cpu/m68040_decode.v \
	rtl/cpu/m68040_core.v \
	rtl/mac/mac_l1_cache.v \
	rtl/mac/mac_q800_mmu.v \
	rtl/mac/mac_mmu68040.v \
	rtl/mac/mac_fpu68040.v \
	rtl/mac/m68k_ahb_bridge.v \
	rtl/mac/mac_via1.v \
	rtl/mac/mac_via2.v \
	rtl/mac/mac_rtc_pram.v \
	rtl/mac/mac_q800_io_stubs.v \
	rtl/video/mac_dafb_video.v \
	rtl/video/mac_slotc_video.v \
	rtl/video/dvi_ch7301_tx.v \
	rtl/video/mac_blitter.v \
	rtl/audio/mac_asc.v \
	rtl/audio/idt_i2c_ctrl.v \
	rtl/usb/dp_bram_256x32_cdc.v \
	rtl/usb/ulpi_usb_host.v \
	rtl/periph/gpio_ctrl.v \
	rtl/periph/uart_dbg.v \
	rtl/periph/mac_fpu_math.v \
	rtl/net/dp_bram_8x32.v \
	rtl/net/eth_crc32.v \
	rtl/net/eth_crc32_8b.v \
	rtl/net/eth_mdio.v \
	rtl/net/eth_mac.v \
	rtl/net/mac_sonic.v \
	rtl/mem/spi_master.v

$(BUILD_DIR)/boot_g2.elf: boot/rom_g2/boot.ld boot/rom_g2/start.S boot/rom_g2/lz4_dec.c boot/rom_g2/boot_main.c | $(BUILD_DIR)
	$(M68K_CC) -m68040 -Os -ffreestanding -nostdlib -fno-builtin -fno-pic -fomit-frame-pointer \
		-Wall -Wextra -Werror -Wl,-T,boot/rom_g2/boot.ld \
		boot/rom_g2/start.S boot/rom_g2/lz4_dec.c boot/rom_g2/boot_main.c -o $@
	$(M68K_SIZE) $@

$(BUILD_DIR)/boot_g2.hex: $(BUILD_DIR)/boot_g2.elf tools/bin2hex32.py
	$(M68K_OBJCOPY) -O binary $< $(BUILD_DIR)/boot_g2.bin
	$(PYTHON) tools/bin2hex32.py $(BUILD_DIR)/boot_g2.bin -o $@ --words 1024 --big-endian

boot-g2: $(BUILD_DIR)/boot_g2.hex

$(BUILD_DIR)/q800_sim_flash.bin: $(QUADRA_ROM) tools/mk_sim_flash_g2.py | $(BUILD_DIR)
	$(PYTHON) tools/check_rom.py $(QUADRA_ROM)
	$(PYTHON) tools/mk_sim_flash_g2.py $(QUADRA_ROM) -o $@

$(BUILD_DIR)/test_040.hex: boot/test_040/test_040.ld boot/test_040/test_040.S | $(BUILD_DIR)
	$(M68K_CC) -m68040 -Os -ffreestanding -nostdlib -fno-builtin -fno-pic \
		-Wl,-T,boot/test_040/test_040.ld boot/test_040/test_040.S -o $(BUILD_DIR)/test_040.elf
	$(M68K_OBJCOPY) -O binary $(BUILD_DIR)/test_040.elf $(BUILD_DIR)/test_040.bin
	$(PYTHON) -c "d=open('$(BUILD_DIR)/test_040.bin','rb').read(); d+=b'\x00'*(len(d)%2); open('$@','w').write('\n'.join(f'{d[i]<<8|d[i+1]:04x}' for i in range(0,len(d),2))+'\n')"

test-tg68k-040: $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/test_040.hex sim/tb/tb_tg68k_040.v
	$(IVERILOG) -g2012 -o $(BUILD_DIR)/tb_tg68k_040.vvp $(BUILD_DIR)/tg68k_kernel.v sim/tb/tb_tg68k_040.v
	$(VVP) $(BUILD_DIR)/tb_tg68k_040.vvp

test-mmu68040-unit: | $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_mmu68040.vvp \
		rtl/mac/mac_mmu68040.v sim/tb/tb_mac_mmu68040.v
	$(VVP) $(BUILD_DIR)/tb_mac_mmu68040.vvp

test-m1-g2-unit: | $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_q800_m1.vvp \
		rtl/mac/mac_q800_mmu.v rtl/mac/mac_via2.v rtl/mac/mac_q800_io_stubs.v sim/tb/tb_mac_q800_m1.v
	$(VVP) $(BUILD_DIR)/tb_mac_q800_m1.vvp

test-m1-g2-verilator: boot-g2 $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/q800_sim_flash.bin sim/verilator/panomac_g2_sim_top.v sim/verilator/tb_panomac_g2_m1.cpp $(PANOMAC_G2_M1_VERILOG)
	@mkdir -p $(BUILD_DIR)/obj_g2_m1
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot_g2.hex"' \
		-GCPU_CORE=0 \
		--top-module panomac_g2_sim_top -Mdir $(BUILD_DIR)/obj_g2_m1 \
		sim/verilator/panomac_g2_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_G2_M1_VERILOG) \
		sim/verilator/tb_panomac_g2_m1.cpp
	$(BUILD_DIR)/obj_g2_m1/Vpanomac_g2_sim_top $(BUILD_DIR)/q800_sim_flash.bin

test-m1-g2: test-tg68k-040 test-m1-g2-unit test-m1-g2-verilator

$(BUILD_DIR)/q800_sim_flash_m2.bin: $(QUADRA_ROM) $(BUILD_DIR)/slotC_decl.bin tools/mk_sim_flash_g2.py | $(BUILD_DIR)
	$(PYTHON) tools/check_rom.py $(QUADRA_ROM)
	$(PYTHON) tools/mk_sim_flash_g2.py $(QUADRA_ROM) --slotC $(BUILD_DIR)/slotC_decl.bin -o $@

test-dafb-unit: | $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_dafb_video.vvp \
		rtl/video/mac_dafb_video.v rtl/video/dvi_ch7301_tx.v sim/tb/tb_mac_dafb_video.v
	$(VVP) $(BUILD_DIR)/tb_mac_dafb_video.vvp

test-blitter-g2-unit: | $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_blitter_g2.vvp \
		rtl/video/mac_blitter.v sim/tb/tb_mac_blitter_g2.v
	$(VVP) $(BUILD_DIR)/tb_mac_blitter_g2.vvp

test-m2-g2-unit: test-dafb-unit test-blitter-g2-unit

test-m2-g2-verilator: boot-g2 slotC-decl $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/q800_sim_flash_m2.bin sim/verilator/panomac_g2_sim_top.v sim/verilator/tb_panomac_g2_m2.cpp $(PANOMAC_G2_M1_VERILOG)
	@mkdir -p $(BUILD_DIR)/obj_g2_m2
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot_g2.hex"' \
		-GCPU_CORE=0 \
		--top-module panomac_g2_sim_top -Mdir $(BUILD_DIR)/obj_g2_m2 \
		sim/verilator/panomac_g2_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_G2_M1_VERILOG) \
		sim/verilator/tb_panomac_g2_m2.cpp
	$(BUILD_DIR)/obj_g2_m2/Vpanomac_g2_sim_top $(BUILD_DIR)/q800_sim_flash_m2.bin $(BUILD_DIR)/m2_g2_640x480.ppm

test-m2-g2: test-m2-g2-unit test-m2-g2-verilator

test-ulpi-dma-unit: | $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_ulpi_usb_dma.vvp \
		rtl/usb/dp_bram_256x32_cdc.v rtl/usb/ulpi_usb_host.v sim/models/ulpi_hs_hub_model.v sim/tb/tb_ulpi_usb_dma.v
	$(VVP) $(BUILD_DIR)/tb_ulpi_usb_dma.vvp

test-easc-unit: | $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_easc.vvp \
		rtl/audio/mac_asc.v sim/tb/tb_mac_easc.v
	$(VVP) $(BUILD_DIR)/tb_mac_easc.vvp

test-sonic-unit: | $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_sonic.vvp \
		rtl/net/dp_bram_8x32.v rtl/net/eth_crc32.v rtl/net/eth_crc32_8b.v \
		rtl/net/eth_mdio.v rtl/net/eth_mac.v rtl/net/mac_sonic.v sim/tb/tb_mac_sonic.v
	$(VVP) $(BUILD_DIR)/tb_mac_sonic.vvp

test-m3-g2-unit: test-ulpi-dma-unit test-easc-unit test-m7-unit

$(BUILD_DIR)/q800_sim_flash_m3.bin: $(QUADRA_ROM) $(BUILD_DIR)/slotE_decl.bin $(BUILD_DIR)/slotC_decl.bin tools/mk_sim_flash_g2.py | $(BUILD_DIR)
	$(PYTHON) tools/check_rom.py $(QUADRA_ROM)
	$(PYTHON) tools/mk_sim_flash_g2.py $(QUADRA_ROM) --slotE $(BUILD_DIR)/slotE_decl.bin --slotC $(BUILD_DIR)/slotC_decl.bin -o $@

test-m3-g2-verilator: boot-g2 slotE-decl slotC-decl $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/q800_sim_flash_m3.bin sim/verilator/panomac_g2_sim_top.v sim/verilator/ulpi_usb_model.h sim/verilator/tb_panomac_g2_m3.cpp $(PANOMAC_G2_M1_VERILOG)
	@mkdir -p $(BUILD_DIR)/obj_g2_m3
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot_g2.hex"' \
		-GCPU_CORE=0 \
		--top-module panomac_g2_sim_top -Mdir $(BUILD_DIR)/obj_g2_m3 \
		sim/verilator/panomac_g2_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_G2_M1_VERILOG) \
		sim/verilator/tb_panomac_g2_m3.cpp
	$(BUILD_DIR)/obj_g2_m3/Vpanomac_g2_sim_top $(BUILD_DIR)/q800_sim_flash_m3.bin $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/m3_g2_640x480.ppm

test-m3-g2: test-m3-g2-unit test-m3-g2-verilator

$(BUILD_DIR)/q800_sim_flash_m4.bin: $(QUADRA_ROM) $(BUILD_DIR)/slotE_decl.bin $(BUILD_DIR)/slotB_decl.bin $(BUILD_DIR)/slotC_decl.bin $(BUILD_DIR)/slotD_decl.bin tools/mk_sim_flash_g2.py | $(BUILD_DIR)
	$(PYTHON) tools/check_rom.py $(QUADRA_ROM)
	$(PYTHON) tools/mk_sim_flash_g2.py $(QUADRA_ROM) --slotE $(BUILD_DIR)/slotE_decl.bin --slotB $(BUILD_DIR)/slotB_decl.bin --slotC $(BUILD_DIR)/slotC_decl.bin --slotD $(BUILD_DIR)/slotD_decl.bin -o $@

test-m4-g2-verilator-sonic: boot-g2 slotE-decl slotB-decl slotC-decl slotD-decl $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/q800_sim_flash_m4.bin sim/verilator/panomac_g2_sim_top.v sim/verilator/ulpi_usb_model.h sim/verilator/tb_panomac_g2_m4.cpp $(PANOMAC_G2_M1_VERILOG)
	@mkdir -p $(BUILD_DIR)/obj_g2_m4_sonic
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot_g2.hex"' \
		-GETH_MODE=0 -GCPU_CORE=0 \
		--top-module panomac_g2_sim_top -Mdir $(BUILD_DIR)/obj_g2_m4_sonic \
		sim/verilator/panomac_g2_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_G2_M1_VERILOG) \
		sim/verilator/tb_panomac_g2_m4.cpp
	$(BUILD_DIR)/obj_g2_m4_sonic/Vpanomac_g2_sim_top $(BUILD_DIR)/q800_sim_flash_m4.bin $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/m4_g2_sonic_640x480.ppm 0

test-m4-g2-verilator-nubus: boot-g2 slotE-decl slotB-decl slotC-decl slotD-decl $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/q800_sim_flash_m4.bin sim/verilator/panomac_g2_sim_top.v sim/verilator/ulpi_usb_model.h sim/verilator/tb_panomac_g2_m4.cpp $(PANOMAC_G2_M1_VERILOG)
	@mkdir -p $(BUILD_DIR)/obj_g2_m4_nubus
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot_g2.hex"' \
		-GETH_MODE=1 -GCPU_CORE=0 \
		--top-module panomac_g2_sim_top -Mdir $(BUILD_DIR)/obj_g2_m4_nubus \
		sim/verilator/panomac_g2_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_G2_M1_VERILOG) \
		sim/verilator/tb_panomac_g2_m4.cpp
	$(BUILD_DIR)/obj_g2_m4_nubus/Vpanomac_g2_sim_top $(BUILD_DIR)/q800_sim_flash_m4.bin $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/m4_g2_nubus_640x480.ppm 1

test-m4-g2: test-sonic-unit test-fpu-unit test-panomath-unit test-panomath-m68k test-fpu-math test-m4-g2-verilator-sonic test-m4-g2-verilator-nubus

test-slotc-vid-unit: | $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_slotc_video.vvp \
		rtl/video/mac_slotc_video.v rtl/video/dvi_ch7301_tx.v sim/tb/tb_mac_slotc_video.v
	$(VVP) $(BUILD_DIR)/tb_mac_slotc_video.vvp

test-m5a-g2-verilator: boot-g2 slotE-decl slotB-decl slotC-decl slotD-decl $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/q800_sim_flash_m4.bin sim/verilator/panomac_g2_sim_top.v sim/verilator/ulpi_usb_model.h sim/verilator/tb_panomac_g2_m5a.cpp $(PANOMAC_G2_M1_VERILOG)
	@mkdir -p $(BUILD_DIR)/obj_g2_m5a
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot_g2.hex"' \
		-GETH_MODE=0 -GDUAL_HEAD=1 -GCPU_CORE=0 \
		--top-module panomac_g2_sim_top -Mdir $(BUILD_DIR)/obj_g2_m5a \
		sim/verilator/panomac_g2_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_G2_M1_VERILOG) \
		sim/verilator/tb_panomac_g2_m5a.cpp
	$(BUILD_DIR)/obj_g2_m5a/Vpanomac_g2_sim_top $(BUILD_DIR)/q800_sim_flash_m4.bin $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/m5a_head0_dvi0.ppm $(BUILD_DIR)/m5a_head1_dvi1.ppm

test-m5a-g2: test-slotc-vid-unit test-m5a-g2-verilator

test-m5b-g2-verilator: boot-g2 slotE-decl slotB-decl slotC-decl slotD-decl $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/q800_sim_flash_m4.bin sim/verilator/panomac_g2_sim_top.v sim/verilator/ulpi_usb_model.h sim/verilator/tb_panomac_g2_m5b.cpp $(PANOMAC_G2_M1_VERILOG)
	@mkdir -p $(BUILD_DIR)/obj_g2_m5b
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot_g2.hex"' \
		-GETH_MODE=0 -GDUAL_HEAD=0 -GHW_MMU=$(HW_MMU) -GCPU_CORE=0 \
		--top-module panomac_g2_sim_top -Mdir $(BUILD_DIR)/obj_g2_m5b \
		sim/verilator/panomac_g2_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_G2_M1_VERILOG) \
		sim/verilator/tb_panomac_g2_m5b.cpp
	$(BUILD_DIR)/obj_g2_m5b/Vpanomac_g2_sim_top $(BUILD_DIR)/q800_sim_flash_m4.bin $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/m5b_g2_640x480.ppm

test-m5b-g2: test-mmu68040-unit test-m5b-g2-verilator

$(BUILD_DIR)/test_fpu040.hex: boot/test_fpu040/test_fpu040.ld boot/test_fpu040/test_fpu040.S | $(BUILD_DIR)
	$(M68K_CC) -m68040 -Os -ffreestanding -nostdlib -fno-builtin -fno-pic \
		-Wl,-T,boot/test_fpu040/test_fpu040.ld boot/test_fpu040/test_fpu040.S -o $(BUILD_DIR)/test_fpu040.elf
	$(M68K_OBJCOPY) -O binary $(BUILD_DIR)/test_fpu040.elf $(BUILD_DIR)/test_fpu040.bin
	$(PYTHON) -c "d=open('$(BUILD_DIR)/test_fpu040.bin','rb').read(); d+=b'\x00'*(len(d)%2); open('$@','w').write('\n'.join(f'{d[i]<<8|d[i+1]:04x}' for i in range(0,len(d),2))+'\n')"

test-fpu68040-unit: | $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_mac_fpu68040.vvp \
		rtl/mac/mac_fpu68040.v sim/tb/tb_mac_fpu68040.v
	$(VVP) $(BUILD_DIR)/tb_mac_fpu68040.vvp

test-fpu68040-cpu: $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/test_fpu040.hex rtl/mac/mac_fpu68040.v sim/tb/tb_tg68k_fpu68040.v
	$(IVERILOG) -g2012 -o $(BUILD_DIR)/tb_tg68k_fpu68040.vvp $(BUILD_DIR)/tg68k_kernel.v rtl/mac/mac_fpu68040.v sim/tb/tb_tg68k_fpu68040.v
	$(VVP) $(BUILD_DIR)/tb_tg68k_fpu68040.vvp

M68040_CORE_SRCS := \
	rtl/cpu/m68040_alu.v \
	rtl/cpu/m68040_muldiv.v \
	rtl/cpu/m68040_bf.v \
	rtl/cpu/m68040_decode.v \
	rtl/cpu/m68040_core.v

$(BUILD_DIR)/test_m5d.hex: boot/test_m5d/test_m5d.ld boot/test_m5d/test_m5d.S | $(BUILD_DIR)
	$(M68K_CC) -m68040 -Os -ffreestanding -nostdlib -fno-builtin -fno-pic \
		-Wl,-T,boot/test_m5d/test_m5d.ld boot/test_m5d/test_m5d.S -o $(BUILD_DIR)/test_m5d.elf
	$(M68K_OBJCOPY) -O binary $(BUILD_DIR)/test_m5d.elf $(BUILD_DIR)/test_m5d.bin
	$(PYTHON) -c "d=open('$(BUILD_DIR)/test_m5d.bin','rb').read(); d+=b'\x00'*(len(d)%2); open('$@','w').write('\n'.join(f'{d[i]<<8|d[i+1]:04x}' for i in range(0,len(d),2))+'\n')"

test-m68040-alu: | $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_m68040_alu.vvp \
		rtl/cpu/m68040_alu.v sim/tb/tb_m68040_alu.v
	$(VVP) $(BUILD_DIR)/tb_m68040_alu.vvp

test-m68040-muldiv: | $(BUILD_DIR)
	$(IVERILOG) -g2012 -DSIMULATION -Wall -o $(BUILD_DIR)/tb_m68040_muldiv.vvp \
		rtl/cpu/m68040_muldiv.v sim/tb/tb_m68040_muldiv.v
	$(VVP) $(BUILD_DIR)/tb_m68040_muldiv.vvp

test-m68040-core: $(BUILD_DIR)/test_040.hex $(BUILD_DIR)/test_fpu040.hex $(BUILD_DIR)/test_m5d.hex $(M68040_CORE_SRCS) rtl/mac/mac_fpu68040.v sim/tb/tb_m68040_core.v
	$(IVERILOG) -g2005 -DSIMULATION -Wall -Ptb_m68040_core.TEST_MODE=0 -o $(BUILD_DIR)/tb_m68040_040.vvp \
		$(M68040_CORE_SRCS) rtl/mac/mac_fpu68040.v sim/tb/tb_m68040_core.v
	$(VVP) $(BUILD_DIR)/tb_m68040_040.vvp
	$(IVERILOG) -g2005 -DSIMULATION -Wall -Ptb_m68040_core.TEST_MODE=1 -o $(BUILD_DIR)/tb_m68040_fpu.vvp \
		$(M68040_CORE_SRCS) rtl/mac/mac_fpu68040.v sim/tb/tb_m68040_core.v
	$(VVP) $(BUILD_DIR)/tb_m68040_fpu.vvp
	$(IVERILOG) -g2005 -DSIMULATION -Wall -Ptb_m68040_core.TEST_MODE=2 -o $(BUILD_DIR)/tb_m68040_m5d.vvp \
		$(M68040_CORE_SRCS) rtl/mac/mac_fpu68040.v sim/tb/tb_m68040_core.v
	$(VVP) $(BUILD_DIR)/tb_m68040_m5d.vvp

test-m5c-g2-verilator: boot-g2 slotE-decl slotB-decl slotC-decl slotD-decl $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/tg68k_kernel.v $(BUILD_DIR)/q800_sim_flash_m4.bin sim/verilator/panomac_g2_sim_top.v sim/verilator/ulpi_usb_model.h sim/verilator/tb_panomac_g2_m5c.cpp $(PANOMAC_G2_M1_VERILOG)
	@mkdir -p $(BUILD_DIR)/obj_g2_m5c
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot_g2.hex"' \
		-GETH_MODE=0 -GDUAL_HEAD=0 -GHW_MMU=$(HW_MMU) -GHW_FPU=$(HW_FPU) -GCPU_CORE=0 \
		--top-module panomac_g2_sim_top -Mdir $(BUILD_DIR)/obj_g2_m5c \
		sim/verilator/panomac_g2_sim_top.v $(BUILD_DIR)/tg68k_kernel.v $(PANOMAC_G2_M1_VERILOG) \
		sim/verilator/tb_panomac_g2_m5c.cpp
	$(BUILD_DIR)/obj_g2_m5c/Vpanomac_g2_sim_top $(BUILD_DIR)/q800_sim_flash_m4.bin $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/m5c_g2_640x480.ppm

test-m5c-g2: test-fpu68040-unit test-fpu68040-cpu test-m5c-g2-verilator

test-m5d-g2-verilator: boot-g2 slotE-decl slotB-decl slotC-decl slotD-decl $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/q800_sim_flash_m4.bin sim/verilator/panomac_g2_sim_top.v sim/verilator/ulpi_usb_model.h sim/verilator/tb_panomac_g2_m5d.cpp $(PANOMAC_G2_M1_VERILOG)
	@mkdir -p $(BUILD_DIR)/obj_g2_m5d
	$(VERILATOR) --cc --exe --build -j 4 -CFLAGS "-O3" \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNDRIVEN -Wno-LATCH -Wno-COMBDLY -Wno-BLKSEQ -Wno-UNOPTFLAT \
		-Wno-UNSIGNED -Wno-PINCONNECTEMPTY -Wno-CASEINCOMPLETE -Wno-DECLFILENAME \
		-DSIMULATION \
		-GBOOT_INIT_HEX='"$(CURDIR)/$(BUILD_DIR)/boot_g2.hex"' \
		-GETH_MODE=0 -GDUAL_HEAD=0 -GHW_MMU=$(HW_MMU) -GHW_FPU=$(HW_FPU) -GCPU_CORE=1 \
		--top-module panomac_g2_sim_top -Mdir $(BUILD_DIR)/obj_g2_m5d \
		sim/verilator/panomac_g2_sim_top.v $(PANOMAC_G2_M1_VERILOG) \
		sim/verilator/tb_panomac_g2_m5d.cpp
	$(BUILD_DIR)/obj_g2_m5d/Vpanomac_g2_sim_top $(BUILD_DIR)/q800_sim_flash_m4.bin $(BUILD_DIR)/m6_usb_hd.img $(BUILD_DIR)/m5d_g2_640x480.ppm

test-m5d-g2: test-m68040-alu test-m68040-muldiv test-m68040-core test-m5d-g2-verilator

BOARD        ?= g2b
ETH_MODE     ?= SONIC
DUAL_HEAD    ?= 0
HW_MMU       ?= 1
HW_FPU       ?= 1
CPU_CORE     ?= 1
DDR2_CLK_MHZ ?= 100

ifeq ($(BOARD),g2c)
  G2_PART := xc6slx100-3-fgg484
else
  G2_PART := xc6slx150-2-fgg484
endif

ifeq ($(ETH_MODE),NUBUS)
  G2_ETH_PARAM := 1
else
  G2_ETH_PARAM := 0
endif

G2_BUILD_TAG := $(BOARD)_$(ETH_MODE)$(if $(filter 1,$(DUAL_HEAD)),_dh1,)_d$(DDR2_CLK_MHZ)

G2_SYNTH_VERILOG := \
	rtl/top/g2_clock_reset.v \
	rtl/top/g2_video_clkgen.v \
	rtl/top/g2_audio_clkgen.v \
	rtl/mem/ddr2_phy_s6.v \
	rtl/mem/ddr2_ctrl.v \
	$(PANOMAC_G2_M1_VERILOG) \
	rtl/top/panomac_g2_top.v

panomac-g2-prep: boot-g2 constraints/panomac_g2.ucf
	@mkdir -p $(BUILD_DIR)/xst/projnav.tmp
	@rm -f $(BUILD_DIR)/panomac_g2_$(G2_BUILD_TAG).prj $(BUILD_DIR)/panomac_g2_$(G2_BUILD_TAG).xst
	@if [ "$(CPU_CORE)" = "0" ]; then for f in $(TG68K_VHDL_SRCS); do echo "vhdl work \"../$$f\"" >> $(BUILD_DIR)/panomac_g2_$(G2_BUILD_TAG).prj; done; fi
	@for f in $(G2_SYNTH_VERILOG); do echo "verilog work \"../$$f\"" >> $(BUILD_DIR)/panomac_g2_$(G2_BUILD_TAG).prj; done
	@printf "set -tmpdir \"xst/projnav.tmp\"\nset -xsthdpdir \"xst\"\nrun -ifn panomac_g2_$(G2_BUILD_TAG).prj -ifmt mixed -ofn panomac_g2_$(G2_BUILD_TAG) -ofmt NGC -p $(G2_PART) -top panomac_g2_top -opt_mode Speed -opt_level 2 -use_new_parser yes -fsm_extract NO -generics {BOOT_INIT_HEX=\"$(CURDIR)/$(BUILD_DIR)/boot_g2.hex\" ETH_MODE=$(G2_ETH_PARAM) DUAL_HEAD=$(DUAL_HEAD) HW_MMU=$(HW_MMU) HW_FPU=$(HW_FPU) CPU_CORE=$(CPU_CORE) DDR2_CLK_MHZ=$(DDR2_CLK_MHZ)}\n" > $(BUILD_DIR)/panomac_g2_$(G2_BUILD_TAG).xst

G2_UCF_ARGS := -uc ../constraints/panomac_g2.ucf $(if $(filter 50,$(DDR2_CLK_MHZ)),-uc ../constraints/panomac_g2_d50.ucf,)

panomac-g2-ise:
	set -e; source "$(ISE_SETTINGS)" >/dev/null 2>&1; \
	cd $(BUILD_DIR) && \
	xst -ifn panomac_g2_$(G2_BUILD_TAG).xst -ofn panomac_g2_$(G2_BUILD_TAG).syr && \
	ngdbuild -p $(G2_PART) $(G2_UCF_ARGS) panomac_g2_$(G2_BUILD_TAG).ngc panomac_g2_$(G2_BUILD_TAG).ngd && \
	map -p $(G2_PART) -pr b -ol high -w -o panomac_g2_$(G2_BUILD_TAG)_map.ncd panomac_g2_$(G2_BUILD_TAG).ngd panomac_g2_$(G2_BUILD_TAG).pcf && \
	par -ol high -w panomac_g2_$(G2_BUILD_TAG)_map.ncd panomac_g2_$(G2_BUILD_TAG).ncd panomac_g2_$(G2_BUILD_TAG).pcf && \
	trce -v 3 -n 5 -fastpaths panomac_g2_$(G2_BUILD_TAG).ncd panomac_g2_$(G2_BUILD_TAG).pcf -o panomac_g2_$(G2_BUILD_TAG).twr && \
	bitgen -w -g Binary:Yes -g StartupClk:Cclk -g ConfigRate:26 -g Compress panomac_g2_$(G2_BUILD_TAG).ncd panomac_g2_$(G2_BUILD_TAG).bit panomac_g2_$(G2_BUILD_TAG).pcf && \
	$(PYTHON) ../tools/bit2bin.py panomac_g2_$(G2_BUILD_TAG).bit -o panomac_g2_$(G2_BUILD_TAG).bin
	@grep -E "Timing errors:|0 errors|ERROR" $(BUILD_DIR)/panomac_g2_$(G2_BUILD_TAG).twr | head -n 10 || true

panomac-g2-bit: panomac-g2-prep panomac-g2-ise

panomac-g2-images: slotE-decl slotB-decl slotC-decl slotD-decl $(QUADRA_ROM) tools/pack_panomac_g2.py
	$(PYTHON) tools/pack_panomac_g2.py --board g2b --rom $(QUADRA_ROM) \
		--slotE $(BUILD_DIR)/slotE_decl.bin --slotB $(BUILD_DIR)/slotB_decl.bin \
		--slotC $(BUILD_DIR)/slotC_decl.bin --slotD $(BUILD_DIR)/slotD_decl.bin \
		$(if $(wildcard $(BUILD_DIR)/panomac_g2_g2b_$(ETH_MODE)_d$(DDR2_CLK_MHZ).bin),--bit $(BUILD_DIR)/panomac_g2_g2b_$(ETH_MODE)_d$(DDR2_CLK_MHZ).bin,) \
		-o $(BUILD_DIR)/panomac_g2b_multiboot.bin
	$(PYTHON) tools/pack_panomac_g2.py --board g2c --rom $(QUADRA_ROM) \
		--slotE $(BUILD_DIR)/slotE_decl.bin --slotB $(BUILD_DIR)/slotB_decl.bin \
		--slotC $(BUILD_DIR)/slotC_decl.bin --slotD $(BUILD_DIR)/slotD_decl.bin \
		$(if $(wildcard $(BUILD_DIR)/panomac_g2_g2c_$(ETH_MODE)_d$(DDR2_CLK_MHZ).bin),--bit $(BUILD_DIR)/panomac_g2_g2c_$(ETH_MODE)_d$(DDR2_CLK_MHZ).bin,) \
		-o $(BUILD_DIR)/panomac_g2c_multiboot.bin
	$(PYTHON) tools/pack_panomac_g2.py --board g2b --standalone --rom $(QUADRA_ROM) \
		--slotE $(BUILD_DIR)/slotE_decl.bin --slotB $(BUILD_DIR)/slotB_decl.bin \
		--slotC $(BUILD_DIR)/slotC_decl.bin --slotD $(BUILD_DIR)/slotD_decl.bin \
		$(if $(wildcard $(BUILD_DIR)/panomac_g2_g2b_$(ETH_MODE)_d$(DDR2_CLK_MHZ).bin),--bit $(BUILD_DIR)/panomac_g2_g2b_$(ETH_MODE)_d$(DDR2_CLK_MHZ).bin,) \
		-o $(BUILD_DIR)/panomac_g2_standalone.bin

clean:
	rm -rf $(BUILD_DIR) obj_dir
