#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Verify presence, size, and checksums of Quadra 800 (1 MB) or Mac IIci (512 KB) ROM."""

import argparse
import hashlib
import os
import struct
import sys
import zlib

ROM_PROFILES = {
    "quadra800": {
        "label": "Macintosh Quadra 800",
        "size": 1048576,
        "mac_sum": 0xF1ACAD13,
        "crc32": 0x4E70E3C0,
    },
    "iici": {
        "label": "Macintosh IIci",
        "size": 524288,
        "mac_sum": 0x368CADFE,
        "crc32": 0x46ADBF74,
    },
}

DEFAULT_ROM = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "build",
    "quadra800.rom",
)


def check_rom(rom_path: str, rom_type: str = "auto") -> int:
    if not os.path.isfile(rom_path):
        prof = ROM_PROFILES["quadra800" if rom_type == "auto" else rom_type]
        print(
            f"ERROR: Missing {prof['label']} ROM image at {rom_path}.\n"
            f"Please supply {rom_path} ({prof['size']} bytes, "
            f"expected Apple ROM checksum 0x{prof['mac_sum']:08X}, "
            f"expected CRC32 0x{prof['crc32']:08X}).",
            file=sys.stderr,
        )
        return 1

    with open(rom_path, "rb") as f:
        data = f.read()

    if rom_type == "auto":
        if len(data) == ROM_PROFILES["quadra800"]["size"]:
            prof = ROM_PROFILES["quadra800"]
        elif len(data) == ROM_PROFILES["iici"]["size"]:
            prof = ROM_PROFILES["iici"]
        else:
            print(
                f"ERROR: Unrecognized ROM size for {rom_path}: "
                f"got {len(data)} bytes (expected 1048576 for Quadra 800 or 524288 for Mac IIci).",
                file=sys.stderr,
            )
            return 1
    else:
        prof = ROM_PROFILES[rom_type]
        if len(data) != prof["size"]:
            print(
                f"ERROR: Invalid ROM size for {rom_path}: "
                f"got {len(data)} bytes, expected {prof['size']} bytes ({prof['label']}).",
                file=sys.stderr,
            )
            return 1

    stored_sum = struct.unpack(">I", data[:4])[0]
    calc_sum = sum(struct.unpack(f">{len(data[4:]) // 2}H", data[4:])) & 0xFFFFFFFF
    crc = zlib.crc32(data) & 0xFFFFFFFF
    sha256 = hashlib.sha256(data).hexdigest()

    mac_ok = (stored_sum == prof["mac_sum"]) and (calc_sum == prof["mac_sum"])
    crc_ok = (crc == prof["crc32"])

    print(f"ROM found ({prof['label']}): {rom_path}")
    print(f"  Size:    {len(data)} bytes (OK)")
    print(
        f"  Mac Sum: hdr=0x{stored_sum:08X} calc=0x{calc_sum:08X} "
        f"(expected 0x{prof['mac_sum']:08X}) [{'OK' if mac_ok else 'MISMATCH'}]"
    )
    print(
        f"  CRC32:   0x{crc:08X} "
        f"(expected 0x{prof['crc32']:08X}) [{'OK' if crc_ok else 'MISMATCH'}]"
    )
    print(f"  SHA256:  {sha256}")

    if not mac_ok or not crc_ok:
        print(
            f"WARNING: ROM checksum/CRC32 does not match expected {prof['label']} ROM "
            f"(Apple Sum 0x{prof['mac_sum']:08X}, CRC32 0x{prof['crc32']:08X}); "
            "continuing with user-supplied ROM.",
            file=sys.stderr,
        )

    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Check Quadra 800 or Mac IIci ROM presence and checksums.")
    parser.add_argument(
        "rom",
        nargs="?",
        default=None,
        help="Path to ROM image (default: build/quadra800.rom)",
    )
    parser.add_argument(
        "--rom",
        dest="rom_flag",
        default=None,
        help="Path to ROM image (default: build/quadra800.rom)",
    )
    parser.add_argument(
        "--type",
        choices=["auto", "quadra800", "iici"],
        default="auto",
        help="Expected ROM profile (default: auto-detect by size)",
    )
    args = parser.parse_args()
    rom_path = args.rom_flag or args.rom or DEFAULT_ROM
    return check_rom(rom_path, args.type)


if __name__ == "__main__":
    sys.exit(main())
