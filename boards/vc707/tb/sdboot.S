/* SPDX-License-Identifier: MIT
 * A boot sector for the simulation's SD card: says it runs, reads the next sector with the CHS
 * call and prints the text in it, writes a sector with the packet call and reads it back. */
    .code16
    .globl _start
_start:
    xorw  %ax, %ax
    movw  %ax, %ds
    movw  %ax, %es
    movw  %ax, %ss
    movw  $0x7c00, %sp
    movw  $m_run, %si
    call  puts
    movw  $0x0201, %ax          /* read 1 sector: cylinder 0, head 0, sector 2 */
    movw  $0x7e00, %bx
    movw  $0x0002, %cx
    movb  $0x00, %dh
    int   $0x13
    jc    fail
    movw  $0x7e00, %si
    call  puts
    movw  $0x8000, %di          /* a sector of a pattern, to block 5 by the packet call */
    movw  $512, %cx
1:  movb  %cl, %al
    xorb  $0x5a, %al
    stosb
    loop  1b
    movb  $0x43, %ah
    movw  $dap, %si
    int   $0x13
    jc    fail
    movw  $0x8200, dap + 4      /* and back to another place */
    movb  $0x42, %ah
    movw  $dap, %si
    int   $0x13
    jc    fail
    movw  $0x8000, %si
    movw  $0x8200, %di
    movw  $512, %cx
    repe  cmpsb
    jne   fail
    movw  $0x0201, %ax          /* the second drive (LINUX.IMG): its first sector */
    movw  $0x7e00, %bx
    movw  $0x0001, %cx
    movw  $0x0081, %dx
    int   $0x13
    jc    fail
    movw  $0x7e00, %si
    call  puts
    movw  $m_disk, %si
    call  puts
    movw  $3, %cx               /* three keys, shown as they come */
3:  xorw  %ax, %ax
    int   $0x16
    movb  $0x0e, %ah
    movw  $7, %bx
    int   $0x10
    loop  3b
    movw  $m_ok, %si
    call  puts
2:  hlt
    jmp   2b
fail:
    movw  $m_bad, %si
    call  puts
    jmp   2b
puts:
    lodsb
    testb %al, %al
    jz    1f
    movb  $0x0e, %ah
    movw  $7, %bx
    int   $0x10
    jmp   puts
1:  ret
dap:    .byte 16, 0
        .word 1, 0x8000, 0
        .quad 5
m_run:  .asciz "boots\r\n"
m_disk: .asciz "SD disk ok, keys: "
m_ok:   .asciz "\r\nSD BOOT OK\r\n"
m_bad:  .asciz "FAILED\r\n"
    .org 510
    .word 0xaa55
