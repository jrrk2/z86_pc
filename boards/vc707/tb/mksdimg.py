#!/usr/bin/env python3
"""The simulation's SD card: mksdimg.py <boot sector> <image> [<kernel> <root image>]

Sector 0 is the test boot sector (tb/sdboot.S) with a partition table in it; sector 1 a line of
text it reads back; from sector 63 a small FAT16 partition whose root directory has LINUX.IMG,
which the board controller makes the second IDE drive.

With a kernel and a root image (tb/linuxboot.S as the boot sector): the kernel from sector 1,
the partition from sector 1024, LINUX.IMG the root image, and the card 4 MiB."""
import struct, sys
linux = len(sys.argv) > 4
SECTORS = 8192 if linux else 2048
boot = bytearray(open(sys.argv[1], 'rb').read())
assert len(boot) == 512 and not any(boot[446:510]), 'the boot sector leaves no room for the partition table'
img = bytearray(SECTORS * 512)
P = 1024 if linux else 63                    # the partition
N = SECTORS - P
spc, reserved, nfats, rootents, fatsz = (4, 1, 2, 32, 8) if linux else (1, 1, 2, 32, 8)
root = P + reserved + nfats * fatsz
data = root + rootents * 32 // 512
boot[446:462] = struct.pack('<BBBBBBBBII', 0x80, 1, 1, 0, 0x06, 15, 63, 1, P, N)
img[0:512] = boot
if linux:
    k = open(sys.argv[3], 'rb').read()
    assert 512 + len(k) <= P * 512
    img[512:512 + len(k)] = k
else:
    text = b'The second sector, read through INT 13h\r\n\0'
    img[512:512 + len(text)] = text
bs = bytearray(512)
bs[0:3] = b'\xeb\x3c\x90'; bs[3:11] = b'MSDOS5.0'
struct.pack_into('<HBHBHHBHHHII', bs, 11, 512, spc, reserved, nfats, rootents, N, 0xf8, fatsz, 63, 16, P, 0)
bs[38] = 0x29; bs[43:54] = b'NO NAME    '; bs[54:62] = b'FAT16   '; bs[510:512] = b'\x55\xaa'
img[P * 512:(P + 1) * 512] = bs
# files: a small one first, so that LINUX.IMG does not begin at the first cluster
files = [(b'README  TXT', b'the card of the simulation\r\n'),
         (b'LINUX   IMG', open(sys.argv[4], 'rb').read() if linux else
          (b'The drive that is LINUX.IMG\r\n\0').ljust(512, b'\0') + bytes(range(256)) * 2 * 39)]
fat = [0xfff8, 0xffff]
dirent = b''
cl = 2
for name, body in files:
    n = (len(body) + spc * 512 - 1) // (spc * 512)
    dirent += name + bytes([0x20]) + bytes(14) + struct.pack('<HI', cl, len(body))
    for i in range(n):
        fat.append(cl + i + 1 if i + 1 < n else 0xffff)
        o, c = (data + (cl - 2 + i) * spc) * 512, spc * 512
        img[o:o + c] = body[i * c:(i + 1) * c].ljust(c, b'\0')
    cl += n
fatb = b''.join(struct.pack('<H', x) for x in fat).ljust(fatsz * 512, b'\0')
for k in range(nfats):
    img[(P + reserved + k * fatsz) * 512:(P + reserved + (k + 1) * fatsz) * 512] = fatb
img[root * 512:root * 512 + len(dirent)] = dirent
open(sys.argv[2], 'wb').write(img)
