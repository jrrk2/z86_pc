/* z86_pc boot monitor entry for the VC707.
 *
 * The reset vector's far jump (patched into the BIOS image by scripts/mkrom.py) lands here, at
 * D000:0000, in real mode. The monitor's C code is 32-bit: enter protected mode with flat
 * segments, run main(), come back to real mode and continue at the BIOS's own reset entry.
 * Until main() has initialised the DDR3 nothing but the ROM window's block RAM may be touched,
 * so code, data and stack are all in it (data and stack through its writable place, link.ld).
 */
        .code16
        .section .text.start, "ax"
        .globl  _start
_start:
        jmp     1f
        .org    4
/* D000:0004, INT 13h (the option ROM, vgacon.S, puts it there and the BIOS's own in INT 66h):
 * the SD card is drive 80h. Its driver is the monitor's 32-bit C, so a call for that drive
 * goes to protected mode and back, on the monitor's stack, the caller's registers in a frame
 * on the caller's stack that int13_c() reads and writes (int13.c). */
int13_entry:
        cmpb    $0x80, %dl
        je      2f
        int     $0x66
        lret    $2
2:      pushal
        pushw   %ds
        pushw   %es
        pushw   %fs
        pushw   %gs
        xorl    %ebx, %ebx
        movw    %ss, %bx
        movl    %ebx, %edx
        shll    $16, %edx
        movw    %sp, %dx                        /* edx: the caller's SS:SP */
        shll    $4, %ebx
        movzwl  %sp, %eax
        addl    %eax, %ebx                      /* ebx: the frame */
        inb     $0x92, %al
        movb    %al, %cl                        /* cl: the A20 gate as it was */
        orb     $2, %al
        outb    %al, $0x92
        cld
        lgdtl   %cs:(gdt_desc - _start)
        movl    %cr0, %eax
        orl     $1, %eax
        movl    %eax, %cr0
        ljmpl   $0x08, $i13_pm32
1:
        cli
        cld
        lgdtl   %cs:(gdt_desc - _start)
        movl    %cr0, %eax
        orl     $1, %eax
        movl    %eax, %cr0
        ljmpl   $0x08, $pm32

        .code32
pm32:
        movw    $0x10, %ax
        movw    %ax, %ds
        movw    %ax, %es
        movw    %ax, %ss
        movw    %ax, %fs
        movw    %ax, %gs
        movl    $__stack_top, %esp
        movl    $__bss_start, %edi
        movl    $__bss_end, %ecx
        subl    %edi, %ecx
        xorl    %eax, %eax
        rep stosb
        call    main
        ljmp    $0x18, $(pm16 - _start)

i13_pm32:
        movw    $0x10, %ax
        movw    %ax, %ds
        movw    %ax, %es
        movw    %ax, %ss
        movw    %ax, %fs
        movw    %ax, %gs
        movl    $__stack_top, %esp
        pushl   %ecx
        pushl   %edx
        pushl   %ebx
        call    int13_c
        popl    %ebx
        popl    %edx
        popl    %ecx
        movl    %eax, %esi                      /* 1: answered */
        ljmp    $0x18, $(i13_pm16 - _start)

        .code16
i13_pm16:
        movw    $0x20, %ax
        movw    %ax, %ds
        movw    %ax, %es
        movw    %ax, %ss
        movw    %ax, %fs
        movw    %ax, %gs
        movl    %cr0, %eax
        andl    $0xfffffffe, %eax
        movl    %eax, %cr0
        ljmp    $0xd000, $(i13_rm - _start)
i13_rm:
        movl    %edx, %eax
        shrl    $16, %eax
        movw    %ax, %ss
        movw    %dx, %sp
        movb    %cl, %al
        outb    %al, $0x92
        movw    %si, %cx
        popw    %gs
        popw    %fs
        popw    %es
        popw    %ds
        jcxz    3f
        popal
        iret
3:      popal
        int     $0x66
        lret    $2

pm16:
        movw    $0x20, %ax                      /* 64 KiB limits back in the segment registers */
        movw    %ax, %ds
        movw    %ax, %es
        movw    %ax, %ss
        movw    %ax, %fs
        movw    %ax, %gs
        movl    %cr0, %eax
        andl    $0xfffffffe, %eax
        movl    %eax, %cr0
        ljmp    $0xd000, $(rm16 - _start)
rm16:
        xorw    %ax, %ax
        movw    %ax, %ds
        movw    %ax, %es
        movw    %ax, %ss
        movw    %ax, %fs
        movw    %ax, %gs
        xorl    %eax, %eax
        xorl    %edx, %edx
        ljmp    $BIOS_ENTRY_SEG, $BIOS_ENTRY_OFF  /* where the reset vector pointed before mkrom.py */

        .balign 8
gdt:
        .quad   0
        .quad   0x00cf9b000000ffff              /* 0x08 code, 32 bit, flat */
        .quad   0x00cf93000000ffff              /* 0x10 data, 32 bit, flat */
        .quad   0x00009b0d0000ffff              /* 0x18 code, 16 bit, base 0xD0000 */
        .quad   0x000093000000ffff              /* 0x20 data, 16 bit */
gdt_desc:
        .word   gdt_desc - gdt - 1
        .long   gdt
