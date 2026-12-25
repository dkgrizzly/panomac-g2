/* SPDX-License-Identifier: GPL-3.0-or-later */
/* 68020/68040 PIC ULPI USB 2.0 HS/FS/LS Host Controller Driver for PanoMac G2 */

#include "usb9_state.h"

#define ULPI_ID_OFF        0x0000u
#define ULPI_CTRL_OFF      0x0004u
#define ULPI_STAT_OFF      0x0008u
#define ULPI_PHY_OFF       0x000Cu
#define ULPI_XFER_OFF      0x0010u
#define ULPI_SPLIT_OFF     0x0014u
#define ULPI_XSTAT_OFF     0x0018u
#define ULPI_SCRATCH_OFF   0x001Cu
#define ULPI_DMA_ADDR_OFF  0x0020u
#define ULPI_DMA_CTRL_OFF  0x0024u
#define ULPI_TX_BUF_OFF    0x0400u
#define ULPI_RX_BUF_OFF    0x0800u

#define ULPI_ID_MAGIC      0x554C5049u /* 'ULPI' */

#define ULPI_CTRL_PHY_RST  (1u << 0)
#define ULPI_CTRL_SOF_EN   (1u << 2)
#define ULPI_CTRL_LS_PRE   (1u << 3)
#define ULPI_CTRL_HS_MODE  (1u << 4)
#define ULPI_CTRL_CHIRP_GO (1u << 5)

#define ULPI_STAT_BUSY     (1u << 0)
#define ULPI_STAT_LINE_MSK (3u << 1)
#define ULPI_STAT_RX_OK    (1u << 4)
#define ULPI_STAT_RX_TMO   (1u << 5)
#define ULPI_STAT_RX_CRC_E (1u << 6)
#define ULPI_STAT_HS_OK    (1u << 7)
#define ULPI_STAT_PID_SH   8u

#define ULPI_XSTAT_LEN_MSK 0x3FFu
#define ULPI_XSTAT_HS_OK   (1u << 13)
#define ULPI_XSTAT_HS_ACT  (1u << 14)

#define ULPI_DMA_BUSY      (1u << 0)
#define ULPI_DMA_TX        (1u << 16)
#define ULPI_DMA_BSWAP     (1u << 17)
#define ULPI_DMA_CAP       (1u << 31)

#define PID_OUT            0x1u
#define PID_ACK            0x2u
#define PID_DATA0          0x3u
#define PID_PING           0x4u
#define PID_NYET           0x6u
#define PID_IN             0x9u
#define PID_NAK            0xAu
#define PID_DATA1          0xBu
#define PID_SETUP          0xDu
#define PID_STALL          0xEu

#define SYS_TIME_US_OFF    0x001Cu

static inline uint32_t ulpi_rd32(const usb9_state_t *st, uint32_t off)
{
    return *(volatile uint32_t *)(usb9_slot_base(st->slot) + off);
}

static inline void ulpi_wr32(const usb9_state_t *st, uint32_t off, uint32_t val)
{
    *(volatile uint32_t *)(usb9_slot_base(st->slot) + off) = val;
}

static inline uint32_t time_us(void)
{
    return *(volatile uint32_t *)(usb9_sys_base() + SYS_TIME_US_OFF);
}

static void delay_us(uint32_t us)
{
    uint32_t t0 = time_us();
    while ((uint32_t)(time_us() - t0) < us) {
    }
}

void usb_delay_ms(uint32_t ms)
{
    delay_us(ms * 1000u);
}

static void mem_zero(void *dst, uint32_t n)
{
    uint8_t *p = (uint8_t *)dst;
    for (uint32_t i = 0u; i < n; i++)
        p[i] = 0u;
}

#if PANOMAC_UART_DEBUG
__attribute__((noinline))
static uint8_t usb_dbg_on(void)
{
    return pm_dbg_enabled(usb9_sys_base());
}

static void usb_uart_putc_raw(char c)
{
    uint32_t base = usb9_gpio_base();
    while ((*(volatile uint32_t *)(base + 0x14u)) & 1u) {
    }
    *(volatile uint32_t *)(base + 0x10u) = (uint32_t)(uint8_t)c;
}

void usb_uart_puts(const char *s)
{
    if (!usb_dbg_on())
        return;
    while (*s)
        usb_uart_putc_raw(*s++);
}

void usb_uart_hex(uint32_t v, uint8_t digits)
{
    static const char hex[] = "0123456789abcdef";
    if (!usb_dbg_on())
        return;
    for (int8_t i = (int8_t)(digits - 1u); i >= 0; i--)
        usb_uart_putc_raw(hex[(v >> ((uint8_t)i * 4u)) & 0x0Fu]);
}

void usb_uart_dec(uint32_t v)
{
    char buf[10];
    uint8_t n = 0u;
    if (!usb_dbg_on())
        return;
    if (v == 0u) {
        usb_uart_putc_raw('0');
        return;
    }
    while (v > 0u && n < (uint8_t)sizeof(buf)) {
        buf[n++] = (char)('0' + (v % 10u));
        v /= 10u;
    }
    while (n > 0u)
        usb_uart_putc_raw(buf[--n]);
}
#endif

static int ulpi_wait_idle(const usb9_state_t *st, uint32_t timeout_us)
{
    uint32_t t0 = time_us();
    while (ulpi_rd32(st, ULPI_STAT_OFF) & ULPI_STAT_BUSY) {
        if ((uint32_t)(time_us() - t0) > timeout_us)
            return -1;
    }
    return 0;
}

static int ulpi_dma_wait_idle(const usb9_state_t *st, uint32_t timeout_us)
{
    uint32_t t0 = time_us();
    while (ulpi_rd32(st, ULPI_DMA_CTRL_OFF) & ULPI_DMA_BUSY) {
        if ((uint32_t)(time_us() - t0) > timeout_us)
            return -1;
    }
    return 0;
}

static int ulpi_phy_write(const usb9_state_t *st, uint8_t addr, uint8_t val)
{
    if (ulpi_wait_idle(st, 3000u) != 0)
        return -1;
    ulpi_wr32(st, ULPI_PHY_OFF, (((uint32_t)addr & 0x3Fu) << 8) | val);
    return ulpi_wait_idle(st, 3000u);
}

static int ulpi_phy_read(const usb9_state_t *st, uint8_t addr)
{
    if (ulpi_wait_idle(st, 3000u) != 0)
        return -1;
    ulpi_wr32(st, ULPI_PHY_OFF, (1u << 14) | (((uint32_t)addr & 0x3Fu) << 8));
    if (ulpi_wait_idle(st, 3000u) != 0)
        return -1;
    return (int)(ulpi_rd32(st, ULPI_PHY_OFF) & 0xFFu);
}

static int can_dma_buf(const usb9_state_t *st, const void *buf, uint32_t len)
{
    uint32_t a = (uint32_t)(uintptr_t)buf;
    if (!st->bus.has_hw_dma)
        return 0;
    if (len < 16u || (len & 15u) != 0u || len > 512u)
        return 0;
    if ((a & 15u) != 0u)
        return 0;
    if (!usb9_mmu32())
        return (a + len <= 0x00800000u);
    return (a + len <= 0x04000000u);
}

static void ulpi_wr_tx(const usb9_state_t *st, const uint8_t *src, uint32_t len)
{
    if (len == 0u)
        return;
    if (can_dma_buf(st, src, len)) {
        uint32_t bursts = len >> 4;
        ulpi_wr32(st, ULPI_DMA_ADDR_OFF, (uint32_t)(uintptr_t)src);
        ulpi_wr32(st, ULPI_DMA_CTRL_OFF, ULPI_DMA_BSWAP | ULPI_DMA_TX | bursts);
        if (ulpi_dma_wait_idle(st, 5000u) == 0)
            return;
    }
    uint32_t words = (len + 3u) >> 2;
    for (uint32_t i = 0u; i < words; i++) {
        uint32_t b0 = (i * 4u + 0u < len) ? src[i * 4u + 0u] : 0u;
        uint32_t b1 = (i * 4u + 1u < len) ? src[i * 4u + 1u] : 0u;
        uint32_t b2 = (i * 4u + 2u < len) ? src[i * 4u + 2u] : 0u;
        uint32_t b3 = (i * 4u + 3u < len) ? src[i * 4u + 3u] : 0u;
        ulpi_wr32(st, ULPI_TX_BUF_OFF + (i << 2), b0 | (b1 << 8) | (b2 << 16) | (b3 << 24));
    }
}

static void ulpi_rd_rx(const usb9_state_t *st, uint8_t *dst, uint32_t len)
{
    if (len == 0u || !dst)
        return;
    if (can_dma_buf(st, dst, len)) {
        uint32_t bursts = len >> 4;
        ulpi_wr32(st, ULPI_DMA_ADDR_OFF, (uint32_t)(uintptr_t)dst);
        ulpi_wr32(st, ULPI_DMA_CTRL_OFF, ULPI_DMA_BSWAP | bursts);
        if (ulpi_dma_wait_idle(st, 5000u) == 0)
            return;
    }
    uint32_t words = (len + 3u) >> 2;
    for (uint32_t i = 0u; i < words; i++) {
        uint32_t w = ulpi_rd32(st, ULPI_RX_BUF_OFF + (i << 2));
        if (i * 4u + 0u < len) dst[i * 4u + 0u] = (uint8_t)(w & 0xFFu);
        if (i * 4u + 1u < len) dst[i * 4u + 1u] = (uint8_t)((w >> 8) & 0xFFu);
        if (i * 4u + 2u < len) dst[i * 4u + 2u] = (uint8_t)((w >> 16) & 0xFFu);
        if (i * 4u + 3u < len) dst[i * 4u + 3u] = (uint8_t)((w >> 24) & 0xFFu);
    }
}

static uint32_t encode_xfer_cmd(uint16_t len, uint8_t ep, uint8_t addr,
                                uint8_t pid, uint8_t dt, uint8_t has_data,
                                uint8_t send_ack, uint8_t use_split)
{
    uint32_t l = (len > 512u) ? 512u : (uint32_t)len;
    return (l & 0x7Fu) |
           (((uint32_t)ep & 0xFu) << 7) |
           (((uint32_t)addr & 0x7Fu) << 11) |
           (((uint32_t)pid & 0xFu) << 18) |
           (dt ? (1u << 22) : 0u) |
           (has_data ? (1u << 23) : 0u) |
           (send_ack ? (1u << 24) : 0u) |
           (((l >> 7) & 0x7u) << 25) |
           (use_split ? (1u << 28) : 0u);
}

static int ulpi_pkt_xfer(usb9_state_t *st, const usb_device_t *dev,
                         uint8_t ep, uint8_t pid, uint8_t ept,
                         uint8_t *dt_io, void *buf, uint16_t len,
                         uint32_t nak_timeout_us)
{
    uint8_t dt = dt_io ? (*dt_io & 1u) : 0u;
    uint8_t has_data = (pid == PID_SETUP || pid == PID_OUT) ? 1u : 0u;
    uint8_t is_hs_root = (st->bus.root_speed == USB_SPEED_HIGH) ? 1u : 0u;
    uint8_t use_split = (is_hs_root && dev && dev->speed != USB_SPEED_HIGH && dev->tt_hub != 0u) ? 1u : 0u;
    uint32_t t0 = time_us();
    uint32_t ctrl = ulpi_rd32(st, ULPI_CTRL_OFF) & ~(ULPI_CTRL_LS_PRE | ULPI_CTRL_CHIRP_GO | (1u << 7));
    if (!is_hs_root && dev && dev->speed == USB_SPEED_LOW)
        ctrl |= ULPI_CTRL_LS_PRE;
    ulpi_wr32(st, ULPI_CTRL_OFF, ctrl);

    if (has_data && len > 0u)
        ulpi_wr_tx(st, (const uint8_t *)buf, len);

    for (;;) {
        if (ulpi_wait_idle(st, 5000u) != 0)
            return -1;

        if (use_split) {
            uint8_t s_bit = (dev->speed == USB_SPEED_LOW) ? 1u : 0u;
            uint32_t spl_ss = ((uint32_t)dev->tt_hub & 0x7Fu) |
                              (((uint32_t)dev->tt_port & 0x7Fu) << 8) |
                              ((uint32_t)s_bit << 16) |
                              (((uint32_t)ept & 3u) << 17);
            ulpi_wr32(st, ULPI_SPLIT_OFF, spl_ss);
            ulpi_wr32(st, ULPI_XFER_OFF,
                      encode_xfer_cmd(len, ep, dev->addr, pid, dt, has_data, 0u, 1u));
            if (ulpi_wait_idle(st, 10000u) != 0)
                return -1;

            uint32_t ss_st = ulpi_rd32(st, ULPI_STAT_OFF);
            uint8_t ss_pid = (uint8_t)((ss_st >> ULPI_STAT_PID_SH) & 0xFu);
            if (!(ss_st & ULPI_STAT_RX_OK) || (ss_st & (ULPI_STAT_RX_TMO | ULPI_STAT_RX_CRC_E)) ||
                ss_pid == PID_NAK) {
                if (nak_timeout_us == 0u)
                    return 0;
                if ((uint32_t)(time_us() - t0) >= nak_timeout_us)
                    return -1;
                delay_us(50u);
                continue;
            }
            if (ss_pid == PID_STALL)
                return -2;

            /* CSPLIT phase */
            uint32_t spl_cs = spl_ss | (1u << 7);
            ulpi_wr32(st, ULPI_SPLIT_OFF, spl_cs);
            for (uint32_t cs_try = 0u; cs_try < 32u; cs_try++) {
                ulpi_wr32(st, ULPI_XFER_OFF,
                          encode_xfer_cmd(0u, ep, dev->addr, pid, dt, 0u, 0u, 1u));
                if (ulpi_wait_idle(st, 10000u) != 0)
                    return -1;
                uint32_t cs_st = ulpi_rd32(st, ULPI_STAT_OFF);
                uint8_t cs_pid = (uint8_t)((cs_st >> ULPI_STAT_PID_SH) & 0xFu);
                if (!(cs_st & ULPI_STAT_RX_OK) || (cs_st & (ULPI_STAT_RX_TMO | ULPI_STAT_RX_CRC_E))) {
                    delay_us(20u);
                    continue;
                }
                if (cs_pid == PID_NYET) {
                    delay_us(20u);
                    continue;
                }
                if (cs_pid == PID_STALL)
                    return -2;
                if (cs_pid == PID_NAK) {
                    if (nak_timeout_us == 0u)
                        return 0;
                    if ((uint32_t)(time_us() - t0) >= nak_timeout_us)
                        return -1;
                    break;
                }
                if (has_data && cs_pid == PID_ACK) {
                    if (dt_io) *dt_io = (uint8_t)(dt ^ 1u);
                    return (int)len;
                }
                if (!has_data && (cs_pid == PID_DATA0 || cs_pid == PID_DATA1)) {
                    uint16_t rx_len = (uint16_t)(ulpi_rd32(st, ULPI_XSTAT_OFF) & ULPI_XSTAT_LEN_MSK);
                    if (rx_len > len) rx_len = len;
                    if (rx_len > 0u && buf)
                        ulpi_rd_rx(st, (uint8_t *)buf, rx_len);
                    if (dt_io) *dt_io = (uint8_t)(dt ^ 1u);
                    return (int)rx_len;
                }
                break;
            }
            if (nak_timeout_us == 0u)
                return 0;
            if ((uint32_t)(time_us() - t0) >= nak_timeout_us)
                return -1;
            continue;
        }

        /* Direct HS/FS/LS transaction */
        ulpi_wr32(st, ULPI_XFER_OFF,
                  encode_xfer_cmd(len, ep, dev ? dev->addr : 0u, pid, dt,
                                  has_data, (pid == PID_IN) ? 1u : 0u, 0u));
        if (ulpi_wait_idle(st, 10000u) != 0)
            return -1;

        uint32_t sr = ulpi_rd32(st, ULPI_STAT_OFF);
        uint8_t rx_pid = (uint8_t)((sr >> ULPI_STAT_PID_SH) & 0xFu);
        if (!(sr & ULPI_STAT_RX_OK) || (sr & (ULPI_STAT_RX_TMO | ULPI_STAT_RX_CRC_E))) {
            if (nak_timeout_us == 0u)
                return 0;
            if ((uint32_t)(time_us() - t0) >= nak_timeout_us)
                return -1;
            delay_us(50u);
            continue;
        }
        if (rx_pid == PID_STALL)
            return -2;
        if (rx_pid == PID_NAK) {
            if (nak_timeout_us == 0u)
                return 0;
            if ((uint32_t)(time_us() - t0) >= nak_timeout_us)
                return -1;
            delay_us(40u);
            continue;
        }
        if (has_data) {
            if (rx_pid == PID_ACK || rx_pid == PID_NYET) {
                if (dt_io) *dt_io = (uint8_t)(dt ^ 1u);
                if (rx_pid == PID_NYET && is_hs_root && ept == 2u) {
                    /* PING until ACK */
                    for (uint32_t pt = 0u; pt < 1000u; pt++) {
                        ulpi_wr32(st, ULPI_XFER_OFF,
                                  encode_xfer_cmd(0u, ep, dev ? dev->addr : 0u, PID_PING, 0u, 0u, 0u, 0u));
                        if (ulpi_wait_idle(st, 10000u) != 0)
                            return -1;
                        uint32_t pr = ulpi_rd32(st, ULPI_STAT_OFF);
                        uint8_t ppid = (uint8_t)((pr >> ULPI_STAT_PID_SH) & 0xFu);
                        if ((pr & ULPI_STAT_RX_OK) && ppid == PID_ACK)
                            break;
                        if (ppid == PID_STALL)
                            return -2;
                        delay_us(20u);
                    }
                }
                return (int)len;
            }
            if (nak_timeout_us == 0u) return 0;
            if ((uint32_t)(time_us() - t0) >= nak_timeout_us) return -1;
            delay_us(50u);
            continue;
        } else {
            if (rx_pid != PID_DATA0 && rx_pid != PID_DATA1) {
                if (nak_timeout_us == 0u) return 0;
                if ((uint32_t)(time_us() - t0) >= nak_timeout_us) return -1;
                delay_us(50u);
                continue;
            }
            uint16_t rx_len = (uint16_t)(ulpi_rd32(st, ULPI_XSTAT_OFF) & ULPI_XSTAT_LEN_MSK);
            if (rx_len > len) rx_len = len;
            if (rx_len > 0u && buf)
                ulpi_rd_rx(st, (uint8_t *)buf, rx_len);
            if (dt_io) *dt_io = (uint8_t)(dt ^ 1u);
            return (int)rx_len;
        }
    }
}

int usb_ctrl_xfer(usb9_state_t *st, const usb_device_t *dev,
                  uint8_t bmRequestType, uint8_t bRequest,
                  uint16_t wValue, uint16_t wIndex,
                  void *data, uint16_t wLength)
{
    uint8_t setup[8];
    uint8_t dt = 0u;
    setup[0] = bmRequestType;
    setup[1] = bRequest;
    setup[2] = (uint8_t)(wValue & 0xFFu);
    setup[3] = (uint8_t)(wValue >> 8);
    setup[4] = (uint8_t)(wIndex & 0xFFu);
    setup[5] = (uint8_t)(wIndex >> 8);
    setup[6] = (uint8_t)(wLength & 0xFFu);
    setup[7] = (uint8_t)(wLength >> 8);

    int rc = ulpi_pkt_xfer(st, dev, 0u, PID_SETUP, 0u, &dt, setup, 8u, 200000u);
    if (rc < 0)
        return rc;

    uint16_t mps = (dev && dev->ep0_mps >= 8u && dev->ep0_mps <= 64u) ? dev->ep0_mps : 64u;
    uint8_t dir_in = (bmRequestType & 0x80u) ? 1u : 0u;
    uint32_t done = 0u;
    dt = 1u;
    while (done < wLength) {
        uint16_t chunk = (uint16_t)((wLength - done > mps) ? mps : (wLength - done));
        rc = ulpi_pkt_xfer(st, dev, 0u, dir_in ? PID_IN : PID_OUT, 0u,
                           &dt, (uint8_t *)data + done, chunk, 200000u);
        if (rc < 0)
            return rc;
        done += (uint32_t)rc;
        if ((uint16_t)rc < chunk)
            break;
    }

    dt = 1u;
    rc = ulpi_pkt_xfer(st, dev, 0u, dir_in ? PID_OUT : PID_IN, 0u, &dt, 0, 0u, 200000u);
    if (rc < 0)
        return rc;
    return dir_in ? (int)done : (int)wLength;
}

int usb_bulk_xfer(usb9_state_t *st, usb_device_t *dev, uint8_t ep, uint8_t dir_in,
                  uint16_t mps, uint8_t *dt_io, void *data, uint32_t len)
{
    uint32_t done = 0u;
    uint16_t eff_mps = (mps >= 8u && mps <= 512u) ? mps : 512u;
    uint8_t  pid = dir_in ? PID_IN : PID_OUT;

    while (done < len) {
        uint16_t chunk = (uint16_t)((len - done > eff_mps) ? eff_mps : (len - done));
        int rc = ulpi_pkt_xfer(st, dev, ep, pid, 2u, dt_io,
                               (uint8_t *)data + done, chunk, 500000u);
        if (rc < 0)
            return rc;
        done += (uint32_t)rc;
        if (dir_in && (uint16_t)rc < chunk)
            break;
    }
    return (int)done;
}

int usb_int_in_arm_slot(usb9_state_t *st, usb_device_t *dev, uint8_t ep_idx, uint8_t slot)
{
    (void)st; (void)dev; (void)ep_idx; (void)slot;
    return 0;
}

int usb_int_in_poll_slot(usb9_state_t *st, usb_device_t *dev, uint8_t ep_idx, uint8_t slot,
                         void *buf, uint16_t max_len)
{
    (void)slot;
    if (!dev || ep_idx >= dev->hid_ep_count)
        return 0;
    usb_hid_ep_t *hep = &dev->hid_eps[ep_idx];
    uint16_t req = (hep->mps_in > 0u && hep->mps_in < max_len) ? hep->mps_in : max_len;
    if (req > 64u) req = 64u;
    return ulpi_pkt_xfer(st, dev, hep->ep_in, PID_IN, 3u, &hep->dt_in, buf, req, 0u);
}

int usb_int_in_xfer_once(usb9_state_t *st, usb_device_t *dev, uint8_t ep, uint16_t mps,
                         uint8_t interval, uint8_t *dt_io, void *buf, uint16_t len,
                         uint32_t timeout_ms)
{
    (void)interval;
    uint16_t req = (mps > 0u && mps < len) ? mps : len;
    return ulpi_pkt_xfer(st, dev, ep, PID_IN, 3u, dt_io, buf, req, timeout_ms * 1000u);
}

void usb_int_in_clear_slots(usb9_state_t *st)
{
    if (st) {
        st->bus.int_active_mask = 0u;
        st->bus.int_done_latch  = 0u;
    }
}

static uint16_t rd16_le(const uint8_t *p)
{
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static void parse_config_desc(usb_device_t *dev, const uint8_t *cfg, uint16_t total)
{
    uint16_t pos = 0u;
    uint8_t  cur_if = 0u, cur_cls = 0u, cur_sub = 0u, cur_pro = 0u;
    int8_t   cur_hid_idx = -1;

    while (pos + 2u <= total) {
        uint8_t dlen  = cfg[pos];
        uint8_t dtype = cfg[pos + 1u];
        if (dlen < 2u || pos + dlen > total)
            break;
        if (dtype == 0x04u && dlen >= 9u) {
            cur_if  = cfg[pos + 2u];
            cur_cls = cfg[pos + 5u];
            cur_sub = cfg[pos + 6u];
            cur_pro = cfg[pos + 7u];
            cur_hid_idx = -1;
            if (cur_cls == 0x08u && (cur_sub == 0x06u || cur_sub == 0x04u) && !dev->has_msc) {
                dev->has_msc      = 1u;
                dev->msc_iface    = cur_if;
                dev->msc_subclass = cur_sub;
                dev->msc_proto    = cur_pro;
            } else if (cur_cls == 0x03u && dev->hid_ep_count < USB_MAX_HID_EPS) {
                cur_hid_idx = (int8_t)dev->hid_ep_count++;
                dev->has_hid = 1u;
                dev->hid_eps[cur_hid_idx].iface    = cur_if;
                dev->hid_eps[cur_hid_idx].subclass = cur_sub;
                dev->hid_eps[cur_hid_idx].proto    = cur_pro;
            }
        } else if (dtype == 0x21u && dlen >= 9u && cur_hid_idx >= 0) {
            dev->hid_eps[cur_hid_idx].rdesc_len = rd16_le(cfg + pos + 7u);
        } else if (dtype == 0x05u && dlen >= 7u) {
            uint8_t  ea   = cfg[pos + 2u];
            uint8_t  attr = cfg[pos + 3u] & 3u;
            uint16_t mps  = rd16_le(cfg + pos + 4u) & 0x07FFu;
            uint8_t  iv   = cfg[pos + 6u];
            if (cur_cls == 0x08u && attr == 2u) {
                if (ea & 0x80u) {
                    dev->msc_ep_in  = ea & 0x0Fu;
                    dev->msc_mps_in = mps;
                } else {
                    dev->msc_ep_out  = ea & 0x0Fu;
                    dev->msc_mps_out = mps;
                }
            } else if (cur_cls == 0x08u && attr == 3u && (ea & 0x80u)) {
                dev->msc_ep_int   = ea & 0x0Fu;
                dev->msc_mps_int  = mps;
                dev->msc_interval = iv;
            } else if (cur_cls == 0x03u && cur_hid_idx >= 0 && attr == 3u && (ea & 0x80u)) {
                dev->hid_eps[cur_hid_idx].ep_in    = ea & 0x0Fu;
                dev->hid_eps[cur_hid_idx].mps_in   = mps;
                dev->hid_eps[cur_hid_idx].interval = iv;
            }
        }
        pos += dlen;
    }
}

static int enum_device(usb9_state_t *st, uint8_t new_addr, uint8_t speed,
                       uint8_t parent_addr, uint8_t parent_port,
                       uint8_t tt_hub, uint8_t tt_port)
{
    if (st->bus.dev_count >= USB_MAX_DEVS)
        return -1;

    uint8_t idx = st->bus.dev_count;
    usb_device_t *dev = &st->bus.devs[idx];
    mem_zero(dev, (uint32_t)sizeof(*dev));
    dev->addr        = 0u;
    dev->speed       = speed;
    dev->parent_addr = parent_addr;
    dev->parent_port = parent_port;
    dev->tt_hub      = tt_hub;
    dev->tt_port     = tt_port;
    dev->ep0_mps     = (speed == USB_SPEED_LOW) ? 8u : 64u;

    uint8_t desc[18];
    int rc = usb_ctrl_xfer(st, dev, 0x80u, 0x06u, 0x0100u, 0u, desc, 8u);
    if (rc < 8)
        return -1;
    dev->ep0_mps = (desc[7] >= 8u && desc[7] <= 64u) ? desc[7] : 64u;

    rc = usb_ctrl_xfer(st, dev, 0x00u, 0x05u, new_addr, 0u, 0, 0u);
    if (rc < 0)
        return -1;
    dev->addr = new_addr;
    delay_us(200u);

    rc = usb_ctrl_xfer(st, dev, 0x80u, 0x06u, 0x0100u, 0u, desc, 18u);
    if (rc < 18)
        return -1;
    dev->vid = rd16_le(desc + 8u);
    dev->pid = rd16_le(desc + 10u);
    if (desc[4] == 0x09u)
        dev->is_hub = 1u;

    uint8_t cfg[256];
    rc = usb_ctrl_xfer(st, dev, 0x80u, 0x06u, 0x0200u, 0u, cfg, 9u);
    if (rc < 9)
        return -1;
    uint16_t total = rd16_le(cfg + 2u);
    if (total > (uint16_t)sizeof(cfg)) total = (uint16_t)sizeof(cfg);
    rc = usb_ctrl_xfer(st, dev, 0x80u, 0x06u, 0x0200u, 0u, cfg, total);
    if (rc < 9)
        return -1;
    parse_config_desc(dev, cfg, (uint16_t)rc);

    uint8_t cfg_val = cfg[5] ? cfg[5] : 1u;
    (void)usb_ctrl_xfer(st, dev, 0x00u, 0x09u, cfg_val, 0u, 0, 0u);

    if (dev->has_hid) {
        for (uint8_t h = 0u; h < dev->hid_ep_count; h++) {
            if (dev->hid_eps[h].subclass == 1u)
                (void)usb_ctrl_xfer(st, dev, 0x21u, 0x0Bu, 0u, dev->hid_eps[h].iface, 0, 0u); /* SET_PROTOCOL(boot) */
            (void)usb_ctrl_xfer(st, dev, 0x21u, 0x0Au, 0u, dev->hid_eps[h].iface, 0, 0u); /* SET_IDLE(0) */
        }
        if (st->bus.hid_idx < 0)
            st->bus.hid_idx = (int8_t)idx;
    }
    if (dev->has_msc && st->bus.msc_idx < 0)
        st->bus.msc_idx = (int8_t)idx;

    if (dev->is_hub) {
        uint8_t hdesc[16];
        rc = usb_ctrl_xfer(st, dev, 0xA0u, 0x06u, 0x2900u, 0u, hdesc, 9u);
        dev->hub_ports = (rc >= 3 && hdesc[2] <= 8u) ? hdesc[2] : 0u;
    }

    st->bus.dev_count++;
    usb_uart_puts("ULPI dev ");
    usb_uart_dec(dev->addr);
    usb_uart_puts(dev->is_hub ? " HUB\r\n" : (dev->has_msc ? " MSC\r\n" : " HID\r\n"));
    return (int)idx;
}

int usb_scan_bus(usb9_state_t *st)
{
    st->bus.dev_count = 0u;
    st->bus.msc_idx   = -1;
    st->bus.hid_idx   = -1;

    uint8_t next_addr = 1u;
    int root_idx = enum_device(st, next_addr++, st->bus.root_speed, 0u, 0u, 0u, 0u);
    if (root_idx < 0)
        return 0;

    usb_device_t *hub = &st->bus.devs[root_idx];
    if (!hub->is_hub || hub->hub_ports == 0u)
        return (int)st->bus.dev_count;

    uint8_t hub_addr = hub->addr;
    uint8_t nports   = hub->hub_ports;
    for (uint8_t p = 1u; p <= nports; p++)
        (void)usb_ctrl_xfer(st, hub, 0x23u, 0x03u, 8u, p, 0, 0u); /* PORT_POWER */
    delay_us(200u);

    for (uint8_t p = 1u; p <= nports && st->bus.dev_count < USB_MAX_DEVS; p++) {
        uint8_t pst[4] = {0, 0, 0, 0};
        if (usb_ctrl_xfer(st, hub, 0xA3u, 0x00u, 0u, p, pst, 4u) < 4)
            continue;
        if (!(pst[0] & 1u))
            continue;

        (void)usb_ctrl_xfer(st, hub, 0x23u, 0x03u, 4u, p, 0, 0u); /* PORT_RESET */
        delay_us(500u);
        (void)usb_ctrl_xfer(st, hub, 0x23u, 0x01u, 20u, p, 0, 0u); /* C_PORT_RESET */
        if (usb_ctrl_xfer(st, hub, 0xA3u, 0x00u, 0u, p, pst, 4u) < 4)
            continue;

        uint8_t pspd = (pst[1] & 0x04u) ? USB_SPEED_HIGH :
                       (pst[1] & 0x02u) ? USB_SPEED_LOW  : USB_SPEED_FULL;
        uint8_t tt_h = (st->bus.root_speed == USB_SPEED_HIGH && pspd != USB_SPEED_HIGH) ? hub_addr : 0u;
        uint8_t tt_p = tt_h ? p : 0u;
        (void)enum_device(st, next_addr++, pspd, hub_addr, p, tt_h, tt_p);
    }

    return (int)st->bus.dev_count;
}

int usb_poll_hotplug(usb9_state_t *st)
{
    (void)st;
    return 0;
}

int usb_isp1760_init(usb9_state_t *st)
{
    uint32_t id = ulpi_rd32(st, ULPI_ID_OFF);
    if (id != ULPI_ID_MAGIC)
        return -1;

    st->bus.chip_id     = id;
    st->bus.dcm_locked  = 1u;
    st->bus.has_hw_swap = 1u;
    st->bus.has_hw_dma  = (ulpi_rd32(st, ULPI_DMA_CTRL_OFF) & ULPI_DMA_CAP) ? 1u : 0u;
    st->bus.msc_idx     = -1;
    st->bus.hid_idx     = -1;

    /* Reset ULPI PHY */
    ulpi_wr32(st, ULPI_CTRL_OFF, 0u);
    delay_us(200u);
    ulpi_wr32(st, ULPI_CTRL_OFF, ULPI_CTRL_PHY_RST);
    delay_us(500u);

    int vid = ulpi_phy_read(st, 0x00u);
    if (vid < 0)
        return -2;

    /* Enable 5V VBUS (OTG_CTRL 0x0A = 0x06) and check connect */
    (void)ulpi_phy_write(st, 0x0Au, 0x06u);
    delay_us(200u);

    /* Attempt USB 2.0 High-Speed chirp handshake (FuncCtrl 0x04 = 0x50 -> CHIRP_GO) */
    (void)ulpi_phy_write(st, 0x04u, 0x50u);
    ulpi_wr32(st, ULPI_CTRL_OFF, ULPI_CTRL_PHY_RST | ULPI_CTRL_CHIRP_GO);
    (void)ulpi_wait_idle(st, 50000u);

    uint32_t xst = ulpi_rd32(st, ULPI_XSTAT_OFF);
    if (xst & ULPI_XSTAT_HS_OK) {
        st->bus.root_speed     = USB_SPEED_HIGH;
        st->bus.root_connected = 1u;
        st->bus.root_enabled   = 1u;
        ulpi_wr32(st, ULPI_CTRL_OFF, ULPI_CTRL_PHY_RST | ULPI_CTRL_SOF_EN | ULPI_CTRL_HS_MODE);
    } else {
        st->bus.root_speed     = USB_SPEED_FULL;
        st->bus.root_connected = 1u;
        st->bus.root_enabled   = 1u;
        (void)ulpi_phy_write(st, 0x04u, 0x45u);
        ulpi_wr32(st, ULPI_CTRL_OFF, ULPI_CTRL_PHY_RST | ULPI_CTRL_SOF_EN);
    }

    delay_us(200u);
    return usb_scan_bus(st);
}
