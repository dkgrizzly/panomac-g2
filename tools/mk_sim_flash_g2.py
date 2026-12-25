#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Pack a 1 MB Quadra 800 ROM (and optional Slot $C Decl ROM) into a 2 MB G2 SPI flash image."""

import argparse
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from pack_fw import lz4_compress_block  # noqa: E402

PMRM_MAGIC = 0x504D524D      # "PMRM"
PMDR_MAGIC = 0x504D4452      # "PMDR"
PMDR_EXT_SLOTC = 0x504D4331  # "PMC1"
ROM_OFFSET = 0x100000
DECL_OFFSET = 0x1B0000
FLASH_SIZE = 2 * 1024 * 1024
MAX_ROM_REGION = DECL_OFFSET - ROM_OFFSET
MAX_DECL_REGION = FLASH_SIZE - DECL_OFFSET


def word_sum_be(data: bytes) -> int:
    padded = data + b"\x00" * ((4 - len(data) % 4) % 4)
    total = 0
    for i in range(0, len(padded), 4):
        total = (total + struct.unpack_from(">I", padded, i)[0]) & 0xFFFFFFFF
    return total


def main() -> int:
    ap = argparse.ArgumentParser(description="Pack Quadra 800 ROM into 2 MB G2 sim SPI flash image.")
    ap.add_argument("input", help="Input raw Quadra 800 ROM binary (1 MB)")
    ap.add_argument("--slotC", default=None, help="Optional Slot $C Decl ROM binary")
    ap.add_argument("-o", "--output", required=True, help="Output 2 MB SPI flash binary")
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

    image = bytearray(b"\xFF" * FLASH_SIZE)
    image[ROM_OFFSET : ROM_OFFSET + len(hdr)] = hdr
    image[ROM_OFFSET + len(hdr) : ROM_OFFSET + total_payload] = comp

    if args.slotC:
        sc = open(args.slotC, "rb").read()
        if len(sc) == 0 or (len(sc) % 4) != 0 or len(sc) > 65536:
            print(f"ERROR: {args.slotC} size {len(sc)} must be 4..65536 and multiple of 4", file=sys.stderr)
            return 1
        sc_comp = lz4_compress_block(sc)
        sc_pad = sc_comp + b"\x00" * ((4 - len(sc_comp) % 4) % 4)
        pmdr_hdr = struct.pack(">IIIIIIII", PMDR_MAGIC, 0, 0, 0, 0, 0, 0, PMDR_EXT_SLOTC)
        sc_hdr = struct.pack(">III", len(sc), len(sc_comp), word_sum_be(sc))
        decl_blob = pmdr_hdr + sc_hdr + sc_pad
        if len(decl_blob) > MAX_DECL_REGION:
            print(f"ERROR: Decl ROM container {len(decl_blob)} B > {MAX_DECL_REGION} B", file=sys.stderr)
            return 1
        image[DECL_OFFSET : DECL_OFFSET + len(decl_blob)] = decl_blob
        print(f"Packed Slot $C {args.slotC}: raw={len(sc)} B -> lz4={len(sc_comp)} B at 0x{DECL_OFFSET:06X}")

    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "wb") as fh:
        fh.write(image)

    ratio = 100.0 * len(comp) / len(raw)
    print(
        f"Packed {args.input}: raw={len(raw)} B -> lz4={len(comp)} B ({ratio:.1f}%), "
        f"total={total_payload} / {MAX_ROM_REGION} B at 0x{ROM_OFFSET:06X}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
