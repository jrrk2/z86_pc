/* The board controller's 16 KiB of block RAM: code, data and the stack from the top down. */
OUTPUT_ARCH(riscv)
ENTRY(_start)
MEMORY { ram (rwx) : ORIGIN = 0x00000000, LENGTH = 16K }
SECTIONS {
  .text : { KEEP(*(.text.start)) *(.text .text.*) *(.rodata .rodata.* .srodata .srodata.*) } > ram
  .data : { *(.data .data.* .sdata .sdata.*) } > ram
  . = ALIGN(4);
  __bss_start = .;
  .bss : { *(.bss .bss.* .sbss .sbss.*) *(COMMON) } > ram
  . = ALIGN(4);
  __bss_end = .;
  ASSERT(. <= 0x3c00, "the board controller's program leaves no room for its stack")
  __stack_top = 0x4000;
  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) *(.riscv.attributes) }
}
