    .include "test.inc"
    .section .text.start, "ax"
    .globl _start
_start:
    la t0, fail
    csrw mtvec, t0
    li s0, 0x8000000100000001
    srli t1, s0, 32
    expect t1, 0x80000001
    srai t1, s0, 63
    expect t1, -1
    li s1, 40
    sll t1, s0, s1
    expect t1, 0x10000000000
    addiw t1, s0, -2
    expect t1, -1
    li s2, 0x7fffffff
    addw t1, s0, s2
    expect t1, -2147483648
    subw t1, zero, s0
    expect t1, -1
    slliw t1, s0, 31
    expect t1, -2147483648
    srlw t2, t1, s1
    expect t2, 0x800000
    sraw t2, t1, s1
    expect t2, -8388608

    li s1, -3
    li s2, 0x100000002
    mul t1, s1, s2
    expect t1, -12884901894
    mulh t1, s1, s2
    expect t1, -1
    mulhu t1, s1, s2
    expect t1, 0x100000001
    mulhsu t1, s1, s1
    expect t1, -3
    li s0, -0x100000005
    li s1, 3
    div t1, s0, s1
    expect t1, -1431655767
    rem t1, s0, s1
    expect t1, 0
    li s0, -1
    divu t1, s0, s1
    expect t1, 0x5555555555555555
    remu t1, s0, s1
    expect t1, 0
    li s0, 0x8000000000000000
    li s1, -1
    div t1, s0, s1
    bne t1, s0, fail
    rem t1, s0, s1
    bnez t1, fail
    divu t1, s0, zero
    expect t1, -1
    rem t1, s0, zero
    bne t1, s0, fail
    li s0, 0x1234567880000001
    li s1, 2
    mulw t1, s0, s1
    expect t1, 2
    divw t1, s0, s1
    expect t1, -1073741823
    remw t1, s0, s1
    expect t1, -1
    divuw t1, s0, s1
    expect t1, 0x40000000
    remuw t1, s0, zero
    expect t1, -2147483647

    la s0, cell
    li s1, 0x89abcdef01234567
    sd s1, 0(s0)
    ld t1, 0(s0)
    bne t1, s1, fail
    lw t1, 4(s0)
    expect t1, 0xffffffff89abcdef
    lwu t1, 4(s0)
    expect t1, 0x89abcdef
    addi s2, s0, 4
    li s1, 1
    amoadd.w.aqrl t1, s1, (s2)
    expect t1, 0xffffffff89abcdef
    ld t1, 0(s0)
    expect t1, 0x89abcdf001234567
    lr.w t1, (s2)
    expect t1, 0xffffffff89abcdf0
    sc.w t1, s1, (s2)
    bnez t1, fail
    ld t1, 0(s0)
    expect t1, 0x101234567
    li s1, -2
    amoswap.d t1, s1, (s0)
    expect t1, 0x101234567
    li s1, 0x100000000
    amomin.d t1, s1, (s0)
    expect t1, -2
    amomaxu.d t1, s1, (s0)
    expect t1, -2
    amominu.d t1, s1, (s0)
    expect t1, -2
    lr.d.aq t1, (s0)
    bne t1, s1, fail
    li t2, 0x23456789abcdef01
    sc.d.rl t1, t2, (s0)
    bnez t1, fail
    sc.d t1, zero, (s0)
    beqz t1, fail
    ld t1, 0(s0)
    bne t1, t2, fail
    csrr t0, misa
    srli t0, t0, 62
    expect t0, 2
    csrr t0, mstatus
    srli t0, t0, 32
    andi t0, t0, 15
    expect t0, 10                     # Read-only SXL and UXL both select RV64.
    la t0, machine_irq
    csrw mtvec, t0
    li s1, 0x02000000
    li t0, 1
    sw t0, 0(s1)
    li t0, 8
    csrw mie, t0
    csrs mstatus, t0
after_msip:
    la t0, finish_supervisor
    csrw mtvec, t0
    la t0, user_ecall
    csrw mepc, t0
    la t0, from_user
    csrw stvec, t0
    li t0, 0x100
    csrw medeleg, t0
    li t0, 2
    csrw mideleg, t0
    csrw mie, t0
    csrw mstatus, zero
    mret
user_ecall:
    ecall
    j fail
machine_irq:
    csrr t0, mcause
    expect t0, 0x8000000000000003
    csrr t0, mepc
    la t1, after_msip
    bne t0, t1, fail
    sw zero, 0(s1)
    mret
from_user:
    csrr t0, scause
    expect t0, 8
    csrr t0, sepc
    la t1, user_ecall
    bne t0, t1, fail
    csrr t0, sstatus
    andi t0, t0, 0x100
    bnez t0, fail                     # SPP records that ECALL came from U.
    la t0, supervisor_irq
    csrw stvec, t0
    csrsi sip, 2
    csrsi sstatus, 2
after_ssip:
    ecall
    j fail
supervisor_irq:
    csrr t0, scause
    expect t0, 0x8000000000000001
    csrr t0, sepc
    la t1, after_ssip
    bne t0, t1, fail
    csrci sip, 2
    sret
finish_supervisor:
    csrr t0, mcause
    expect t0, 9
    j pass
    report_routines
    .section .data
    .balign 8
cell: .dword 0
