#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Pack a 1 MB Quadra 800 ROM (and optional Slot $E / Slot $C Decl ROMs & PMRD ROMDisk) into a G2 SPI flash image."""

import argparse
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from pack_fw import lz4_compress_block  # noqa: E402

PMRM_MAGIC = 0x504D524D      # "PMRM"
PMDR_MAGIC = 0x504D4452      # "PMDR"
PMDR_EXT_SLOTC = 0x504D4331  # "PMC1"
PMDR_EXT_G2 = 0x504D4732     # "PMG2" (Slot $E, $B, $C, $D)
PMRD_MAGIC = 0x504D5244      # "PMRD"
ROM_OFFSET = 0x100000
DECL_OFFSET = 0x1B0000
ROMDISK_OFFSET = 0x200000
BASE_FLASH_SIZE = 2 * 1024 * 1024
MAX_ROM_REGION = DECL_OFFSET - ROM_OFFSET
MAX_DECL_REGION = ROMDISK_OFFSET - DECL_OFFSET


def word_sum_be(data: bytes) -> int:
    padded = data + b"\x00" * ((4 - len(data) % 4) % 4)
    total = 0
    for i in range(0, len(padded), 4):
        total = (total + struct.unpack_from(">I", padded, i)[0]) & 0xFFFFFFFF
    return total


def main() -> int:
    ap = argparse.ArgumentParser(description="Pack Quadra 800 ROM into G2 sim SPI flash image.")
    ap.add_argument("input", help="Input raw Quadra 800 ROM binary (1 MB)")
    ap.add_argument("--slotE", default=None, help="Optional Slot $E (.PanoUSB) Decl ROM binary")
    ap.add_argument("--slotB", default=None, help="Optional Slot $B (.ENET) Decl ROM binary")
    ap.add_argument("--slotC", default=None, help="Optional Slot $C (.PanoQD) Decl ROM binary")
    ap.add_argument("--slotD", default=None, help="Optional Slot $D (.PanoFPU) Decl ROM binary")
    ap.add_argument("--romdisk", default=None, help="Optional HFS ROMDisk image (packed as PMRD at 0x200000)")
    ap.add_argument("-o", "--output", required=True, help="Output SPI flash binary")
    args = ap.parse_args()

    with open(args.input, "rb") as fh:
        raw = fh.read()

    if len(raw) == 0 or (len(raw) % 4) != 0:
        print(f"ERROR: input size {len(raw)} must be non-zero multiple of 4 bytes", file=sys.stderr)
        return 1

    comp = lz4_compress_block(raw)
    hdr = struct.pack(">IIII", PMRM_MAGIC, len(raw), len(comp), word_sum_be(raw))
    total_payload = len(hdr) + len(comp)

    if total_payload > MAX_ROM_REGION:
        print(
            f"ERROR: compressed ROM {total_payload} B exceeds region ({MAX_ROM_REGION} B)",
            file=sys.stderr,
        )
        return 1

    rd_blob = b""
    if args.romdisk:
        rd_raw = open(args.romdisk, "rb").read()
        if len(rd_raw) == 0 or (len(rd_raw) % 512) != 0:
            print(f"ERROR: {args.romdisk} size {len(rd_raw)} must be non-zero multiple of 512", file=sys.stderr)
            return 1
        rd_comp = lz4_compress_block(rd_raw)
        rd_hdr = struct.pack(">IIII", PMRD_MAGIC, len(rd_raw), len(rd_comp), word_sum_be(rd_raw))
        rd_blob = rd_hdr + rd_comp
        print(f"Packed ROMDisk {args.romdisk}: raw={len(rd_raw)} B -> lz4={len(rd_comp)} B at 0x{ROMDISK_OFFSET:06X}")

    flash_size = BASE_FLASH_SIZE
    if rd_blob:
        need = ROMDISK_OFFSET + len(rd_blob)
        if need > 8 * 1024 * 1024:
            print(f"ERROR: flash image {need} B exceeds 8 MB", file=sys.stderr)
            return 1
        flash_size = 4 * 1024 * 1024 if need <= 4 * 1024 * 1024 else 8 * 1024 * 1024

    image = bytearray(b"\xFF" * flash_size)
    image[ROM_OFFSET : ROM_OFFSET + len(hdr)] = hdr
    image[ROM_OFFSET + len(hdr) : ROM_OFFSET + total_payload] = comp

    if args.slotE or args.slotB or args.slotC or args.slotD:
        def pack_slot(path, label):
            if not path:
                return 0, 0, 0, b""
            raw_d = open(path, "rb").read()
            if len(raw_d) == 0 or (len(raw_d) % 4) != 0 or len(raw_d) > 65536:
                raise SystemExit(f"ERROR: {path} size {len(raw_d)} must be 4..65536 and multiple of 4")
            comp_d = lz4_compress_block(raw_d)
            pad_d = comp_d + b"\x00" * ((4 - len(comp_d) % 4) % 4)
            print(f"Packed {label} {path}: raw={len(raw_d)} B -> lz4={len(comp_d)} B")
            return len(raw_d), len(comp_d), word_sum_be(raw_d), pad_d

        se_raw, se_len, se_sum, se_pad = pack_slot(args.slotE, "Slot $E")
        sb_raw, sb_len, sb_sum, sb_pad = pack_slot(args.slotB, "Slot $B")
        sc_raw, sc_len, sc_sum, sc_pad = pack_slot(args.slotC, "Slot $C")
        sd_raw, sd_len, sd_sum, sd_pad = pack_slot(args.slotD, "Slot $D")

        use_g2 = bool(args.slotB or args.slotD)
        if use_g2:
            ext_magic = PMDR_EXT_G2
            sc_blob = struct.pack(">III", sc_raw, sc_len, sc_sum) + sc_pad
            sd_blob = struct.pack(">III", sd_raw, sd_len, sd_sum) + sd_pad
            pmdr_hdr = struct.pack(">IIIIIIII", PMDR_MAGIC, se_raw, se_len, se_sum, sb_raw, sb_len, sb_sum, ext_magic)
            decl_blob = pmdr_hdr + se_pad + sb_pad + sc_blob + sd_blob
        else:
            sc_blob = (struct.pack(">III", sc_raw, sc_len, sc_sum) + sc_pad) if args.slotC else b""
            ext_magic = PMDR_EXT_SLOTC if args.slotC else 0
            pmdr_hdr = struct.pack(">IIIIIIII", PMDR_MAGIC, se_raw, se_len, se_sum, 0, 0, 0, ext_magic)
            decl_blob = pmdr_hdr + se_pad + sc_blob

        if len(decl_blob) > MAX_DECL_REGION:
            print(f"ERROR: Decl ROM container {len(decl_blob)} B > {MAX_DECL_REGION} B", file=sys.stderr)
            return 1
        image[DECL_OFFSET : DECL_OFFSET + len(decl_blob)] = decl_blob

    if rd_blob:
        image[ROMDISK_OFFSET : ROMDISK_OFFSET + len(rd_blob)] = rd_blob

    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "wb") as fh:
        fh.write(image)

    ratio = 100.0 * len(comp) / len(raw)
    print(
        f"Packed {args.input}: raw={len(raw)} B -> lz4={len(comp)} B ({ratio:.1f}%), "
        f"total={total_payload} / {MAX_ROM_REGION} B at 0x{ROM_OFFSET:06X}, flash={flash_size // (1024*1024)} MB"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
