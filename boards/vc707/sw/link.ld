/* The monitor inside the PC's ROM window, which on this board is block RAM:
 *   0xD0000  code and constants     0xE0000  data, bss and (from the top down) the stack
 * The CPU cannot write the ROM window, so data and stack are used through the block RAM's
 * second place at 0x07FC0000 (rtl/z86_vc707_mem.sv): they run at 0x07FE0000 and are loaded,
 * as part of the window's image, at 0xE0000. */
OUTPUT_FORMAT(elf32-i386)
ENTRY(_start)
SECTIONS {
  . = 0xD0000;
  .text : { KEEP(*(.text.start)) *(.text .text.*) *(.rodata .rodata.*) }
  ASSERT(. <= 0xE0000, "monitor code does not fit in 64 KiB")
  . = 0x07FE0000;
  .data : AT(0xE0000) { *(.data .data.*) }
  __bss_start = .;
  .bss : { *(.bss .bss.*) *(COMMON) }
  __bss_end = .;
  ASSERT(. <= 0x07FE8000, "monitor data does not leave room for the stack")
  __stack_top = 0x07FF0000;
  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) *(.rel*) }
}
