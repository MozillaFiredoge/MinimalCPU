.include "test.inc"
    .equ LARGE, 0x40000000
    .equ SMALL, 0x40800000
    .equ PBASE, 0x80400000

    .macro status bits
        li t0, \bits
        csrw mstatus, t0
    .endm
    .macro seed addr, value
        li t0, \addr
        li t1, \value
        sw t1, 0(t0)
    .endm
    .macro check_load label, addr, value
        li a0, \addr
\label:
        lw t0, 0(a0)
        li t1, \value
        bne t0, t1, bad
    .endm
    .macro denied label, opcode, cause
        la s7, \label
        li s8, \cause
\label:
        \opcode t2, 0(a0)
        j bad                # The trap handler resumes after this jump.
    .endm

    .section .text.start, "ax"
    .globl _start
_start:
    la t0, handler
    csrw mtvec, t0
    li s7, 0
    la s0, root_pt
    la s1, leaf_pt
    la s2, frame_x
    la s3, frame_rw
    li t0, 0x20100007        # Supervisor RW 4 MiB mapping at PA 0x80400000, A=D=0
    sw t0, 1024(s0)
    li t0, 0x202000c7        # Adjacent 4 MiB mapping at PA 0x80800000
    sw t0, 1028(s0)
    srli t0, s1, 2
    ori t0, t0, 1
    sw t0, 1032(s0)
    srli t0, s2, 2
    ori t0, t0, 0x19         # 4 KiB, user execute-only
    sw t0, 0(s1)
    srli t0, s3, 2
    ori t0, t0, 0x17         # Next 4 KiB page, user RW
    sw t0, 4(s1)
    seed PBASE, 0x11
    seed PBASE+0x123034, 0x22
    seed PBASE+0x3ffffc, 0x33
    seed PBASE+0x400000, 0x44
    seed PBASE+0x1000, 0x55
    li t0, 0x61
    sw t0, 0(s2)
    li t0, 0x62
    sw t0, 4(s2)
    li t0, 0x63
    sw t0, 0(s3)
    srli t0, s0, 12
    li t1, 0x80000000
    or t0, t0, t1
    csrw satp, t0
    sfence.vma

    # Fetch in M. The following marked data accesses translate at the selected privilege.
    status 0x20800
    check_load mega_fill, LARGE, 0x11
    check_load mega_middle, LARGE+0x123034, 0x22
    check_load mega_end, LARGE+0x3ffffc, 0x33
    li s5, 0x70
mega_set_d:
    sw s5, 0(a0)
    li a0, LARGE
mega_dirty_hit:
    sw s5, 0(a0)
    check_load mega_next, LARGE+0x400000, 0x44

    status 0xe0800            # Effective S, SUM and MXR set
    check_load x_fill, SMALL, 0x61
    check_load x_hit, SMALL+4, 0x62
    status 0xa0800            # Clear SUM while the U/X entry is warm
    denied no_sum, lw, 13
    status 0x60800            # Clear MXR instead
    denied no_mxr, lw, 13
    status 0xa0000            # Effective U; MXR does not grant write permission
    denied no_write, sw, 15

    status 0x20000            # Effective U, RW leaf initially clean
    check_load rw_fill, SMALL+0x1000, 0x63
    li s6, 0x77
failed_sc:
    sc.w t0, s6, (a0)
    beqz t0, bad
warm_lr:
    lr.w t0, (a0)
    li t1, 0x63
    bne t0, t1, bad
set_d_sc:
    sc.w t0, s6, (a0)
    bnez t0, bad
    check_load rw_hit, SMALL+0x1000, 0x77
    status 0xe0800
    check_load x_after_refill, SMALL, 0x61

    csrw mstatus, zero
    srli t0, s3, 2
    ori t0, t0, 0xc7          # Replace the warm U/X mapping by a supervisor RW leaf
    sw t0, 0(s1)
    li a0, SMALL
    sfence.vma a0, zero
    status 0x20800
    check_load remap_4k, SMALL, 0x77
    status 0x20000
    denied user_to_s, lw, 13

    csrw mstatus, zero
    li t0, 0x201000c7         # Same VA range now maps one 4 MiB page
    sw t0, 1032(s0)
    sfence.vma
    status 0x20800
    check_load remap_4m, SMALL, 0x70
    check_load remap_offset, SMALL+0x1000, 0x55

    # Warm RW mapping: a genuine S-mode instruction fetch must still fault on X=0.
    li a0, SMALL
    mv s7, a0
    li s8, 12
    csrw mepc, a0
    status 0x800
nx_jump:
    mret

handler:
    csrr t0, mcause
    bne t0, s8, bad
    csrr t0, mtval
    bne t0, a0, bad
    csrr t0, mepc
    bne t0, s7, bad
    li t1, 12
    beq s8, t1, passed_nx
    addi t0, t0, 8
    csrw mepc, t0
    li s7, 0
    status 0x1800
    mret
passed_nx:
    csrw mstatus, zero
    j pass
bad:
    csrw mstatus, zero
    j fail
    report_routines

    .section .bss
    .balign 4096
root_pt:  .space 4096
leaf_pt:  .space 4096
frame_x:  .space 4096
frame_rw: .space 4096
