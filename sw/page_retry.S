.include "test.inc"
    .equ U_CODE,   0x40000000
    .equ U_STORE,  0x40001000
    .equ U_LOAD,   0x40002000
    .equ U_TARGET, 0x40003000
    .equ VALUE,    0x12345678

    .section .text.user, "ax"
    .balign 4096
user_page:
    li t2, U_STORE
    li t3, VALUE
user_store:
    sw t3, 0(t2)
    lw t4, 0(t2)
    li t2, U_LOAD
user_load:
    lw t5, 0(t2)
    li t2, U_TARGET
    jalr ra, 0(t2)
user_ecall:
    ecall
    .balign 4096
user_target:
    li s11, 99
    ret

    .section .text.start, "ax"
    .globl _start
_start:
    la t0, machine_done
    csrw mtvec, t0
    la t0, supervisor_fault
    csrw stvec, t0
    li t0, 0xb000           # Delegate only instruction/load/store page faults.
    csrw medeleg, t0
    la t0, root_pt
    li t1, 2048
    add t1, t0, t1
    li t2, 0x200000cf       # Supervisor text and page tables, identity-mapped.
    sw t2, 0(t1)
    la t1, leaf_pt
    srli t2, t1, 2
    ori t2, t2, 1
    sw t2, 1024(t0)
    la t2, user_page
    srli t2, t2, 2
    ori t2, t2, 0x1b        # U,R,X,V; hardware sets A on the first fetch.
    sw t2, 0(t1)
    la t2, frame_a
    srli t2, t2, 2
    ori t2, t2, 0x53        # U,R,V,A; first user store must fault.
    sw t2, 4(t1)
    la t2, frame_b
    li t3, 0x65
    sw t3, 0(t2)
    srli t0, t0, 12
    li t1, 0x80000000
    or t0, t0, t1
    csrw satp, t0
    sfence.vma
    li s10, 0               # Number of repairs by the supervisor.
    li s11, 0
    li t0, U_CODE
    la s9, user_page
    sub s9, t0, s9          # VA minus linked address for labels in the user page.
    csrw mepc, t0
    csrw mstatus, zero
    mret

supervisor_fault:
    csrr a0, sstatus
    andi a0, a0, 0x100      # SPP must say U.
    bnez a0, supervisor_fail
    csrr a0, scause
    csrr a1, sepc
    csrr a2, stval
    la a3, leaf_pt
    beqz s10, fix_store
    li a4, 1
    beq s10, a4, fix_load
    li a4, 2
    bne s10, a4, supervisor_fail
    li a4, 12
    bne a0, a4, supervisor_fail
    li a4, U_TARGET
    bne a1, a4, supervisor_fail
    bne a2, a4, supervisor_fail
    la a4, user_target
    srli a4, a4, 2
    ori a4, a4, 0x1b
    sw a4, 12(a3)
    j retry
fix_load:
    li a4, 13
    bne a0, a4, supervisor_fail
    la a4, user_load
    add a4, a4, s9
    bne a1, a4, supervisor_fail
    li a4, U_LOAD
    bne a2, a4, supervisor_fail
    la a4, frame_b
    srli a4, a4, 2
    ori a4, a4, 0x13
    sw a4, 8(a3)
    j retry
fix_store:
    li a4, 15
    bne a0, a4, supervisor_fail
    la a4, user_store
    add a4, a4, s9
    bne a1, a4, supervisor_fail
    li a4, U_STORE
    bne a2, a4, supervisor_fail
    lw a4, 4(a3)
    ori a4, a4, 4           # Add W; hardware sets D when the store retries.
    sw a4, 4(a3)
retry:
    sfence.vma a2, zero
    addi s10, s10, 1
    sret                   # Leave sepc at the faulting instruction.
supervisor_fail:
    ecall                  # S ECALL reaches M, where the serial port is accessible.

machine_done:
    csrr t0, mcause
    expect t0, 8
    csrr t0, mepc
    la t1, user_ecall
    add t1, t1, s9
    bne t0, t1, fail
    expect s10, 3
    expect s11, 99
    expect t4, VALUE
    expect t5, 0x65
    la t0, frame_a
    lw t1, 0(t0)
    expect t1, VALUE
    la t0, leaf_pt
    lw t1, 4(t0)
    andi t1, t1, 0xff
    expect t1, 0xd7
    j pass
    report_routines

    .section .bss
    .balign 4096
root_pt: .space 4096
leaf_pt: .space 4096
frame_a: .space 4096
frame_b: .space 4096
