/* SPDX-License-Identifier: GPL-3.0-or-later */
/* PanoMac G2 68040 M1 Boot Stub
 * - Waits for DDR2 init_done
 * - Sweeps rd_tap 0..7 uncached at $03F0_0000 and picks midpoint passing tap
 * - Scans SPI flash (0x100000, fallback 0x0C0000 / 0x090000) for PMRM LZ4 payload
 * - Decompresses 1 MB Quadra 800 ROM into $4080_0000, verifies checksum 0xF1ACAD13
 * - Flushes 64 KB L1 cache, enables ROM WP + ROM overlay + L1 cache, jumps to $4080_002A
 */

#include <stdint.h>

extern int lz4_decompress_block(const uint8_t *src, uint32_t src_len,
                                uint8_t *dst, uint32_t max_dst_len);

#define SYS_CTRL      (*(volatile uint32_t *)0xF0010000U)
#define SYS_SCRATCH   (*(volatile uint32_t *)0xF001000CU)
#define SYS_ROMDISK   (*(volatile uint32_t *)0xF0010020U)

#define UART_DATA     (*(volatile uint32_t *)0xF0011010U)
#define UART_STAT     (*(volatile uint32_t *)0xF0011014U)

#define SPI_CTRL      (*(volatile uint32_t *)0xF0012000U)
#define SPI_STAT      (*(volatile uint32_t *)0xF0012004U)
#define SPI_XFER8     (*(volatile uint32_t *)0xF0012008U)
#define SPI_XFER32    (*(volatile uint32_t *)0xF001200CU)

#define SYS_BOOT_OVL  (1U << 0)
#define SYS_ROM_OVL   (1U << 1)
#define SYS_ROM_WP    (1U << 2)
#define SYS_CACHE_EN  (1U << 4)
#define SYS_FLUSH     (1U << 5)
#define SYS_SLOTC_EN  (1U << 13)
#define SYS_SLOTE_EN  (1U << 15)
#define SYS_TAP_SHIFT 8U
#define SYS_TAP_MASK  (7U << 8)
#define SYS_DDR2_RDY  (1U << 16)
#define SYS_FLUSHING  (1U << 17)

#define DDR2_CAL_BUF  ((volatile uint32_t *)0x03F00000U)
#define SPI_STAGING   ((uint8_t *)0x03D00000U)
#define MAC_ROM_DST   ((uint8_t *)0x40800000U)
#define MAC_ROM_HDR   ((volatile uint32_t *)0x40800000U)

#define PMRM_MAGIC     0x504D524DU
#define PMDR_MAGIC     0x504D4452U
#define PMDR_EXT_SLOTC 0x504D4331U
#define PMRD_MAGIC     0x504D5244U
#define FLASH_DECL_OFF 0x001B0000U
#define FLASH_RD_OFF   0x00200000U
#define MAX_RD_BYTES   (46U * 1024U * 1024U)
#define SYS_RD_FLASH   (1U << 30)
#define WLSC_MAGIC     0x574C5343U
#define MAX_ROM_BYTES  0x00100000U
#define RAM_TOP_WLSC  ((volatile uint32_t *)0x03FFFF80U)

static void uart_putc(char c)
{
    while (UART_STAT & 1U) {
    }
    UART_DATA = (uint32_t)(uint8_t)c;
}

static void uart_puts(const char *s)
{
    while (*s)
        uart_putc(*s++);
}

static void uart_hex32(uint32_t v)
{
    static const char hx[] = "0123456789ABCDEF";
    int i;
    for (i = 28; i >= 0; i -= 4)
        uart_putc(hx[(v >> i) & 0xFU]);
}

static void cache_flush_sync(void)
{
    SYS_CTRL |= SYS_FLUSH;
    while (SYS_CTRL & SYS_FLUSHING) {
    }
}

static void set_rd_tap(uint32_t tap)
{
    SYS_CTRL = (SYS_CTRL & ~SYS_TAP_MASK) | ((tap & 7U) << SYS_TAP_SHIFT);
}

static void spi_cs(int on)
{
    SPI_CTRL = (0U << 8) | (on ? 1U : 0U);
}

static uint32_t spi_tx32(uint32_t w)
{
    SPI_XFER32 = w;
    while (SPI_STAT & 1U) {
    }
    return SPI_XFER32;
}

static void spi_read(uint32_t off, uint8_t *dst, uint32_t len)
{
    uint32_t nwords = (len + 3U) >> 2;
    uint32_t *dw = (uint32_t *)dst;
    uint32_t i;

    spi_cs(1);
    while (SPI_STAT & 1U) {
    }
    spi_tx32(0x03000000U | (off & 0x00FFFFFFU));
    if (nwords > 0U) {
        SPI_XFER32 = 0xFFFFFFFFU;
        for (i = 0U; i + 1U < nwords; i++) {
            uint32_t w;
            while (SPI_STAT & 1U) {
            }
            w = SPI_XFER32;
            SPI_XFER32 = 0xFFFFFFFFU;
            dw[i] = w;
        }
        while (SPI_STAT & 1U) {
        }
        dw[nwords - 1U] = SPI_XFER32;
    }
    spi_cs(0);
}

static int calibrate_ddr2(void)
{
    static const uint32_t pat[4] = {
        0x55AA33CCU, 0xA55A2BADU, 0x12345678U, 0xF0E1D2C3U
    };
    uint32_t mask = 0U;
    uint32_t tap, i;
    int first = -1, last = -1;

    for (tap = 0U; tap < 8U; tap++) {
        int ok = 1;
        set_rd_tap(tap);
        for (i = 0U; i < 4U; i++)
            DDR2_CAL_BUF[i] = pat[i] ^ (tap * 0x01010101U);
        for (i = 0U; i < 4U; i++) {
            if (DDR2_CAL_BUF[i] != (pat[i] ^ (tap * 0x01010101U)))
                ok = 0;
        }
        if (ok) {
            mask |= (1U << tap);
            if (first < 0)
                first = (int)tap;
            last = (int)tap;
        }
    }
    if (first < 0)
        return -1;
    set_rd_tap((uint32_t)((first + last) / 2));
    return (int)mask;
}

static uint32_t verify_and_sum_rom(const uint8_t *p, uint32_t len, uint32_t *apple_out)
{
    const uint32_t *w = (const uint32_t *)p;
    uint32_t n = len >> 2;
    uint32_t wsum = 0U, asum = 0U, i;
    for (i = 0U; i < n; i++) {
        uint32_t v = w[i];
        wsum += v;
        if (i > 0U)
            asum += (v >> 16) + (v & 0xFFFFU);
    }
    *apple_out = asum;
    return wsum;
}

void boot_main(void)
{
    static const uint32_t offsets[3] = { 0x00100000U, 0x000C0000U, 0x00090000U };
    uint32_t hdr[4];
    uint32_t rom_off = 0U;
    uint32_t i;
    int cal, dec;

    uart_puts("[G2BOOT] PanoMac G2 M1\r\n");

    while (!(SYS_CTRL & SYS_DDR2_RDY)) {
    }

    cal = calibrate_ddr2();
    uart_puts("[G2BOOT] CAL=");
    uart_hex32((uint32_t)cal);
    uart_puts("\r\n");
    if (cal < 0) {
        SYS_SCRATCH = 0xDEAD0001U;
        return;
    }
    SYS_CTRL |= SYS_CACHE_EN;

    for (i = 0U; i < 3U; i++) {
        spi_read(offsets[i], (uint8_t *)hdr, 16U);
        if (hdr[0] == PMRM_MAGIC && hdr[1] > 0U && hdr[1] <= MAX_ROM_BYTES) {
            rom_off = offsets[i];
            break;
        }
    }
    if (rom_off == 0U) {
        uart_puts("[G2BOOT] NO PMRM\r\n");
        SYS_SCRATCH = 0xDEAD0002U;
        return;
    }

    uart_puts("[G2BOOT] SPI=");
    uart_hex32(rom_off);
    uart_puts(" RAW=");
    uart_hex32(hdr[1]);
    uart_puts(" LZ4=");
    uart_hex32(hdr[2]);
    uart_puts("\r\n");

    spi_read(rom_off + 16U, SPI_STAGING, hdr[2]);
    uart_puts("[G2BOOT] LZ4 DEC\r\n");
    dec = lz4_decompress_block(SPI_STAGING, hdr[2], MAC_ROM_DST, hdr[1]);
    if (dec != (int)hdr[1]) {
        uart_puts("[G2BOOT] LZ4 ERR\r\n");
        SYS_SCRATCH = 0xDEAD0003U;
        return;
    }

    uint32_t apple_sum = 0U;
    if (verify_and_sum_rom(MAC_ROM_DST, hdr[1], &apple_sum) != hdr[3]) {
        uart_puts("[G2BOOT] SUM ERR\r\n");
        SYS_SCRATCH = 0xDEAD0004U;
        return;
    }

    /* Unpack optional Slot $E (.PanoUSB) and Slot $C (.PanoQD) Decl ROMs at 0x1B0000 (rom_wp == 0) */
    {
        uint32_t pmdr[8];
        spi_read(FLASH_DECL_OFF, (uint8_t *)pmdr, 32U);
        if (pmdr[0] == PMDR_MAGIC) {
            if (pmdr[1] > 0U && pmdr[1] <= 65536U && (pmdr[1] & 3U) == 0U &&
                pmdr[2] > 0U && pmdr[2] <= 65536U) {
                uint8_t *dst = (uint8_t *)(uintptr_t)(0xFF000000U - pmdr[1]);
                uint32_t asum_unused = 0U;
                SYS_CTRL |= SYS_SLOTE_EN;
                spi_read(FLASH_DECL_OFF + 32U, SPI_STAGING, pmdr[2]);
                if (lz4_decompress_block(SPI_STAGING, pmdr[2], dst, pmdr[1]) == (int)pmdr[1] &&
                    verify_and_sum_rom(dst, pmdr[1], &asum_unused) == pmdr[3]) {
                    uart_puts("[G2BOOT] SLOTE OK\r\n");
                } else {
                    SYS_CTRL &= ~SYS_SLOTE_EN;
                    uart_puts("[G2BOOT] SLOTE ERR\r\n");
                }
            }
            if (pmdr[7] == PMDR_EXT_SLOTC) {
                uint32_t sc_hdr[3];
                uint32_t sc_off = FLASH_DECL_OFF + 32U + ((pmdr[2] + 3U) & ~3U) + ((pmdr[5] + 3U) & ~3U);
                spi_read(sc_off, (uint8_t *)sc_hdr, 12U);
                if (sc_hdr[0] > 0U && sc_hdr[0] <= 65536U && (sc_hdr[0] & 3U) == 0U &&
                    sc_hdr[1] > 0U && sc_hdr[1] <= 65536U) {
                    uint8_t *dst = (uint8_t *)(uintptr_t)(0xFD000000U - sc_hdr[0]);
                    uint32_t asum_unused = 0U;
                    SYS_CTRL |= SYS_SLOTC_EN;
                    spi_read(sc_off + 12U, SPI_STAGING, sc_hdr[1]);
                    if (lz4_decompress_block(SPI_STAGING, sc_hdr[1], dst, sc_hdr[0]) == (int)sc_hdr[0] &&
                        verify_and_sum_rom(dst, sc_hdr[0], &asum_unused) == sc_hdr[2]) {
                        uart_puts("[G2BOOT] SLOTC OK\r\n");
                    } else {
                        SYS_CTRL &= ~SYS_SLOTC_EN;
                        uart_puts("[G2BOOT] SLOTC ERR\r\n");
                    }
                }
            }
        }
    }

    /* Probe optional PMRD ROMDisk header at 0x200000 for deferred 'R' boot */
    {
        uint32_t rdh[4];
        spi_read(FLASH_RD_OFF, (uint8_t *)rdh, 16U);
        if (rdh[0] == PMRD_MAGIC && rdh[1] > 0U && (rdh[1] & 511U) == 0U &&
            rdh[1] <= MAX_RD_BYTES && rdh[2] > 0U) {
            SYS_ROMDISK = (rdh[1] >> 9) | SYS_RD_FLASH;
            uart_puts("[G2BOOT] PMRD OK\r\n");
        }
    }

    /* Seed Apple 'WLSC' warm-start magic at top of 64 MB RAM so ROM skips the
     * destructive 64 MB march test (same approach as G1 boot_main.c). */
    for (i = 0U; i < 32U; i++)
        RAM_TOP_WLSC[i] = WLSC_MAGIC;

    uart_puts("[G2BOOT] ROMHDR=");
    uart_hex32(MAC_ROM_HDR[0]);
    uart_puts(" APPLE=");
    uart_hex32(apple_sum);
    uart_puts("\r\n");

    cache_flush_sync();
    SYS_SCRATCH = apple_sum;

    /* Enable ROM WP + 64 KB L1 cache, drop boot and ROM overlays so RAM starts at $0 */
    uint32_t ctrl = SYS_CTRL;
    ctrl &= ~(SYS_BOOT_OVL | SYS_ROM_OVL);
    ctrl |= SYS_ROM_WP | SYS_CACHE_EN;
    SYS_CTRL = ctrl;

    /* Jump to Quadra 800 ROM reset entry. Leave 0x0CFC clear so the startup chime plays;
     * RAM_TOP_WLSC at 0x03FFFF80 already skips the 64 MB RAM march test. */
    uint32_t entry = 0x40800000U | (MAC_ROM_HDR[1] & 0x000FFFFFU);
    uart_puts("[G2BOOT] JMP 4080002A\r\n");
    __asm__ volatile(
        "move.l %0, %%a0\n\t"
        "jmp (%%a0)"
        :
        : "r"(entry)
        : "a0", "memory"
    );
}
