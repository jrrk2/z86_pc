/* SPDX-License-Identifier: MIT */
/* LBOOT.COM [kernel options]: start a Linux 1.0 zImage (the file NET in the current directory) from DOS the way
 * a boot sector does: boot sector and setup to 9000:0000, the system to 1000:0000, root device
 * ROOTDEV, then setup at 9020:0000. DOS does not come back. */
    .code16
    .text
    .globl _start
_start:
    movw  $m_hello, %dx
    movb  $9, %ah
    int   $0x21
    movw  $0x3d00, %ax          /* open */
    movw  $fname, %dx
    int   $0x21
    jc    fail
    movw  %ax, %bx
    movb  $0x3f, %ah            /* boot sector and setup */
    movw  $2560, %cx
    movw  $buf, %dx
    int   $0x21
    jc    fail
    movw  $0x4000, %bp          /* the system, 32 KiB at a time, to 4000:0000 on */
1:  pushw %ds
    movw  %bp, %ds
    xorw  %dx, %dx
    movw  $0x8000, %cx
    movb  $0x3f, %ah
    int   $0x21
    popw  %ds
    jc    fail
    pushw %ax
    movb  $2, %ah
    movb  $'.', %dl
    int   $0x21
    popw  %ax
    addw  $0x0800, %bp
    cmpw  $0x8000, %ax
    je    1b
    movw  $m_go, %dx
    movb  $9, %ah
    int   $0x21
    cli
    cld
    movw  $0x9000, %ax
    movw  %ax, %es
    movw  $buf, %si
    xorw  %di, %di
    movw  $1280, %cx
    rep movsw
    movw  $ROOTDEV, %es:508
    movw  $0x81, %si            /* the command line: the kernel looks for A33Fh at 9000:0020 */
    movw  $0x7000, %di          /* and the text's place in that segment after it */
    xorw  %cx, %cx
    movb  0x80, %cl
    rep movsb
    xorb  %al, %al
    stosb
    movw  $0xa33f, %es:0x20
    movw  $0x7000, %es:0x22
    movw  $stub, %si
    movw  $0x6000, %di
    movw  $(stub_end - stub), %cx
    rep movsb
    ljmp  $0x9000, $0x6000
fail:
    movw  $m_bad, %dx
    movb  $9, %ah
    int   $0x21
    ret
/* runs at 9000:6000: move the system down over DOS, give INT 15h back to the BIOS (HIMEM's
 * says there is no extended memory), enter setup */
stub:
    movw  $0x4000, %ax
    movw  $0x1000, %bx
    movw  $5, %dx
1:  movw  %ax, %ds
    movw  %bx, %es
    xorw  %si, %si
    xorw  %di, %di
    movw  $0x8000, %cx
    rep movsw
    addw  $0x1000, %ax
    addw  $0x1000, %bx
    decw  %dx
    jnz   1b
    xorw  %ax, %ax
    movw  %ax, %ds
    movw  $0xf859, 0x54
    movw  $0xf000, 0x56
    movw  $0x9000, %ax
    movw  %ax, %ds
    movw  %ax, %es
    movw  %ax, %ss
    movw  $0x3ff4, %sp
    ljmp  $0x9020, $0
stub_end:
fname:   .asciz "NET"
m_hello: .ascii "Loading Linux$"
m_go:    .ascii "\r\nStarting setup\r\n$"
m_bad:   .ascii "\r\ncannot read NET\r\n$"
buf:
