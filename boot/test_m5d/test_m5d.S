/* SPDX-License-Identifier: GPL-3.0-or-later */
/* M5d Comprehensive MC68040 Core Verification & Differential Test */

    .section .vectors, "ax"
    .global _start
    .long 0x0000F000        /* Initial SP (ISP) */
    .long _start            /* Initial PC */
    .long vec_berr          /* 2: Access Error ($08) */
    .long vec_default       /* 3: Address Error ($0C) */
    .long vec_illegal       /* 4: Illegal Instruction ($10) */
    .long vec_div0          /* 5: Zero Divide ($14) */
    .long vec_chk           /* 6: CHK/CHK2 ($18) */
    .long vec_trapv         /* 7: TRAPV/TRAPcc ($1C) */
    .long vec_priv          /* 8: Privilege ($20) */
    .long vec_trace         /* 9: Trace ($24) */
    .long vec_linea         /* 10: Line-A ($28) */
    .long vec_linef         /* 11: Line-F ($2C) */
    .fill 20, 4, 0
    .long vec_trap0         /* 32: TRAP #0 ($80) */
    .long vec_trap1         /* 33: TRAP #1 ($84) */

    .text
    .align 4
_start:
    lea     0x0000E000, %a6
    move.l  #0x12345678, %d6    /* Running differential checksum */

    /* Macro-like helper: fold %d0 into %d6 */
    /* rol.l #5, %d6 ; eor.l %d0, %d6 */

    /* --------------------------------------------------------------------- */
    /* Test 1: Unaligned .W / .L reads & writes across 32-bit boundaries     */
    /* --------------------------------------------------------------------- */
    moveq   #1, %d7
    lea     0x00005000, %a0
    clr.l   0(%a0)
    clr.l   4(%a0)
    clr.l   8(%a0)
    move.l  #0xA1B2C3D4, 1(%a0)
    move.l  1(%a0), %d0
    cmp.l   #0xA1B2C3D4, %d0
    bne     fail
    rol.l   #5, %d6
    eor.l   %d0, %d6
    move.l  0(%a0), %d0
    cmp.l   #0x00A1B2C3, %d0
    bne     fail
    move.l  4(%a0), %d0
    cmp.l   #0xD4000000, %d0
    bne     fail
    move.w  #0xBEEF, 3(%a0)
    move.w  3(%a0), %d0
    cmp.w   #0xBEEF, %d0
    bne     fail
    move.l  0(%a0), %d0
    cmp.l   #0x00A1B2BE, %d0
    bne     fail
    move.l  4(%a0), %d0
    cmp.l   #0xEF000000, %d0
    bne     fail
    rol.l   #5, %d6
    eor.l   %d0, %d6

    /* --------------------------------------------------------------------- */
    /* Test 2: Full-ext memory-indirect pre/post-indexed EAs                 */
    /* --------------------------------------------------------------------- */
    moveq   #2, %d7
    lea     0x00005100, %a0
    lea     0x00005200, %a1
    move.l  #0x00005200, 0x0C(%a0)   /* pointer at 5100 + 4 + 8 */
    move.l  #0x55AA1234, 0x10(%a1)   /* target at 5200 + 0x10 */
    move.l  #0xCAFEBABE, 0x2E(%a1)   /* target at 5200 + 0x28 + 6 */
    moveq   #2, %d1
    moveq   #3, %d2
    /* Pre-indexed: ([4, %a0, %d1.l*4], 0x10) -> [510C]+0x10 = 5210 */
    move.l  ([4, %a0, %d1.l*4], 0x10), %d0
    cmp.l   #0x55AA1234, %d0
    bne     fail
    rol.l   #5, %d6
    eor.l   %d0, %d6
    /* Post-indexed: ([0x0C, %a0], %d2.w*2, 0x28) -> 5200 + 6 + 0x28 = 522E */
    move.l  ([0x0C, %a0], %d2.w*2, 0x28), %d0
    cmp.l   #0xCAFEBABE, %d0
    bne     fail
    rol.l   #5, %d6
    eor.l   %d0, %d6

    /* --------------------------------------------------------------------- */
    /* Test 3: MOVEM predec/postinc (.W and .L) + MOVEP                      */
    /* --------------------------------------------------------------------- */
    moveq   #3, %d7
    lea     0x00005300, %a0
    move.l  #0x11111111, %d0
    move.l  #0x22222222, %d1
    move.l  #0x33333333, %d2
    move.l  #0x44444444, %d3
    movem.l %d0-%d3, -(%a0)
    cmp.l   #0x000052F0, %a0
    bne     fail
    clr.l   %d0
    clr.l   %d1
    clr.l   %d2
    clr.l   %d3
    movem.l (%a0)+, %d0-%d3
    cmp.l   #0x00005300, %a0
    bne     fail
    cmp.l   #0x11111111, %d0
    bne     fail
    cmp.l   #0x44444444, %d3
    bne     fail
    rol.l   #5, %d6
    eor.l   %d0, %d6
    eor.l   %d3, %d6

    /* MOVEP.L / MOVEP.W */
    lea     0x00005340, %a0
    move.l  #0x12345678, %d0
    movep.l %d0, 0(%a0)
    cmp.b   #0x12, 0(%a0)
    bne     fail
    cmp.b   #0x34, 2(%a0)
    bne     fail
    cmp.b   #0x56, 4(%a0)
    bne     fail
    cmp.b   #0x78, 6(%a0)
    bne     fail
    clr.l   %d1
    movep.l 0(%a0), %d1
    cmp.l   #0x12345678, %d1
    bne     fail
    movep.w %d0, 1(%a0)
    clr.l   %d2
    movep.w 1(%a0), %d2
    cmp.w   #0x5678, %d2
    bne     fail
    rol.l   #5, %d6
    eor.l   %d1, %d6

    /* --------------------------------------------------------------------- */
    /* Test 4: BCD (ABCD, SBCD, NBCD) + PACK / UNPK                          */
    /* --------------------------------------------------------------------- */
    moveq   #4, %d7
    move.w  #0x0000, %ccr
    move.b  #0x19, %d0
    move.b  #0x28, %d1
    abcd    %d0, %d1            /* 19 + 28 = 47 BCD */
    cmp.b   #0x47, %d1
    bne     fail
    move.b  #0x09, %d2
    sbcd    %d2, %d1            /* 47 - 09 = 38 BCD */
    cmp.b   #0x38, %d1
    bne     fail
    move.w  #0x0000, %ccr
    move.b  #0x25, %d3
    nbcd    %d3                 /* 0 - 25 = 75 BCD, X=C=1 */
    cmp.b   #0x75, %d3
    bne     fail
    move.w  #0x0307, %d0
    pack    %d0, %d1, #0x0000
    cmp.b   #0x37, %d1
    bne     fail
    move.b  #0x49, %d1
    unpk    %d1, %d2, #0x3030
    cmp.w   #0x3439, %d2
    bne     fail
    rol.l   #5, %d6
    eor.l   %d2, %d6
    /* Quick EXG check (Dn<->Dn and Dn<->An) */
    move.l  #0x11223344, %d0
    move.l  #0xAABBCCDD, %d1
    exg     %d0, %d1
    cmp.l   #0xAABBCCDD, %d0
    bne     fail
    cmp.l   #0x11223344, %d1
    bne     fail
    move.l  #0x00004400, %a0
    exg     %d0, %a0
    cmp.l   #0x00004400, %d0
    bne     fail
    cmp.l   #0xAABBCCDD, %a0
    bne     fail

    /* --------------------------------------------------------------------- */
    /* Test 5: Bitfield unit (all 8 BF* ops, Dn and Memory)                  */
    /* --------------------------------------------------------------------- */
    moveq   #5, %d7
    move.l  #0xF05AA50F, %d0
    bfextu  %d0{8:8}, %d1
    cmp.l   #0x0000005A, %d1
    bne     fail
    bfexts  %d0{4:8}, %d1
    cmp.l   #0x00000005, %d1
    bne     fail
    bfexts  %d0{0:4}, %d1
    cmp.l   #0xFFFFFFFF, %d1
    bne     fail
    bfffo   %d0{8:8}, %d1       /* 0x5A = 0101_1010 -> first 1 at offset 8+1 = 9 */
    cmp.l   #9, %d1
    bne     fail
    bfchg   %d0{28:4}
    cmp.l   #0xF05AA500, %d0
    bne     fail
    bfset   %d0{28:4}
    cmp.l   #0xF05AA50F, %d0
    bne     fail
    bfclr   %d0{0:4}
    cmp.l   #0x005AA50F, %d0
    bne     fail
    move.l  #0x0000000D, %d2
    bfins   %d2, %d0{0:4}
    cmp.l   #0xD05AA50F, %d0
    bne     fail
    bftst   %d0{0:4}
    bpl     fail
    rol.l   #5, %d6
    eor.l   %d0, %d6

    /* Memory BF spanning byte boundary */
    lea     0x00005380, %a0
    move.l  #0x12345678, (%a0)
    move.l  #0x9ABCDEF0, 4(%a0)
    bfextu  (%a0){12:12}, %d1   /* bits 12..23 -> 0x456 */
    cmp.l   #0x00000456, %d1
    bne     fail
    move.l  #0x00000ABC, %d2
    bfins   %d2, (%a0){28:12}   /* crosses longword boundary! */
    move.l  (%a0), %d0
    cmp.l   #0x1234567A, %d0
    bne     fail
    move.l  4(%a0), %d1
    cmp.l   #0xBCBCDEF0, %d1
    bne     fail
    rol.l   #5, %d6
    eor.l   %d0, %d6
    eor.l   %d1, %d6

    /* --------------------------------------------------------------------- */
    /* Test 6: CHK / CHK2 / CMP2                                             */
    /* --------------------------------------------------------------------- */
    moveq   #6, %d7
    clr.l   chk_cnt
    move.l  #5, %d0
    chk.w   #10, %d0            /* OK */
    cmp.l   #0, chk_cnt
    bne     fail
    move.l  #15, %d0
    chk.w   #10, %d0            /* Traps Vec 6 */
    cmp.l   #1, chk_cnt
    bne     fail

    lea     0x000053A0, %a0
    move.l  #10, (%a0)
    move.l  #20, 4(%a0)
    move.l  #15, %d0
    cmp2.l  (%a0), %d0          /* in bounds -> C=0, Z=0 */
    bcs     fail
    beq     fail
    move.l  #10, %d0
    cmp2.l  (%a0), %d0          /* on bound -> Z=1, C=0 */
    bcs     fail
    bne     fail
    move.l  #25, %d0
    chk2.l  (%a0), %d0          /* out of bounds -> Traps Vec 6 */
    cmp.l   #2, chk_cnt
    bne     fail
    rol.l   #5, %d6
    move.l  chk_cnt, %d0
    eor.l   %d0, %d6

    /* --------------------------------------------------------------------- */
    /* Test 7: CAS / CAS2                                                    */
    /* --------------------------------------------------------------------- */
    moveq   #7, %d7
    lea     0x000053C0, %a0
    move.l  #0x11223344, (%a0)
    move.l  #0x11223344, %d0
    move.l  #0x55667788, %d1
    cas.l   %d0, %d1, (%a0)     /* match -> Z=1, mem updated */
    bne     fail
    cmp.l   #0x55667788, (%a0)
    bne     fail
    move.l  #0x99AABBCC, %d0
    move.l  #0xDDEEFF00, %d1
    cas.l   %d0, %d1, (%a0)     /* mismatch -> Z=0, %d0 updated */
    beq     fail
    cmp.l   #0x55667788, %d0
    bne     fail
    cmp.l   #0x55667788, (%a0)
    bne     fail

    /* CAS2 */
    move.l  #0xAAAA0001, 0(%a0)
    move.l  #0xBBBB0002, 4(%a0)
    lea     4(%a0), %a1
    move.l  #0xAAAA0001, %d0
    move.l  #0xBBBB0002, %d1
    move.l  #0xCCCC0003, %d2
    move.l  #0xDDDD0004, %d3
    cas2.l  %d0:%d1, %d2:%d3, (%a0):(%a1)
    bne     fail
    cmp.l   #0xCCCC0003, 0(%a0)
    bne     fail
    cmp.l   #0xDDDD0004, 4(%a0)
    bne     fail
    rol.l   #5, %d6
    move.l  0(%a0), %d0
    eor.l   %d0, %d6
    move.l  4(%a0), %d0
    eor.l   %d0, %d6

    /* --------------------------------------------------------------------- */
    /* Test 8: LINK.L / UNLK / RTD / Bcc.L / DBcc / Scc                      */
    /* --------------------------------------------------------------------- */
    moveq   #8, %d7
    move.l  %sp, %a3
    link.l  %a4, #-0x10020
    move.l  %a4, %d0
    sub.l   %sp, %d0
    cmp.l   #0x10020, %d0
    bne     fail
    unlk    %a4
    cmpa.l  %a3, %sp
    bne     fail
    bsr.l   rtd_target
    cmp.l   #0x00C0FFEE, %d0
    bne     fail
    cmpa.l  %a3, %sp
    bne     fail
    rol.l   #5, %d6
    eor.l   %d0, %d6

    /* DBcc & Scc */
    moveq   #4, %d2
    moveq   #0, %d3
1:  addq.l  #1, %d3
    dbf     %d2, 1b
    cmp.l   #5, %d3
    bne     fail
    moveq   #0, %d0
    tst.l   %d0
    seq     %d1
    cmp.b   #0xFF, %d1
    bne     fail
    rol.l   #5, %d6
    eor.l   %d3, %d6

    /* --------------------------------------------------------------------- */
    /* Test 9: TRAP / TRAPcc / Line-A / DIV0 / Trace                         */
    /* --------------------------------------------------------------------- */
    moveq   #9, %d7
    clr.l   trap_cnt
    trap    #0
    cmp.l   #1, trap_cnt
    bne     fail
    moveq   #0, %d0
    tst.l   %d0
    .word   0x57FC              /* trapt (no op) -> Vec 7 */
    cmp.l   #2, trap_cnt
    bne     fail
    .word   0xA123              /* Line-A -> Vec 10 */
    cmp.l   #3, trap_cnt
    bne     fail
    clr.l   div0_cnt
    move.l  #42, %d0
    moveq   #0, %d1
    divs.w  %d1, %d0            /* DIV0 -> Vec 5 */
    cmp.l   #1, div0_cnt
    bne     fail
    /* Write shared differential checksum BEFORE m68040-only MOVES */
    move.l  %d6, 4(%a6)

    /* Test 10: MOVES (implemented in clean-room m68040_core; TG68K traps Illegal) */
    moveq   #10, %d7
    moveq   #5, %d0
    movec   %d0, %dfc
    movec   %d0, %sfc
    lea     0x000053E0, %a0
    move.l  #0x5A5A3C3C, %d1
    moves.l %d1, (%a0)
    clr.l   %d2
    moves.l (%a0), %d2
    cmp.l   #0x5A5A3C3C, %d2
    bne     fail

    move.l  #0x0000600D, (%a6)
    stop    #0x2700

rtd_target:
    move.l  #0x00C0FFEE, %d0
    rtd     #0

fail:
    or.l    #0xDEAD0000, %d7
    move.l  %d6, 4(%a6)
    move.l  %d7, (%a6)
    stop    #0x2700

vec_chk:
    addq.l  #1, chk_cnt
    rte

vec_trap0:
    addq.l  #1, trap_cnt
    rte

vec_trap1:
    addq.l  #1, trap_cnt
    rte

vec_trapv:
    addq.l  #1, trap_cnt
    rte

vec_linea:
    addq.l  #1, trap_cnt
    addq.l  #2, 2(%sp)
    rte

vec_div0:
    addq.l  #1, div0_cnt
    rte

vec_illegal:
    or.l    #0xBAD10000, %d7
    move.l  %d7, (%a6)
    stop    #0x2700

vec_priv:
    or.l    #0xBAD20000, %d7
    move.l  %d7, (%a6)
    stop    #0x2700

vec_trace:
    rte

vec_linef:
    or.l    #0xBAD30000, %d7
    move.l  %d7, (%a6)
    stop    #0x2700

vec_berr:
    or.l    #0xBAD40000, %d7
    move.l  %d7, (%a6)
    stop    #0x2700

vec_default:
    or.l    #0xBAD00000, %d7
    move.l  %d7, (%a6)
    stop    #0x2700

    .data
    .align 4
chk_cnt:  .long 0
trap_cnt: .long 0
div0_cnt: .long 0
