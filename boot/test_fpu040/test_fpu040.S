/* SPDX-License-Identifier: GPL-3.0-or-later */
/* 68040 CPU + Hardware FPU (mac_fpu68040) Integration Test */

    .section .vectors, "ax"
    .global _start
    .long 0x0000F000        /* Initial SP */
    .long _start            /* Initial PC */
    .long vec_default       /* 2: Access Error ($08) */
    .long vec_default       /* 3: Address Error ($0C) */
    .long vec_default       /* 4: Illegal Instruction ($10) */
    .long vec_default       /* 5: Zero Divide ($14) */
    .long vec_default       /* 6: CHK ($18) */
    .long vec_ftrap         /* 7: TRAPV / FTRAPcc ($1C) */
    .long vec_default       /* 8: Privilege ($20) */
    .long vec_default       /* 9: Trace ($24) */
    .long vec_default       /* 10: Line-A ($28) */
    .long vec_linef         /* 11: Line-F ($2C) */

    .text
    .align 4
_start:
    lea     0x0000E000, %a6

    /* Test 1: Probe 68040 FPU via FNOP + FSAVE Null -> must not trap */
    moveq   #1, %d7
    .word   0xF280, 0x0000  /* fnop */
    fsave   -(%sp)
    move.l  (%sp)+, %d0
    cmp.l   #0x41000000, %d0
    bne     fail

    /* Test 2: .L/.S/.D/.X arithmetic + (d16,PC) + (d8,An,Xn*4) */
    moveq   #2, %d7
    fmove.l #12, %fp0
    fmove.s #0x40200000, %fp1   /* 2.5 */
    fadd.x  %fp1, %fp0          /* 14.5 */
    fmul.l  #4, %fp0            /* 58.0 */
    fmove.l %fp0, %d0
    cmp.l   #58, %d0
    bne     fail

    lea     dbl_tbl(%pc), %a0
    moveq   #1, %d1
    fmove.d (0, %a0, %d1.l*8), %fp2 /* dbl_tbl[1] = 2.0 */
    fdsqrt.x %fp2, %fp3
    fmove.d %fp3, 0x00004000
    cmp.l   #0x3FF6A09E, 0x00004000
    bne     fail
    cmp.l   #0x667F3BCD, 0x00004004
    bne     fail

    /* Test 3: FMOVECR, FGETEXP, FGETMAN, FSCALE */
    moveq   #3, %d7
    fmovecr #0x00, %fp0         /* pi */
    fmove.s %fp0, %d0
    cmp.l   #0x40490FDB, %d0
    bne     fail

    fmove.s #0x41400000, %fp0   /* 12.0 */
    fgetexp.x %fp0, %fp1
    fmove.l %fp1, %d0
    cmp.l   #3, %d0
    bne     fail
    fscale.l #2, %fp0           /* 48.0 */
    fmove.l %fp0, %d0
    cmp.l   #48, %d0
    bne     fail

    /* Test 4: FCMP + FBcc + FScc + FDBcc + FTRAPcc */
    moveq   #4, %d7
    fmove.l #10, %fp0
    fcmp.l  #5, %fp0            /* 10 - 5 > 0 */
    fbgt    1f
    bra     fail
1:
    fsgt    %d0
    cmp.b   #0xFF, %d0
    bne     fail

    moveq   #2, %d2
    moveq   #0, %d3
2:
    addq.l  #1, %d3
    fmove.l #1, %fp4
    ftst.x  %fp4
    fdbeq   %d2, 2b             /* Z=0 -> loops 3 times */
    cmp.l   #3, %d3
    bne     fail

    clr.l   ftrap_cnt
    fmove.l #10, %fp0
    fcmp.l  #5, %fp0
    .word   0xF27C, 0x0012      /* ftrapgt (Format $2 Vec 7) */
    cmp.l   #1, ftrap_cnt
    bne     fail

    /* Test 5: FMOVEM.X & FPCR Rounding Modes */
    moveq   #5, %d7
    fmove.l #0x20, %fpcr        /* RM */
    fmove.s #0xC0200000, %fp0   /* -2.5 */
    fint.x  %fp0, %fp1
    fmove.l %fp1, %d0
    cmp.l   #-3, %d0
    bne     fail
    fintrz.x %fp0, %fp1
    fmove.l %fp1, %d0
    cmp.l   #-2, %d0
    bne     fail
    fmove.l #0, %fpcr

    fmove.l #111, %fp0
    fmove.l #222, %fp1
    fmovem.x %fp0-%fp1, -(%sp)
    fmove.l #0, %fp0
    fmove.l #0, %fp1
    fmovem.x (%sp)+, %fp0-%fp1
    fmove.l %fp0, %d0
    cmp.l   #111, %d0
    bne     fail
    fmove.l %fp1, %d0
    cmp.l   #222, %d0
    bne     fail

    /* Test 6: Unimplemented FSIN -> Format $2 Vector 11 + FSAVE $4130 */
    moveq   #6, %d7
    clr.l   linef_cnt
    clr.l   fsave_hdr
    clr.l   fsave_cmd1b
    fmove.s #0x3F800000, %fp0   /* 1.0 */
    fsin.x  %fp0, %fp1
    cmp.l   #1, linef_cnt
    bne     fail
    cmp.l   #0x41300000, fsave_hdr
    bne     fail
    cmp.w   #0x008E, fsave_cmd1b
    bne     fail

    /* Next FSAVE must be Idle $4100 */
    fsave   -(%sp)
    move.l  (%sp)+, %d0
    cmp.l   #0x41000000, %d0
    bne     fail

    move.l  #0x0000600D, (%a6)
    stop    #0x2700

fail:
    or.l    #0xDEAD0000, %d7
    move.l  %d7, (%a6)
    stop    #0x2700

vec_ftrap:
    addq.l  #1, ftrap_cnt
    rte

vec_linef:
    addq.l  #1, linef_cnt
    fsave   -(%sp)
    move.l  (%sp), fsave_hdr
    move.w  0x10(%sp), fsave_cmd1b
    addq.l  #1, 0x06(%sp)       /* no-op check: just inspect frame */
    subq.l  #1, 0x06(%sp)
    move.w  #0x4100, (%sp)      /* sanitize header to idle $4100 before frestore? No, pop 52B cleanly! */
    lea     52(%sp), %sp
    rte

vec_default:
    or.l    #0xDEADFF00, %d7
    move.l  %d7, (%a6)
    stop    #0x2700

    .align 8
dbl_tbl:
    .long 0x3FF00000, 0x00000000 /* 1.0 */
    .long 0x40000000, 0x00000000 /* 2.0 */

    .data
ftrap_cnt:   .long 0
linef_cnt:   .long 0
fsave_hdr:   .long 0
fsave_cmd1b: .word 0
    .align 4
