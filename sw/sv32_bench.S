.include "test.inc"
    .section .text.start, "ax"
    .globl _start
_start:
    la t0, machine_return
    csrw mtvec, t0
    la t0, root_pt
    li t1, 2048
    add t1, t1, t0
    li t2, 0x2000004b         # Executable 4 MiB identity leaf at 0x80000000; A=1
    sw t2, 0(t1)
    la t1, leaf_pt
    srli t2, t1, 2
    ori t2, t2, 1
    sw t2, 1024(t0)           # data VA 0x40000000
    la t3, frames
    li t4, 4096
    li t5, 0
1:  srli t2, t3, 2
    ori t2, t2, 0xc7
    sw t2, 0(t1)
    sw t5, 0(t3)              # Physical page i contains the value i
    addi t1, t1, 4
    add t3, t3, t4
    addi t5, t5, 1
    li t2, 16
    bne t5, t2, 1b
    srli t0, t0, 12
    li t1, 0x80000000
    or t0, t0, t1
    csrw satp, t0
    sfence.vma
    li t0, 0x800
    csrw mstatus, t0
    la t0, window_start
    csrw mepc, t0
    .if PAGE_MASK == 0
    li s0, 0x40001000          # Repeating page 1 gives a nonzero checksum.
    .else
    li s0, 0x40000000
    .endif
    li s1, 0
    li s2, 16
    li s3, 0
    li s4, PAGE_MASK
    mret

    # Exactly 8 instructions per iteration, then one ECALL fetch in S mode.
window_start:
    slli t0, s1, 12
    add t0, s0, t0
    lw t1, 0(t0)
    add s3, s3, t1
    addi s1, s1, 1
    and s1, s1, s4
    addi s2, s2, -1
    bnez s2, window_start
window_end:
    ecall
machine_return:
    csrr t0, mcause
    expect t0, 9
    csrr t0, mepc
    la t1, window_end
    bne t0, t1, fail
    .if PAGE_MASK == 15
    expect s3, 120
    .elseif PAGE_MASK == 1
    expect s3, 8
    .else
    expect s3, 16
    .endif
    j pass
    report_routines
    .section .bss
    .balign 4096
root_pt: .space 4096
leaf_pt: .space 4096
frames:  .space 65536
