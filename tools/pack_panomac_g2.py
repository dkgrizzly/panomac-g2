#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Pack PanoMac G2 SPI flash images for G2B (16 MB) and G2C (8 MB).

Supports pano_ldr MultiBoot layout (preserving locked factory MAC and last-sector
pano_ldr settings) as well as --standalone raw 0x000000 flash images.
"""

import argparse
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from pack_fw import lz4_compress_block  # noqa: E402

PMRM_MAGIC = 0x504D524D   # "PMRM"
PMDR_MAGIC = 0x504D4452   # "PMDR"
PMDR_EXT_G2 = 0x504D4732  # "PMG2"
PMRD_MAGIC = 0x504D5244   # "PMRD"

LAYOUTS = {
    "g2b": {
        "flash_size": 16 * 1024 * 1024,
        "bit_off":    0x480000,
        "bit_end":    0x8C0000,
        "rom_off":    0x900000,
        "decl_off":   0x9B0000,
        "rd_off":     0xA00000,
        "rd_end":     0xFC0000,
    },
    "g2c": {
        "flash_size": 8 * 1024 * 1024,
        "bit_off":    0x280000,
        "bit_end":    0x5B0000,
        "rom_off":    0x5B0000,
        "decl_off":   0x650000,
        "rd_off":     0x6D0000,
        "rd_end":     0x7F0000,
    },
    "standalone": {
        "flash_size": 8 * 1024 * 1024,
        "bit_off":    0x000000,
        "bit_end":    0x5B0000,
        "rom_off":    0x5B0000,
        "decl_off":   0x650000,
        "rd_off":     0x6D0000,
        "rd_end":     0x800000,
    },
}


def word_sum_be(data: bytes) -> int:
    padded = data + b"\x00" * ((4 - len(data) % 4) % 4)
    total = 0
    for i in range(0, len(padded), 4):
        total = (total + struct.unpack_from(">I", padded, i)[0]) & 0xFFFFFFFF
    return total


def pack_decl(path: str | None) -> tuple[int, int, int, bytes]:
    if not path:
        return 0, 0, 0, b""
    raw = open(path, "rb").read()
    if len(raw) == 0 or (len(raw) % 4) != 0 or len(raw) > 65536:
        raise ValueError(f"{path}: Decl ROM size {len(raw)} must be 4..65536 (multiple of 4)")
    comp = lz4_compress_block(raw)
    pad = comp + b"\x00" * ((4 - len(comp) % 4) % 4)
    return len(raw), len(comp), word_sum_be(raw), pad


def main() -> int:
    ap = argparse.ArgumentParser(description="Pack PanoMac G2 SPI flash image (G2B/G2C/standalone).")
    ap.add_argument("--board", choices=["g2b", "g2c"], required=True, help="Target board (g2b=16MB, g2c=8MB)")
    ap.add_argument("--standalone", action="store_true", help="Emit raw standalone 0x000000 image")
    ap.add_argument("--bit", default=None, help="Compressed FPGA bitstream (.bin)")
    ap.add_argument("--rom", required=True, help="Raw 1 MB Quadra 800 ROM binary")
    ap.add_argument("--slotE", default=None, help="Slot $E (.PanoUSB) Decl ROM")
    ap.add_argument("--slotB", default=None, help="Slot $B (.ENET) Decl ROM")
    ap.add_argument("--slotC", default=None, help="Slot $C (.PanoQD) Decl ROM")
    ap.add_argument("--slotD", default=None, help="Slot $D (.PanoFPU) Decl ROM")
    ap.add_argument("--romdisk", default=None, help="Optional HFS ROMDisk image")
    ap.add_argument("-o", "--output", required=True, help="Output flash image path")
    args = ap.parse_args()

    lay = LAYOUTS["standalone" if args.standalone else args.board]
    rom_raw = open(args.rom, "rb").read()
    if len(rom_raw) == 0 or (len(rom_raw) % 4) != 0:
        print(f"ERROR: ROM size {len(rom_raw)} must be non-zero multiple of 4", file=sys.stderr)
        return 1

    rom_comp = lz4_compress_block(rom_raw)
    rom_hdr = struct.pack(">IIII", PMRM_MAGIC, len(rom_raw), len(rom_comp), word_sum_be(rom_raw))
    rom_blob = rom_hdr + rom_comp

    # Enforce strict non-overlap with Decl ROM / locked factory data
    rom_limit = lay["decl_off"] - lay["rom_off"]
    if len(rom_blob) > rom_limit:
        print(f"ERROR: compressed ROM {len(rom_blob)} B exceeds slot {rom_limit} B", file=sys.stderr)
        return 1

    se_raw, se_len, se_sum, se_pad = pack_decl(args.slotE)
    sb_raw, sb_len, sb_sum, sb_pad = pack_decl(args.slotB)
    sc_raw, sc_len, sc_sum, sc_pad = pack_decl(args.slotC)
    sd_raw, sd_len, sd_sum, sd_pad = pack_decl(args.slotD)
    pmdr_hdr = struct.pack(">IIIIIIII", PMDR_MAGIC, se_raw, se_len, se_sum, sb_raw, sb_len, sb_sum, PMDR_EXT_G2)
    decl_blob = (
        pmdr_hdr + se_pad + sb_pad
        + struct.pack(">III", sc_raw, sc_len, sc_sum) + sc_pad
        + struct.pack(">III", sd_raw, sd_len, sd_sum) + sd_pad
    )
    decl_limit = (0x6B0000 if (args.board == "g2c" and not args.standalone) else lay["rd_off"]) - lay["decl_off"]
    if len(decl_blob) > decl_limit:
        print(f"ERROR: Decl ROM container {len(decl_blob)} B exceeds {decl_limit} B", file=sys.stderr)
        return 1

    rd_blob = b""
    if args.romdisk:
        rd_raw = open(args.romdisk, "rb").read()
        if len(rd_raw) == 0 or (len(rd_raw) % 512) != 0:
            print(f"ERROR: ROMDisk size {len(rd_raw)} must be non-zero multiple of 512", file=sys.stderr)
            return 1
        rd_comp = lz4_compress_block(rd_raw)
        rd_blob = struct.pack(">IIII", PMRD_MAGIC, len(rd_raw), len(rd_comp), word_sum_be(rd_raw)) + rd_comp
        rd_limit = lay["rd_end"] - lay["rd_off"]
        if len(rd_blob) > rd_limit:
            print(f"ERROR: compressed ROMDisk {len(rd_blob)} B exceeds {rd_limit} B", file=sys.stderr)
            return 1

    flash = bytearray(b"\xFF" * lay["flash_size"])
    if args.bit:
        bit_data = open(args.bit, "rb").read()
        bit_limit = lay["bit_end"] - lay["bit_off"]
        if len(bit_data) == 0 or len(bit_data) > bit_limit:
            print(f"ERROR: bitstream {len(bit_data)} B exceeds {bit_limit} B", file=sys.stderr)
            return 1
        flash[lay["bit_off"] : lay["bit_off"] + len(bit_data)] = bit_data

    flash[lay["rom_off"] : lay["rom_off"] + len(rom_blob)] = rom_blob
    flash[lay["decl_off"] : lay["decl_off"] + len(decl_blob)] = decl_blob
    if rd_blob:
        flash[lay["rd_off"] : lay["rd_off"] + len(rd_blob)] = rd_blob

    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "wb") as fh:
        fh.write(flash)

    mode = "standalone" if args.standalone else f"{args.board}-multiboot"
    print(
        f"Packed {args.output} ({mode}, {len(flash) // (1024 * 1024)} MB): "
        f"rom={len(rom_blob)} B @0x{lay['rom_off']:06X}, "
        f"decl={len(decl_blob)} B @0x{lay['decl_off']:06X}"
        + (f", rd={len(rd_blob)} B @0x{lay['rd_off']:06X}" if rd_blob else "")
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
