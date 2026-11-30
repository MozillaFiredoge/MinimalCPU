.include "test.inc"
    .macro set_status bits
        li t0, \bits
        csrw mstatus, t0
    .endm
    .macro install_root reg
        srli t0, \reg, 12
        li t1, 0x80000000
        or t0, t0, t1
        csrw satp, t0
        sfence.vma
    .endm
    # Set up a synchronous exception that returns to label 2 in M mode.
    .macro memory_trap cause, status
        li s4, 3
        li s8, \cause
        mv s6, a0
        la s7, 1f
        la s9, 2f
        set_status \status
    .endm
    .section .text.start, "ax"
    .globl _start
_start:
    la t0, trap_handler
    csrw mtvec, t0
    la s0, root_a
    la s1, leaf_a
    la s2, frame_a
    la s3, frame_b
    li s10, 0
    srli t0, s1, 2
    ori t0, t0, 1
    sw t0, 1024(s0)
    srli t0, s2, 2
    ori t1, t0, 7             # S RW, A=D=0
    sw t1, 0(s1)
    ori t1, t0, 0xc7          # VA alias of same physical word
    sw t1, 4(s1)
    ori t1, t0, 0x19          # U execute-only
    sw t1, 8(s1)
    ori t1, t0, 3             # S read-only, A=D=0
    sw t1, 12(s1)
    ori t1, t0, 5             # Invalid W without R
    sw t1, 16(s1)
    li t1, 0x600000c7         # PA 0x1_80000000, low 32 bits alias valid RAM
    sw t1, 20(s1)
    la t0, user_code
    srli t0, t0, 2
    ori t0, t0, 0x1b          # U RX, A=0
    sw t0, 24(s1)
    li t1, 0x60000001         # Inaccessible physical child page table
    sw t1, 1028(s0)
    li t1, 0x200004c7         # Misaligned superpage PPN
    sw t1, 1032(s0)
    srli t1, s1, 2
    ori t1, t1, 0x11          # Reserved U bit on a non-leaf
    sw t1, 1036(s0)
    srli t1, s1, 2
    ori t1, t1, 1
    sw t1, 28(s1)             # Non-leaf at the final level
    li t0, 0x25
    sw t0, 0(s2)
    li t0, 0x72
    sw t0, 0(s3)
    install_root s0

    li a0, 0x40000000
    set_status 0x20800        # MPRV, MPP=S
    lw t1, 0(a0)
    expect t1, 0x25
    set_status 0
    lw t0, 0(s1)
    andi t0, t0, 255
    expect t0, 0x47
    set_status 0x20800
    li t2, 0x31
    sw t2, 0(a0)
    set_status 0
    lw t0, 0(s1)
    andi t0, t0, 255
    expect t0, 0xc7
    lw t0, 0(s2)
    expect t0, 0x31

    set_status 0x20800
    li a1, 0x40001000
    lr.w t1, (a0)
    addi t1, t1, 1
alias_sc:
    sc.w t2, t1, (a1)         # Same physical word via different virtual addresses
    # The ISA permits this SC to fail. Test forward progress on the original VA as well.
    beqz t2, 3f
    lr.w t1, (a0)
    addi t1, t1, 1
    sc.w t2, t1, (a0)
    bnez t2, fail_physical
3:  li t2, 0x10
    amoadd.w t1, t2, (a1)
    expect t1, 0x32
    set_status 0
    lw t0, 0(s2)
    expect t0, 0x42

    # A failed SC with valid write permission must not create a dirty writeback in this core.
    srli t0, s2, 2
    ori t0, t0, 0x47
    sw t0, 4(s1)
    sfence.vma
    set_status 0x20800
    sc.w t1, zero, (a1)
    beqz t1, fail_physical
    set_status 0
    lw t0, 4(s1)
    andi t0, t0, 128
    bnez t0, fail

    li a0, 0x40002000
    memory_trap 13, 0xa0800  # MXR but SUM clear
1:  lw t1, 0(a0)
    j fail_physical
2:  memory_trap 13, 0x60800  # SUM but MXR clear
1:  lw t1, 0(a0)
    j fail_physical
2:  set_status 0xe0800        # SUM and MXR
    lw t1, 0(a0)
    expect t1, 0x42
    set_status 0xa0000        # Effective U, MXR
    lw t1, 0(a0)
    expect t1, 0x42
    memory_trap 15, 0xa0000
1:  sw zero, 0(a0)
    j fail_physical
2:  li a0, 0x40000000
    memory_trap 13, 0x20000  # U reading S page
1:  lw t1, 0(a0)
    j fail_physical
2:  li a0, 0x40003000
    memory_trap 15, 0x20800  # AMO requires write permission before changing the PTE or data
1:  amoswap.w t1, zero, (a0)
    j fail_physical
2:  lw t0, 12(s1)
    andi t0, t0, 0xbf        # The ISA permits a speculative A; D must remain clear
    expect t0, 3
    li a0, 0x40004000
    memory_trap 13, 0x20800
1:  lw t1, 0(a0)
    j fail_physical
2:
    .ifndef ARCH_REFERENCE
    # This platform returns a physical bus error for unimplemented 34-bit addresses.
    li a0, 0x40005000
    memory_trap 5, 0x20800
1:  lw t1, 0(a0)
    j fail_physical
2:  li a0, 0x40400000
    memory_trap 5, 0x20800
1:  lw t1, 0(a0)
    j fail_physical
2:
    .endif
    li a0, 0x40800000
    memory_trap 13, 0x20800
1:  lw t1, 0(a0)
    j fail_physical
2:  li a0, 0x40c00000
    memory_trap 13, 0x20800
1:  lw t1, 0(a0)
    j fail_physical
2:  li a0, 0x40007000
    memory_trap 13, 0x20800
1:  lw t1, 0(a0)
    j fail_physical
2:
    # Newly selected root gives the same VA a different physical backing.
    la t2, leaf_b
    srli t0, s3, 2
    ori t0, t0, 0xc7
    sw t0, 0(t2)
    la t3, root_b
    srli t2, t2, 2
    ori t2, t2, 1
    sw t2, 1024(t3)
    install_root t3
    li a0, 0x40000000
    set_status 0x20800
    lw t1, 0(a0)
    expect t1, 0x72
    set_status 0
    install_root s0
    set_status 0x20800
    lw t1, 0(a0)
    expect t1, 0x42
    set_status 0

    # Execute instructions at a nonidentity U virtual address. ECALL returns to M.
    li s4, 0
    li s8, 8
    li s6, 0
    li s7, 0x40006004
    la s9, returned_from_user
    li t0, 0x40006000
    csrw mepc, t0
    mret
returned_from_user:
    expect s11, 123
    lw t0, 24(s1)
    andi t0, t0, 255
    expect t0, 0x5b

    # S may never fetch from a U page, even with SUM set.
    li s4, 1
    li s8, 12
    li s6, 0x40006000
    mv s7, s6
    la s9, returned_from_fetch_fault
    csrw mepc, s6
    set_status 0x40800
    mret
returned_from_fetch_fault:
    .ifdef ARCH_REFERENCE
    expect s10, 11
    .else
    expect s10, 13
    .endif
    j pass

trap_handler:
    csrr t0, mcause
    bne t0, s8, fail_physical
    csrr t0, mtval
    bne t0, s6, fail_physical
    csrr t0, mepc
    bne t0, s7, fail_physical
    csrr t0, mstatus
    srli t0, t0, 11
    andi t0, t0, 3
    bne t0, s4, fail_physical
    addi s10, s10, 1
    set_status 0x1800
    csrw mepc, s9
    mret
fail_physical:
    csrw mstatus, zero
    j fail
    report_routines
    .section .text.guest, "ax"
    .balign 4096
user_code:
    li s11, 123
    ecall
    .section .bss
    .balign 4096
root_a:  .space 4096
leaf_a:  .space 4096
root_b:  .space 4096
leaf_b:  .space 4096
frame_a: .space 4096
frame_b: .space 4096
