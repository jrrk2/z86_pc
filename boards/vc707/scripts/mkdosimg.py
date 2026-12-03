#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""A bootable FreeDOS SD card image for the z86 PC on the VC707.

  mkdosimg.py --freedos FD13LITE.img --out z86_vc707_dos.img [--add DIR[=DOSDIR]]... [--file HOST=DOSPATH]...

FD13LITE.img is the disk image inside FreeDOS 1.3's LiteUSB download (FD13-LiteUSB.zip from
freedos.org). Its files, boot sector code and master boot code are used; its installer is not
started (FDAUTO.BAT is replaced; the image's own is kept as FDAUTO.ORG, SETUP.BAT as SETUP.ORG).

The image is a whole card: a master boot record and one FAT16 partition of 64 MiB from sector
2048, the layout the board's README describes. --add copies a host directory tree into the
partition (names are upper-cased and must be 8.3), --file a single file. Needs no privileges
and no tools: the FAT16 reading and writing is done here."""
import argparse, os, struct, sys

SECTOR = 512
P_START, P_SECTORS = 2048, 131072            # the partition: 64 MiB from 1 MiB
SPC, RESERVED, NFATS, ROOT_ENTS = 4, 1, 2, 512
HEADS, SPT = 255, 63                         # what the BIOS says of a card this size or larger
DATE = ((2026 - 1980) << 9) | (12 << 5) | 3  # one date on everything, so the image is reproducible
TIME = 12 << 11

# ---------------------------------------------------------------- reading the FreeDOS image
def read_fat16(img, start):
    b = img[start:start + SECTOR]
    bps, spc, res, nfats, rootents, tot16, _, fatsz = struct.unpack('<HBHBHHBH', b[11:24])
    assert bps == 512 and b[54:59] == b'FAT16', 'the FreeDOS image is not FAT16'
    fat = start + res * SECTOR
    root = fat + nfats * fatsz * SECTOR
    data = root + rootents * 32
    def chain(cl):
        out = bytearray()
        while 2 <= cl < 0xfff8:
            o = data + (cl - 2) * spc * SECTOR
            out += img[o:o + spc * SECTOR]
            cl = struct.unpack_from('<H', img, fat + 2 * cl)[0]
        return bytes(out)
    def entries(raw):
        tree = {}
        for i in range(0, len(raw), 32):
            e = raw[i:i + 32]
            if e[0] == 0: break
            if e[0] == 0xe5 or e[11] & 0x08 or e[0:1] == b'.': continue     # deleted, label or long name, . and ..
            cl, size = struct.unpack('<H', e[26:28])[0], struct.unpack('<I', e[28:32])[0]
            tree[e[0:11]] = (e[11], entries(chain(cl)) if e[11] & 0x10 else chain(cl)[:size])
        return tree
    return entries(img[root:data])

def name83(name):
    base, _, ext = name.upper().partition('.')
    if not (0 < len(base) <= 8 and len(ext) <= 3 and '.' not in ext):
        sys.exit(f'{name}: not an 8.3 name')
    return base.ljust(8).encode('ascii') + ext.ljust(3).encode('ascii')

def put(tree, dospath, data, attr=0x20):
    parts = [p for p in dospath.replace('\\', '/').split('/') if p]
    for p in parts[:-1]:
        tree = tree.setdefault(name83(p), (0x10, {}))[1]
    tree[name83(parts[-1])] = (attr, data)

def add_dir(tree, host, dosdir):
    for dp, _, files in sorted(os.walk(host)):
        rel = os.path.relpath(dp, host)
        for f in sorted(files):
            put(tree, '/'.join(x for x in (dosdir, '' if rel == '.' else rel, f) if x), open(os.path.join(dp, f), 'rb').read())

# ---------------------------------------------------------------- writing the partition
def write_fat16(tree, boot_code):
    clusters_max = (P_SECTORS - RESERVED - ROOT_ENTS * 32 // SECTOR) // SPC
    fatsz = (2 * (clusters_max + 2) + SECTOR - 1) // SECTOR
    root = RESERVED + NFATS * fatsz
    data = root + ROOT_ENTS * 32 // SECTOR
    nclusters = (P_SECTORS - data) // SPC
    assert 4085 <= nclusters < 65525
    part = bytearray(P_SECTORS * SECTOR)
    fat = [0] * (nclusters + 2)
    fat[0], fat[1] = 0xfff8, 0xffff
    nxt = [2]
    def store(body):                                           # in one piece; the first cluster
        n = (len(body) + SPC * SECTOR - 1) // (SPC * SECTOR)
        if n == 0: return 0
        first = nxt[0]
        if first + n > nclusters + 2: sys.exit('the files do not fit in 64 MiB')
        for i in range(n): fat[first + i] = first + i + 1 if i < n - 1 else 0xffff
        o = (data + (first - 2) * SPC) * SECTOR
        part[o:o + len(body)] = body
        nxt[0] += n
        return first
    def entry(name, attr, cl, size):
        return name + bytes([attr]) + bytes(10) + struct.pack('<HHHI', TIME, DATE, cl, size)
    def directory(t, parent, is_root):
        # the kernel first, so that it is at the front of the root directory and of the data
        order = sorted(t, key=lambda k: (k != b'KERNEL  SYS', not (t[k][0] & 0x10 == 0 and is_root), k))
        if is_root:
            raw = bytearray()
            for k in order:
                attr, v = t[k]
                if attr & 0x10: raw += entry(k, 0x10, directory(v, 0, False), 0)
                else: raw += entry(k, attr, store(v), len(v))
            assert len(raw) <= ROOT_ENTS * 32
            part[root * SECTOR:root * SECTOR + len(raw)] = raw
            return 0
        n = ((len(t) + 2) * 32 + SPC * SECTOR - 1) // (SPC * SECTOR)
        me = store(bytes(n * SPC * SECTOR))
        raw = entry(b'.          ', 0x10, me, 0) + entry(b'..         ', 0x10, parent, 0)
        for k in order:
            attr, v = t[k]
            if attr & 0x10: raw += entry(k, 0x10, directory(v, me, False), 0)
            else: raw += entry(k, attr, store(v), len(v))
        o = (data + (me - 2) * SPC) * SECTOR
        part[o:o + len(raw)] = raw
        return me
    directory(tree, 0, True)
    for c in range(NFATS):
        o = (RESERVED + c * fatsz) * SECTOR
        part[o:o + 2 * len(fat)] = struct.pack(f'<{len(fat)}H', *fat)
    bs = bytearray(boot_code)
    bs[3:11] = b'FRDOS5.1'
    bs[11:36] = struct.pack('<HBHBHHBHHHII', SECTOR, SPC, RESERVED, NFATS, ROOT_ENTS, 0, 0xf8, fatsz, SPT, HEADS,
                            P_START, P_SECTORS)
    bs[36:62] = bytes([0x80, 0, 0x29]) + struct.pack('<I', 0x7a383601) + b'Z86 VC707  ' + b'FAT16   '
    bs[510:512] = b'\x55\xaa'
    part[0:SECTOR] = bs
    return part, (nxt[0] - 2) * SPC * SECTOR

def chs(lba):
    c, h, s = lba // (HEADS * SPT), lba // SPT % HEADS, lba % SPT + 1
    if c > 1023: c, h, s = 1023, HEADS - 1, SPT
    return bytes([h, s | (c >> 8) << 6, c & 0xff])

FDAUTO = ('@echo off\r\nSET DOSDIR=C:\\FREEDOS\r\nSET PATH=%dosdir%\\BIN;C:\\NET\r\nSET DIRCMD=/OGN /Y\r\n'
          'if exist %dosdir%\\NLS\\NUL set NLSPATH=%dosdir%\\NLS\r\nSET OS_NAME=FreeDOS\r\nSET OS_VERSION=1.3\r\n'
          'echo.\r\necho FreeDOS 1.3 on the z86 PC, from the SD card. The installer was not started:\r\n'
          'echo FDAUTO.ORG and SETUP.ORG are the image\'s own start-up files. See README.TXT.\r\necho.\r\n')

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--freedos', required=True); ap.add_argument('--out', required=True)
    ap.add_argument('--add', action='append', default=[]); ap.add_argument('--file', action='append', default=[])
    a = ap.parse_args()
    fd = open(a.freedos, 'rb').read()
    fd_start = struct.unpack_from('<I', fd, 446 + 8)[0] * SECTOR
    src = read_fat16(fd, fd_start)
    tree = {}
    for k in (b'KERNEL  SYS', b'COMMAND COM', b'FDCONFIGSYS', b'FREEDOS    ', b'PACKAGES   '):
        if k not in src: sys.exit(f'{k}: not in the FreeDOS image')
        tree[k] = src[k]
    tree[b'FDAUTO  ORG'] = src[b'FDAUTO  BAT']
    tree[b'SETUP   ORG'] = src[b'SETUP   BAT']
    put(tree, 'FDAUTO.BAT', FDAUTO.encode('ascii'))
    for spec in a.add:
        host, _, dosdir = spec.partition('=')
        add_dir(tree, host, dosdir)
    for spec in a.file:
        host, _, dospath = spec.partition('=')
        put(tree, dospath or os.path.basename(host), open(host, 'rb').read())
    part, used = write_fat16(tree, fd[fd_start:fd_start + SECTOR])
    mbr = bytearray(SECTOR)
    mbr[0:440] = fd[0:440]                                     # FreeDOS's master boot code
    mbr[440:444] = struct.pack('<I', 0x7a383600)
    mbr[446:462] = bytes([0x80]) + chs(P_START) + bytes([0x06]) + chs(P_START + P_SECTORS - 1) + \
        struct.pack('<II', P_START, P_SECTORS)
    mbr[510:512] = b'\x55\xaa'
    with open(a.out, 'wb') as f:
        f.write(mbr); f.write(bytes((P_START - 1) * SECTOR)); f.write(part)
    print(f'{a.out}: {(P_START + P_SECTORS) * SECTOR >> 20} MiB, {used >> 20} MiB of the partition used')

if __name__ == '__main__':
    main()
