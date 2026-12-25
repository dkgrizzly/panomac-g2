/* SPDX-License-Identifier: GPL-3.0-or-later */
/* 68040 ISA Unit Test Program for TG68KdotC_Kernel */

    .section .vectors, "ax"
    .global _start
    .long 0x0000F000        /* Initial SP */
    .long _start            /* Initial PC */
    .long vec_berr          /* 2: Access Error ($08) */
    .long vec_default       /* 3: Address Error ($0C) */
    .long vec_illegal       /* 4: Illegal Instruction ($10) */
    .long vec_default       /* 5: Zero Divide ($14) */
    .long vec_default       /* 6: CHK ($18) */
    .long vec_default       /* 7: TRAPV ($1C) */
    .long vec_default       /* 8: Privilege ($20) */
    .long vec_default       /* 9: Trace ($24) */
    .long vec_default       /* 10: Line-A ($28) */
    .long vec_linef         /* 11: Line-F ($2C) */

    .text
    .align 4
_start:
    /* Status word write addr = 0x0000E000 (PASS = 0x600D, FAIL = 0xDEAD0000 | test) */
    lea     0x0000E000, %a6
    moveq   #0, %d7

    /* Test 1: MOVEC CACR (0x80008000 sticks, 0x00002000 masked out) */
    moveq   #1, %d7
    move.l  #0x8000A000, %d0
    movec   %d0, %cacr
    movec   %cacr, %d1
    cmp.l   #0x80008000, %d1
    bne     fail
    move.l  #0x00002000, %d0
    movec   %d0, %cacr
    movec   %cacr, %d1
    tst.l   %d1
    bne     fail

    /* Test 2: MOVEC TC, ITT0/1, DTT0/1, URP, SRP, MMUSR, USP, VBR, MSP, ISP */
    moveq   #2, %d7
    move.l  #0x0000C000, %d0
    movec   %d0, %tc
    movec   %tc, %d1
    cmp.l   #0x0000C000, %d1
    bne     fail
    move.l  #0x807FC040, %d0
    movec   %d0, %dtt0
    movec   %dtt0, %d1
    cmp.l   %d0, %d1
    bne     fail
    move.l  #0x500FC040, %d0
    movec   %d0, %dtt1
    movec   %dtt1, %d1
    cmp.l   %d0, %d1
    bne     fail
    move.l  #0x12345600, %d0
    movec   %d0, %urp
    movec   %urp, %d1
    cmp.l   %d0, %d1
    bne     fail
    move.l  #0x23456800, %d0
    movec   %d0, %srp
    movec   %srp, %d1
    cmp.l   %d0, %d1
    bne     fail
    move.l  #0x00009000, %d0
    movec   %d0, %usp
    movec   %usp, %d1
    cmp.l   %d0, %d1
    bne     fail
    move.l  #0x0000A000, %d0
    movec   %d0, %msp
    movec   %msp, %d1
    cmp.l   %d0, %d1
    bne     fail
    move.l  #0x0000B000, %d0
    movec   %d0, %isp
    movec   %isp, %d1
    cmp.l   %d0, %d1
    bne     fail

    /* Test 3: MOVEC CAAR (0x802) must trap Illegal Instruction ($10) */
    moveq   #3, %d7
    clr.l   ill_cnt
    .word   0x4E7A, 0x0802  /* movec %caar, %d0 */
    cmp.l   #1, ill_cnt
    bne     fail

    /* Test 4: CINV* / CPUSH* */
    moveq   #4, %d7
    lea     0x00003450, %a0
    .word   0xF4D8          /* cinva bc */
    .word   0xF4F8          /* cpusha bc */
    .word   0xF448          /* cinvl dc, (%a0) */
    .word   0xF4E8          /* cpushl bc, (%a0) */

    /* Test 5: PFLUSH* / PTEST */
    moveq   #5, %d7
    lea     0x00005678, %a0
    .word   0xF518          /* pflusha */
    .word   0xF508          /* pflush (%a0) */
    .word   0xF568          /* ptestr (%a0) */
    movec   %mmusr, %d1
    cmp.l   #0x00005001, %d1
    bne     fail
    lea     0x00009ABC, %a0
    .word   0xF548          /* ptestw (%a0) */
    movec   %mmusr, %d1
    cmp.l   #0x00009001, %d1
    bne     fail

    /* Test 6: MOVE16 (A0)+, (A1)+ and MOVE16 (A0)+, (abs).L */
    moveq   #6, %d7
    lea     0x00004000, %a0
    lea     0x00004100, %a1
    move.l  #0x11223344, (%a0)+
    move.l  #0x55667788, (%a0)+
    move.l  #0x99AABBCC, (%a0)+
    move.l  #0xDDEEFF00, (%a0)+
    lea     0x00004000, %a0
    .word   0xF620, 0x9000  /* move16 (%a0)+, (%a1)+ */
    cmp.l   #0x00004010, %a0
    bne     fail
    cmp.l   #0x00004110, %a1
    bne     fail
    cmp.l   #0x11223344, 0x00004100
    bne     fail
    cmp.l   #0x55667788, 0x00004104
    bne     fail
    cmp.l   #0x99AABBCC, 0x00004108
    bne     fail
    cmp.l   #0xDDEEFF00, 0x0000410C
    bne     fail

    lea     0x00004000, %a0
    .word   0xF600, 0x0000, 0x4200  /* move16 (%a0)+, 0x00004200 */
    cmp.l   #0x00004010, %a0
    bne     fail
    cmp.l   #0x11223344, 0x00004200
    bne     fail
    cmp.l   #0xDDEEFF00, 0x0000420C
    bne     fail

    /* Test 7: Bus Error Format $7 (60 B frame) + RTE */
    moveq   #7, %d7
    clr.l   berr_cnt_mem
    clr.l   berr_fmt
    clr.l   berr_fa
    move.l  %sp, saved_sp
    move.l  0x0000DEAD0, %d0   /* Triggers BERR from testbench (0x000DEAD0) */
after_berr:
    cmp.l   #1, berr_cnt_mem
    bne     fail
    cmpa.l  saved_sp, %sp
    bne     fail
    cmp.l   #0x7008, berr_fmt
    bne     fail
    cmp.l   #0x000DEAD0, berr_fa
    bne     fail

    /* Test 8: FSAVE / FRESTORE / FNOP -> Line-F ($2C) */
    moveq   #8, %d7
    clr.l   linef_cnt
    .word   0xF280, 0x0000  /* fnop */
    .word   0xF327          /* fsave -(%sp) */
    .word   0xF35F          /* frestore (%sp)+ */
    cmp.l   #3, linef_cnt
    bne     fail

    move.l  #0x0000600D, (%a6)
    stop    #0x2700

fail:
    or.l    #0xDEAD0000, %d7
    move.l  %d7, (%a6)
    stop    #0x2700

vec_illegal:
    addq.l  #1, ill_cnt
    addq.l  #4, 2(%sp)
    rte

vec_linef:
    addq.l  #1, linef_cnt
    move.w  (%sp), %d0
    move.l  2(%sp), %a2
    cmp.w   #0xF280, (%a2)
    bne.s   1f
    addq.l  #4, 2(%sp)
    rte
1:
    addq.l  #2, 2(%sp)
    rte

vec_berr:
    addq.l  #1, berr_cnt_mem
    move.w  6(%sp), berr_fmt+2
    move.l  0x14(%sp), berr_fa
    move.l  #after_berr, 2(%sp)
    rte

vec_default:
    move.l  #0xBAD00000, (%a6)
    stop    #0x2700

    .bss
    .align 4
ill_cnt:      .long 0
linef_cnt:    .long 0
berr_cnt_mem: .long 0
berr_fmt:     .long 0
berr_fa:      .long 0
saved_sp:     .long 0
