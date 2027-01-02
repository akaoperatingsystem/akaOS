#include <akaos/errno.h>
#include <xscore/audio.h>
#include <xscore/apic.h>
#include <xscore/memory.h>
#include <xscore/pci.h>
#include <xscore/serial.h>
#include <xscore/smp.h>
#include <xscore/vmm.h>
#include <stddef.h>
#include <stdint.h>

/* Intel High Definition Audio (Azalia) — PCI class 0x04, subclass 0x03
 * Register offsets per Intel HDA Spec / OSDev Wiki. */
#define HDA_REG_GCAP        0x00U
#define HDA_REG_GCTL        0x08U
#define HDA_REG_STATESTS    0x0eU
#define HDA_REG_INTCTL      0x20U
#define HDA_REG_INTSTS      0x24U
#define HDA_REG_CORBLBASE   0x40U
#define HDA_REG_CORBUBASE   0x44U
#define HDA_REG_CORBWP      0x48U
#define HDA_REG_CORBRP      0x4aU
#define HDA_REG_CORBCTL     0x4cU
#define HDA_REG_CORBSIZE    0x4eU
#define HDA_REG_RIRBLBASE   0x50U
#define HDA_REG_RIRBUBASE   0x54U
#define HDA_REG_RIRBWP      0x58U
#define HDA_REG_RINTCNT     0x5aU
#define HDA_REG_RIRBCTL     0x5cU
#define HDA_REG_RIRBSTS     0x5dU
#define HDA_REG_RIRBSIZE    0x5eU
#define HDA_REG_DPLBASE     0x70U
#define HDA_REG_DPUBASE     0x74U

#define HDA_SD_CTL0         0x00U
#define HDA_SD_CTL2         0x02U
#define HDA_SD_STS          0x03U
#define HDA_SD_LPIB         0x04U
#define HDA_SD_CBL          0x08U
#define HDA_SD_LVI          0x0cU
#define HDA_SD_FMT          0x12U
#define HDA_SD_BDLPL        0x18U
#define HDA_SD_BDLPU        0x1cU

#define HDA_GCTL_CRST       (1U << 0)
#define HDA_SD_CTL_SRST     (1U << 0)
#define HDA_SD_CTL_RUN      (1U << 1)
#define HDA_SD_CTL_IOCE     (1U << 2)
#define HDA_SD_STS_BCIS     (1U << 2)

#define HDA_VERB_GET_PARAM      0xf00U
#define HDA_VERB_GET_CONN_LIST  0xf02U
#define HDA_VERB_SET_CONN_SEL   0x701U
#define HDA_VERB_SET_POWER      0x705U
#define HDA_VERB_SET_STREAM_CH  0x706U
#define HDA_VERB_SET_PIN_CTL    0x707U
#define HDA_VERB_SET_EAPD       0x70cU
#define HDA_VERB_GET_PIN_CFG    0xf1cU
#define HDA_VERB_SET_AMP_GAIN   0x3U
#define HDA_VERB_SET_CONV_FMT   0x2U

#define HDA_PARAM_NODE_COUNT    0x04U
#define HDA_PARAM_FG_TYPE       0x05U
#define HDA_PARAM_WIDGET_CAP    0x09U
#define HDA_PARAM_PIN_CAP       0x0cU
#define HDA_PARAM_CONN_LIST_LEN 0x0eU
#define HDA_PARAM_OUT_AMP_CAP   0x12U

#define HDA_BDL_ENTRIES         8U
#define HDA_PERIOD_BYTES        4096U
#define HDA_RING_BYTES          (HDA_BDL_ENTRIES * HDA_PERIOD_BYTES) /* 32 KiB */
#define HDA_STREAM_TAG          1U

struct hda_bdl_entry {
    uint64_t addr;
    uint32_t length;
    uint32_t ioc;
} __attribute__((packed));

struct hda_state {
    volatile uint8_t *mmio;
    volatile uint8_t *sd;
    uint8_t num_iss;
    uint8_t num_oss;
    uint8_t codec_addr;
    uint8_t afg_nid;
    uint8_t dac_nid;
    uint8_t pin_nid;
    uint8_t mixer_nid;
    uint32_t dac_amp_steps;
    int has_hw_amp;

    uint64_t corb_phys;
    uint64_t rirb_phys;
    uint64_t bdl_phys;
    uint64_t pcm_phys;
    uint16_t corb_wp;
    uint16_t rirb_rp;

    uint32_t write_pos;
    uint32_t last_lpib;
    uint32_t buffered;
    uint32_t rate;
    uint16_t channels;
    int started;
    int irq_seen;
    int use_msi;
};

static struct hda_state g_hda;
static struct xscore_audio_device g_hda_dev;
static int g_hda_present = 0;

static void zero_mem(void *p, size_t n) {
    uint8_t *b = (uint8_t *)p;
    for (size_t i = 0; i < n; ++i) b[i] = 0;
}

static void copy_str(char *dst, size_t cap, const char *src) {
    size_t i = 0;
    while (src && src[i] && i + 1 < cap) {
        dst[i] = src[i];
        ++i;
    }
    dst[i] = '\0';
}

static inline uint8_t hda_r8(struct hda_state *h, uint32_t off) {
    return *(volatile uint8_t *)(h->mmio + off);
}
static inline void hda_w8(struct hda_state *h, uint32_t off, uint8_t v) {
    *(volatile uint8_t *)(h->mmio + off) = v;
}
static inline uint16_t hda_r16(struct hda_state *h, uint32_t off) {
    return *(volatile uint16_t *)(h->mmio + off);
}
static inline void hda_w16(struct hda_state *h, uint32_t off, uint16_t v) {
    *(volatile uint16_t *)(h->mmio + off) = v;
}
static inline uint32_t hda_r32(struct hda_state *h, uint32_t off) {
    return *(volatile uint32_t *)(h->mmio + off);
}
static inline void hda_w32(struct hda_state *h, uint32_t off, uint32_t v) {
    *(volatile uint32_t *)(h->mmio + off) = v;
}

static void hda_diag_hex(const char *label, uint32_t v) {
    static const char hex[] = "0123456789abcdef";
    char buf[11];
    buf[0] = '0'; buf[1] = 'x';
    for (int i = 0; i < 8; ++i) buf[2 + i] = hex[(v >> ((7 - i) * 4)) & 0xfU];
    buf[10] = '\0';
    xscore_serial_write(label);
    xscore_serial_write(buf);
}

static void hda_reset_rirb_sts(struct hda_state *h) {
    uint8_t rsts = hda_r8(h, HDA_REG_RIRBSTS);
    if (rsts & 0x05U) hda_w8(h, HDA_REG_RIRBSTS, (uint8_t)(rsts & 0x05U));
}

static int hda_send_verb(struct hda_state *h, uint8_t codec, uint8_t nid,
                         uint32_t verb, uint32_t payload, uint32_t *out_resp) {
    uint32_t cmd = ((uint32_t)(codec & 0x0fU) << 28) |
                   ((uint32_t)(nid & 0x7fU) << 20);
    if (verb < 0x10U) {
        cmd |= (verb << 16) | (payload & 0xffffU);
    } else {
        cmd |= (verb << 8) | (payload & 0xffU);
    }
    volatile uint32_t *corb = (volatile uint32_t *)(uintptr_t)h->corb_phys;
    volatile uint64_t *rirb = (volatile uint64_t *)(uintptr_t)h->rirb_phys;
    uint16_t next_wp = (uint16_t)((h->corb_wp + 1U) & 0xffU);
    corb[next_wp] = cmd;
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    h->corb_wp = next_wp;
    hda_w16(h, HDA_REG_CORBWP, next_wp);

    uint32_t spins = 0;
    while ((hda_r16(h, HDA_REG_RIRBWP) & 0xffU) == h->rirb_rp) {
        if (++spins > 2000000U) {
            hda_diag_hex("[WARN] intel-hda: verb timeout cmd=", cmd);
            hda_diag_hex(" cwp=", hda_r16(h, HDA_REG_CORBWP));
            hda_diag_hex(" crp=", hda_r16(h, HDA_REG_CORBRP));
            hda_diag_hex(" rwp=", hda_r16(h, HDA_REG_RIRBWP));
            hda_diag_hex(" rsts=", hda_r8(h, HDA_REG_RIRBSTS));
            hda_diag_hex(" cctl=", hda_r8(h, HDA_REG_CORBCTL));
            hda_diag_hex(" rctl=", hda_r8(h, HDA_REG_RIRBCTL));
            xscore_serial_write("\n");
            return 0;
        }
        __asm__ volatile("pause");
    }
    h->rirb_rp = (uint16_t)((h->rirb_rp + 1U) & 0xffU);
    uint64_t entry = rirb[h->rirb_rp];
    hda_reset_rirb_sts(h);
    if (out_resp) *out_resp = (uint32_t)(entry & 0xffffffffU);
    return 1;
}

static int hda_trace_to_dac(struct hda_state *h, uint8_t codec, uint8_t nid,
                            int depth, uint8_t *out_dac, uint8_t *out_mix) {
    if (depth > 4) return 0;
    uint32_t wcap = 0;
    if (!hda_send_verb(h, codec, nid, HDA_VERB_GET_PARAM, HDA_PARAM_WIDGET_CAP, &wcap)) {
        return 0;
    }
    uint32_t type = (wcap >> 20) & 0x0fU;
    if (type == 0U) { /* Audio Output DAC */
        *out_dac = nid;
        return 1;
    }
    uint32_t clen = 0;
    if (!hda_send_verb(h, codec, nid, HDA_VERB_GET_PARAM, HDA_PARAM_CONN_LIST_LEN, &clen)) {
        return 0;
    }
    uint32_t nconn = clen & 0x7fU;
    if (nconn == 0) return 0;
    if (nconn > 16U) nconn = 16U;
    for (uint32_t i = 0; i < nconn; ++i) {
        uint32_t word = 0;
        if (!hda_send_verb(h, codec, nid, HDA_VERB_GET_CONN_LIST, i & ~3U, &word)) {
            continue;
        }
        uint8_t next_nid = (uint8_t)((word >> ((i & 3U) * 8U)) & 0x7fU);
        if (next_nid == 0) continue;
        if (hda_trace_to_dac(h, codec, next_nid, depth + 1, out_dac, out_mix)) {
            if (depth == 1 && (type == 2U || type == 3U)) {
                *out_mix = nid;
                (void)hda_send_verb(h, codec, nid, HDA_VERB_SET_CONN_SEL, i, 0);
            }
            return 1;
        }
    }
    return 0;
}

static int hda_discover_codec(struct hda_state *h) {
    uint16_t statests = hda_r16(h, HDA_REG_STATESTS);
    if (statests == 0) {
        xscore_serial_write("[WARN] intel-hda: STATESTS=0 (no codec signaled)\n");
        return 0;
    }

    uint32_t roots = 0;
    for (uint8_t codec = 0; codec < 15; ++codec) {
        if (!(statests & (1U << codec))) continue;
        if (!hda_send_verb(h, codec, 0, HDA_VERB_GET_PARAM, HDA_PARAM_NODE_COUNT, &roots)) {
            xscore_serial_write("[WARN] intel-hda: verb timeout on codec root node\n");
            continue;
        }
        uint8_t start_fg = (uint8_t)((roots >> 16) & 0xffU);
        uint8_t num_fg = (uint8_t)(roots & 0xffU);
        if (num_fg == 0) {
            hda_diag_hex("[WARN] intel-hda: 0 FGs roots=", roots);
            xscore_serial_write("\n");
            continue;
        }
        for (uint8_t f = 0; f < num_fg; ++f) {
            uint8_t fg = (uint8_t)(start_fg + f);
            uint32_t fgtype = 0;
            if (!hda_send_verb(h, codec, fg, HDA_VERB_GET_PARAM, HDA_PARAM_FG_TYPE, &fgtype)) {
                hda_diag_hex("[WARN] intel-hda: FG_TYPE verb timeout fg=", fg);
                xscore_serial_write("\n");
                continue;
            }
            if ((fgtype & 0xffU) != 0x01U) {
                hda_diag_hex("[INFO] intel-hda: skip non-AFG type=", fgtype);
                xscore_serial_write("\n");
                continue;
            }
            (void)hda_send_verb(h, codec, fg, HDA_VERB_SET_POWER, 0x00U, 0);

            uint32_t nodes = 0;
            if (!hda_send_verb(h, codec, fg, HDA_VERB_GET_PARAM, HDA_PARAM_NODE_COUNT, &nodes)) {
                xscore_serial_write("[WARN] intel-hda: AFG NODE_COUNT timeout\n");
                continue;
            }
            uint8_t start_w = (uint8_t)((nodes >> 16) & 0xffU);
            uint8_t num_w = (uint8_t)(nodes & 0xffU);
            if (num_w > 64U) num_w = 64U;

            uint8_t best_pin = 0, best_dac = 0, best_mix = 0;
            int best_score = -1;
            for (uint8_t wi = 0; wi < num_w; ++wi) {
                uint8_t w = (uint8_t)(start_w + wi);
                uint32_t wcap = 0;
                if (!hda_send_verb(h, codec, w, HDA_VERB_GET_PARAM, HDA_PARAM_WIDGET_CAP, &wcap)) {
                    continue;
                }
                if (((wcap >> 20) & 0x0fU) != 4U) continue; /* Pin Complex */
                uint32_t pcap = 0;
                if (!hda_send_verb(h, codec, w, HDA_VERB_GET_PARAM, HDA_PARAM_PIN_CAP, &pcap)) {
                    continue;
                }
                if (!(pcap & (1U << 4))) continue; /* Output capable */
                uint32_t cfg = 0;
                (void)hda_send_verb(h, codec, w, HDA_VERB_GET_PIN_CFG, 0, &cfg);
                uint32_t conn = (cfg >> 30) & 3U;
                if (conn == 1U) continue; /* Not physically connected */
                uint32_t dev_type = (cfg >> 20) & 0x0fU;
                int score = 10;
                if (dev_type == 1U) score = 100;      /* Speaker */
                else if (dev_type == 2U) score = 90;  /* Headphone */
                else if (dev_type == 0U) score = 80;  /* Line Out */
                else if (dev_type == 6U) score = 20;  /* Digital/HDMI */

                uint8_t dac = 0, mix = 0;
                if (score > best_score && hda_trace_to_dac(h, codec, w, 0, &dac, &mix)) {
                    best_score = score;
                    best_pin = w;
                    best_dac = dac;
                    best_mix = mix;
                }
            }

            if (best_pin && best_dac) {
                h->codec_addr = codec;
                h->afg_nid = fg;
                h->pin_nid = best_pin;
                h->dac_nid = best_dac;
                h->mixer_nid = best_mix;
                uint32_t dac_wcap = 0;
                (void)hda_send_verb(h, codec, best_dac, HDA_VERB_GET_PARAM,
                                    HDA_PARAM_WIDGET_CAP, &dac_wcap);
                /* Per Intel HDA spec: widgets without Amp Param Override (bit 7)
                 * inherit OUT_AMP_CAP from the parent Audio Function Group. */
                uint8_t amp_node = (dac_wcap & (1U << 7)) ? best_dac : fg;
                uint32_t amp_cap = 0;
                if (hda_send_verb(h, codec, amp_node, HDA_VERB_GET_PARAM,
                                  HDA_PARAM_OUT_AMP_CAP, &amp_cap)) {
                    uint32_t steps = (amp_cap >> 8) & 0x7fU;
                    if (steps > 0) {
                        h->has_hw_amp = 1;
                        h->dac_amp_steps = steps;
                    }
                }
                return 1;
            }
            xscore_serial_write("[WARN] intel-hda: AFG scanned, no valid output pin->DAC path\n");
        }
    }
    return 0;
}

static void hda_apply_gain(struct hda_state *h, uint32_t vol, int muted) {
    if (!h->dac_nid) return;
    if (h->has_hw_amp) {
        uint32_t gain = 0;
        if (!muted && vol > 0) {
            gain = (h->dac_amp_steps * vol + 50U) / 100U;
            if (gain > h->dac_amp_steps) gain = h->dac_amp_steps;
        }
        uint32_t payload = (1U << 15) | (1U << 13) | (1U << 12) |
                           (muted || vol == 0 ? (1U << 7) : 0U) | (gain & 0x7fU);
        (void)hda_send_verb(h, h->codec_addr, h->dac_nid, HDA_VERB_SET_AMP_GAIN, payload, 0);
    }
    if (h->mixer_nid) {
        uint32_t mpay = (1U << 15) | (1U << 14) | (1U << 13) | (1U << 12) |
                        (muted ? (1U << 7) : 0U);
        (void)hda_send_verb(h, h->codec_addr, h->mixer_nid, HDA_VERB_SET_AMP_GAIN, mpay, 0);
    }
    uint32_t pin_wcap = 0;
    if (hda_send_verb(h, h->codec_addr, h->pin_nid, HDA_VERB_GET_PARAM,
                      HDA_PARAM_WIDGET_CAP, &pin_wcap) && (pin_wcap & (1U << 2))) {
        uint32_t ppay = (1U << 15) | (1U << 13) | (1U << 12) |
                        (muted ? (1U << 7) : 0U) |
                        ((h->has_hw_amp ? h->dac_amp_steps : 0U) & 0x7fU);
        (void)hda_send_verb(h, h->codec_addr, h->pin_nid, HDA_VERB_SET_AMP_GAIN, ppay, 0);
    }
}

static uint16_t hda_format_code(uint32_t rate, uint16_t channels) {
    uint16_t base = (rate == 44100U) ? (1U << 14) : 0U;
    uint16_t bits = 1U << 4; /* 16-bit */
    uint16_t ch = (uint16_t)((channels > 0 ? channels - 1U : 1U) & 0x0fU);
    return (uint16_t)(base | bits | ch);
}

static void hda_reset_stream(struct hda_state *h) {
    volatile uint8_t *sd = h->sd;
    *(volatile uint8_t *)(sd + HDA_SD_CTL0) &= ~(uint8_t)HDA_SD_CTL_RUN;
    *(volatile uint8_t *)(sd + HDA_SD_CTL0) |= (uint8_t)HDA_SD_CTL_SRST;
    for (uint32_t i = 0; i < 100000U; ++i) {
        if (*(volatile uint8_t *)(sd + HDA_SD_CTL0) & HDA_SD_CTL_SRST) break;
        __asm__ volatile("pause");
    }
    *(volatile uint8_t *)(sd + HDA_SD_CTL0) &= ~(uint8_t)HDA_SD_CTL_SRST;
    for (uint32_t i = 0; i < 100000U; ++i) {
        if (!(*(volatile uint8_t *)(sd + HDA_SD_CTL0) & HDA_SD_CTL_SRST)) break;
        __asm__ volatile("pause");
    }
    *(volatile uint8_t *)(sd + HDA_SD_STS) = 0x1cU;
}

static int hda_init_stream(struct xscore_audio_device *dev, uint32_t rate,
                           uint16_t channels, uint16_t bits) {
    struct hda_state *h = (struct hda_state *)dev->priv;
    if (!h || bits != 16U || (channels != 1U && channels != 2U)) return 0;
    if (rate != 48000U && rate != 44100U) return 0;

    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    hda_reset_stream(h);
    h->started = 0;
    h->write_pos = 0;
    h->last_lpib = 0;
    h->buffered = 0;
    h->rate = rate;
    h->channels = channels;
    dev->rate = rate;
    dev->channels = channels;
    dev->bits = 16U;

    zero_mem((void *)(uintptr_t)h->pcm_phys, HDA_RING_BYTES);
    struct hda_bdl_entry *bdl = (struct hda_bdl_entry *)(uintptr_t)h->bdl_phys;
    for (uint32_t i = 0; i < HDA_BDL_ENTRIES; ++i) {
        bdl[i].addr = h->pcm_phys + (uint64_t)i * HDA_PERIOD_BYTES;
        bdl[i].length = HDA_PERIOD_BYTES;
        bdl[i].ioc = 1U;
    }

    uint16_t fmt = hda_format_code(rate, channels);
    volatile uint8_t *sd = h->sd;
    *(volatile uint8_t *)(sd + HDA_SD_CTL2) = (uint8_t)(HDA_STREAM_TAG << 4);
    *(volatile uint32_t *)(sd + HDA_SD_CBL) = HDA_RING_BYTES;
    *(volatile uint16_t *)(sd + HDA_SD_LVI) = (uint16_t)(HDA_BDL_ENTRIES - 1U);
    *(volatile uint16_t *)(sd + HDA_SD_FMT) = fmt;
    *(volatile uint32_t *)(sd + HDA_SD_BDLPL) = (uint32_t)(h->bdl_phys & 0xffffffffU);
    *(volatile uint32_t *)(sd + HDA_SD_BDLPU) = (uint32_t)(h->bdl_phys >> 32);

    /* Power up DAC/pin, configure stream tag 1, converter format, EAPD, and amp. */
    (void)hda_send_verb(h, h->codec_addr, h->dac_nid, HDA_VERB_SET_POWER, 0x00U, 0);
    (void)hda_send_verb(h, h->codec_addr, h->pin_nid, HDA_VERB_SET_POWER, 0x00U, 0);
    (void)hda_send_verb(h, h->codec_addr, h->dac_nid, HDA_VERB_SET_STREAM_CH,
                        (HDA_STREAM_TAG << 4), 0);
    (void)hda_send_verb(h, h->codec_addr, h->dac_nid, HDA_VERB_SET_CONV_FMT, fmt, 0);
    (void)hda_send_verb(h, h->codec_addr, h->pin_nid, HDA_VERB_SET_PIN_CTL, 0xc0U, 0);
    (void)hda_send_verb(h, h->codec_addr, h->pin_nid, HDA_VERB_SET_EAPD, 0x02U, 0);
    hda_apply_gain(h, dev->volume, (int)dev->muted);

    hda_w32(h, HDA_REG_INTCTL, (1U << 31) | (1U << h->num_iss));
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return 1;
}

static void hda_sync_lpib_locked(struct hda_state *h) {
    uint32_t lpib = *(volatile uint32_t *)(h->sd + HDA_SD_LPIB);
    if (lpib >= HDA_RING_BYTES) lpib %= HDA_RING_BYTES;
    uint32_t delta = (lpib >= h->last_lpib)
        ? (lpib - h->last_lpib)
        : (HDA_RING_BYTES - h->last_lpib + lpib);
    if (delta == 0) return;

    /* Zero consumed bytes behind the playhead so underruns emit silence. */
    uint8_t *ring = (uint8_t *)(uintptr_t)h->pcm_phys;
    uint32_t zpos = h->last_lpib;
    uint32_t zleft = delta;
    while (zleft > 0) {
        uint32_t chunk = HDA_RING_BYTES - zpos;
        if (chunk > zleft) chunk = zleft;
        zero_mem(ring + zpos, chunk);
        zpos = (zpos + chunk) % HDA_RING_BYTES;
        zleft -= chunk;
    }

    h->last_lpib = lpib;
    uint32_t fb = (uint32_t)(h->channels ? h->channels : 2U) * 2U;
    if (fb) g_hda_dev.frames_played += delta / fb;

    if (delta >= h->buffered) {
        if (h->buffered > 0) ++g_hda_dev.xruns;
        h->buffered = 0;
        h->write_pos = lpib;
    } else {
        h->buffered -= delta;
    }
    xscore_audio_notify_space();
}

static int64_t hda_write(struct xscore_audio_device *dev, const void *pcm,
                         uint64_t frames) {
    struct hda_state *h = (struct hda_state *)dev->priv;
    if (!h || !pcm || frames == 0) return -AKAOS_ENODEV;
    uint32_t fb = (uint32_t)(h->channels ? h->channels : 2U) * 2U;
    if (frames > UINT64_MAX / fb) return -AKAOS_EINVAL;
    uint64_t total_bytes = frames * fb;
    const uint8_t *src = (const uint8_t *)pcm;
    uint8_t *ring = (uint8_t *)(uintptr_t)h->pcm_phys;

    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    hda_sync_lpib_locked(h);

    uint32_t free_bytes = (h->buffered < HDA_RING_BYTES - fb)
        ? (HDA_RING_BYTES - fb - h->buffered)
        : 0U;
    if (free_bytes == 0) {
        xscore_spin_unlock_irqrestore(&dev->lock, flags);
        return -AKAOS_EAGAIN;
    }
    uint32_t take = total_bytes < free_bytes ? (uint32_t)total_bytes : free_bytes;
    take -= take % fb;
    if (take == 0) {
        xscore_spin_unlock_irqrestore(&dev->lock, flags);
        return -AKAOS_EAGAIN;
    }

    uint32_t off = 0;
    while (off < take) {
        uint32_t chunk = HDA_RING_BYTES - h->write_pos;
        if (chunk > take - off) chunk = take - off;
        if (dev->muted || dev->volume == 0) {
            zero_mem(ring + h->write_pos, chunk);
        } else if (dev->volume >= 100U || h->has_hw_amp) {
            for (uint32_t i = 0; i < chunk; ++i) ring[h->write_pos + i] = src[off + i];
        } else {
            const int16_t *sp = (const int16_t *)(src + off);
            int16_t *dp = (int16_t *)(ring + h->write_pos);
            int32_t vol = (int32_t)dev->volume;
            for (uint32_t i = 0; i < chunk / 2U; ++i) {
                int32_t v = ((int32_t)sp[i] * vol) / 100;
                if (v > 32767) v = 32767;
                if (v < -32768) v = -32768;
                dp[i] = (int16_t)v;
            }
        }
        h->write_pos = (h->write_pos + chunk) % HDA_RING_BYTES;
        off += chunk;
    }
    h->buffered += take;

    if (!h->started) {
        __atomic_thread_fence(__ATOMIC_SEQ_CST);
        *(volatile uint8_t *)(h->sd + HDA_SD_CTL0) |=
            (uint8_t)(HDA_SD_CTL_RUN | HDA_SD_CTL_IOCE);
        h->started = 1;
        __atomic_store_n(&dev->running, 1, __ATOMIC_RELEASE);
    }
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return (int64_t)(take / fb);
}

static uint32_t hda_avail(struct xscore_audio_device *dev) {
    struct hda_state *h = (struct hda_state *)dev->priv;
    if (!h) return 0;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    hda_sync_lpib_locked(h);
    uint32_t fb = (uint32_t)(h->channels ? h->channels : 2U) * 2U;
    uint32_t free_bytes = (h->buffered < HDA_RING_BYTES - fb)
        ? (HDA_RING_BYTES - fb - h->buffered) : 0U;
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return free_bytes;
}

static uint64_t hda_get_pos(struct xscore_audio_device *dev) {
    struct hda_state *h = (struct hda_state *)dev->priv;
    if (!h) return 0;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    hda_sync_lpib_locked(h);
    uint64_t p = dev->frames_played;
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return p;
}

static int hda_set_volume(struct xscore_audio_device *dev, uint32_t percent) {
    struct hda_state *h = (struct hda_state *)dev->priv;
    if (!h) return -1;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    hda_apply_gain(h, percent, (int)dev->muted);
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return 0;
}

static int hda_set_mute(struct xscore_audio_device *dev, int muted) {
    struct hda_state *h = (struct hda_state *)dev->priv;
    if (!h) return -1;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    hda_apply_gain(h, dev->volume, muted);
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return 0;
}

static void hda_stop(struct xscore_audio_device *dev) {
    struct hda_state *h = (struct hda_state *)dev->priv;
    if (!h) return;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    *(volatile uint8_t *)(h->sd + HDA_SD_CTL0) &= ~(uint8_t)HDA_SD_CTL_RUN;
    *(volatile uint8_t *)(h->sd + HDA_SD_STS) = 0x1cU;
    h->started = 0;
    h->buffered = 0;
    __atomic_store_n(&dev->running, 0, __ATOMIC_RELEASE);
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
}

static void hda_poll_irq(struct xscore_audio_device *dev) {
    struct hda_state *h = (struct hda_state *)dev->priv;
    if (!h) return;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    hda_sync_lpib_locked(h);
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
}

void xscore_intel_hda_interrupt(void) {
    if (!g_hda_present) return;
    if (!g_hda.irq_seen) {
        g_hda.irq_seen = 1;
        xscore_serial_write("[INFO] Audio IRQ received (intel-hda)\n");
    }
    uint8_t sts = *(volatile uint8_t *)(g_hda.sd + HDA_SD_STS);
    if (sts & 0x1cU) {
        *(volatile uint8_t *)(g_hda.sd + HDA_SD_STS) = sts;
    }
    hda_reset_rirb_sts(&g_hda);
    uintptr_t flags = xscore_spin_lock_irqsave(&g_hda_dev.lock);
    hda_sync_lpib_locked(&g_hda);
    xscore_spin_unlock_irqrestore(&g_hda_dev.lock, flags);
}

void xscore_intel_hda_initialize(void) {
#if defined(__x86_64__) || defined(__i386__)
    uint32_t pci_total = xscore_pci_device_count();
    const struct xscore_pci_device *dev = 0;
    for (uint32_t i = 0; i < pci_total; ++i) {
        const struct xscore_pci_device *cand = xscore_pci_get_device(i);
        if (!cand || cand->class_code != 0x04 || cand->subclass != 0x03) continue;
        if (!cand->bar_is_io[0] && cand->bars[0]) {
            dev = cand;
            break;
        }
    }
    if (!dev) return;
    if (!xscore_pci_enable_bus_master(dev)) return;

    uint64_t map_len = dev->bar_sizes[0] ? dev->bar_sizes[0] : 0x4000U;
    if (map_len > 0x10000U) map_len = 0x10000U;
    void *mapped = xscore_pci_map_mmio(dev->bars[0], map_len);
    if (!mapped) return;

    zero_mem(&g_hda, sizeof(g_hda));
    zero_mem(&g_hda_dev, sizeof(g_hda_dev));
    g_hda.mmio = (volatile uint8_t *)mapped;

    /* Bounded controller reset. */
    hda_w32(&g_hda, HDA_REG_GCTL, 0);
    for (uint32_t i = 0; i < 200000U; ++i) {
        if (!(hda_r32(&g_hda, HDA_REG_GCTL) & HDA_GCTL_CRST)) break;
        __asm__ volatile("pause");
    }
    hda_w32(&g_hda, HDA_REG_GCTL, HDA_GCTL_CRST);
    uint32_t wait = 0;
    while (!(hda_r32(&g_hda, HDA_REG_GCTL) & HDA_GCTL_CRST)) {
        if (++wait > 500000U) {
            xscore_serial_write("[WARN] intel-hda: controller reset timeout\n");
            return;
        }
        __asm__ volatile("pause");
    }
    /* Wait briefly for codecs to assert STATESTS. */
    for (uint32_t i = 0; i < 100000U; ++i) {
        if (hda_r16(&g_hda, HDA_REG_STATESTS)) break;
        __asm__ volatile("pause");
    }

    uint16_t gcap = hda_r16(&g_hda, HDA_REG_GCAP);
    g_hda.num_iss = (uint8_t)((gcap >> 8) & 0x0fU);
    g_hda.num_oss = (uint8_t)((gcap >> 12) & 0x0fU);
    if (g_hda.num_oss == 0) {
        xscore_serial_write("[WARN] intel-hda: no output streams\n");
        return;
    }
    g_hda.sd = g_hda.mmio + 0x80U + (uint32_t)g_hda.num_iss * 0x20U;

    /* Allocate DMA rings in <4 GiB contiguous physical memory. */
    g_hda.corb_phys = xscore_pmm_allocate_zone(ZONE_DMA32, 0);
    g_hda.rirb_phys = xscore_pmm_allocate_zone(ZONE_DMA32, 0);
    g_hda.bdl_phys = xscore_pmm_allocate_zone(ZONE_DMA32, 0);
    g_hda.pcm_phys = xscore_pmm_allocate_zone(ZONE_DMA32, 3); /* 32 KiB */
    if (!g_hda.corb_phys || !g_hda.rirb_phys || !g_hda.bdl_phys || !g_hda.pcm_phys) {
        xscore_serial_write("[WARN] intel-hda: DMA allocation failed\n");
        return;
    }
    zero_mem((void *)(uintptr_t)g_hda.corb_phys, 4096U);
    zero_mem((void *)(uintptr_t)g_hda.rirb_phys, 4096U);
    zero_mem((void *)(uintptr_t)g_hda.bdl_phys, 4096U);
    zero_mem((void *)(uintptr_t)g_hda.pcm_phys, HDA_RING_BYTES);

    /* Configure CORB (256 entries) and RIRB (256 entries) with full OSDev/Intel reset handshake. */
    hda_w8(&g_hda, HDA_REG_CORBCTL, 0);
    hda_w8(&g_hda, HDA_REG_RIRBCTL, 0);
    for (uint32_t i = 0; i < 100000U; ++i) {
        if (!(hda_r8(&g_hda, HDA_REG_CORBCTL) & 0x02U) &&
            !(hda_r8(&g_hda, HDA_REG_RIRBCTL) & 0x02U)) break;
        __asm__ volatile("pause");
    }
    hda_w32(&g_hda, HDA_REG_CORBLBASE, (uint32_t)(g_hda.corb_phys & 0xffffffffU));
    hda_w32(&g_hda, HDA_REG_CORBUBASE, (uint32_t)(g_hda.corb_phys >> 32));
    hda_w8(&g_hda, HDA_REG_CORBSIZE, 0x02U); /* 256 entries */
    hda_w16(&g_hda, HDA_REG_CORBRP, 0x8000U);
    for (uint32_t i = 0; i < 100000U; ++i) {
        if (hda_r16(&g_hda, HDA_REG_CORBRP) & 0x8000U) break;
        __asm__ volatile("pause");
    }
    hda_w16(&g_hda, HDA_REG_CORBRP, 0);
    for (uint32_t i = 0; i < 100000U; ++i) {
        if (!(hda_r16(&g_hda, HDA_REG_CORBRP) & 0x8000U)) break;
        __asm__ volatile("pause");
    }
    hda_w16(&g_hda, HDA_REG_CORBWP, 0);
    g_hda.corb_wp = 0;

    hda_w32(&g_hda, HDA_REG_RIRBLBASE, (uint32_t)(g_hda.rirb_phys & 0xffffffffU));
    hda_w32(&g_hda, HDA_REG_RIRBUBASE, (uint32_t)(g_hda.rirb_phys >> 32));
    hda_w8(&g_hda, HDA_REG_RIRBSIZE, 0x02U); /* 256 entries */
    hda_w16(&g_hda, HDA_REG_RIRBWP, 0x8000U);
    for (uint32_t i = 0; i < 100000U; ++i) {
        if (!(hda_r16(&g_hda, HDA_REG_RIRBWP) & 0x8000U)) break;
        __asm__ volatile("pause");
    }
    hda_w16(&g_hda, HDA_REG_RINTCNT, 255U);
    hda_w8(&g_hda, HDA_REG_RIRBSTS, 0x05U);
    g_hda.rirb_rp = 0;

    hda_w8(&g_hda, HDA_REG_CORBCTL, 0x02U); /* RUN */
    /* Enable RIRB DMA + Response Interrupt Flag (RINTCTL) so clearing RIRBSTS
     * resets QEMU/hardware RIRB response counters cleanly across >255 verbs. */
    hda_w8(&g_hda, HDA_REG_RIRBCTL, 0x03U); /* RUN | RINTCTL */
    hda_w32(&g_hda, HDA_REG_DPLBASE, 0);
    hda_w32(&g_hda, HDA_REG_DPUBASE, 0);

    if (!hda_discover_codec(&g_hda)) {
        xscore_serial_write("[WARN] intel-hda: no usable output codec/pin found\n");
        hda_w8(&g_hda, HDA_REG_CORBCTL, 0);
        hda_w8(&g_hda, HDA_REG_RIRBCTL, 0);
        return;
    }

    /* Enable MSI vector 46 if supported; otherwise route INTx GSI. */
    g_hda.use_msi = xscore_pci_enable_msi(dev, XSCORE_IRQ_INTEL_HDA);
    if (!g_hda.use_msi) {
        uint32_t il = xscore_pci_read32(dev->bus, dev->slot, dev->function, 0x3c);
        uint8_t irq = (uint8_t)(il & 0xffU);
        if (irq > 0 && irq < 32) {
            (void)xscore_irq_route_gsi(irq, XSCORE_IRQ_INTEL_HDA, 1, 1);
        }
    }

    copy_str(g_hda_dev.name, sizeof(g_hda_dev.name), "Intel High Definition Audio");
    copy_str(g_hda_dev.driver_name, sizeof(g_hda_dev.driver_name), "intel-hda");
    g_hda_dev.driver_type = AKAOS_AUDIO_DRV_INTEL_HDA;
    g_hda_dev.caps = AKAOS_AUDIO_CAP_PLAYBACK |
                      AKAOS_AUDIO_CAP_RATE_48000 |
                      AKAOS_AUDIO_CAP_RATE_44100 |
                      (g_hda.has_hw_amp ? (AKAOS_AUDIO_CAP_HW_VOLUME | AKAOS_AUDIO_CAP_HW_MUTE) : 0U);
    g_hda_dev.priority = XSCORE_AUDIO_PRIO_HDA;
    g_hda_dev.rate = 48000U;
    g_hda_dev.channels = 2U;
    g_hda_dev.bits = 16U;
    g_hda_dev.priv = &g_hda;
    g_hda_dev.init = hda_init_stream;
    g_hda_dev.write = hda_write;
    g_hda_dev.read = 0;
    g_hda_dev.set_volume = hda_set_volume;
    g_hda_dev.set_mute = hda_set_mute;
    g_hda_dev.get_pos = hda_get_pos;
    g_hda_dev.avail = hda_avail;
    g_hda_dev.stop = hda_stop;
    g_hda_dev.suspend = hda_stop;
    g_hda_dev.release = hda_stop;
    g_hda_dev.poll_irq = hda_poll_irq;

    g_hda_present = 1;
    (void)hda_init_stream(&g_hda_dev, 48000U, 2U, 16U);
    (void)xscore_audio_register_device(&g_hda_dev);
#endif
}
