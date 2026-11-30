.include "test.inc"
    .section .text.start, "ax"
    .globl _start
_start:
    la s0, vectors
    la s1, vectors_end
next_vector:
    lw t0, 0(s0)
    lw t1, 4(s0)
    .macro m_test opcode, offset
        \opcode t2, t0, t1
        lw t3, \offset(s0)
        bne t2, t3, fail
    .endm
    m_test mul, 8
    m_test mulh, 12
    m_test mulhsu, 16
    m_test mulhu, 20
    m_test div, 24
    m_test divu, 28
    m_test rem, 32
    m_test remu, 36
    addi s0, s0, 40
    bne s0, s1, next_vector

    la s0, atom
    li s1, 0x80000010
    li s2, 0x7fffffe3
    .macro a_test opcode, wanted
        sw s1, 0(s0)
        \opcode t0, s2, (s0)
        bne t0, s1, fail
        lw t1, 0(s0)
        expect t1, \wanted
    .endm
    a_test amoswap.w.aqrl, 0x7fffffe3
    a_test amoadd.w,       0xfffffff3
    a_test amoxor.w,       0xfffffff3
    a_test amoor.w,        0xfffffff3
    a_test amoand.w,       0
    a_test amomin.w,       0x80000010
    a_test amomax.w,       0x7fffffe3
    a_test amominu.w,      0x7fffffe3
    a_test amomaxu.w,      0x80000010
    # Overlapping bits distinguish ADD, XOR and OR; reverse both comparison orderings.
    li s1, 0x7ffffffd
    li s2, 0x8000000f
    a_test amoswap.w,      0x8000000f
    a_test amoadd.w,       0x0000000c
    a_test amoxor.w,       0xfffffff2
    a_test amoor.w,        0xffffffff
    a_test amoand.w,       0x0000000d
    a_test amomin.w,       0x8000000f
    a_test amomax.w,       0x7ffffffd
    a_test amominu.w,      0x7ffffffd
    a_test amomaxu.w,      0x8000000f
    sw s1, 0(s0)
    lr.w.aq t0, (s0)
    bne t0, s1, fail
    sc.w.rl t0, s2, (s0)
    bnez t0, fail
    sc.w t0, s1, (s0)
    beqz t0, fail
    lw t0, 0(s0)
    bne t0, s2, fail
    lr.w t0, (s0)
    li t2, 0x5a
    sb t2, 1(s0)
local_sc:
    sc.w t0, s1, (s0)
    # An intervening local store is outside the constrained LR/SC loop.
    # Check memory in both cases; the RTL regression also checks its invalidation policy.
    lw t1, 0(s0)
    bnez t0, 1f
    bne t1, s1, fail
    j 2f
1:  expect t1, 0x80005a0f
2:
    addi s3, s0, 4
    lr.w t0, (s0)
    sc.w t0, s2, (s3)
    beqz t0, fail
    lw t0, 0(s3)
    bnez t0, fail
    j pass
    report_routines
    .section .rodata
    .balign 4
vectors:
    .include "muldiv_vectors.inc"
vectors_end:
    .section .bss
    .balign 4
atom: .space 8
