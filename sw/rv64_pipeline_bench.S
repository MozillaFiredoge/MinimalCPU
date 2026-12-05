    .include "test.inc"
    .section .text.start, "ax"
    .globl _start
_start:
    la t0, fail
    csrw mtvec, t0
    la t0, root
    li t1, 0xc7                       # S-mode UART and finisher
    sd t1, 0(t0)
    li t1, (0x80000000 >> 2) | 0xcf   # Identity-map RAM with one Sv39 1 GiB leaf.
    sd t1, 16(t0)
    srli t0, t0, 12
    li t1, 8 << 60
    or t0, t0, t1
    csrw satp, t0
    sfence.vma
    li t0, 0x800
    csrw mstatus, t0
    la t0, supervisor
    csrw mepc, t0
    mret
supervisor:
    li s0, 0
alu_start:
    nop
    .rept 128
    addi s0, s0, 1
    .endr
    .set alu_last, . - 4
    expect s0, 128

    li t0, 64
    li s0, 0
branch_start:
    nop
branch_loop:
    andi t1, t0, 1
    beqz t1, even
    addi s0, s0, 1
even:
    addi t0, t0, -1
branch_last:
    bnez t0, branch_loop
    expect s0, 32

    la s1, sample
    li s0, 0
load_use_start:
    nop
    .rept 64
    ld t1, 0(s1)
    add s0, s0, t1
    .endr
    .set load_use_last, . - 4
    expect s0, 448
    j pass
    report_routines
    .section .data
    .balign 8
sample: .dword 7
    .section .bss
    .balign 4096
root: .skip 4096
