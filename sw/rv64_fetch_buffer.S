    .include "test.inc"
    .equ ALIAS_DELTA, 0x40000000
    .section .text.start, "ax"
    .globl _start
_start:
    la t0, fail
    csrw mtvec, t0
    la t0, patched
    li t1, 0x00200493                # addi s1,zero,2
    .balign 8
    nop
    sw t1, 0(t0)                    # Lookahead fetches the fence and its stale upper word.
code_fence:
    fence.i
patched:
    addi s1, zero, 1
    expect s1, 2

    la t0, root
    li t1, (0x80000000 >> 2) | 0x0b # S RX alias, A clear, D clear
    sd t1, 8(t0)
    ori t1, t1, 0x40                # S RX identity mapping, A already set
    sd t1, 16(t0)
    srli s0, t0, 12
    li t0, 8 << 60
    or s0, s0, t0
    .balign 8
write_satp:
    csrw satp, s0                   # Executing in M: same physical beat before and after.
after_satp:
    addi s1, s1, 1
fence_mapping:
    sfence.vma
after_sfence:
    addi s1, s1, 1

    la t0, trap
    csrw mtvec, t0
    li t1, ALIAS_DELTA
    la s2, alias_after
    sub s2, s2, t1
    la s3, user_denied
    sub s3, s3, t1
    csrw sepc, s3
    la t0, alias_jump
    csrw mepc, t0
    li t0, 0x800                    # MPP=S, SPP=U
    csrw mstatus, t0
    mret

    .balign 8
alias_jump:
    jr s2                           # Cold Sv39 alias of the next word in the same physical beat.
alias_after:
    addi s1, s1, 1
drop_to_user:
    sret                            # Upper word is resident, but U lacks execute permission.
user_denied:
    j fail

trap:
    csrr t0, mcause
    expect t0, 12
    csrr t0, mepc
    bne t0, s3, fail
    csrr t0, mtval
    bne t0, s3, fail
    expect s1, 5
    j pass
    report_routines
    .section .bss
    .balign 4096
root: .skip 4096
