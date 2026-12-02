// SPDX-License-Identifier: MIT
// CoreMark port for DOS (DJGPP, 32-bit protected mode under a DPMI host): time from uclock(),
// the 8254's count (1,193,180 per second). Otherwise the Linux port of legend64's sw/linux-bench.
#include <time.h>
#include "coremark.h"
volatile ee_s32 seed1_volatile = 0x0, seed2_volatile = 0x0, seed3_volatile = 0x66;
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;
ee_u32 default_num_contexts = 1;
static CORE_TICKS t_start, t_stop;
void start_time(void) { t_start = uclock(); }
void stop_time(void) { t_stop = uclock(); }
CORE_TICKS get_time(void) { return t_stop - t_start; }
secs_ret time_in_secs(CORE_TICKS ticks) { return (secs_ret)ticks / UCLOCKS_PER_SEC; }
void portable_init(core_portable *p, int *argc, char *argv[]) { (void)argc; (void)argv; p->portable_id = 1; }
void portable_fini(core_portable *p) { p->portable_id = 0; }
