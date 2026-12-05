    .include "test.inc"
    .equ BASE, 0x40000000
    .macro map slot, frame, flags
        la t0, \frame
        srli t0, t0, 2
        ori t0, t0, \flags
        la t1, \slot
        sd t0, 0(t1)
    .endm
    .macro make_satp reg, root
        la \reg, \root
        srli \reg, \reg, 12
        li t0, 8 << 60
        or \reg, \reg, t0
    .endm
    .section .text.start, "ax"
    .globl _start
_start:
    la t0, fail
    csrw mtvec, t0
    li s1, 1
    .balign 8
    nop
    bnez s1, kept
wrong_store:
    sd zero, 0(zero)                # Fetch is harmless. Executing this store is not.
    ebreak
kept:
    la t0, rewritten
    li t1, 0x00200993                # addi s3, zero, 2
    sw t1, 0(t0)
code_fence:
    fence.i
rewritten:
    addi s3, zero, 1
    expect s3, 2

    map root_a+8, mid_a, 1
    map mid_a, leaf_a, 1
    map leaf_a, edge_page, 0x4b
    # leaf_a[1] deliberately remains invalid.
    map leaf_a+16, switch_old, 0x4b
    map leaf_a+32, mul_page, 0x4b
    map leaf_a+40, data_page, 0x43   # Readable, non-executable.
    map leaf_a+48, fault_page, 0x4b
    map leaf_a+56, data_page, 0x43
    map root_b+8, mid_b, 1
    map mid_b, leaf_b, 1
    map leaf_b+16, switch_new, 0x4b
    la t0, root_b
    li t1, (0x80000000 >> 2) | 0xc7
    sd t1, 16(t0)                    # S can edit the leaf through its physical identity alias.
    make_satp s0, root_b
    la s4, switch_final
    srli s4, s4, 2
    ori s4, s4, 0x4b
    la s5, leaf_b+16
    li s6, BASE+0x2000
    li s7, 0                         # Expected trap sequence index
    li s3, 0
    la t0, trap
    csrw mtvec, t0
    make_satp s2, root_a
    csrw satp, s2
    sfence.vma
    li t0, BASE+4092
    csrw mepc, t0
    li t0, 0x800
    csrw mstatus, t0
    mret

trap:
    csrr t0, mcause
    li t1, 1
    beq t0, t1, fetch_access_fault
    li t1, 13
    beq t0, t1, older_load_fault
    li t1, 12
    bne t0, t1, finished
    csrr t0, mepc
    csrr t1, mtval
    bne t0, t1, fail
    beqz s7, first_fault
    expect s7, 2
    expect t0, BASE+0x5000
    expect a4, 42                    # The older MUL retired before the queued fetch fault.
    li t0, BASE+0x6000
    j resume
first_fault:
    expect t0, BASE+4096
    expect s3, 1                     # Taken branch already reached its correct target.
    la t0, leaf_a+8
    li t1, (0x180000000 >> 2) | 0x0b # A starts clear. The physical fetch returns a bus error.
    sd t1, 0(t0)
    sfence.vma
    li s1, 1
    li t0, BASE+4092
    j resume
fetch_access_fault:
    expect s7, 1
    expect s3, 2
    csrr t0, mepc
    expect t0, BASE+4096
    csrr t0, mtval
    expect t0, BASE+4096
    li t0, BASE+0x4000
    j resume
older_load_fault:
    expect s7, 3
    expect a4, 42
    csrr t0, mepc
    expect t0, BASE+0x6ffc
    csrr t0, mtval
    expect t0, 0x4000000000
    mv t0, s6
resume:
    addi s7, s7, 1
    csrw mepc, t0
    mret
finished:
    expect t0, 9
    expect s7, 4
    expect s3, 14
    j pass
    report_routines

    .section .text
    .balign 4096
edge_page:
    addi s3, s3, 1
    li s1, 0
    j edge_branch
    .space 4092 - (. - edge_page)
edge_branch:
    bnez s1, edge_page               # First taken, then falls through to a real page fault.

    .balign 4096
mul_page:
    li a0, BASE+0x5000
    ld t0, 0(a0)                     # Warm the no-execute entry in the shared TLB.
    li t1, 7
    li t2, 6
    j mul_last
    .space 4092 - (. - mul_page)
mul_last:
    mul a4, t1, t2

    .balign 4096
fault_page:
    li a0, BASE+0x7000
    ld t0, 0(a0)                     # Fall-through fetch will fail X permission immediately.
    li a0, 0x4000000000              # Noncanonical data VA for the older instruction.
    j fault_last
    .space 4092 - (. - fault_page)
fault_last:
    ld a4, 0(a0)

    .balign 4096
switch_old:
    csrw satp, s0                    # This hart flushes its TLB on a satp write.
    ebreak                           # Old mapping of the next instruction.
    .balign 4096
switch_new:
    ebreak
    addi s3, s3, 4
    sd s4, 0(s5)
remap_fence:
    sfence.vma s6, zero
    ebreak                           # Old mapping of the post-fence instruction.
    .balign 4096
switch_final:
    .rept 4
    ebreak
    .endr
remapped:
    addi s3, s3, 8
    ecall
    .section .bss
    .balign 4096
data_page: .skip 4096
root_a:    .skip 4096
mid_a:     .skip 4096
leaf_a:    .skip 4096
root_b:    .skip 4096
mid_b:     .skip 4096
leaf_b:    .skip 4096
