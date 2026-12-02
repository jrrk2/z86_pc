/* SPDX-License-Identifier: Apache-2.0
 *
 * vgacon: an option ROM (at 0xC8000) that copies the BIOS's teletype output to COM1.
 *
 * The VC707 has no video output, and the BIOS and boot loaders print through INT 10h,
 * AH=0Eh. The ROM's initialisation, which the BIOS calls after the VGA BIOS has installed
 * its INT 10h, moves that vector to INT 65h and takes INT 10h: a teletype call sends its
 * character to the 16550 and then goes on to the VGA BIOS as before. The ROM window cannot
 * be written, which is why the old vector is kept in the vector table and not here.
 * Text written straight into the video memory is not seen.
 */
#define OLD_INT 0x65
    .code16
    .section .text
    .globl _start
_start:
    .byte 0x55, 0xaa
    .byte 1                     /* length in 512-byte blocks */
    jmp   init                  /* entry: far call from the BIOS */

init:
    pushfw
    pushw %ax
    pushw %ds
    xorw  %ax, %ax
    movw  %ax, %ds
    cli
    movw  0x10*4, %ax
    movw  %ax, OLD_INT*4
    movw  0x10*4+2, %ax
    movw  %ax, OLD_INT*4+2
    movw  $handler, 0x10*4
    movw  %cs, 0x10*4+2
    /* INT 13h: the monitor's entry for the SD card (start.S, D000:0004), the BIOS's own to INT 66h */
    movw  0x13*4, %ax
    movw  %ax, 0x66*4
    movw  0x13*4+2, %ax
    movw  %ax, 0x66*4+2
    movw  $4, 0x13*4
    movw  $0xd000, 0x13*4+2
    popw  %ds
    popw  %ax
    popfw
    lret

handler:
    cmpb  $0x0e, %ah
    jne   1f
    pushw %ax
    pushw %cx
    pushw %dx
    movb  %al, %ah
    movw  $0x3fd, %dx
    xorw  %cx, %cx
2:  inb   %dx, %al              /* wait for the transmitter, but not for ever */
    testb $0x20, %al
    loopz 2b
    movw  $0x3f8, %dx
    movb  %ah, %al
    outb  %al, %dx
    popw  %dx
    popw  %cx
    popw  %ax
1:  int   $OLD_INT
    iret
