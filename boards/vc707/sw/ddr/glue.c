// SPDX-License-Identifier: MIT
// What LiteX's liblitedram (sdram.c, accessors.c) and the monitor need from a C library:
// formatted output, memory and string functions, and the memory test liblitedram runs after
// levelling. After legend64's fpga/sw/ddr/glue.c, for a 32-bit x86 without libgcc (so no
// 64-bit division: %ll values are printed in hexadecimal).
#include <stdint.h>
#include <stddef.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include "../board.h"

void mon_putch(int c);

int putchar(int c) { mon_putch(c); return c; }
int puts(const char *s) { while (*s) mon_putch(*s++); mon_putch('\n'); return 0; }

void *memset(void *d, int c, size_t n) { unsigned char *p = d; while (n--) *p++ = (unsigned char)c; return d; }
void *memcpy(void *d, const void *s, size_t n) { unsigned char *p = d; const unsigned char *q = s; while (n--) *p++ = *q++; return d; }
size_t strlen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }

static void out_num(unsigned long v, unsigned base, int width, char pad, int neg) {
  char b[24]; int n = 0;
  do { b[n++] = "0123456789abcdef"[v % base]; v /= base; } while (v);
  if (neg && pad == '0') { mon_putch('-'); width--; }
  else if (neg) b[n++] = '-';
  while (width-- > n) mon_putch(pad);
  while (n) mon_putch(b[--n]);
}

// Supports %d %i %u %x %X %c %s %p %%, the flags '0' and '-' (ignored), a width, and l/ll/z.
int printf(const char *f, ...) {
  va_list ap;
  va_start(ap, f);
  for (; *f; f++) {
    if (*f != '%') { mon_putch(*f); continue; }
    char pad = ' '; int width = 0, lng = 0;
    f++;
    while (*f == '0' || *f == '-') { if (*f == '0') pad = '0'; f++; }
    while (*f >= '0' && *f <= '9') width = width * 10 + (*f++ - '0');
    while (*f == 'l' || *f == 'z') { if (*f == 'l') lng++; f++; }
    if (lng >= 2 && *f && *f != 's' && *f != 'c' && *f != '%') {
      unsigned long long v = va_arg(ap, unsigned long long);
      if (v >> 32) out_num((unsigned long)(v >> 32), 16, 0, ' ', 0);
      out_num((unsigned long)v, 16, (v >> 32) ? 8 : width, (v >> 32) ? '0' : pad, 0);
      continue;
    }
    switch (*f) {
      case 'd': case 'i': {
        long v = va_arg(ap, long);
        out_num(v < 0 ? -(unsigned long)v : (unsigned long)v, 10, width, pad, v < 0);
        break;
      }
      case 'u': out_num(va_arg(ap, unsigned long), 10, width, pad, 0); break;
      case 'x': case 'X': out_num(va_arg(ap, unsigned long), 16, width, pad, 0); break;
      case 'p': out_num(va_arg(ap, unsigned long), 16, 8, '0', 0); break;
      case 'c': mon_putch(va_arg(ap, int)); break;
      case 's': {
        const char *s = va_arg(ap, const char *);
        int n = 0;
        while (s[n]) mon_putch(s[n++]);
        while (width-- > n) mon_putch(' ');
        break;
      }
      case '%': mon_putch('%'); break;
      default: if (!*f) { va_end(ap); return 0; }
    }
  }
  va_end(ap);
  return 0;
}

// The test liblitedram runs after levelling, before it reports the memory as ready: a
// pseudo-random pattern over `maxsize` bytes (2 MiB, four times the L2 cache), then an address
// pattern at power-of-two offsets across the memory the PC can reach. Returns 1 when all match.
static uint32_t lfsr(uint32_t x) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; return x; }

int memtest(unsigned int *addr, unsigned long maxsize) {
  volatile uint32_t *p = (volatile uint32_t *)addr;
  unsigned long n = maxsize / 4, errors = 0;
  uint32_t x = 0x1234abcd;
  for (unsigned long i = 0; i < n; i++) { x = lfsr(x); p[i] = x; }
  x = 0x1234abcd;
  for (unsigned long i = 0; i < n; i++) {
    x = lfsr(x);
    uint32_t got = p[i];
    if (got != x) {
      if (errors < 8) printf("  memtest: [0x%08lx] = 0x%08x, expected 0x%08x\n", (unsigned long)&p[i], got, x);
      errors++;
    }
  }
  for (unsigned long off = 4; off < MAIN_RAM_SIZE; off <<= 1) p[off / 4] = ~off;
  p[0] = 0x5a5aa5a5;
  for (unsigned long off = 4; off < MAIN_RAM_SIZE; off <<= 1)
    if (p[off / 4] != ~off) {
      if (errors < 8) printf("  memtest: address line test failed at offset 0x%08lx\n", off);
      errors++;
    }
  printf("Memtest of %lu KiB and the address lines: %lu error%s\n", maxsize / 1024, errors, errors == 1 ? "" : "s");
  return errors == 0;
}

void memspeed(unsigned int *addr, unsigned long size, bool read_only, bool random) {
  (void)addr; (void)size; (void)read_only; (void)random;
}
