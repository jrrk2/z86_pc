// See LICENSE of lowrisc-chip for the sequences' origin.
//
// The VC707's SD card through lowRISC's SD host (sd_periph), for the boot monitor and its
// INT 13h service. The command sequence, the card's initialisation and the meaning of the
// host's registers are those of legend64's monitor driver for the same host
// (lowrisc-chip, fpga/board/vc707/sw/lowrisc_sd.h), which follows lowRISC's bare-metal driver;
// what differs is the way to the registers (the I/O port bridge, 32 bits at a time) and that
// the data always goes through the host's buffer: the host's port into main memory is not
// connected on this board.
#include <stdint.h>
#include "board.h"
#include "sd.h"

int printf(const char *fmt, ...);
void busy_wait(unsigned int ms);

#define LSD_BASE 0x30000000u
#define LSD_BUF  (LSD_BASE + 0x4000u)       // 4 KiB: eight blocks
enum { lsd_align, lsd_div, lsd_arg, lsd_cmd, lsd_setting, lsd_start, lsd_reset, lsd_blkcnt, lsd_blksize, lsd_timeout,
       lsd_dma, lsd_irq_en, lsd_led = 15 };
enum { lsd_resp0, lsd_resp1, lsd_resp2, lsd_resp3, lsd_wait, lsd_status, lsd_packet0, lsd_packet1, lsd_data_wait,
       lsd_trans_cnt, lsd_detect = 12, lsd_xfr_addr, lsd_irq_stat };
enum { LSD_NONE = 0, LSD_SHORT = 1, LSD_LONG = 3, LSD_DATA = 4, LSD_WRITE = 8, LSD_READ = 0x10, LSD_WIDE = 0x20 };
enum { LSD_ST_DATA_CRC_OK = 1 << 5, LSD_ST_CRC_OK = 1 << 6, LSD_ST_CMD_END = 1 << 8, LSD_ST_DATA_END = 1 << 10 };

static inline uint32_t lsd_rd(int n) { return br_read(LSD_BASE + 8 * n); }
static inline void lsd_wr(int n, uint32_t v) { br_write(LSD_BASE + 8 * n, v); }

// Kept over a warm reset (the card is not reset with the PC), so in .data: .bss is cleared
// each time the monitor is entered.
struct sd_state sd __attribute__((section(".data"))) = { 0 };
static uint32_t sd_r[4];
#define SD_RSP (sd_r[0])

// A register read through the bridge is some tens of clocks: these many of them are about a
// second at 25 MHz, which is the longest a card may take over a block.
#define SD_POLLS 100000u

// the SD clock: the system clock / (2 * (n + 1)), not above hz
static uint32_t sd_clock(uint32_t hz) {
  uint32_t clk = br_read(BOARD_CLK_HZ);
  uint32_t n = (clk + 2 * hz - 1) / (2 * hz);
  n = n ? n - 1 : 0; if (n > 255) n = 255;
  lsd_wr(lsd_div, n);
  sd.tmo_clocks = clk / (2 * (n + 1)) / 2;      // half a second of SD clocks
  return clk / (2 * (n + 1));
}
static void sd_idle(void) { lsd_wr(lsd_reset, 5); lsd_wr(lsd_start, 0); lsd_wr(lsd_reset, 7); }

// 0, or what went wrong: 1 no answer, 2 the answer's CRC, 0x10 the data did not end, 0x20 the
// data's CRC, 0x40 the card refused a written block
static int sd_cmd(uint32_t cmd, uint32_t arg, uint32_t how, uint32_t blocks, uint32_t blksize) {
  int e = 0;
  uint32_t st = 0, n;
  // the command engine leaves its last command when it has seen "start" low for an SD clock
  lsd_wr(lsd_start, 0);
  for (n = 0; (lsd_rd(lsd_status) & LSD_ST_CMD_END) && n < 1000; n++) ;
  lsd_wr(lsd_reset, 5);                     // the clock on, the command engine out of reset, the data engine in
  lsd_wr(lsd_align, 0); lsd_wr(lsd_arg, arg); lsd_wr(lsd_cmd, cmd);
  lsd_wr(lsd_setting, how | ((how & LSD_DATA) ? sd.wide : 0));
  if (how & LSD_DATA) { lsd_wr(lsd_blkcnt, blocks); lsd_wr(lsd_blksize, blksize); }
  lsd_wr(lsd_dma, 0);
  lsd_wr(lsd_start, 0);
  lsd_wr(lsd_reset, 7);
  lsd_wr(lsd_timeout, sd.tmo_clocks);
  lsd_wr(lsd_start, 1);
  for (n = 0; !((st = lsd_rd(lsd_status)) & LSD_ST_CMD_END); n++) if (n > SD_POLLS) { e = 1; break; }
  if (!e && (how & 3)) {
    if (lsd_rd(lsd_wait) >= sd.tmo_clocks) e = 1;
    else if (!(st & LSD_ST_CRC_OK) && cmd != 41 && !(how == LSD_LONG)) e = 2;
  }
  for (int i = 0; i < 4; i++) sd_r[i] = lsd_rd(lsd_resp0 + i);
  if (!e && (how & LSD_DATA)) {
    uint32_t dw;
    for (n = 0; !((st = lsd_rd(lsd_status)) & LSD_ST_DATA_END); n++) if (n > 2 * SD_POLLS) { e = 0x10; break; }
    dw = lsd_rd(lsd_data_wait);
    if (!e && dw >= 0xffffffe0u) e = 0x40;  // the card's answer to a written block was not "taken"
    else if (!e && dw >= sd.tmo_clocks) e = 0x10;
    // the host's "data CRC ok" is the four lines' together after a read
    else if (!e && (how & LSD_READ) && sd.wide && !(st & LSD_ST_DATA_CRC_OK)) e = 0x20;
  }
  sd_idle();
  return e;
}
static uint32_t sd_long(int i) { return i == 3 ? sd_r[0] << 8 : sd_r[3 - i] << 8 | sd_r[2 - i] >> 24; }
static int sd_acmd(uint32_t cmd, uint32_t arg, uint32_t how, uint32_t blocks, uint32_t blksize) {
  int e = sd_cmd(55, sd.rca << 16, LSD_SHORT, 0, 0);
  return e ? e : sd_cmd(cmd, arg, how, blocks, blksize);
}
static int sd_fail(const char *what, int e) {
  printf("SD card: %s failed (%s; status %x, waited %u / %u clocks)\n", what,
         e & 1 ? "no answer" : e & 2 ? "the answer's CRC" : e & 0x10 ? "no data"
         : e & 0x40 ? "the card refused a written block" : "the data's CRC",
         lsd_rd(lsd_status), lsd_rd(lsd_wait), lsd_rd(lsd_data_wait));
  return 0;
}

// CMD0, 8, ACMD41, CMD2, 3, 9, 7, then four data lines at the data clock. 1: a card is ready.
int sd_start(int quiet) {
  int e, n;
  uint32_t r[4];
  sd.ready = 0; sd.rca = 0; sd.hc = 0; sd.wide = 0; sd.blocks = 0;
  lsd_wr(lsd_reset, 0); busy_wait(1);
  sd_clock(400000);
  lsd_wr(lsd_reset, 4); busy_wait(2);       // the clock alone, for more than 74 periods
  sd_cmd(0, 0, LSD_NONE, 0, 0);
  int v2 = !sd_cmd(8, 0x1aa, LSD_SHORT, 0, 0) && (SD_RSP & 0xfff) == 0x1aa;
  for (n = 1; ; n++) {
    if ((e = sd_acmd(41, 0x00ff8000 | (v2 ? 1u << 30 : 0), LSD_SHORT, 0, 0))) {
      if (!quiet) { if (e & 1) printf("SD card: none answers\n"); else sd_fail("ACMD41", e); }
      return 0;
    }
    if (SD_RSP >> 31) break;
    if (n == 1000) { if (!quiet) printf("SD card: stays busy (OCR %x)\n", SD_RSP); return 0; }
    busy_wait(1);
  }
  sd.hc = (SD_RSP >> 30) & 1;
  if ((e = sd_cmd(2, 0, LSD_LONG, 0, 0))) return quiet ? 0 : sd_fail("CMD2", e);
  if ((e = sd_cmd(3, 0, LSD_SHORT, 0, 0))) return quiet ? 0 : sd_fail("CMD3", e);
  sd.rca = SD_RSP >> 16;
  if ((e = sd_cmd(9, sd.rca << 16, LSD_LONG, 0, 0))) return quiet ? 0 : sd_fail("CMD9", e);
  for (int i = 0; i < 4; i++) r[i] = sd_long(i);
  // the card's size in 512-byte blocks, from CSD version 2 or 1 (kept to 32 bits: 2 TiB)
  sd.blocks = (r[0] >> 30) == 1 ? (((r[1] & 0x3f) << 16 | r[2] >> 16) + 1) << 10
            : (((r[1] & 0x3ff) << 2 | r[2] >> 30) + 1) << (((r[2] >> 15) & 7) + 2 + ((r[1] >> 16) & 15) - 9);
  if ((e = sd_cmd(7, sd.rca << 16, LSD_SHORT, 0, 0))) return quiet ? 0 : sd_fail("CMD7", e);
  uint32_t hz = sd_clock(SD_FAST_HZ);
  if ((e = sd_acmd(6, 2, LSD_SHORT, 0, 0))) return quiet ? 0 : sd_fail("ACMD6", e);
  sd.wide = LSD_WIDE;
  sd.ready = 1;
  if (!quiet)
    printf("SD card: %u blocks (%u MiB), %s addressed, four data lines at %u Hz\n", sd.blocks, sd.blocks >> 11,
           sd.hc ? "block" : "byte", hz);
  return 1;
}

// n blocks (1..8) from lba to dest, through the host's buffer. 0, or sd_cmd's error.
int sd_read(uint32_t lba, uint32_t n, uint8_t *dest) {
  int e;
  uint32_t a = sd.hc ? lba : lba * 512;
  if (n == 1) e = sd_cmd(17, a, LSD_SHORT | LSD_DATA | LSD_READ, 1, 512);
  else { e = sd_cmd(18, a, LSD_SHORT | LSD_DATA | LSD_READ, n, 512); sd_cmd(12, 0, LSD_SHORT, 0, 0); }
  if (e) return e;
  uint32_t *d = (uint32_t *)dest;           // x86: unaligned is fine
  for (uint32_t i = 0; i < n * 128; i++) d[i] = br_read(LSD_BUF + 4 * i);
  return 0;
}
// one block from src to lba
int sd_write(uint32_t lba, const uint8_t *src) {
  const uint32_t *s = (const uint32_t *)src;
  for (uint32_t i = 0; i < 128; i++) br_write(LSD_BUF + 4 * i, s[i]);
  return sd_cmd(24, sd.hc ? lba : lba * 512, LSD_SHORT | LSD_DATA | LSD_WRITE, 1, 512);
}
