#!/usr/bin/env python3
"""ROM window image for z86_pc on the VC707: rom_lo.hex and rom_hi.hex for z86_vc707_mem
($readmemh; the low and high 64 bits of each 16-byte word).

The 256 KiB at 0xC0000..0xFFFFF, which the Zynq boards' host loads into guest RAM and this
board keeps in block RAM:

  0xC0000  VGA BIOS (firmware/boot1.rom)
  0xC8000  option ROM that copies the BIOS's teletype output to COM1 (sw/vgacon.S)
  0xD0000  boot monitor (sw/): code at 0xD0000, data and stack in 0xE0000..0xEFFFF
  0xF0000  system BIOS (firmware/boot0.rom), its reset vector pointed at the monitor

  mkrom.py --entry boot0.rom           print the BIOS's own reset entry: "seg off"
  mkrom.py --vga boot1.rom --bios boot0.rom --monitor monitor.bin [--option vgacon.bin] --out DIR
"""
import argparse
import sys
from pathlib import Path

BASE = 0xC0000
SIZE = 0x40000
OPTION = 0xC8000
MONITOR = 0xD0000
BIOS = 0xF0000


def reset_entry(bios):
    v = bios[0xFFF0:0xFFF5]
    if v[0] != 0xEA:
        sys.exit('boot0.rom: the reset vector is not a far jump')
    return v[3] | v[4] << 8, v[1] | v[2] << 8


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--entry', type=Path)
    ap.add_argument('--vga', type=Path)
    ap.add_argument('--bios', type=Path)
    ap.add_argument('--monitor', type=Path)
    ap.add_argument('--option', type=Path)
    ap.add_argument('--out', type=Path)
    args = ap.parse_args()

    if args.entry:
        seg, off = reset_entry(args.entry.read_bytes())
        print(f'0x{seg:04x} 0x{off:04x}')
        return

    img = bytearray(SIZE)
    vga = args.vga.read_bytes()
    bios = bytearray(args.bios.read_bytes())
    mon = args.monitor.read_bytes()
    if len(bios) != 0x10000:
        sys.exit('boot0.rom must be 64 KiB')
    opt = bytearray(args.option.read_bytes()) if args.option else bytearray()
    if opt:
        # whole 512-byte blocks, the count in byte 2, and a last byte that makes the sum zero
        opt += bytes(-len(opt) % 512 or 512)
        opt[2] = len(opt) // 512
        opt[-1] = -sum(opt[:-1]) & 0xFF
    if len(vga) > OPTION - BASE or len(opt) > MONITOR - OPTION or len(mon) > BIOS - MONITOR:
        sys.exit('an image does not fit its part of the ROM window')
    reset_entry(bios)
    # jmp far D000:0000, and the checksum byte so the BIOS still sums to zero
    bios[0xFFF0:0xFFF5] = bytes([0xEA, 0x00, 0x00, MONITOR >> 4 & 0xFF, MONITOR >> 12 & 0xFF])
    bios[0xFFFF] = (bios[0xFFFF] - sum(bios)) & 0xFF
    img[0:len(vga)] = vga
    img[OPTION - BASE:OPTION - BASE + len(opt)] = opt
    img[MONITOR - BASE:MONITOR - BASE + len(mon)] = mon
    img[BIOS - BASE:] = bios
    with (args.out / 'rom_lo.hex').open('w') as lo, (args.out / 'rom_hi.hex').open('w') as hi:
        for i in range(0, SIZE, 16):
            lo.write(img[i:i + 8][::-1].hex() + '\n')
            hi.write(img[i + 8:i + 16][::-1].hex() + '\n')


if __name__ == '__main__':
    main()
