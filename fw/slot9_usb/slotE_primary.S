/* SPDX-License-Identifier: GPL-3.0-or-later */
/* PanoMac G2 Slot $E NuBus Declaration ROM PrimaryInit (68020 PIC)
 * Verifies ULPI USB 2.0 Host ID ("ULPI") and SCRATCH readback dynamically.
 */

    .text
    .global _start
_start:
    movem.l %d0-%d3/%a1-%a2, -(%sp)

    /* Signal success in SEBlock.seStatus (+2) */
    move.w  #1, 2(%a0)

    /* Derive NuBus slot MMIO base dynamically from SEBlock.seSlot (+0)
     * and MMU32Bit (0x0CB2): 24-bit = $00s0_0000, 32-bit = $Fs00_0000.
     */
    moveq   #0, %d0
    move.b  0(%a0), %d0
    tst.b   0x0CB2
    bne.s   1f
    lsl.l   #8, %d0
    lsl.l   #8, %d0
    lsl.l   #4, %d0
    movea.l %d0, %a1
    movea.l #0x00FF000C, %a2
    bra.s   2f
1:
    moveq   #24, %d1
    lsl.l   %d1, %d0
    or.l    #0xF0000000, %d0
    movea.l %d0, %a1
    movea.l #0x50FF000C, %a2
2:
    /* Verify ULPI ID (+0x0000 == "ULPI") and SCRATCH (+0x001C) R/W;
     * allow PMRD-only fallback if SYS_ROMDISK (+0x20, offset +0x14 from +0x0C) != 0.
     */
    move.l  0x0000(%a1), %d2
    cmp.l   #0x554C5049, %d2        /* 'ULPI' */
    bne.s   check_rd_fallback
    move.l  #0x504D3931, %d0        /* 'PM91' */
    move.l  %d0, 0x001C(%a1)
    move.l  0x001C(%a1), %d2
    cmp.l   %d0, %d2
    beq.s   id_ok
check_rd_fallback:
    tst.l   0x14(%a2)               /* SYS_ROMDISK */
    bne.s   id_ok_pmrd
    move.l  #0xBAD90001, (%a2)
    bra.s   pram_init
id_ok_pmrd:
    move.l  #0x504D3931, %d0
id_ok:
    move.l  %d0, (%a2)
pram_init:
    /* Disable ROM 20 s internal SCSI spin-up wait (PRAM[0x01] bit 7) */
    moveq   #0x01, %d0
    move.l  %d0, 4(%a2)             /* SYS_PRAM_ADDR */
    move.l  8(%a2), %d1             /* SYS_PRAM_DATA */
    btst    #7, %d1
    bne.s   pram_wait_ok
    ori.l   #0x80, %d1
    move.l  %d1, 8(%a2)
pram_wait_ok:
    /* Point DefaultStartup (PRAM[0x7A..0x7B]) at this dynamic slot sRsrcId 0x80 */
    moveq   #0x7A, %d0
    move.l  %d0, 4(%a2)
    move.l  8(%a2), %d1
    moveq   #0x7B, %d0
    move.l  %d0, 4(%a2)
    move.l  8(%a2), %d2
    moveq   #0, %d3
    move.b  0(%a0), %d3
    cmp.b   %d3, %d1
    bne.s   fix_default_startup
    cmp.b   #0x80, %d2
    beq.s   pram_startup_ok
fix_default_startup:
    cmp.b   #0xFF, %d1
    bne.s   write_slot_startup
    cmp.b   #0xD9, %d2
    bcs.s   write_slot_startup
    cmp.b   #0xDF, %d2
    bhi.s   write_slot_startup
    moveq   #0x79, %d0
    move.l  %d0, 4(%a2)
    andi.l  #0xFF, %d2
    move.l  %d2, 8(%a2)
write_slot_startup:
    moveq   #0x7A, %d0
    move.l  %d0, 4(%a2)
    move.l  %d3, 8(%a2)
    moveq   #0x7B, %d0
    move.l  %d0, 4(%a2)
    move.l  #0x80, 8(%a2)
pram_startup_ok:
    movem.l (%sp)+, %d0-%d3/%a1-%a2
    rts
