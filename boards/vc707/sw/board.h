// SPDX-License-Identifier: MIT
// The VC707 board bridge (rtl/z86_vc707_io.sv) and what is behind it, from 32-bit x86 code.
#pragma once
#include <stdint.h>

#define COM1          0x3f8
#define BRIDGE        0xa00       // +0 ADDR (32 bit), +4 DATA (32 bit), +8 command / busy

#define BOARD_LED      0x20000000u
#define BOARD_SWITCHES 0x20000004u
#define BOARD_STATUS   0x20000008u
#define   ST_DDR_READY 1u
#define   ST_DDR_SOFT  2u
#define   ST_SIM       4u
#define BOARD_CLK_HZ   0x2000000cu
#define BOARD_BUILD_ID 0x20000010u
#define BOARD_CLK_MEAS 0x20000014u
#define BOARD_ETH      0x20000018u    // bit 0 link up, bit 1 PHY ready
#define BOARD_BMC      0x2000001cu    // the board controller: bit 31 ready, bit 30 no card, the card's blocks
#define   BMC_READY    0x80000000u
#define   BMC_NO_CARD  0x40000000u
#define   BMC_IMAGE    0x20000000u    // LINUX.IMG is the second IDE drive
#define DDR_CSR_BASE   0x40000000u
#define FLASH_BASE     0x60000000u

// DDR3 the monitor tests: clear of the ROM window, its copy and the VGA apertures
#define MAIN_RAM_BASE  0x01000000u
#define ROM_WINDOW     0x000c0000u    // 256 KiB
#define ROM_COPY       0x00fc0000u    // where the reset vector finds it (system.sv's BIOS_MIRROR_BASE)

static inline void outb(uint16_t p, uint8_t v) { __asm__ volatile("outb %0, %1" : : "a"(v), "Nd"(p)); }
static inline void outl(uint16_t p, uint32_t v) { __asm__ volatile("outl %0, %1" : : "a"(v), "Nd"(p)); }
static inline uint8_t inb(uint16_t p) { uint8_t v; __asm__ volatile("inb %1, %0" : "=a"(v) : "Nd"(p)); return v; }
static inline uint32_t inl(uint16_t p) { uint32_t v; __asm__ volatile("inl %1, %0" : "=a"(v) : "Nd"(p)); return v; }

static inline uint32_t br_read(uint32_t a) {
  outl(BRIDGE, a);
  outb(BRIDGE + 8, 0x01);
  while (inb(BRIDGE + 8) & 1) ;
  return inl(BRIDGE + 4);
}
static inline void br_write(uint32_t a, uint32_t v) {
  outl(BRIDGE, a);
  outl(BRIDGE + 4, v);
  outb(BRIDGE + 8, 0xf2);
  while (inb(BRIDGE + 8) & 1) ;
}
