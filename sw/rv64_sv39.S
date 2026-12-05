    .include "test.inc"
    .equ VA, 0xffffffc000000000
    .equ S_DATA, 0x20800              # MPRV with MPP=S
    .macro entry slot, frame, flags
        la t0, \frame
        srli t0, t0, 2                # (physical address >> 12) << 10
        ori t0, t0, \flags
        la t1, \slot
        sd t0, 0(t1)
    .endm
    .macro root_table table
        la t0, \table
        srli t0, t0, 12
        li t1, 8 << 60
        or t0, t0, t1
        csrw satp, t0
    .endm
    .macro load_va
        csrw mstatus, s5
        ld a1, 0(a0)
        csrw mstatus, zero
    .endm
    .macro faulting_load cause
        li s8, \cause
        la s7, 1f
        csrw mstatus, s5
1:      ld a1, 0(a0)
        csrw mstatus, zero
    .endm
    .section .text.start, "ax"
    .globl _start
_start:
    la t0, trap
    csrw mtvec, t0
    li s6, 0
    li s5, S_DATA
    entry root+2048, middle, 1
    entry middle, leaves, 1
    entry leaves, frame_a, 7
    entry root_b+2048, middle_b, 1
    entry middle_b, leaves_b, 1
    entry leaves_b, frame_b, 0xc7
    root_table root
    sfence.vma
    li a0, VA
    load_va
    expect a1, 0x123456789abcdef0
    load_va
    expect a1, 0x123456789abcdef0
    la s0, leaves
    ld t0, 0(s0)
    andi t0, t0, 255
    expect t0, 0x47
    li a1, 0xdeadbeefcafef00d
    csrw mstatus, s5
    sd a1, 0(a0)
    csrw mstatus, zero
    ld t0, 0(s0)
    andi t0, t0, 255
    expect t0, 0xc7
    load_va
    expect a1, 0xdeadbeefcafef00d

    li s5, 0x20000                    # User cannot read a supervisor mapping.
    faulting_load 13
    li s5, S_DATA
    li a0, 0x4000000000               # Noncanonical, same low bits as VA.
    faulting_load 13
    li a0, VA
    root_table root_b                 # This core flushes on an accepted satp write.
    .ifdef ARCH_REFERENCE
    sfence.vma                        # Portable software fences after changing address spaces.
    .endif
    load_va
    expect a1, 0x456789abcdef0123
    entry leaves_b, frame_a, 0xc7
    sfence.vma a0, zero
    load_va
    expect a1, 0xdeadbeefcafef00d

    root_table root
    sfence.vma
    li t0, (0x80000000 >> 2) | 0xc7
    la t1, middle+8                   # 2 MiB leaf
    sd t0, 0(t1)
    la t1, root+2056                  # 1 GiB leaf
    sd t0, 0(t1)
    la s1, frame_b
    li t0, 0x80000000
    sub s1, s1, t0
    li a0, VA + 0x200000
    add a0, a0, s1
    load_va
    expect a1, 0x456789abcdef0123
    li a0, VA + 0x40000000
    add a0, a0, s1
    load_va
    expect a1, 0x456789abcdef0123

    li t0, (0x80001000 >> 2) | 0xc7   # Misaligned superpage.
    la t1, middle+8
    sd t0, 0(t1)
    sfence.vma
    li a0, VA + 0x200000
    faulting_load 13
    li a0, VA
    li t0, 1 << 63                    # Reserved PTE bit, Svnapot absent.
    ori t0, t0, 0xc7
    sd t0, 0(s0)
    sfence.vma
    faulting_load 13
    .ifdef ARCH_REFERENCE
    expect s6, 4
    .else
    li t0, (1 << 34) >> 2             # A representable PPN outside the physical bus.
    ori t0, t0, 0xc7
    sd t0, 0(s0)
    sfence.vma
    faulting_load 5
    expect s6, 5
    .endif
    j pass
trap:
    csrr t0, mcause
    bne t0, s8, bad_trap
    csrr t0, mtval
    bne t0, a0, bad_trap
    csrr t0, mepc
    bne t0, s7, bad_trap
    addi t0, t0, 4
    csrw mepc, t0
    addi s6, s6, 1
    mret
bad_trap:
    csrw mstatus, zero
    j fail
    report_routines
    .section .data
    .balign 4096
frame_a: .dword 0x123456789abcdef0
    .balign 4096
frame_b: .dword 0x456789abcdef0123
    .section .bss
    .balign 4096
root:     .skip 4096
middle:   .skip 4096
leaves:   .skip 4096
root_b:   .skip 4096
middle_b: .skip 4096
leaves_b: .skip 4096
