    .option norvc
    .section .text.start, "ax"
    .globl _start
_start:
    csrr a0, mhartid
    li a1, DTB_ADDR
    la a2, dynamic_info
    li t0, FW_ADDR
    jr t0

    # OpenSBI FW_DYNAMIC v2 handoff, each field is an unsigned long.
    .balign 8
dynamic_info:
    .if XLEN == 64
    .dword 0x4942534f, 2, KERNEL_ADDR, 1, 0, 0
    .else
    .word  0x4942534f, 2, KERNEL_ADDR, 1, 0, 0
    .endif
