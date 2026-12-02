// SPDX-License-Identifier: MIT
//
// INT 13h for the SD card as the PC's first hard disk (drive 80h).
//
// The option ROM (vgacon.S) points INT 13h at the entry in start.S, which for drive 80h comes
// here in 32-bit protected mode with the caller's registers in `f`, on the monitor's own stack,
// and goes back to real mode with what is left in `f`. So the card's driver is the monitor's
// (sd.c). What that costs: the caller must be in real mode (not under EMM386 or another V86
// monitor), and interrupts are off for as long as a call takes.
#include <stdint.h>
#include "sd.h"

#pragma GCC diagnostic ignored "-Warray-bounds"     // the BIOS data area is at fixed low addresses

struct frame {                  // as start.S pushes it, from the lowest address
  uint16_t gs, fs, es, ds;
  uint32_t edi, esi, ebp, esp, ebx, edx, ecx, eax;
  uint16_t ip, cs, flags;
} __attribute__((packed));

#define AH(f)  ((uint8_t)((f)->eax >> 8))
#define AL(f)  ((uint8_t)(f)->eax)
#define SET_AH(f, v) ((f)->eax = ((f)->eax & ~0xff00u) | (uint32_t)(uint8_t)(v) << 8)
#define SET_AL(f, v) ((f)->eax = ((f)->eax & ~0xffu) | (uint8_t)(v))
#define FAR(seg, off) ((uint8_t *)(((uint32_t)(seg) << 4) + (uint16_t)(off)))

// The translation BIOSes give a disk reached by block number: 63 sectors, and the fewest
// heads of 16, 32, 64, 128, 255 that keep the cylinders within 1024.
static void geometry(void) {
  static const uint16_t h[] = {16, 32, 64, 128, 255};
  uint32_t c = 0;
  int i;
  sd.spt = 63;
  for (i = 0; i < 5; i++) { sd.heads = h[i]; c = sd.blocks / (sd.heads * 63); if (c <= 1024) break; }
  sd.cyls = c > 1024 ? 1024 : c;
}

// 0, or INT 13h's status
static int transfer(int write, uint32_t lba, uint32_t n, uint8_t *buf, uint32_t *done) {
  *done = 0;
  while (n) {
    uint32_t c = write ? 1 : n > 8 ? 8 : n;
    int e;
    if (lba >= sd.blocks || lba + c > sd.blocks) return 0x04;      // sector not found
    e = write ? sd_write(lba, buf) : sd_read(lba, c, buf);
    if (e) {                    // once more, the card set up again
      if (!sd_start(1)) return 0x80;
      e = write ? sd_write(lba, buf) : sd_read(lba, c, buf);
      if (e) return e & 0x20 ? 0x10 : write && (e & 0x40) ? 0xcc : 0x20;
    }
    lba += c; n -= c; buf += 512 * c; *done += c;
  }
  return 0;
}

// 1: the call was this drive's and is answered in f; 0: it is to go on to the BIOS
int int13_c(struct frame *f) {
  int st = 0;
  uint32_t done = 0;
  if (!sd.ready) return 0;
  if (!sd.spt) geometry();
  if (*(volatile uint8_t *)0x475 == 0) *(volatile uint8_t *)0x475 = 1;     // the BIOS's count of hard disks
  switch (AH(f)) {
    case 0x00: case 0x0d: case 0x09: case 0x0c: case 0x10: case 0x11: case 0x14: case 0x47:
      break;
    case 0x01:
      st = sd.status;
      SET_AH(f, st);
      f->flags = st ? f->flags | 1 : f->flags & ~1;
      return 1;
    case 0x02: case 0x03: case 0x04: {
      uint32_t cl = (uint8_t)f->ecx, ch = (uint8_t)(f->ecx >> 8), dh = (uint8_t)(f->edx >> 8);
      uint32_t cyl = ch | (cl & 0xc0) << 2, sec = cl & 63, n = AL(f);
      if (!sec || sec > sd.spt || dh >= sd.heads || !n) { st = 0x01; break; }
      uint32_t lba = (cyl * sd.heads + dh) * sd.spt + sec - 1;
      if (AH(f) == 0x04) done = n;
      else st = transfer(AH(f) == 0x03, lba, n, FAR(f->es, f->ebx), &done);
      SET_AL(f, done);
      break;
    }
    case 0x08: {
      uint32_t c = sd.cyls - 1;
      f->ebx &= ~0xffu;
      f->ecx = (f->ecx & ~0xffffu) | (c & 0xff) << 8 | (c >> 8) << 6 | sd.spt;
      f->edx = (f->edx & ~0xffffu) | (sd.heads - 1) << 8 | 1;      // one hard disk
      f->es = 0; f->edi &= ~0xffffu;
      SET_AL(f, 0);
      break;
    }
    case 0x15: {
      uint32_t t = sd.cyls * sd.heads * sd.spt;
      f->ecx = (f->ecx & ~0xffffu) | t >> 16;
      f->edx = (f->edx & ~0xffffu) | (t & 0xffff);
      sd.status = 0;
      SET_AH(f, 3);             // a hard disk
      f->flags &= ~1;
      return 1;
    }
    case 0x41:
      if ((uint16_t)f->ebx != 0x55aa) { st = 0x01; break; }
      f->ebx = (f->ebx & ~0xffffu) | 0xaa55;
      f->ecx = (f->ecx & ~0xffffu) | 0x0001;      // the packet calls
      sd.status = 0;
      SET_AH(f, 0x21);          // version 2.1
      f->flags &= ~1;
      return 1;
    case 0x42: case 0x43: case 0x44: {
      uint8_t *p = FAR(f->ds, f->esi);
      uint32_t n = p[2] | p[3] << 8;
      uint32_t lba = p[8] | p[9] << 8 | p[10] << 16 | (uint32_t)p[11] << 24;
      uint32_t hi = p[12] | p[13] | p[14] | p[15];
      if (p[0] < 16 || hi) { st = 0x01; break; }
      if (AH(f) == 0x44) done = n;
      else st = transfer(AH(f) == 0x43, lba, n, FAR(p[6] | p[7] << 8, p[4] | p[5] << 8), &done);
      p[2] = done; p[3] = done >> 8;
      break;
    }
    case 0x48: {
      uint8_t *p = FAR(f->ds, f->esi);
      uint32_t v[] = {sd.cyls, sd.heads, sd.spt, sd.blocks, 0};
      if ((p[0] | p[1] << 8) < 26) { st = 0x01; break; }
      p[0] = 26; p[1] = 0; p[2] = 2; p[3] = 0;    // the geometry is valid
      for (int i = 0; i < 20; i++) p[4 + i] = v[i / 4] >> (8 * (i % 4));
      p[24] = 0; p[25] = 2;     // 512 bytes a sector
      break;
    }
    default:
      st = 0x01;
  }
  sd.status = st;
  SET_AH(f, st);
  f->flags = st ? f->flags | 1 : f->flags & ~1;
  return 1;
}
