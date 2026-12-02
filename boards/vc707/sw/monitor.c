// SPDX-License-Identifier: MIT
// z86_pc boot monitor for the VC707: what the host processor does on the Zynq boards, done by
// the PC itself before its BIOS runs. It initialises and levels the DDR3 through LiteDRAM's
// control registers (LiteX's liblitedram, the same code legend64's monitor uses), checks the
// memory, and returns to start.S, which enters the BIOS.
//
// Runs in 32-bit protected mode from the ROM window (block RAM). Output is on the screen, with a copy on COM1 (115200 8N1).
#include <stdint.h>
#include "board.h"

int sdram_init(void);                 // liblitedram
int printf(const char *fmt, ...);
void *memcpy(void *d, const void *s, __SIZE_TYPE__ n);

static void uart_init(void) {
  outb(COM1 + 3, 0x80);               // divisor latch (the UART runs at 115200 whatever it holds)
  outb(COM1 + 0, 0x01);
  outb(COM1 + 1, 0x00);
  outb(COM1 + 3, 0x03);               // 8N1
  outb(COM1 + 1, 0x00);               // no interrupts
  outb(COM1 + 2, 0x07);               // FIFOs on, cleared
  outb(COM1 + 4, 0x03);               // DTR, RTS
}

static void mon_putch_uart(int c) {
  while (!(inb(COM1 + 5) & 0x20)) ;
  outb(COM1, (uint8_t)c);
}
// ---------------------------------------------------------------- the screen
// The VGA BIOS has not run yet, so the monitor sets up the 80x25 text mode itself: the standard
// register values, the 16 colours, and the 8x16 font, which it finds in the VGA BIOS's ROM by
// the shape of its 'A'. The VGA has its own memory, so this works before the DDR3 does.
#define TEXT ((volatile uint16_t *)0xb8000)
static int scr_on, scr_row, scr_col;
static void vga_idx(uint16_t port, uint8_t i, uint8_t v) { outb(port, i); outb(port + 1, v); }
static void scr_cursor(void) {
  unsigned p = scr_row * 80 + scr_col;
  vga_idx(0x3d4, 0x0e, p >> 8); vga_idx(0x3d4, 0x0f, p);
}
static void screen_init(void) {
  static const uint8_t glyph_a[16] = {0, 0, 0x10, 0x38, 0x6c, 0xc6, 0xc6, 0xfe, 0xc6, 0xc6, 0xc6, 0xc6, 0, 0, 0, 0};
  static const uint8_t seq[5] = {0x03, 0x00, 0x03, 0x00, 0x02};
  static const uint8_t crtc[25] = {0x5f, 0x4f, 0x50, 0x82, 0x55, 0x81, 0xbf, 0x1f, 0x00, 0x4f, 0x0d, 0x0e, 0x00, 0x00,
                                   0x00, 0x00, 0x9c, 0x8e, 0x8f, 0x28, 0x1f, 0x96, 0xb9, 0xa3, 0xff};
  static const uint8_t gc[9] = {0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x0e, 0x00, 0xff};
  static const uint8_t ac[21] = {0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x14, 0x07, 0x38, 0x39, 0x3a, 0x3b, 0x3c, 0x3d,
                                 0x3e, 0x3f, 0x0c, 0x00, 0x0f, 0x08, 0x00};
  const uint8_t *rom = (const uint8_t *)0xc0000, *font = 0;
  int i, j;
  for (i = 65 * 16; i < 0x8000 - 16 && !font; i++) {
    for (j = 0; j < 16 && rom[i + j] == glyph_a[j]; j++) ;
    if (j == 16) font = rom + i - 65 * 16;
  }
  if (!font) return;
  outb(0x3c2, 0x67);
  for (i = 0; i < 5; i++) vga_idx(0x3c4, i, seq[i]);
  vga_idx(0x3d4, 0x11, 0x0e);                               // the first eight CRTC registers unlocked
  for (i = 0; i < 25; i++) vga_idx(0x3d4, i, crtc[i]);
  for (i = 0; i < 9; i++) vga_idx(0x3ce, i, gc[i]);
  (void)inb(0x3da);
  for (i = 0; i < 21; i++) { outb(0x3c0, i); outb(0x3c0, ac[i]); }
  outb(0x3c6, 0xff); outb(0x3c8, 0);                        // the 64 colours of the EGA
  for (i = 0; i < 64; i++)
    for (j = 0; j < 3; j++) outb(0x3c9, ((i >> (2 - j)) & 1) * 0x2a + ((i >> (5 - j)) & 1) * 0x15);
  vga_idx(0x3c4, 0, 1); vga_idx(0x3c4, 2, 4); vga_idx(0x3c4, 4, 7); vga_idx(0x3c4, 0, 3);    // the font, to plane 2
  vga_idx(0x3ce, 4, 2); vga_idx(0x3ce, 5, 0); vga_idx(0x3ce, 6, 0);
  for (i = 0; i < 256; i++)
    for (j = 0; j < 16; j++) ((volatile uint8_t *)0xa0000)[i * 32 + j] = font[i * 16 + j];
  vga_idx(0x3c4, 0, 1); vga_idx(0x3c4, 2, 3); vga_idx(0x3c4, 4, 2); vga_idx(0x3c4, 0, 3);
  vga_idx(0x3ce, 4, 0); vga_idx(0x3ce, 5, 0x10); vga_idx(0x3ce, 6, 0x0e);
  for (i = 0; i < 80 * 25; i++) TEXT[i] = 0x0720;
  (void)inb(0x3da); outb(0x3c0, 0x20);                      // the picture on
  scr_row = scr_col = 0; scr_on = 1;
  scr_cursor();
}
static void scr_putch(int c) {
  if (c == '\r') scr_col = 0;
  else if (c == '\n') { scr_col = 0; scr_row++; }
  else {
    if (scr_col == 80) { scr_col = 0; scr_row++; }
    if (scr_row < 25) TEXT[scr_row * 80 + scr_col] = 0x0700 | (uint8_t)c;
    scr_col++;
  }
  if (scr_row >= 25) {
    int i;
    for (i = 0; i < 80 * 24; i++) TEXT[i] = TEXT[i + 80];
    for (; i < 80 * 25; i++) TEXT[i] = 0x0720;
    scr_row = 24;
    if (c != '\n' && c != '\r') { TEXT[24 * 80] = 0x0700 | (uint8_t)c; scr_col = 1; }
  }
  if (c == '\n') scr_cursor();
}

// to the screen, and a copy to COM1
void mon_putch(int c) {
  if (scr_on) scr_putch(c);
  if (c == '\n') mon_putch_uart('\r');
  mon_putch_uart(c);
}

// ---------------------------------------------------------------- delays, from the PIT
// Channel 0 counts down from 65536 at 1.193182 MHz; the BIOS programs it again later.
static int sim;                       // in simulation the delays are not waited out
static uint16_t pit_read(void) {
  outb(0x43, 0x00);                   // latch channel 0
  uint16_t lo = inb(0x40);
  return (uint16_t)(lo | (inb(0x40) << 8));
}
static void pit_init(void) {
  outb(0x43, 0x34);                   // channel 0, low then high byte, mode 2
  outb(0x40, 0);
  outb(0x40, 0);
}
void busy_wait_us(unsigned int us) {
  if (sim) return;
  // ticks = us * 1.193182, in steps that keep the product in 32 bits
  while (us) {
    unsigned int step = us > 20000 ? 20000 : us;
    unsigned int ticks = step * 1193 / 1000 + 1;
    uint16_t last = pit_read();
    while (ticks) {
      uint16_t now = pit_read();
      uint16_t gone = (uint16_t)(last - now);
      last = now;
      ticks = gone >= ticks ? 0 : ticks - gone;
    }
    us -= step;
  }
}
void busy_wait(unsigned int ms) { busy_wait_us(ms * 1000); }

// ---------------------------------------------------------------- a first look at the memory
static uint32_t mix(uint32_t x) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; return x; }
static int quick_test(void) {
  volatile uint32_t *m = (volatile uint32_t *)MAIN_RAM_BASE;
  uint32_t x = 0x1234abcd;
  int bad = 0;
  // 64 lines 4 KiB apart: more sets than either cache keeps of one index, so they go out
  for (int i = 0; i < 64; i++) { x = mix(x); m[i * 1024 + (i & 15)] = x; }
  x = 0x1234abcd;
  for (int i = 0; i < 64; i++) { x = mix(x); if (m[i * 1024 + (i & 15)] != x) bad++; }
  return bad;
}

void main(void) {
  uint32_t st = br_read(BOARD_STATUS);
  if (st & ST_DDR_READY) return;      // a warm reset: the memory is up and holds the PC's state
  sim = (st & ST_SIM) != 0;

  uart_init();
  screen_init();
  // the measured clock is not there until legend_freq's first count is over; until then, the nominal one
  uint32_t hz = sim ? 0 : br_read(BOARD_CLK_MEAS);
  if (hz == 0) hz = br_read(BOARD_CLK_HZ);
  printf("\nz86_pc on the VC707: boot monitor, build %x, clock %u Hz\n", br_read(BOARD_BUILD_ID), hz);
  br_write(BOARD_LED, 0x01);

  uint8_t a20 = inb(0x92);
  outb(0x92, a20 | 0x02);             // the memory tests reach above 1 MiB
  br_write(BOARD_STATUS, ST_DDR_READY);  // the memory port is open; liblitedram tests through it

  int ok;
  pit_init();
  if (sim) {
    ok = 1;                           // the testbench's memory needs no initialisation,
    sim = 0;                          // but one real delay shows the timer the delays use counts
    busy_wait_us(200);
    sim = 1;
  } else {
    ok = 0;
    for (int tries = 0; tries < 3 && !ok; tries++) ok = sdram_init();
  }
  br_write(BOARD_LED, 0x03);
  if (ok) {
    int bad = quick_test();
    printf("DDR3: %s, quick test %d error%s\n", sim ? "simulation model" : "initialised", bad, bad == 1 ? "" : "s");
    ok = bad == 0;
  }
  if (!ok) {
    printf("DDR3 FAILED: the BIOS is not started. Reset to try again.\n");
    br_write(BOARD_STATUS, 0);
    for (unsigned n = 0;; n++) { br_write(BOARD_LED, (n & 1) ? 0x2a : 0x15); busy_wait(250); }
  }
  // The reset vector reads the ROM window's copy just below 16 MiB, which is DDR3 from now on
  // (on the other boards system.sv's boot loader writes it; here the memory was not there yet).
  memcpy((void *)ROM_COPY, (const void *)ROM_WINDOW, 0x40000);
  br_write(BOARD_LED, 0x07);
  // The disk is the board controller's business (bmc/): the BIOS finds an IDE drive, or none.
  { uint32_t b = 0;
    for (int n = 0; n < 3000 && !((b = br_read(BOARD_BMC)) & BMC_READY); n++) busy_wait(1);
    if (!(b & BMC_READY)) printf("Disk: the board controller does not answer\n");
    else if (b & BMC_NO_CARD) printf("Disk: no SD card\n");
    else printf("Disk: SD card, %u blocks (%u MiB), as the first IDE drive%s\n", b & 0x1fffffff, (b & 0x1fffffff) >> 11,
                b & BMC_IMAGE ? "; LINUX.IMG on it as the second" : ""); }
  { uint32_t e = br_read(BOARD_ETH);
    printf("Ethernet (NE2000 at 0x300, IRQ 3): PHY %s, link %s\n", e & 2 ? "ready" : "not ready", e & 1 ? "up" : "down"); }
  printf("Starting the BIOS\n");
  while (!(inb(COM1 + 5) & 0x40)) ;   // let the line drain before the BIOS reprograms the port
  outb(0x92, a20);
}
