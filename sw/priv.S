.include "test.inc"
    .section .text.start, "ax"
    .globl _start
_start:
    la t0, m_vectors
    ori t0, t0, 1
    csrw mtvec, t0
    la t0, s_vectors
    ori t0, t0, 1
    csrw stvec, t0
    csrw mscratch, zero
    csrrwi t0, mscratch, 5
    expect t0, 0
    csrrsi t0, mscratch, 10
    expect t0, 5
    csrrci t0, mscratch, 3
    expect t0, 15
    csrr t0, mscratch
    expect t0, 12
    li s4, 3                 # Expected previous privilege for synchronous traps
    li s3, 0                 # Synchronous handler visits
    li s2, 0                 # Interrupt handler visits
    .macro sync cause, value
        li s8, \cause
        li s6, \value
        la s7, 1f
    .endm
    sync 2, 0x7b
1:  .word 0x0000007b          # Unimplemented, unambiguously 32-bit custom opcode
    sync 11, 0
1:  ecall
    li s8, 3
    la s7, 1f
    mv s6, s7
1:  ebreak
    .ifndef ARCH_REFERENCE
    # Board-specific MMIO holes and aligned-only LSU fault priority.
    sync 4, 1
1:  lw t0, 1(zero)
    sync 6, 2
1:  sw t0, 2(zero)
    sync 5, 0
1:  lw t0, 0(zero)
    sync 7, 0
1:  sw t0, 0(zero)
    sync 6, 2
    li s5, 2
1:  amoadd.w t0, t2, (s5)
    sync 4, 2
1:  lr.w t0, (s5)
    sync 6, 2
1:  sc.w t0, t2, (s5)
    li s8, 1                 # Fetch from an unmapped physical address.
    li s7, 0x90000000
    mv s6, s7
    jalr ra, 0(s7)           # The handler returns to the link address.
    .endif
    sync 0, 2
1:  jalr zero, 2(zero)
    sync 2, 0xc0001073
1:  csrw cycle, zero
    .ifdef ARCH_REFERENCE
    expect s3, 5
    .else
    expect s3, 13
    .endif

    # MSIP remains pending with MIE clear, then enters vectored slot 3.
    li t0, 8
    csrw mie, t0
    li t1, 0x02000000
    li t2, 1
    sw t2, 0(t1)
    csrr t2, mip
    andi t2, t2, 8
    beqz t2, fail
    la s7, after_msip
    csrs mstatus, t0
after_msip:
    expect s2, 1

    # A real CLINT compare wakes WFI and enters vectored slot 7.
    csrw mie, zero
    li t1, 0x0200bff8
    lw t2, 0(t1)
    addi t2, t2, 500
    li t1, 0x02004000
    li t0, -1
    sw t0, 4(t1)
    sw t2, 0(t1)
    sw zero, 4(t1)
    la s7, after_timer
    li t0, 0x80
    csrw mie, t0
    wfi
after_timer:
    expect s2, 2
    # Hold UART source 10 pending below the M-context threshold, then release it.
    li t0, 0x0c000028
    li t1, 1
    sw t1, 0(t0)
    li t0, 0x0c200000
    sw t1, 0(t0)
    li t0, 0x0c002000
    li t1, 1024
    sw t1, 0(t0)
    li t1, 0x800
    csrw mie, t1
    li t0, 0x10000000
    li t1, 2
    sb t1, 1(t0)
    li t0, 0x0c001000
    lw t1, 0(t0)
    andi t1, t1, 1024
    beqz t1, fail
    li t0, 0x0c200000
    la s7, after_meip
    sw zero, 0(t0)
after_meip:
    expect s2, 3
    csrw mie, zero
    li t0, 0x0c002000
    sw zero, 0(t0)
    li t1, 1024
    sw t1, 128(t0)

    li t0, 0x104             # Delegate illegal instruction and U ECALL to S
    csrw medeleg, t0
    li t0, 0x222
    csrw mideleg, t0
    li t0, 7
    csrw mcounteren, t0
    csrw scounteren, t0
    li t0, 0x800
    csrw mstatus, t0
    la t0, supervisor
    csrw mepc, t0
    mret
supervisor:
    li s4, 1
    li t0, 2
    csrw sie, t0
    csrs sip, t0
    la s7, after_ssip
    csrs sstatus, t0
after_ssip:
    expect s2, 4
    li t0, 0x200
    csrw sie, t0
    li t0, 0x10000000
    li t1, 2
    la s7, after_seip
    sb t1, 1(t0)
after_seip:
    expect s2, 5
    li t0, 0x20
    la s7, after_stip
    csrw sie, t0
after_stip:
    expect s2, 6
    sync 2, 0x300022f3
1:  csrr t0, mstatus
    la t0, user
    csrw sepc, t0
    li t0, 0x100
    csrc sstatus, t0
    sret
user:
    li s4, 0
    rdcycle t0
    rdtime t1
    rdinstret t2
    sync 2, 0x10200073
1:  sret
    sync 2, 0x12000073
1:  sfence.vma
    sync 8, 0
1:  ecall
s_finish:
    li s4, 1
    sync 9, 0
1:  ecall
    j fail

    .balign 128
m_vectors:
    j m_sync
    j fail
    j fail
    j m_soft
    j fail
    j fail
    j fail
    j m_timer
    j fail
    j fail
    j fail
    j m_ext
m_sync:
    csrr t0, mcause
    bne t0, s8, fail
    csrr t0, mtval
    li t1, 3
    bne s8, t1, 3f
    beqz t0, 4f              # Breakpoint tval may be zero or the address of EBREAK.
3:
    bne t0, s6, fail
4:
    csrr t0, mepc
    bne t0, s7, fail
    csrr t1, mstatus
    srli t1, t1, 11
    andi t1, t1, 3
    bne t1, s4, fail
    addi s3, s3, 1
    li t1, 9
    beq s8, t1, finish
    addi t0, t0, 4
    .ifndef ARCH_REFERENCE
    li t1, 1
    bne s8, t1, 5f
    mv t0, ra
5:
    .endif
    csrw mepc, t0
    mret
finish:
    .ifdef ARCH_REFERENCE
    expect s3, 10
    .else
    expect s3, 18
    .endif
    j pass
m_soft:
    csrr t0, mcause
    expect t0, 0x80000003
    li t0, 0x02000000
    sw zero, 0(t0)
    j m_irq_return
m_timer:
    csrr t0, mcause
    expect t0, 0x80000007
    li t0, 0x02004000
    li t1, -1
    sw t1, 4(t0)
    li t1, 0x20              # M-mode timer service forwards a tick to S via STIP
    csrs mip, t1
    j m_irq_return
m_ext:
    csrr t0, mcause
    expect t0, 0x8000000b
    li t0, 0x0c200004
    lw t1, 0(t0)
    expect t1, 10
    li t2, 0x10000000
    sb zero, 1(t2)
    sw t1, 0(t0)
m_irq_return:
    csrr t0, mepc
    bne t0, s7, fail
    csrr t0, mstatus
    andi t0, t0, 0x88
    expect t0, 0x80          # MPIE saved, MIE cleared
    addi s2, s2, 1
    mret

    .balign 128
s_vectors:
    j s_sync
    j s_soft
    .rept 3
    j fail
    .endr
    j s_timer
    .rept 3
    j fail
    .endr
    j s_ext
s_timer:
    csrr t0, scause
    expect t0, 0x80000005
    li t0, 0x20
    csrc sie, t0
    j s_irq_return
s_ext:
    csrr t0, scause
    expect t0, 0x80000009
    li t0, 0x0c201004
    lw t1, 0(t0)
    expect t1, 10
    li t2, 0x10000000
    sb zero, 1(t2)
    sw t1, 0(t0)
    j s_irq_return
s_soft:
    csrr t0, scause
    expect t0, 0x80000001
    li t0, 2
    csrc sip, t0
s_irq_return:
    csrr t0, sepc
    bne t0, s7, fail
    csrr t0, sstatus
    andi t0, t0, 0x122
    expect t0, 0x120
    addi s2, s2, 1
    sret
s_sync:
    csrr t0, scause
    bne t0, s8, fail
    csrr t0, stval
    bne t0, s6, fail
    csrr t0, sepc
    bne t0, s7, fail
    csrr t1, sstatus
    srli t1, t1, 8
    andi t1, t1, 1
    bne t1, s4, fail
    addi s3, s3, 1
    li t1, 8
    bne s8, t1, 2f
    li t1, 0x100
    csrs sstatus, t1
    la t0, s_finish
    csrw sepc, t0
    sret
2:  addi t0, t0, 4
    csrw sepc, t0
    sret
    report_routines
