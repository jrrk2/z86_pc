/* SPDX-License-Identifier: MIT
 * A boot sector that starts a Linux 1.0 zImage, as LOADLIN does from DOS, for the simulation:
 * the image is on the card from sector 1 (its boot sector to 9000:0000, the four sectors of
 * setup behind it, the system to 1000:0000), then setup is entered at 9020:0000. */
    .code16
    .globl _start
_start:
    xorw  %ax, %ax
    movw  %ax, %ds
    movw  %ax, %ss
    movw  $0x7c00, %sp
    movw  $m_load, %si
    call  puts
    movw  $1, %bx               /* 5 sectors: boot sector and setup, to 9000:0000 */
    movw  $5, %cx
    movw  $0x9000, %dx
    call  load
    movw  $6, %bx               /* the system: KSECTS sectors, 64 at a time */
    movw  $0x1000, %dx
#ifdef SINGLE                   /* a sector at a time */
1:  movw  $1, %cx
    call  load
    incw  %bx
    addw  $0x0020, %dx
    cmpw  $(6 + KSECTS), %bx
    jb    1b
    jmp   7f
#endif
1:  movw  $64, %cx
    call  load
#ifdef SUMS                     /* the sum of each sector's words in the first chunk, to compare with the file's */
    cmpw  $6, %bx
    jne   6f
    pushw %ds
    movw  %dx, %ds
    xorw  %si, %si
    movw  $64, %bp
5:  xorw  %di, %di
    movw  $0x100, %cx
3:  lodsw
    addw  %ax, %di
    loop  3b
    movw  $4, %cx
4:  rolw  $4, %di
    movw  %di, %ax
    andb  $15, %al
    addb  $0x90, %al
    daa
    adcb  $0x40, %al
    daa
    movb  $0x0e, %ah
    pushw %bx
    movw  $7, %bx
    int   $0x10
    popw  %bx
    loop  4b
    movw  $0x0e20, %ax
    pushw %bx
    movw  $7, %bx
    int   $0x10
    popw  %bx
    decw  %bp
    jnz   5b
    popw  %ds
6:
#endif
    addw  $64, %bx
    addw  $0x0800, %dx
    cmpw  $(6 + KSECTS), %bx
    jb    1b
7:
    movw  $m_go, %si
    call  puts
    movw  $0x9000, %ax
    movw  %ax, %ds
    movw  $ROOTDEV, 508         /* the root device, where the kernel's boot sector keeps it */
    movw  %ax, %es
    movw  %ax, %ss
    movw  $0x4000 - 12, %sp
    ljmp  $0x9020, $0
/* cx sectors from sector bx to dx:0000 */
load:
    movw  %cx, dap + 2
    movw  %dx, dap + 6
    movw  %bx, dap + 8
    movb  $0x42, %ah
    movb  $0x80, %dl
    movw  $dap, %si
    int   $0x13
    jc    fail
    ret
fail:
    movw  $m_bad, %si
    call  puts
2:  hlt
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
        .word 0, 0, 0
        .quad 0
m_load: .asciz "Loading Linux\r\n"
m_go:   .asciz "Starting setup\r\n"
m_bad:  .asciz "read FAILED\r\n"
    .org 510
    .word 0xaa55
