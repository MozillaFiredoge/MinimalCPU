.include "test.inc"
    .equ VA0, 0x40000000
    .equ VA1, 0x40400000
    .equ VA2, 0x40800000
    .equ VA3, 0x40c00000

    .macro load_page va, value
        li t0, \va
        lw t1, 0(t0)
        li t2, \value
        bne t1, t2, mismatch
    .endm

    .section .text.start, "ax"
    .globl _start
_start:
    la t0, mismatch
    csrw mtvec, t0
    la s1, root_a
    la s2, root_b
    li t0, 0x80000000
    srli s5, s1, 12
    or s5, s5, t0
    srli s6, s2, 12
    or s6, s6, t0
    addi s1, s1, 1024          # VPN[1] 256..259 in each root
    addi s2, s2, 1024
    la t0, leaves
    la t1, frames
    mv t2, s1
    li t3, 0x10
    li t5, 4096
    li t6, 0x14
1:  srli t4, t0, 2
    ori t4, t4, 1              # Valid non-leaf
    sw t4, 0(t2)
    srli t4, t1, 2
    ori t4, t4, 0xc7           # Supervisor RW page, A/D already set
    sw t4, 0(t0)
    sw t3, 0(t1)               # Frames contain distinct values 0x10..0x13
    add t0, t0, t5
    add t1, t1, t5
    addi t2, t2, 4
    addi t3, t3, 1
    bne t3, t6, 1b
    lw t0, 4(s1)
    sw t0, 0(s2)
    lw t0, 8(s1)
    sw t0, 4(s2)
    lw t0, 12(s1)
    sw t0, 8(s2)
    lw t0, 0(s1)
    sw t0, 12(s2)              # Root B initially maps to frames 1,2,3,0

    csrw satp, s5
    li s3, 0x20800             # Fetch in M, translate data as S via MPRV
    csrw mstatus, s3
    load_page VA0, 0x10
    load_page VA1, 0x11
    load_page VA2, 0x12
    csrr t0, satp              # A read-only CSR access must preserve the cache
    load_page VA0, 0x10
    load_page VA3, 0x13        # FIFO evicts VA0 despite the preceding hit
    load_page VA1, 0x11
    load_page VA2, 0x12
    load_page VA0, 0x10

    csrw satp, s6              # Deliberately no fence: test this core's satp flush
    load_page VA3, 0x10
    load_page VA0, 0x11
    load_page VA2, 0x13
    load_page VA3, 0x10

    csrw mstatus, zero         # Replace all three warm non-leaves in the same root
    lw t0, 8(s1)
    sw t0, 12(s2)
    lw t0, 0(s1)
    sw t0, 0(s2)
    lw t0, 4(s1)
    sw t0, 8(s2)
    sfence.vma
    csrw mstatus, s3
    load_page VA3, 0x12
    load_page VA0, 0x10
    load_page VA2, 0x11
    load_page VA0, 0x10

    li t0, VA0
    sfence.vma t0, zero        # This implementation flushes the whole bank
    load_page VA0, 0x10
    load_page VA0, 0x10
    load_page VA2, 0x11
    csrw satp, s5              # Switch back with VA2 warm under root B
    load_page VA2, 0x12
    load_page VA2, 0x12
    csrw mstatus, zero
    j pass
mismatch:
    csrw mstatus, zero
    j fail
    report_routines

    .section .bss
    .balign 4096
root_a: .space 4096
root_b: .space 4096
leaves: .space 4 * 4096
frames: .space 4 * 4096
