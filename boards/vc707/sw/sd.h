// The SD card as the monitor and its INT 13h service see it (sd.c).
#pragma once
#include <stdint.h>
#define SD_FAST_HZ 6250000      /* the clock for data, once the card is known */
struct sd_state {
  uint32_t ready;               // a card has been initialised and switched to four data lines
  uint32_t hc;                  // it takes block numbers (else byte addresses)
  uint32_t rca, wide, tmo_clocks;
  uint32_t blocks;              // its size in 512-byte blocks
  uint32_t cyls, heads, spt;    // the geometry INT 13h gives it
  uint32_t status;              // INT 13h's last status
};
extern struct sd_state sd;
int sd_start(int quiet);
int sd_read(uint32_t lba, uint32_t n, uint8_t *dest);
int sd_write(uint32_t lba, const uint8_t *src);
