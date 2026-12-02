// SPDX-License-Identifier: MIT
//
// The VC707 board controller's program: the SD card as the PC's IDE disk.
//
// The PC's IDE controller (rtl/pc/soc/ide.v) is the registers of a drive with nothing behind
// them: every command is carried out by a host over the management bus, which on the Zynq
// boards is Linux (linux/userspace/z86-ide.c). Here it is this program on a PicoRV32 beside the
// PC (rtl/z86_vc707_bmc.sv). What it does with a command is z86-ide.c's, without the image
// formats; the sectors come from and go to the SD card through lowRISC's SD host, with the
// sequences of sw/sd.c (legend64's monitor driver for that host).
//
// A second drive is a file: if the card's first partition is FAT16 and has LINUX.IMG in its
// root directory, in one piece, that file's sectors are the first controller's slave drive
// (hdb to Linux), so a system that wants a disk of its own can have one without the card
// being partitioned again.
//
// It also does what the Zynq host does once at the start: says which drives there are, that
// the floppy drives are empty, and fills in the CMOS memory the BIOS reads its set-up from.
#include <stdint.h>

#define MG(a)      (*(volatile uint32_t *)(0x10000000u + 4u * (a)))   // the PC's management bus, a 16-bit word at a
#define SDR(n)     (*(volatile uint32_t *)(0x20000000u + 8u * (n)))   // the SD host's registers
#define SDBUF(i)   (*(volatile uint32_t *)(0x20004000u + 4u * (i)))   // its buffer, 32 bits at a time
#define STATUS     (*(volatile uint32_t *)0x30000000u)   // for the PC's monitor to read (board bridge)
#define CYCLES     (*(volatile uint32_t *)0x30000004u)   // system clocks since reset
#define CLK_HZ     (*(volatile uint32_t *)0x30000008u)
#define REQUESTS   (*(volatile uint32_t *)0x3000000cu)   // {IDE1's request, IDE0's}
#define DEBUG_CH   (*(volatile uint32_t *)0x30000010u)   // a character for the debug line (DIP switch 7)
#define SIM        (*(volatile uint32_t *)0x30000014u)   // 1: a simulation, delays are not waited out

enum { ST_READY = 1u << 31, ST_NO_CARD = 1u << 30, ST_IMAGE = 1u << 29 };   // STATUS: with the card's size in blocks below

// ---------------------------------------------------------------- small things
static void putch(char c) { DEBUG_CH = (uint8_t)c; }
static void puts_(const char *s) { while (*s) putch(*s++); }
static void puthex(uint32_t v, int n) { for (int i = n - 1; i >= 0; i--) putch("0123456789abcdef"[(v >> (4 * i)) & 15]); }
static void wait_ms(uint32_t ms) {
  if (SIM) return;
  uint32_t per = CLK_HZ / 1000, t0 = CYCLES;
  while (CYCLES - t0 < ms * per) ;
}

// ---------------------------------------------------------------- the SD card (as sw/sd.c)
enum { lsd_align, lsd_div, lsd_arg, lsd_cmd, lsd_setting, lsd_start, lsd_reset, lsd_blkcnt, lsd_blksize, lsd_timeout,
       lsd_dma, lsd_irq_en, lsd_led = 15 };
enum { lsd_resp0, lsd_resp1, lsd_resp2, lsd_resp3, lsd_wait, lsd_status, lsd_packet0, lsd_packet1, lsd_data_wait,
       lsd_trans_cnt, lsd_detect = 12 };
enum { LSD_NONE = 0, LSD_SHORT = 1, LSD_LONG = 3, LSD_DATA = 4, LSD_WRITE = 8, LSD_READ = 0x10, LSD_WIDE = 0x20 };
enum { LSD_ST_DATA_CRC_OK = 1 << 5, LSD_ST_CRC_OK = 1 << 6, LSD_ST_CMD_END = 1 << 8, LSD_ST_DATA_END = 1 << 10 };
#define SD_FAST_HZ 6250000

static uint32_t sd_hc, sd_rca, sd_wide, sd_tmo_clocks, sd_blocks, sd_r[4];
#define SD_RSP (sd_r[0])

static uint32_t sd_clock(uint32_t hz) {
  uint32_t clk = CLK_HZ;
  uint32_t n = (clk + 2 * hz - 1) / (2 * hz);
  n = n ? n - 1 : 0; if (n > 255) n = 255;
  SDR(lsd_div) = n;
  sd_tmo_clocks = clk / (2 * (n + 1)) / 2;      // half a second of SD clocks
  return clk / (2 * (n + 1));
}
static void sd_idle(void) { SDR(lsd_reset) = 5; SDR(lsd_start) = 0; SDR(lsd_reset) = 7; }

// 0, or what went wrong: 1 no answer, 2 the answer's CRC, 0x10 the data did not end, 0x20 the
// data's CRC, 0x40 the card refused a written block
static int sd_cmd(uint32_t cmd, uint32_t arg, uint32_t how, uint32_t blocks, uint32_t blksize) {
  int e = 0;
  uint32_t st = 0, t0, sec = CLK_HZ;
  SDR(lsd_start) = 0;
  for (t0 = CYCLES; SDR(lsd_status) & LSD_ST_CMD_END; ) if (CYCLES - t0 > sec / 100) break;
  SDR(lsd_reset) = 5;
  SDR(lsd_align) = 0; SDR(lsd_arg) = arg; SDR(lsd_cmd) = cmd;
  SDR(lsd_setting) = how | ((how & LSD_DATA) ? sd_wide : 0);
  if (how & LSD_DATA) { SDR(lsd_blkcnt) = blocks; SDR(lsd_blksize) = blksize; }
  SDR(lsd_dma) = 0;
  SDR(lsd_start) = 0;
  SDR(lsd_reset) = 7;
  SDR(lsd_timeout) = sd_tmo_clocks;
  SDR(lsd_start) = 1;
  for (t0 = CYCLES; !((st = SDR(lsd_status)) & LSD_ST_CMD_END); ) if (CYCLES - t0 > sec) { e = 1; break; }
  if (!e && (how & 3)) {
    if (SDR(lsd_wait) >= sd_tmo_clocks) e = 1;
    else if (!(st & LSD_ST_CRC_OK) && cmd != 41 && !(how == LSD_LONG)) e = 2;
  }
  for (int i = 0; i < 4; i++) sd_r[i] = SDR(lsd_resp0 + i);
  if (!e && (how & LSD_DATA)) {
    uint32_t dw;
    for (t0 = CYCLES; !((st = SDR(lsd_status)) & LSD_ST_DATA_END); ) if (CYCLES - t0 > 2 * sec) { e = 0x10; break; }
    dw = SDR(lsd_data_wait);
    if (!e && dw >= 0xffffffe0u) e = 0x40;
    else if (!e && dw >= sd_tmo_clocks) e = 0x10;
    else if (!e && (how & LSD_READ) && sd_wide && !(st & LSD_ST_DATA_CRC_OK)) e = 0x20;
  }
  sd_idle();
  return e;
}
static uint32_t sd_long(int i) { return i == 3 ? sd_r[0] << 8 : sd_r[3 - i] << 8 | sd_r[2 - i] >> 24; }
static int sd_acmd(uint32_t cmd, uint32_t arg, uint32_t how, uint32_t blocks, uint32_t blksize) {
  int e = sd_cmd(55, sd_rca << 16, LSD_SHORT, 0, 0);
  return e ? e : sd_cmd(cmd, arg, how, blocks, blksize);
}
// CMD0, 8, ACMD41, CMD2, 3, 9, 7, then four data lines at the data clock. 1: a card is ready.
static int sd_start(void) {
  uint32_t r[4];
  int n;
  sd_rca = 0; sd_hc = 0; sd_wide = 0; sd_blocks = 0;
  SDR(lsd_reset) = 0; wait_ms(1);
  sd_clock(400000);
  SDR(lsd_reset) = 4; wait_ms(2);
  sd_cmd(0, 0, LSD_NONE, 0, 0);
  int v2 = !sd_cmd(8, 0x1aa, LSD_SHORT, 0, 0) && (SD_RSP & 0xfff) == 0x1aa;
  for (n = 1; ; n++) {
    if (sd_acmd(41, 0x00ff8000 | (v2 ? 1u << 30 : 0), LSD_SHORT, 0, 0)) return 0;
    if (SD_RSP >> 31) break;
    if (n == 1000) return 0;
    wait_ms(1);
  }
  sd_hc = (SD_RSP >> 30) & 1;
  if (sd_cmd(2, 0, LSD_LONG, 0, 0)) return 0;
  if (sd_cmd(3, 0, LSD_SHORT, 0, 0)) return 0;
  sd_rca = SD_RSP >> 16;
  if (sd_cmd(9, sd_rca << 16, LSD_LONG, 0, 0)) return 0;
  for (int i = 0; i < 4; i++) r[i] = sd_long(i);
  sd_blocks = (r[0] >> 30) == 1 ? (((r[1] & 0x3f) << 16 | r[2] >> 16) + 1) << 10
            : (((r[1] & 0x3ff) << 2 | r[2] >> 30) + 1) << (((r[2] >> 15) & 7) + 2 + ((r[1] >> 16) & 15) - 9);
  if (sd_cmd(7, sd_rca << 16, LSD_SHORT, 0, 0)) return 0;
  sd_clock(SD_FAST_HZ);
  if (sd_acmd(6, 2, LSD_SHORT, 0, 0)) return 0;
  sd_wide = LSD_WIDE;
  return 1;
}
// one block between the card and the host's buffer; once more, the card set up again, if it fails
static int sd_block(int write, uint32_t lba) {
  for (int tries = 0; ; tries++) {
    int e = sd_cmd(write ? 24 : 17, sd_hc ? lba : lba * 512,
                   LSD_SHORT | LSD_DATA | (write ? LSD_WRITE : LSD_READ), 1, 512);
    if (!e) return 0;
    puts_("sd "); puthex(lba, 8); putch(' '); puthex(e, 2); putch('\n');
    if (tries || !sd_start()) return e;
  }
}

// ---------------------------------------------------------------- the IDE drive (as z86-ide.c)
#define IDE_BASE 0xf000u
#define ATA_RDY 0x40
#define ATA_DSC 0x10
#define ATA_DRQ 0x08
#define ATA_IRQ 0x04
#define ATA_END 0x02
#define ATA_ERR 0x01
enum { PHASE_IDLE, PHASE_READ_WAIT, PHASE_WRITE_WAIT };

static struct {
  uint8_t io_size, error, head, drive, lba, status;
  uint16_t sector_count, sector;
  uint32_t cylinder;
} regs;
static int phase;
static struct drive { uint32_t base, nsect, ncyl, nhead, nspt, multiple; } drives[2];
static uint16_t identify[256];
#define D              (drives[regs.drive & 1])
#define total_sectors      (D.nsect)
#define cylinders          (D.ncyl)
#define heads              (D.nhead)
#define sectors_per_track  (D.nspt)

static void set_ident_string(unsigned base, unsigned words, const char *text) {
  for (unsigned i = 0; i < words; i++) {
    uint8_t a = *text ? (uint8_t)*text++ : ' ';
    uint8_t b = *text ? (uint8_t)*text++ : ' ';
    identify[base + i] = (uint16_t)(a << 8 | b);
  }
}
static void update_identify(void) {
  uint32_t chs = cylinders * heads * sectors_per_track;
  uint32_t lba28 = total_sectors > 0x0fffffffu ? 0x0fffffffu : total_sectors;
  for (int i = 0; i < 256; i++) identify[i] = 0;
  identify[0] = 0x0040;
  identify[1] = cylinders;
  identify[3] = heads;
  identify[4] = 512 * sectors_per_track;
  identify[5] = 512;
  identify[6] = sectors_per_track;
  set_ident_string(10, 10, regs.drive ? "VC707SD1" : "VC707SD0");
  identify[20] = 3; identify[21] = 512; identify[22] = 4;
  set_ident_string(23, 4, "1");
  set_ident_string(27, 20, regs.drive ? "z86 LINUX.IMG" : "z86 SD card");
  identify[47] = 0x0000; identify[48] = 0x0001; identify[49] = 1 << 9; identify[50] = 0x4001;
  identify[51] = 0x0200; identify[52] = 0x0200; identify[53] = 0x0007;
  identify[54] = cylinders; identify[55] = heads; identify[56] = sectors_per_track;
  identify[57] = chs & 0xffff; identify[58] = chs >> 16;
  identify[59] = D.multiple ? 0x0101 : 0x0000;
  identify[60] = lba28 & 0xffff; identify[61] = lba28 >> 16;
  identify[65] = 120; identify[66] = 120; identify[67] = 120; identify[68] = 120;
  identify[80] = 0x007e;
  identify[82] = (1 << 14) | (1 << 9);
  identify[83] = (1 << 14) | (1 << 13) | (1 << 12);
  identify[84] = 1 << 14;
  identify[85] = (1 << 14) | (1 << 9);
  identify[86] = (1 << 14) | (1 << 13) | (1 << 12);
  identify[87] = 1 << 14;
  identify[93] = (1 << 14) | (1 << 13) | (1 << 9) | (1 << 8) | (1 << 3) | (1 << 1) | 1;
  identify[100] = total_sectors & 0xffff; identify[101] = total_sectors >> 16;
}
static void set_geometry(uint32_t h, uint32_t s) {
  uint32_t c;
  heads = h; sectors_per_track = s;
  c = total_sectors / (heads * sectors_per_track);
  cylinders = c > 16383 ? 16383 : c;
}

static uint32_t get_lba(void) {
  if (regs.lba) return (regs.sector & 0xff) | (regs.cylinder & 0xffff) << 8 | (uint32_t)(regs.head & 0x0f) << 24;
  return (regs.cylinder * heads + regs.head) * sectors_per_track + regs.sector - 1;
}
static void put_lba(uint32_t lba) {
  if (regs.lba) {
    regs.sector = lba & 0xff; regs.cylinder = (lba >> 8) & 0xffff; regs.head = (lba >> 24) & 0x0f;
  } else {
    uint32_t track = heads * sectors_per_track;
    regs.cylinder = lba / track; lba %= track;
    regs.head = lba / sectors_per_track; regs.sector = lba % sectors_per_track + 1;
  }
}
static void send_regs(void) {
  if (regs.status & ATA_RDY) regs.status |= ATA_DSC;
  MG(IDE_BASE + 0) = (uint32_t)regs.error << 8 | regs.io_size;
  MG(IDE_BASE + 1) = (uint32_t)(regs.sector & 0xff) << 8 | (regs.sector_count & 0xff);
  MG(IDE_BASE + 2) = regs.cylinder & 0xffff;
  MG(IDE_BASE + 3) = (uint32_t)(regs.sector >> 8) << 8 | (regs.sector_count >> 8);
  MG(IDE_BASE + 4) = regs.cylinder >> 16;
  MG(IDE_BASE + 5) = (uint32_t)regs.status << 8 | (regs.lba ? 0xe0 : 0xa0) | (regs.drive ? 0x10 : 0) | regs.head;
}
static uint8_t read_taskfile(void) {
  uint32_t v1 = MG(IDE_BASE + 1), v2 = MG(IDE_BASE + 2), v3 = MG(IDE_BASE + 3), v4 = MG(IDE_BASE + 4),
           v5 = MG(IDE_BASE + 5);
  regs.sector_count = (v1 & 0xff) | (v3 & 0xff) << 8;
  regs.sector = (v1 >> 8 & 0xff) | (v3 & 0xff00);
  regs.cylinder = (v2 & 0xffff) | v4 << 16;
  regs.drive = (v5 >> 4) & 1;
  regs.lba = (v5 >> 6) & 1;
  regs.head = v5 & 0x0f;
  return v5 >> 8;
}
static void fail(uint8_t error) {
  regs.error = error;
  regs.status = ATA_RDY | ATA_ERR | ATA_IRQ;
  phase = PHASE_IDLE;
  send_regs();
}

// the next sector of a read into the drive's buffer
static void prepare_read(void) {
  uint32_t lba = get_lba();
  if (lba >= total_sectors || sd_block(0, D.base + lba)) { fail(0x40); return; }      // uncorrectable
  for (int i = 0; i < 128; i++) {
    uint32_t w = SDBUF(i);
    MG(IDE_BASE + 0xff) = w & 0xffff;
    MG(IDE_BASE + 0xff) = w >> 16;
  }
  put_lba(lba + 1);
  regs.sector_count--;
  regs.io_size = 1;
  regs.error = 0;
  regs.status = ATA_RDY | ATA_DRQ | ATA_IRQ;
  if (!regs.sector_count) regs.status |= ATA_END;
  send_regs();
  phase = regs.sector_count ? PHASE_READ_WAIT : PHASE_IDLE;
}
static void prepare_write(int irq) {
  regs.io_size = 1;
  regs.error = 0;
  regs.status = ATA_RDY | ATA_DRQ | (irq ? ATA_IRQ : 0);
  phase = PHASE_WRITE_WAIT;
  send_regs();
}
// the sector the PC has filled the buffer with, to the card
static void finish_write(void) {
  uint32_t lba = get_lba();
  for (int i = 0; i < 128; i++) {
    uint32_t lo = MG(IDE_BASE + 0xff) & 0xffff;
    uint32_t hi = MG(IDE_BASE + 0xff) & 0xffff;
    SDBUF(i) = lo | hi << 16;
  }
  if (lba >= total_sectors || sd_block(1, D.base + lba)) { fail(0x04); return; }
  put_lba(lba + 1);
  regs.sector_count--;
  if (regs.sector_count) { prepare_write(1); return; }
  regs.error = 0;
  regs.status = ATA_RDY | ATA_IRQ;
  phase = PHASE_IDLE;
  send_regs();
}
static void reset_drive(void) {
  uint32_t v = MG(IDE_BASE + 5);
  regs.io_size = 0; regs.error = 1; regs.head = 0;           // 1: the diagnostic a reset runs found nothing wrong
  regs.drive = (v >> 4) & 1;
  regs.lba = (v >> 6) & 1;
  regs.sector_count = 1;
  regs.sector = 1;
  regs.cylinder = total_sectors ? 0 : 0xffff;
  regs.status = total_sectors ? ATA_RDY : 0;
  phase = PHASE_IDLE;
  send_regs();
}
static void done(void) { regs.error = 0; regs.status = ATA_RDY | ATA_IRQ; send_regs(); }

static void handle_command(void) {
  uint8_t command = read_taskfile();
  regs.sector_count &= 0xff;
  regs.sector &= 0xff;
  regs.cylinder &= 0xffff;
  if ((command == 0x20 || command == 0x21 || command == 0x30 || command == 0x31 || command == 0xc4 || command == 0xc5)
      && !regs.sector_count)
    regs.sector_count = 256;
  if (!total_sectors) {         // no such drive
    regs.error = 0; regs.status = 0;
    send_regs();
    return;
  }
  switch (command) {
    case 0xec:                  // IDENTIFY DEVICE
      regs.error = 0; regs.sector_count = 0; regs.sector = 0; regs.cylinder = 0; regs.head = 0; regs.lba = 0;
      regs.io_size = 1;
      regs.status = ATA_RDY | ATA_DRQ | ATA_IRQ | ATA_END;
      phase = PHASE_IDLE;
      update_identify();
      for (int i = 0; i < 256; i++) MG(IDE_BASE + 0xff) = identify[i];
      send_regs();
      break;
    case 0x20: case 0x21: case 0xc4:
      prepare_read();
      break;
    case 0x30: case 0x31: case 0xc5:
      prepare_write(0);
      break;
    case 0xc6:                  // SET MULTIPLE MODE: the buffer is one sector
      if (regs.sector_count > 1) { fail(0x04); break; }
      D.multiple = regs.sector_count;
      done();
      break;
    case 0x90:                  // EXECUTE DEVICE DIAGNOSTIC
      regs.error = 0x01; regs.sector_count = 1; regs.sector = 1; regs.cylinder = 0; regs.head = 0;
      regs.status = ATA_RDY | ATA_IRQ;
      send_regs();
      break;
    case 0xe5:                  // CHECK POWER MODE
      regs.sector_count = 0xff;
      done();
      break;
    case 0xe7: case 0xe0: case 0xe1:
      done();
      break;
    case 0x91:                  // INITIALIZE DEVICE PARAMETERS
      set_geometry(regs.head + 1, regs.sector_count ? regs.sector_count : 63);
      regs.status = ATA_RDY | ATA_IRQ;
      send_regs();
      break;
    case 0x40: case 0x41:       // READ VERIFY
    case 0x70:                  // SEEK
      done();
      break;
    default:
      if (command >= 0x10 && command <= 0x1f) { regs.cylinder = 0; done(); break; }    // RECALIBRATE
      fail(0x04);
  }
}
// the second controller is there and has no drives
static void service_absent(uint32_t base, uint32_t request) {
  if (request == 4 || request == 6) {
    uint32_t dc = MG(base + 5);
    MG(base + 0) = request == 4 ? 0x0400 : 0x0000;
    MG(base + 1) = 0x0101; MG(base + 2) = 0xffff; MG(base + 3) = 0; MG(base + 4) = 0;
    MG(base + 5) = (request == 4 ? 0x5500 : 0x5000) | (dc & 0xff);
  }
}

// ---------------------------------------------------------------- what the BIOS is told
static uint8_t bcd(unsigned v) { return (v / 10) << 4 | v % 10; }
static void configure_cmos(int disk, int second) {
  static uint8_t cmos[128];
  unsigned sum = 0;
  for (int i = 0; i < 128; i++) cmos[i] = 0;
  cmos[0x00] = bcd(0); cmos[0x02] = bcd(0); cmos[0x04] = bcd(12);
  cmos[0x05] = 0x12; cmos[0x06] = 4; cmos[0x07] = bcd(2); cmos[0x08] = bcd(12); cmos[0x09] = bcd(26);
  cmos[0x0a] = 0x26; cmos[0x0b] = 0x02; cmos[0x0d] = 0x80;
  cmos[0x12] = (disk ? 0xf0 : 0x00) | (second ? 0x0f : 0x00);   // hard disks, of the types the bytes below give
  cmos[0x14] = 0x4d; cmos[0x15] = 0x80; cmos[0x16] = 0x02;
  cmos[0x17] = 0x00; cmos[0x18] = 0x3c;                     // 15 MiB above 1 MiB, the most these bytes say
  cmos[0x19] = disk ? 0x2f : 0x00;
  cmos[0x1a] = second ? 0x2f : 0x00;
  cmos[0x30] = 0x00; cmos[0x31] = 0x3c; cmos[0x32] = 0x20; cmos[0x37] = 0x20;
  cmos[0x39] = drives[0].nsect > 1032192u ? 0x01 : 0x02;      // LBA translation for more than 504 MiB; the second drive as it is
  for (int i = 0x10; i <= 0x2d; i++) sum += cmos[i];
  cmos[0x2e] = sum >> 8; cmos[0x2f] = sum;
  for (int i = 0; i < 128; i++) MG(0xf400u + i) = cmos[i];
}
static void absent_floppy(unsigned drive) {
  uint32_t base = 0xf200u + (drive << 7);
  MG(base + 0) = 0; MG(base + 1) = 1; MG(base + 2) = 0; MG(base + 3) = 0; MG(base + 4) = 0; MG(base + 5) = 0;
  MG(base + 0x0c) = 0;
}

// ---------------------------------------------------------------- a file as the second drive
static uint8_t  b8(int o)  { return SDBUF(o >> 2) >> (8 * (o & 3)); }
static uint32_t b16(int o) { return b8(o) | b8(o + 1) << 8; }
static uint32_t b32(int o) { return b16(o) | b16(o + 2) << 16; }
// LINUX.IMG in the root directory of the first partition (FAT16), if its clusters follow one
// another on the card: where it begins and how many sectors it has
static int find_image(uint32_t *base, uint32_t *sectors) {
  uint32_t part, spc, fat, nfats, fatsz, rootents, root, data, cl = 0, size = 0;
  if (sd_block(0, 0) || b16(510) != 0xaa55) return 0;
  uint8_t type = b8(446 + 4);
  if (type != 0x04 && type != 0x06 && type != 0x0e) return 0;
  part = b32(446 + 8);
  if (sd_block(0, part) || b16(510) != 0xaa55 || b16(11) != 512) return 0;
  spc = b8(13); fat = part + b16(14); nfats = b8(16); rootents = b16(17); fatsz = b16(22);
  root = fat + nfats * fatsz;
  data = root + (rootents * 32 + 511) / 512;
  for (uint32_t e = 0; e < rootents && !cl; e++) {
    if (!(e & 15) && sd_block(0, root + e / 16)) return 0;
    int o = (e & 15) * 32;
    if (b8(o) == 0) break;
    if (b8(o + 11) & 0x18) continue;            // a directory or the volume's label
    static const char name[11] = {'L','I','N','U','X',' ',' ',' ','I','M','G'};
    int same = 1;
    for (int i = 0; i < 11; i++) if (b8(o + i) != (uint8_t)name[i]) same = 0;
    if (same) { cl = b16(o + 26); size = b32(o + 28); }
  }
  if (cl < 2 || size < 512) return 0;
  uint32_t n = (size + spc * 512 - 1) / (spc * 512), have = ~0u;
  for (uint32_t i = 0, c = cl; i + 1 < n; i++, c++) {     // each cluster's successor is the next one
    if ((c >> 8) != have) { have = c >> 8; if (sd_block(0, fat + have)) return 0; }
    if (b16((c & 255) * 2) != c + 1) return 0;
  }
  *base = data + (cl - 2) * spc;
  *sectors = size / 512;
  return 1;
}

int main(void) {
  int card = 0;
  STATUS = 0;
  for (int tries = 0; tries < 3 && !card; tries++) card = sd_start();
  int image = 0;
  drives[0].nsect = card ? sd_blocks : 0;
  if (card) {
    regs.drive = 0; set_geometry(16, 63);
    image = find_image(&drives[1].base, &drives[1].nsect);
    if (!image) drives[1].nsect = 0;
    else {                      // a small image has a floppy's geometry, so that it has cylinders at all
      regs.drive = 1;
      if (drives[1].nsect >= 2 * 16 * 63) set_geometry(16, 63); else set_geometry(2, 18);
      regs.drive = 0;
    }
  }
  // the first controller's drives: bit 3 says the low bits are meant, {48-bit addresses, present}
  // for the master in bits 1:0; the same for the slave in bits 7 and 5:4
  MG(IDE_BASE + 6) = (card ? 0x0009 : 0x0008) | (image ? 0x0090 : 0x0080);
  MG(IDE_BASE + 0x100 + 6) = 0x0008;            // the second controller: no drives
  absent_floppy(0); absent_floppy(1);
  configure_cmos(card, image);
  puts_(card ? "bmc: card, blocks " : "bmc: no card "); puthex(drives[0].nsect, 8);
  if (image) { puts_(", LINUX.IMG at "); puthex(drives[1].base, 8); puts_(" sectors "); puthex(drives[1].nsect, 8); }
  putch('\n');
  STATUS = (card ? ST_READY : ST_READY | ST_NO_CARD) | (image ? ST_IMAGE : 0) | (drives[0].nsect & 0x1fffffff);
  for (;;) {
    uint32_t rq = REQUESTS;
    uint32_t r0 = rq & 7, r1 = (rq >> 3) & 7;
    if (r1) service_absent(IDE_BASE + 0x100, r1);
    if (!card) { if (r0) service_absent(IDE_BASE, r0); continue; }
    if (r0 == 4) handle_command();
    else if (r0 == 5) { if (phase == PHASE_READ_WAIT) prepare_read(); else if (phase == PHASE_WRITE_WAIT) finish_write(); }
    else if (r0 == 6) reset_drive();
  }
}
