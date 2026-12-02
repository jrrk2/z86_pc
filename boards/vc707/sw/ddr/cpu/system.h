// SPDX-License-Identifier: MIT
// CPU hooks LiteX software expects. z86's caches are not flushed: the memory test used after
// levelling (ddr/glue.c) is several times their size, and everything before it goes through
// the controller's command registers.
#pragma once
static inline void flush_cpu_icache(void) {}
static inline void flush_cpu_dcache(void) {}
static inline void flush_l2_cache(void) {}
void busy_wait(unsigned int ms);
void busy_wait_us(unsigned int us);
