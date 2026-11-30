.option norvc
    .macro expect reg, value
        li t6, \value
        bne \reg, t6, fail
    .endm

    .macro report_routines
    .section .text
pass:
    la a0, pass_text
    li a2, 0x5555
    j report
fail:
    la a0, fail_text
    li a2, 0x3333
report:
    li a3, 0x10000000
1:  lbu a1, 0(a0)
    beqz a1, 2f
    sb a1, 0(a3)
    addi a0, a0, 1
    j 1b
2:  li a3, 0x00100000
    sw a2, 0(a3)
3:  j 3b
    .pushsection .rodata
pass_text: .asciz "PASS\n"
fail_text: .asciz "FAIL\n"
    .popsection
    .endm
