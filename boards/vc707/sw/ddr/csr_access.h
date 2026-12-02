// SPDX-License-Identifier: MIT
// LiteX CSR accessors for liblitedram on the z86 PC: the memory controller's registers are
// behind the board bridge's I/O ports, not in memory. Forced into every liblitedram source
// (gcc -include) ahead of LiteX's hw/common.h, which then leaves its own versions out.
#pragma once
#define CSR_ACCESSORS_DEFINED
#include "../board.h"
static inline void csr_write_simple(unsigned long v, unsigned long a) { br_write((uint32_t)a, (uint32_t)v); }
static inline unsigned long csr_read_simple(unsigned long a) { return br_read((uint32_t)a); }
