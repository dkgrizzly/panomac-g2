// SPDX-License-Identifier: GPL-3.0-or-later
// Behavioral SMSC USB3300 ULPI PHY + USB2514 HS Hub + Port 1 HS BOT Disk (overlay file-backed)
// + Port 2 LS Boot Keyboard (SPLIT) + Port 3 FS Boot Mouse (SPLIT) for Verilator.

#ifndef PANOMAC_G2_ULPI_USB_MODEL_H
#define PANOMAC_G2_ULPI_USB_MODEL_H

#include <array>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <fstream>
#include <string>
#include <unordered_map>
#include <vector>

class UlpiUsbModel {
public:
    uint8_t ulpi_dir = 0;
    uint8_t ulpi_nxt = 0;
    uint8_t ulpi_data_o = 0;

    // Observability counters
    bool hs_chirp_done = false;
    bool hub_enumerated = false;
    bool msc_enumerated = false;
    bool kbd_enumerated = false;
    bool mouse_enumerated = false;
    uint32_t msc_read_sectors = 0;
    uint32_t msc_write_sectors = 0;
    uint32_t kbd_reports_sent = 0;
    uint32_t mouse_reports_sent = 0;
    uint32_t split_txns = 0;

    bool attach_disk(const char *path) {
        disk_file_.close();
        dirty_secs_.clear();
        disk_sectors_ = 0;
        if (!path || !path[0]) return false;
        disk_file_.open(path, std::ios::binary | std::ios::in);
        if (!disk_file_) {
            std::fprintf(stderr, "WARN: UlpiUsbModel cannot open disk %s\n", path);
            return false;
        }
        disk_file_.seekg(0, std::ios::end);
        std::streamoff sz = disk_file_.tellg();
        disk_file_.seekg(0, std::ios::beg);
        if (sz <= 0) return false;
        disk_sectors_ = static_cast<uint32_t>(sz / 512);
        return disk_sectors_ > 0;
    }

    void queue_kbd_report(uint8_t mods, uint8_t key0) {
        std::array<uint8_t, 8> r{};
        r[0] = mods;
        r[2] = key0;
        kbd_q_.push_back(r);
    }

    void queue_mouse_report(uint8_t buttons, int8_t dx, int8_t dy) {
        std::array<uint8_t, 3> r{};
        r[0] = buttons & 0x07u;
        r[1] = static_cast<uint8_t>(dx);
        r[2] = static_cast<uint8_t>(dy);
        mouse_q_.push_back(r);
    }

    void step(uint8_t rst_n, uint8_t ulpi_stp, uint8_t ulpi_data_i) {
        if (!rst_n) {
            ulpi_dir = 0;
            ulpi_nxt = 0;
            ulpi_data_o = 0;
            state_ = M_IDLE;
            need_attach_ = true;
            chirp_phase_ = 0;
            chirp_timer_ = 0;
            hub_addr_ = msc_addr_ = kbd_addr_ = mouse_addr_ = 0;
            pending_addr_arm_ = false;
            spl_active_ = false;
            spl_sc_ = false;
            cs_toggle_ = false;
            for (int i = 0; i < 4; i++) port_rst_chg_[i] = false;
            bulk_in_rem_ = bulk_in_off_ = 0;
            bulk_out_rem_ = bulk_out_off_ = 0;
            csw_pending_ = false;
            msc_dt_in_ = false;
            ping_nak_next_ = false;
            rep_is_msc_data_ = false;
            rep_is_hid_ = false;
            std::memset(phy_regs_, 0, sizeof(phy_regs_));
            phy_regs_[0x00] = 0x24; // SMSC VID
            phy_regs_[0x01] = 0x04;
            phy_regs_[0x04] = 0x41;
            phy_regs_[0x0A] = 0x06;
            return;
        }

        switch (state_) {
            case M_IDLE: {
                ulpi_dir = 0;
                ulpi_nxt = 0;
                ulpi_data_o = 0;
                if (chirp_phase_ == 1) {
                    if (chirp_timer_ > 0) {
                        chirp_timer_--;
                    } else {
                        pending_rxcmd_ = 0x0E; // VBUS=11, LineState=Chirp-K
                        chirp_phase_ = 2;
                        chirp_timer_ = 250;
                        state_ = M_RXCMD_0;
                    }
                } else if (chirp_phase_ == 2 && chirp_timer_ == 0) {
                    pending_rxcmd_ = 0x0C; // VBUS=11, SE0 end of Chirp-K
                    chirp_phase_ = 0;
                    hs_chirp_done = true;
                    state_ = M_RXCMD_0;
                } else {
                    if (chirp_phase_ == 2) chirp_timer_--;
                    if (need_attach_) {
                        need_attach_ = false;
                        pending_rxcmd_ = 0x0D; // VBUS=11, J-state attached
                        state_ = M_RXCMD_0;
                    } else if (!ulpi_stp && ((ulpi_data_i & 0xC0u) != 0)) {
                        paddr_ = ulpi_data_i & 0x3Fu;
                        tx_pid_ = ulpi_data_i & 0x0Fu;
                        ulpi_nxt = 1;
                        if ((ulpi_data_i & 0xC0u) == 0xC0u) {
                            state_ = M_PHY_RD_TURN;
                        } else if ((ulpi_data_i & 0xC0u) == 0x80u) {
                            state_ = M_PHY_WR_DAT;
                        } else {
                            pkt_buf_[0] = ulpi_data_i;
                            pkt_cnt_ = 1;
                            state_ = M_TX_SKIP1;
                        }
                    }
                }
                break;
            }
            case M_RXCMD_0:
                ulpi_dir = 1;
                ulpi_nxt = 0;
                ulpi_data_o = pending_rxcmd_;
                state_ = M_RXCMD_1;
                break;
            case M_RXCMD_1:
                ulpi_dir = 1;
                ulpi_nxt = 0;
                ulpi_data_o = pending_rxcmd_;
                state_ = M_IDLE;
                break;
            case M_PHY_RD_TURN:
                ulpi_nxt = 0;
                ulpi_dir = 1;
                ulpi_data_o = phy_regs_[paddr_];
                state_ = M_PHY_RD_DAT;
                break;
            case M_PHY_RD_DAT:
                ulpi_dir = 1;
                ulpi_data_o = phy_regs_[paddr_];
                state_ = M_IDLE;
                break;
            case M_PHY_WR_DAT:
                state_ = M_PHY_WR_STP;
                break;
            case M_PHY_WR_STP:
                if (!ulpi_stp) {
                    phy_regs_[paddr_] = ulpi_data_i;
                    if (paddr_ == 0x04 && ulpi_data_i == 0x50) {
                        chirp_phase_ = 1;
                        chirp_timer_ = 250;
                    }
                } else {
                    ulpi_nxt = 0;
                    state_ = M_IDLE;
                }
                break;
            case M_TX_SKIP1:
                state_ = M_TX_CAP;
                break;
            case M_TX_CAP:
                if (ulpi_stp) {
                    ulpi_nxt = 0;
                    handle_host_pkt();
                } else if (pkt_cnt_ < 520) {
                    pkt_buf_[pkt_cnt_++] = ulpi_data_i;
                }
                break;
            case M_REP_GAP:
                if (rep_gap_ > 0) {
                    rep_gap_--;
                } else {
                    ulpi_dir = 1;
                    ulpi_nxt = 0;
                    ulpi_data_o = 0x19; // RX_ACTIVE=1
                    state_ = M_REP_TURN;
                }
                break;
            case M_REP_TURN:
                ulpi_nxt = 1;
                ulpi_data_o = static_cast<uint8_t>(0x40u | rep_pid_);
                rep_idx_ = 0;
                rep_crc_ = 0xFFFFu;
                state_ = M_REP_PID;
                break;
            case M_REP_PID:
                if ((rep_pid_ == 0x3u || rep_pid_ == 0xBu) && rep_len_ > 0) {
                    uint8_t b = rep_buf_[0];
                    ulpi_data_o = b;
                    rep_crc_ = crc16_byte(0xFFFFu, b);
                    rep_idx_ = 1;
                    state_ = M_REP_DAT;
                } else if (rep_pid_ == 0x3u || rep_pid_ == 0xBu) {
                    ulpi_data_o = 0x00;
                    state_ = M_REP_CRC0;
                } else {
                    ulpi_nxt = 0;
                    ulpi_data_o = 0x09; // RX_ACTIVE=0
                    state_ = M_REP_END;
                }
                break;
            case M_REP_DAT:
                if (rep_idx_ < rep_len_) {
                    uint8_t b = rep_buf_[rep_idx_++];
                    ulpi_data_o = b;
                    rep_crc_ = crc16_byte(rep_crc_, b);
                } else {
                    ulpi_data_o = static_cast<uint8_t>(~rep_crc_ & 0xFFu);
                    state_ = M_REP_CRC0;
                }
                break;
            case M_REP_CRC0:
                ulpi_data_o = (rep_len_ == 0) ? 0x00 : static_cast<uint8_t>((~rep_crc_ >> 8) & 0xFFu);
                state_ = M_REP_CRC1;
                break;
            case M_REP_CRC1:
                ulpi_nxt = 0;
                ulpi_data_o = 0x09;
                state_ = M_REP_END;
                break;
            case M_REP_END:
                ulpi_dir = 0;
                ulpi_nxt = 0;
                ulpi_data_o = 0;
                state_ = M_IDLE;
                break;
        }
    }

private:
    enum Dev { DEV_HUB = 0, DEV_MSC = 1, DEV_KBD = 2, DEV_MOUSE = 3 };
    enum State {
        M_IDLE, M_PHY_RD_TURN, M_PHY_RD_DAT, M_PHY_WR_DAT, M_PHY_WR_STP,
        M_TX_SKIP1, M_TX_CAP, M_RXCMD_0, M_RXCMD_1,
        M_REP_GAP, M_REP_TURN, M_REP_PID, M_REP_DAT, M_REP_CRC0, M_REP_CRC1, M_REP_END
    };

    State state_ = M_IDLE;
    uint8_t phy_regs_[64]{};
    uint8_t pkt_buf_[524]{};
    uint8_t ep0_buf_[256]{};
    uint8_t rep_buf_[524]{};

    uint8_t paddr_ = 0, tx_pid_ = 0;
    uint16_t pkt_cnt_ = 0;
    bool need_attach_ = true;
    uint8_t chirp_phase_ = 0, pending_rxcmd_ = 0;
    uint16_t chirp_timer_ = 0;

    uint8_t hub_addr_ = 0, msc_addr_ = 0, kbd_addr_ = 0, mouse_addr_ = 0;
    uint8_t pending_addr_dev_ = 0, pending_addr_val_ = 0;
    bool pending_addr_arm_ = false;
    bool port_rst_chg_[4]{};
    bool spl_active_ = false, spl_sc_ = false, cs_toggle_ = false;

    uint8_t cur_tok_pid_ = 0, cur_addr_ = 0, cur_ep_ = 0;
    uint16_t ep0_len_ = 0, ep0_off_ = 0;
    bool ep0_dt_ = true;

    std::ifstream disk_file_;
    uint32_t disk_sectors_ = 0;
    std::unordered_map<uint32_t, std::array<uint8_t, 512>> dirty_secs_;

    uint32_t cbw_tag_ = 0, msc_lba_ = 0;
    uint8_t msc_op_ = 0, msc_sense_key_ = 0, msc_sense_asc_ = 0;
    uint32_t bulk_in_rem_ = 0, bulk_in_off_ = 0;
    uint32_t bulk_out_rem_ = 0, bulk_out_off_ = 0;
    bool csw_pending_ = false, msc_dt_in_ = false, ping_nak_next_ = false;
    uint8_t csw_status_ = 0;

    uint8_t rep_pid_ = 0, rep_gap_ = 0;
    uint16_t rep_len_ = 0, rep_idx_ = 0, rep_crc_ = 0xFFFFu;
    bool rep_is_msc_data_ = false, rep_is_hid_ = false;

    std::deque<std::array<uint8_t, 8>> kbd_q_;
    std::deque<std::array<uint8_t, 3>> mouse_q_;

    static uint16_t crc16_byte(uint16_t c, uint8_t b) {
        for (int i = 0; i < 8; i++) {
            bool fb = ((b >> i) ^ c) & 1u;
            c = static_cast<uint16_t>((c >> 1) ^ (fb ? 0xA001u : 0u));
        }
        return c;
    }

    Dev target_dev() const {
        if (cur_addr_ != 0) {
            if (cur_addr_ == hub_addr_) return DEV_HUB;
            if (cur_addr_ == msc_addr_) return DEV_MSC;
            if (cur_addr_ == kbd_addr_) return DEV_KBD;
            return DEV_MOUSE;
        }
        if (hub_addr_ == 0) return DEV_HUB;
        if (msc_addr_ == 0 && disk_sectors_ > 0) return DEV_MSC;
        if (kbd_addr_ == 0) return DEV_KBD;
        return DEV_MOUSE;
    }

    void read_sector(uint32_t lba, uint8_t out[512]) {
        auto it = dirty_secs_.find(lba);
        if (it != dirty_secs_.end()) {
            std::memcpy(out, it->second.data(), 512);
            return;
        }
        if (disk_file_ && lba < disk_sectors_) {
            disk_file_.clear();
            disk_file_.seekg(static_cast<std::streamoff>(lba) * 512, std::ios::beg);
            disk_file_.read(reinterpret_cast<char *>(out), 512);
            if (!disk_file_) std::memset(out, 0, 512);
        } else {
            std::memset(out, 0, 512);
        }
    }

    void write_sector(uint32_t lba, const uint8_t in[512]) {
        if (lba >= disk_sectors_) return;
        std::array<uint8_t, 512> sec{};
        std::memcpy(sec.data(), in, 512);
        dirty_secs_[lba] = sec;
    }

    void commit_pending_addr() {
        if (!pending_addr_arm_) return;
        pending_addr_arm_ = false;
        if (pending_addr_dev_ == DEV_HUB)   { hub_addr_ = pending_addr_val_; hub_enumerated = true; }
        if (pending_addr_dev_ == DEV_MSC)   { msc_addr_ = pending_addr_val_; msc_enumerated = true; }
        if (pending_addr_dev_ == DEV_KBD)   { kbd_addr_ = pending_addr_val_; kbd_enumerated = true; }
        if (pending_addr_dev_ == DEV_MOUSE) { mouse_addr_ = pending_addr_val_; mouse_enumerated = true; }
    }

    void setup_ep0(Dev tdev, uint8_t bmReq, uint8_t bReq, uint16_t wVal, uint16_t wIdx, uint16_t wLen) {
        std::memset(ep0_buf_, 0, 64);
        ep0_off_ = 0;
        ep0_dt_ = true;

        if (bReq == 0x05) {
            ep0_len_ = 0;
            pending_addr_dev_ = static_cast<uint8_t>(tdev);
            pending_addr_val_ = static_cast<uint8_t>(wVal & 0x7Fu);
            pending_addr_arm_ = true;
        } else if (bmReq == 0x80 && bReq == 0x06 && (wVal >> 8) == 0x01) {
            ep0_buf_[0] = 18; ep0_buf_[1] = 1; ep0_buf_[2] = 0x00; ep0_buf_[3] = 0x02;
            ep0_buf_[4] = (tdev == DEV_HUB) ? 0x09 : 0x00;
            ep0_buf_[6] = (tdev == DEV_HUB) ? 0x01 : 0x00;
            ep0_buf_[7] = (tdev == DEV_KBD || tdev == DEV_MOUSE) ? 8 : 64;
            if (tdev == DEV_HUB)   { ep0_buf_[8] = 0x24; ep0_buf_[9] = 0x04; ep0_buf_[10] = 0x14; ep0_buf_[11] = 0x25; }
            if (tdev == DEV_MSC)   { ep0_buf_[8] = 0x34; ep0_buf_[9] = 0x12; ep0_buf_[10] = 0x78; ep0_buf_[11] = 0x56; }
            if (tdev == DEV_KBD)   { ep0_buf_[8] = 0xAD; ep0_buf_[9] = 0xDE; ep0_buf_[10] = 0x01; ep0_buf_[11] = 0x00; }
            if (tdev == DEV_MOUSE) { ep0_buf_[8] = 0xAD; ep0_buf_[9] = 0xDE; ep0_buf_[10] = 0x02; ep0_buf_[11] = 0x00; }
            ep0_buf_[17] = 1;
            ep0_len_ = (wLen < 18) ? wLen : 18;
        } else if (bmReq == 0x80 && bReq == 0x06 && (wVal >> 8) == 0x02) {
            if (tdev == DEV_HUB) {
                ep0_buf_[0] = 9; ep0_buf_[1] = 2; ep0_buf_[2] = 25; ep0_buf_[4] = 1; ep0_buf_[5] = 1;
                ep0_buf_[7] = 0xE0; ep0_buf_[8] = 1;
                ep0_buf_[9] = 9; ep0_buf_[10] = 4; ep0_buf_[13] = 1; ep0_buf_[14] = 0x09;
                ep0_buf_[18] = 7; ep0_buf_[19] = 5; ep0_buf_[20] = 0x81; ep0_buf_[21] = 0x03; ep0_buf_[22] = 1; ep0_buf_[24] = 12;
                ep0_len_ = (wLen < 25) ? wLen : 25;
            } else if (tdev == DEV_MSC) {
                ep0_buf_[0] = 9; ep0_buf_[1] = 2; ep0_buf_[2] = 32; ep0_buf_[4] = 1; ep0_buf_[5] = 1;
                ep0_buf_[7] = 0x80; ep0_buf_[8] = 50;
                ep0_buf_[9] = 9; ep0_buf_[10] = 4; ep0_buf_[13] = 2;
                ep0_buf_[14] = 0x08; ep0_buf_[15] = 0x06; ep0_buf_[16] = 0x50;
                ep0_buf_[18] = 7; ep0_buf_[19] = 5; ep0_buf_[20] = 0x81; ep0_buf_[21] = 0x02; ep0_buf_[22] = 0x00; ep0_buf_[23] = 0x02;
                ep0_buf_[25] = 7; ep0_buf_[26] = 5; ep0_buf_[27] = 0x02; ep0_buf_[28] = 0x02; ep0_buf_[29] = 0x00; ep0_buf_[30] = 0x02;
                ep0_len_ = (wLen < 32) ? wLen : 32;
            } else {
                // HID Boot Keyboard (proto=1) or Mouse (proto=2)
                uint8_t proto = (tdev == DEV_KBD) ? 1 : 2;
                ep0_buf_[0] = 9; ep0_buf_[1] = 2; ep0_buf_[2] = 34; ep0_buf_[4] = 1; ep0_buf_[5] = 1;
                ep0_buf_[7] = 0xA0; ep0_buf_[8] = 25;
                ep0_buf_[9] = 9; ep0_buf_[10] = 4; ep0_buf_[13] = 1;
                ep0_buf_[14] = 0x03; ep0_buf_[15] = 0x01; ep0_buf_[16] = proto;
                ep0_buf_[18] = 9; ep0_buf_[19] = 0x21; ep0_buf_[20] = 0x10; ep0_buf_[21] = 0x01;
                ep0_buf_[23] = 1; ep0_buf_[24] = 0x22;
                ep0_buf_[27] = 7; ep0_buf_[28] = 5; ep0_buf_[29] = 0x81; ep0_buf_[30] = 0x03;
                ep0_buf_[31] = 8; ep0_buf_[32] = 0; ep0_buf_[33] = 10;
                ep0_len_ = (wLen < 34) ? wLen : 34;
            }
        } else if (tdev == DEV_HUB && bmReq == 0xA0 && bReq == 0x06) {
            ep0_buf_[0] = 9; ep0_buf_[1] = 0x29; ep0_buf_[2] = 3; ep0_buf_[5] = 5;
            ep0_len_ = (wLen < 9) ? wLen : 9;
        } else if (tdev == DEV_HUB && bmReq == 0x23 && bReq == 0x03 && wVal == 4) {
            if (wIdx >= 1 && wIdx <= 3) port_rst_chg_[wIdx] = true;
            ep0_len_ = 0;
        } else if (tdev == DEV_HUB && bmReq == 0x23 && bReq == 0x01 && wVal == 20) {
            if (wIdx >= 1 && wIdx <= 3) port_rst_chg_[wIdx] = false;
            ep0_len_ = 0;
        } else if (tdev == DEV_HUB && bmReq == 0xA3 && bReq == 0x00) {
            bool conn = (wIdx == 1) ? (disk_sectors_ > 0) : (wIdx == 2 || wIdx == 3);
            if (!conn) {
                ep0_buf_[0] = 0x00; ep0_buf_[1] = 0x01;
            } else if (wIdx == 1) {
                ep0_buf_[0] = 0x03; ep0_buf_[1] = 0x05; // HS connected & enabled
            } else if (wIdx == 2) {
                ep0_buf_[0] = 0x03; ep0_buf_[1] = 0x03; // LS keyboard
            } else {
                ep0_buf_[0] = 0x03; ep0_buf_[1] = 0x01; // FS mouse
            }
            ep0_buf_[2] = (wIdx >= 1 && wIdx <= 3 && port_rst_chg_[wIdx]) ? 0x10 : 0x00;
            ep0_len_ = 4;
        } else if (tdev == DEV_MSC && bmReq == 0xA1 && bReq == 0xFE) {
            ep0_buf_[0] = 0;
            ep0_len_ = 1;
        } else {
            ep0_len_ = 0;
        }
    }

    void fill_msc_in_chunk(uint16_t chunk) {
        std::memset(rep_buf_, 0, chunk);
        if (msc_op_ == 0x12) { // INQUIRY
            static const uint8_t inq[36] = {
                0x00, 0x00, 0x02, 0x02, 31, 0, 0, 0,
                'P','A','N','O','M','A','C',' ',
                'U','L','P','I',' ','H','S',' ','D','i','s','k',' ',' ',' ',' ',
                '1','.','0',' '
            };
            for (uint16_t i = 0; i < chunk && (bulk_in_off_ + i) < 36; i++)
                rep_buf_[i] = inq[bulk_in_off_ + i];
        } else if (msc_op_ == 0x25) { // READ CAPACITY(10)
            uint32_t last = disk_sectors_ ? (disk_sectors_ - 1u) : 0u;
            uint8_t cap[8] = {
                static_cast<uint8_t>(last >> 24), static_cast<uint8_t>(last >> 16),
                static_cast<uint8_t>(last >> 8),  static_cast<uint8_t>(last),
                0x00, 0x00, 0x02, 0x00
            };
            for (uint16_t i = 0; i < chunk && (bulk_in_off_ + i) < 8; i++)
                rep_buf_[i] = cap[bulk_in_off_ + i];
        } else if (msc_op_ == 0x03) { // REQUEST SENSE
            rep_buf_[0] = 0x70;
            rep_buf_[2] = msc_sense_key_;
            rep_buf_[7] = 10;
            rep_buf_[12] = msc_sense_asc_;
        } else if (msc_op_ == 0x1A) { // MODE SENSE(6)
            rep_buf_[0] = 3;
        } else if (msc_op_ == 0x28 || msc_op_ == 0x08) { // READ(10/6)
            uint8_t sec[512];
            uint32_t pos = 0;
            while (pos < chunk) {
                uint32_t abs_off = bulk_in_off_ + pos;
                uint32_t lba = msc_lba_ + (abs_off / 512u);
                uint32_t soff = abs_off % 512u;
                uint32_t take = 512u - soff;
                if (pos + take > chunk) take = chunk - pos;
                read_sector(lba, sec);
                std::memcpy(rep_buf_ + pos, sec + soff, take);
                pos += take;
            }
        }
    }

    void handle_host_pkt() {
        if (tx_pid_ == 0x0 || tx_pid_ == 0x5) {
            state_ = M_IDLE;
        } else if (tx_pid_ == 0x2) { // Host ACK
            commit_pending_addr();
            if (rep_is_msc_data_) {
                rep_is_msc_data_ = false;
                if ((msc_op_ == 0x28 || msc_op_ == 0x08) && rep_len_ == 512)
                    msc_read_sectors++;
                if (bulk_in_rem_ > rep_len_) {
                    bulk_in_rem_ -= rep_len_;
                    bulk_in_off_ += rep_len_;
                } else {
                    bulk_in_rem_ = 0;
                }
            }
            if (rep_is_hid_) {
                rep_is_hid_ = false;
                if (cur_addr_ == kbd_addr_ && !kbd_q_.empty()) {
                    kbd_q_.pop_front();
                    kbd_reports_sent++;
                } else if (cur_addr_ == mouse_addr_ && !mouse_q_.empty()) {
                    mouse_q_.pop_front();
                    mouse_reports_sent++;
                }
            }
            state_ = M_IDLE;
        } else if (tx_pid_ == 0x8) { // SPLIT
            spl_active_ = true;
            spl_sc_ = (pkt_buf_[1] & 0x80u) != 0;
            split_txns++;
            state_ = M_IDLE;
        } else if (tx_pid_ == 0xD || tx_pid_ == 0x1) { // SETUP / OUT
            cur_tok_pid_ = tx_pid_;
            cur_addr_ = pkt_buf_[1] & 0x7Fu;
            cur_ep_ = static_cast<uint8_t>(((pkt_buf_[2] & 7u) << 1) | ((pkt_buf_[1] >> 7) & 1u));
            if (spl_active_ && spl_sc_) {
                spl_active_ = false;
                if (!cs_toggle_) {
                    cs_toggle_ = true;
                    rep_pid_ = 0x6; // NYET
                } else {
                    cs_toggle_ = false;
                    rep_pid_ = 0x2; // ACK
                    commit_pending_addr();
                }
                rep_len_ = 0;
                rep_is_msc_data_ = false;
                rep_is_hid_ = false;
                rep_gap_ = 3;
                state_ = M_REP_GAP;
            } else {
                state_ = M_IDLE;
            }
        } else if (tx_pid_ == 0x4) { // PING
            spl_active_ = false;
            rep_pid_ = ping_nak_next_ ? 0xA : 0x2;
            ping_nak_next_ = false;
            rep_len_ = 0;
            rep_is_msc_data_ = false;
            rep_is_hid_ = false;
            rep_gap_ = 3;
            state_ = M_REP_GAP;
        } else if (tx_pid_ == 0x9) { // IN
            bool was_ss = spl_active_ && !spl_sc_;
            bool was_cs = spl_active_ && spl_sc_;
            spl_active_ = false;
            cur_tok_pid_ = 0x9;
            cur_addr_ = pkt_buf_[1] & 0x7Fu;
            cur_ep_ = static_cast<uint8_t>(((pkt_buf_[2] & 7u) << 1) | ((pkt_buf_[1] >> 7) & 1u));
            rep_is_msc_data_ = false;
            rep_is_hid_ = false;

            if (was_ss) {
                rep_pid_ = 0x2; rep_len_ = 0;
            } else if (was_cs && !cs_toggle_) {
                cs_toggle_ = true;
                rep_pid_ = 0x6; rep_len_ = 0;
            } else {
                if (was_cs) cs_toggle_ = false;
                if (cur_ep_ == 0) {
                    Dev td = target_dev();
                    uint16_t mps = (td == DEV_KBD || td == DEV_MOUSE) ? 8 : 64;
                    uint16_t rem = (ep0_len_ > ep0_off_) ? (ep0_len_ - ep0_off_) : 0;
                    uint16_t take = (rem > mps) ? mps : rem;
                    rep_pid_ = ep0_dt_ ? 0xBu : 0x3u;
                    ep0_dt_ = !ep0_dt_;
                    rep_len_ = take;
                    if (take > 0) std::memcpy(rep_buf_, ep0_buf_ + ep0_off_, take);
                    ep0_off_ += take;
                } else if (was_cs || (cur_ep_ != 0 && (cur_addr_ == kbd_addr_ || cur_addr_ == mouse_addr_))) {
                    if (cur_addr_ == kbd_addr_ && !kbd_q_.empty()) {
                        rep_pid_ = 0x3u;
                        rep_len_ = 8;
                        std::memcpy(rep_buf_, kbd_q_.front().data(), 8);
                        if (was_cs) {
                            // USB 2.0 CSPLIT IN has no host ACK phase: consume report on transmit
                            kbd_q_.pop_front();
                            kbd_reports_sent++;
                            rep_is_hid_ = false;
                        } else {
                            rep_is_hid_ = true;
                        }
                    } else if (cur_addr_ == mouse_addr_ && !mouse_q_.empty()) {
                        rep_pid_ = 0x3u;
                        rep_len_ = 3;
                        std::memcpy(rep_buf_, mouse_q_.front().data(), 3);
                        if (was_cs) {
                            mouse_q_.pop_front();
                            mouse_reports_sent++;
                            rep_is_hid_ = false;
                        } else {
                            rep_is_hid_ = true;
                        }
                    } else {
                        rep_pid_ = 0xAu; // NAK
                        rep_len_ = 0;
                    }
                } else if (bulk_in_rem_ > 0) {
                    uint16_t chunk = (bulk_in_rem_ > 512u) ? 512u : static_cast<uint16_t>(bulk_in_rem_);
                    rep_pid_ = msc_dt_in_ ? 0xBu : 0x3u;
                    msc_dt_in_ = !msc_dt_in_;
                    rep_len_ = chunk;
                    fill_msc_in_chunk(chunk);
                    rep_is_msc_data_ = true;
                } else if (csw_pending_) {
                    csw_pending_ = false;
                    rep_pid_ = msc_dt_in_ ? 0xBu : 0x3u;
                    msc_dt_in_ = !msc_dt_in_;
                    rep_len_ = 13;
                    std::memset(rep_buf_, 0, 13);
                    rep_buf_[0] = 'U'; rep_buf_[1] = 'S'; rep_buf_[2] = 'B'; rep_buf_[3] = 'S';
                    rep_buf_[4] = static_cast<uint8_t>(cbw_tag_);
                    rep_buf_[5] = static_cast<uint8_t>(cbw_tag_ >> 8);
                    rep_buf_[6] = static_cast<uint8_t>(cbw_tag_ >> 16);
                    rep_buf_[7] = static_cast<uint8_t>(cbw_tag_ >> 24);
                    rep_buf_[12] = csw_status_;
                } else {
                    rep_pid_ = 0xAu; rep_len_ = 0;
                }
            }
            rep_gap_ = 3;
            state_ = M_REP_GAP;
        } else if (tx_pid_ == 0x3 || tx_pid_ == 0xB) { // DATA0/1
            bool was_ss = spl_active_ && !spl_sc_;
            spl_active_ = false;
            uint16_t dlen = (pkt_cnt_ >= 3) ? static_cast<uint16_t>(pkt_cnt_ - 3) : 0;
            rep_is_msc_data_ = false;
            rep_is_hid_ = false;

            if (cur_tok_pid_ == 0xD && dlen >= 8) {
                setup_ep0(target_dev(), pkt_buf_[1], pkt_buf_[2],
                          static_cast<uint16_t>(pkt_buf_[3] | (pkt_buf_[4] << 8)),
                          static_cast<uint16_t>(pkt_buf_[5] | (pkt_buf_[6] << 8)),
                          static_cast<uint16_t>(pkt_buf_[7] | (pkt_buf_[8] << 8)));
                rep_pid_ = 0x2; rep_len_ = 0;
            } else if (was_ss || cur_ep_ == 0) {
                rep_pid_ = 0x2; rep_len_ = 0;
            } else if (dlen == 31 && pkt_buf_[1] == 'U' && pkt_buf_[2] == 'S' &&
                       pkt_buf_[3] == 'B' && pkt_buf_[4] == 'C') {
                cbw_tag_ = static_cast<uint32_t>(pkt_buf_[5]) |
                           (static_cast<uint32_t>(pkt_buf_[6]) << 8) |
                           (static_cast<uint32_t>(pkt_buf_[7]) << 16) |
                           (static_cast<uint32_t>(pkt_buf_[8]) << 24);
                uint32_t xlen = static_cast<uint32_t>(pkt_buf_[9]) |
                                (static_cast<uint32_t>(pkt_buf_[10]) << 8) |
                                (static_cast<uint32_t>(pkt_buf_[11]) << 16) |
                                (static_cast<uint32_t>(pkt_buf_[12]) << 24);
                bool dir_in = (pkt_buf_[13] & 0x80u) != 0;
                msc_op_ = pkt_buf_[16];
                if (msc_op_ == 0x28 || msc_op_ == 0x2A) {
                    msc_lba_ = (static_cast<uint32_t>(pkt_buf_[18]) << 24) |
                               (static_cast<uint32_t>(pkt_buf_[19]) << 16) |
                               (static_cast<uint32_t>(pkt_buf_[20]) << 8) |
                               static_cast<uint32_t>(pkt_buf_[21]);
                } else if (msc_op_ == 0x08 || msc_op_ == 0x0A) {
                    msc_lba_ = (static_cast<uint32_t>(pkt_buf_[17] & 0x1Fu) << 16) |
                               (static_cast<uint32_t>(pkt_buf_[18]) << 8) |
                               static_cast<uint32_t>(pkt_buf_[19]);
                }
                bulk_in_off_ = bulk_out_off_ = 0;
                bulk_in_rem_ = dir_in ? xlen : 0;
                bulk_out_rem_ = (!dir_in) ? xlen : 0;
                csw_pending_ = true;
                csw_status_ = 0;
                rep_pid_ = 0x2; rep_len_ = 0;
            } else if (bulk_out_rem_ > 0) {
                if ((msc_op_ == 0x2A || msc_op_ == 0x0A) && dlen == 512) {
                    uint32_t lba = msc_lba_ + (bulk_out_off_ / 512u);
                    write_sector(lba, pkt_buf_ + 1);
                    msc_write_sectors++;
                }
                bulk_out_off_ += dlen;
                bulk_out_rem_ = (bulk_out_rem_ > dlen) ? (bulk_out_rem_ - dlen) : 0;
                rep_pid_ = 0x2; rep_len_ = 0;
            } else {
                rep_pid_ = 0x2; rep_len_ = 0;
            }
            rep_gap_ = 3;
            state_ = M_REP_GAP;
        } else {
            state_ = M_IDLE;
        }
    }
};

#endif // PANOMAC_G2_ULPI_USB_MODEL_H
