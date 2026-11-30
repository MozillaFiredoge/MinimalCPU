    .option norvc
    .section .text.start, "ax"
    .globl _start
_start:
    la      t0, scratch
    li      t1, 0x12345678
    sw      t1, 0(t0)
    lw      t2, 0(t0)
    bne     t1, t2, fail
    li      t2, -1
    sb      t2, 1(t0)
    lbu     t3, 1(t0)
    li      t4, 255
    bne     t3, t4, fail
    lb      t3, 1(t0)
    bne     t2, t3, fail
    la      a0, pass_msg
    li      s0, 0x5555
    j       report
fail:
    la      a0, fail_msg
    li      s0, 0x3333
report:
    jal     ra, puts
    li      t0, 0x00100000       # QEMU virt test finisher
    sw      s0, 0(t0)
stop:
    j       stop
puts:
    li      t0, 0x10000000       # 16550 transmit register
loop:
    lbu     a1, 0(a0)
    beqz    a1, done
    sb      a1, 0(t0)
    addi    a0, a0, 1
    j       loop
done:
    ret

    .section .rodata
pass_msg: .asciz "PASS\n"
fail_msg: .asciz "FAIL\n"
    .section .bss
    .balign 4
scratch: .space 4
