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

/* VirtIO 1.2 §5.14 Sound Device (PCI 0x1AF4:0x1059) */
#define VIRTIO_VENDOR_ID         UINT16_C(0x1af4)
#define VIRTIO_SND_DEVICE_ID     UINT16_C(0x1059)

#define VIRTIO_PCI_CAP_COMMON    1U
#define VIRTIO_PCI_CAP_NOTIFY    2U
#define VIRTIO_PCI_CAP_ISR       3U
#define VIRTIO_PCI_CAP_DEVICE    4U

#define VIRTIO_STATUS_ACK        1U
#define VIRTIO_STATUS_DRIVER     2U
#define VIRTIO_STATUS_DRIVER_OK  4U
#define VIRTIO_STATUS_FEAT_OK    8U
#define VIRTIO_STATUS_FAILED     128U

#define VIRTQ_DESC_F_NEXT        1U
#define VIRTQ_DESC_F_WRITE       2U

#define VIRTIO_SND_VQ_CONTROL    0U
#define VIRTIO_SND_VQ_EVENT      1U
#define VIRTIO_SND_VQ_TX         2U
#define VIRTIO_SND_VQ_RX         3U

#define VIRTIO_SND_D_OUTPUT      0U
#define VIRTIO_SND_D_INPUT       1U

#define VIRTIO_SND_R_PCM_INFO       UINT32_C(0x0100)
#define VIRTIO_SND_R_PCM_SET_PARAMS UINT32_C(0x0101)
#define VIRTIO_SND_R_PCM_PREPARE    UINT32_C(0x0102)
#define VIRTIO_SND_R_PCM_RELEASE    UINT32_C(0x0103)
#define VIRTIO_SND_R_PCM_START      UINT32_C(0x0104)
#define VIRTIO_SND_R_PCM_STOP       UINT32_C(0x0105)

#define VIRTIO_SND_S_OK             UINT32_C(0x8000)

#define VIRTIO_SND_PCM_FMT_S16      5U
#define VIRTIO_SND_PCM_RATE_44100   6U
#define VIRTIO_SND_PCM_RATE_48000   7U

#define VSND_CTRL_QSIZE          16U
#define VSND_EVT_QSIZE           8U
#define VSND_TX_QSIZE            32U
#define VSND_RX_QSIZE            16U
#define VSND_TX_PERIODS          8U
#define VSND_PERIOD_BYTES        4096U
#define VSND_BUFFER_BYTES        (VSND_TX_PERIODS * VSND_PERIOD_BYTES)
#define VSND_MAX_STREAMS         8U

struct virtq_desc {
    uint64_t addr;
    uint32_t len;
    uint16_t flags;
    uint16_t next;
} __attribute__((packed));

struct virtq_avail {
    uint16_t flags;
    uint16_t idx;
    uint16_t ring[];
} __attribute__((packed));

struct virtq_used_elem {
    uint32_t id;
    uint32_t len;
} __attribute__((packed));

struct virtq_used {
    uint16_t flags;
    uint16_t idx;
    struct virtq_used_elem ring[];
} __attribute__((packed));

struct virtio_pci_common_cfg {
    uint32_t device_feature_select;
    uint32_t device_feature;
    uint32_t driver_feature_select;
    uint32_t driver_feature;
    uint16_t msix_config;
    uint16_t num_queues;
    uint8_t  device_status;
    uint8_t  config_generation;
    uint16_t queue_select;
    uint16_t queue_size;
    uint16_t queue_msix_vector;
    uint16_t queue_enable;
    uint16_t queue_notify_off;
    uint64_t queue_desc;
    uint64_t queue_driver;
    uint64_t queue_device;
} __attribute__((packed));

struct virtio_snd_config {
    uint32_t jacks;
    uint32_t streams;
    uint32_t chmaps;
} __attribute__((packed));

struct virtio_snd_hdr {
    uint32_t code;
} __attribute__((packed));

struct virtio_snd_query_info {
    struct virtio_snd_hdr hdr;
    uint32_t start_id;
    uint32_t count;
    uint32_t size;
} __attribute__((packed));

struct virtio_snd_pcm_info {
    uint32_t hda_fn_nid;
    uint32_t features;
    uint64_t formats;
    uint64_t rates;
    uint8_t  direction;
    uint8_t  channels_min;
    uint8_t  channels_max;
    uint8_t  padding[5];
} __attribute__((packed));

struct virtio_snd_pcm_hdr {
    struct virtio_snd_hdr hdr;
    uint32_t stream_id;
} __attribute__((packed));

struct virtio_snd_pcm_set_params {
    struct virtio_snd_pcm_hdr hdr;
    uint32_t buffer_bytes;
    uint32_t period_bytes;
    uint32_t features;
    uint8_t  channels;
    uint8_t  format;
    uint8_t  rate;
    uint8_t  padding;
} __attribute__((packed));

struct virtio_snd_pcm_xfer {
    uint32_t stream_id;
} __attribute__((packed));

struct virtio_snd_pcm_status {
    uint32_t status;
    uint32_t latency_bytes;
} __attribute__((packed));

struct virtio_snd_event {
    struct virtio_snd_hdr hdr;
    uint32_t data;
} __attribute__((packed));

struct vsnd_queue {
    uint16_t size;
    uint16_t notify_off;
    uint16_t last_used_idx;
    uint64_t phys;
    volatile struct virtq_desc *desc;
    volatile struct virtq_avail *avail;
    volatile struct virtq_used *used;
};

struct vsnd_state {
    const struct xscore_pci_device *pci;
    volatile struct virtio_pci_common_cfg *common;
    volatile uint8_t *notify_base;
    uint32_t notify_mult;
    volatile uint8_t *isr;
    volatile struct virtio_snd_config *dev_cfg;
    int use_msix;
    uint8_t irq_line;

    struct vsnd_queue q_ctrl;
    struct vsnd_queue q_evt;
    struct vsnd_queue q_tx;
    struct vsnd_queue q_rx;

    uint64_t ctrl_dma_phys;
    uint64_t evt_dma_phys;
    uint64_t tx_dma_phys;
    uint64_t tx_meta_phys;

    uint32_t tx_stream_id;
    uint32_t rx_stream_id;
    int has_tx;
    int has_rx;
    int prepared;
    int started;
    int irq_seen;

    uint32_t tx_free_mask;
    uint32_t tx_in_flight;
    uint32_t tx_slot_bytes[VSND_TX_PERIODS];
    uint8_t tx_stage[VSND_PERIOD_BYTES];
    uint32_t tx_stage_len;
    uint32_t rate;
    uint16_t channels;
};

static struct vsnd_state g_vsnd;
static struct xscore_audio_device g_vsnd_dev;
static int g_vsnd_present = 0;

static void zero_mem(void *p, size_t n) {
    uint8_t *b = (uint8_t *)p;
    for (size_t i = 0; i < n; ++i) b[i] = 0;
}

static void copy_mem(void *dst, const void *src, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    for (size_t i = 0; i < n; ++i) d[i] = s[i];
}

static void copy_str(char *dst, size_t cap, const char *src) {
    size_t i = 0;
    while (src && src[i] && i + 1 < cap) {
        dst[i] = src[i];
        ++i;
    }
    dst[i] = '\0';
}

static int parse_virtio_caps(struct vsnd_state *s,
                             const struct xscore_pci_device *dev) {
    uint32_t st = xscore_pci_read32(dev->bus, dev->slot, dev->function, 0x04);
    if (!((st >> 16) & (1U << 4))) return 0;
    uint8_t ptr = (uint8_t)(xscore_pci_read32(dev->bus, dev->slot, dev->function, 0x34) & 0xfcU);
    int limit = 0;
    while (ptr >= 0x40 && limit++ < 48) {
        uint32_t w0 = xscore_pci_read32(dev->bus, dev->slot, dev->function, ptr);
        uint8_t cap_id = (uint8_t)(w0 & 0xffU);
        uint8_t next = (uint8_t)((w0 >> 8) & 0xfcU);
        if (cap_id == 0x09U) {
            uint8_t cfg_type = (uint8_t)((w0 >> 24) & 0xffU);
            uint32_t w1 = xscore_pci_read32(dev->bus, dev->slot, dev->function, (uint8_t)(ptr + 4));
            uint8_t bar = (uint8_t)(w1 & 0xffU);
            uint32_t offset = xscore_pci_read32(dev->bus, dev->slot, dev->function, (uint8_t)(ptr + 8));
            uint32_t length = xscore_pci_read32(dev->bus, dev->slot, dev->function, (uint8_t)(ptr + 12));
            if (bar < 6 && !dev->bar_is_io[bar] && dev->bars[bar] && length > 0 &&
                (uint64_t)offset + (uint64_t)length <= (uint64_t)dev->bar_sizes[bar]) {
                uint64_t addr = dev->bars[bar] + offset;
                void *mapped = xscore_pci_map_mmio(addr, length);
                if (!mapped) return 0;
                if (cfg_type == VIRTIO_PCI_CAP_COMMON) {
                    s->common = (volatile struct virtio_pci_common_cfg *)mapped;
                } else if (cfg_type == VIRTIO_PCI_CAP_NOTIFY) {
                    s->notify_base = (volatile uint8_t *)mapped;
                    s->notify_mult = xscore_pci_read32(dev->bus, dev->slot, dev->function, (uint8_t)(ptr + 16));
                } else if (cfg_type == VIRTIO_PCI_CAP_ISR) {
                    s->isr = (volatile uint8_t *)mapped;
                } else if (cfg_type == VIRTIO_PCI_CAP_DEVICE) {
                    s->dev_cfg = (volatile struct virtio_snd_config *)mapped;
                }
            }
        }
        ptr = next;
    }
    return s->common && s->notify_base && s->dev_cfg;
}

static inline void vsnd_notify(struct vsnd_state *s, struct vsnd_queue *q,
                               uint16_t qidx) {
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    volatile uint16_t *doorbell = (volatile uint16_t *)(uintptr_t)(
        s->notify_base + (uint64_t)q->notify_off * (uint64_t)s->notify_mult);
    *doorbell = qidx;
}

static int vsnd_setup_queue(struct vsnd_state *s, uint16_t qidx,
                            struct vsnd_queue *q, uint16_t want_size) {
    s->common->queue_select = qidx;
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    uint16_t max_sz = s->common->queue_size;
    if (max_sz == 0) return 0;
    if (want_size > max_sz) want_size = max_sz;

    /* 1 page (4096B) holds desc + avail + used cleanly for <= 64 entries. */
    uint64_t phys = xscore_pmm_allocate_zone(ZONE_DMA32, 0);
    if (!phys) return 0;
    zero_mem((void *)(uintptr_t)phys, 4096U);

    q->size = want_size;
    q->last_used_idx = 0;
    q->phys = phys;
    q->desc = (volatile struct virtq_desc *)(uintptr_t)phys;
    q->avail = (volatile struct virtq_avail *)(uintptr_t)(phys + 1024U);
    q->used = (volatile struct virtq_used *)(uintptr_t)(phys + 2048U);

    s->common->queue_size = want_size;
    s->common->queue_desc = phys;
    s->common->queue_driver = phys + 1024U;
    s->common->queue_device = phys + 2048U;
    s->common->queue_msix_vector = s->use_msix ? 0U : 0xffffU;
    s->common->queue_enable = 1U;
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    q->notify_off = s->common->queue_notify_off;
    return 1;
}

static int vsnd_ctrl_xfer(struct vsnd_state *s, const void *req, uint32_t req_len,
                          void *resp, uint32_t resp_len, void *extra, uint32_t extra_len) {
    if (!s->ctrl_dma_phys || req_len > 256U || resp_len > 64U || extra_len > 1024U) {
        return 0;
    }
    uint8_t *base = (uint8_t *)(uintptr_t)s->ctrl_dma_phys;
    uint8_t *req_buf = base;
    uint8_t *resp_buf = base + 512U;
    uint8_t *extra_buf = base + 1024U;
    copy_mem(req_buf, req, req_len);
    zero_mem(resp_buf, resp_len);
    if (extra && extra_len) zero_mem(extra_buf, extra_len);

    struct vsnd_queue *q = &s->q_ctrl;
    uint16_t head = 0;
    q->desc[0].addr = s->ctrl_dma_phys;
    q->desc[0].len = req_len;
    q->desc[0].flags = VIRTQ_DESC_F_NEXT;
    q->desc[0].next = 1;

    q->desc[1].addr = s->ctrl_dma_phys + 512U;
    q->desc[1].len = resp_len;
    q->desc[1].flags = VIRTQ_DESC_F_WRITE | (extra && extra_len ? VIRTQ_DESC_F_NEXT : 0);
    q->desc[1].next = 2;

    if (extra && extra_len) {
        q->desc[2].addr = s->ctrl_dma_phys + 1024U;
        q->desc[2].len = extra_len;
        q->desc[2].flags = VIRTQ_DESC_F_WRITE;
        q->desc[2].next = 0;
    }

    uint16_t aidx = q->avail->idx;
    q->avail->ring[aidx % q->size] = head;
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    q->avail->idx = (uint16_t)(aidx + 1U);
    vsnd_notify(s, q, VIRTIO_SND_VQ_CONTROL);

    uint32_t spins = 0;
    while (q->used->idx == q->last_used_idx) {
        if (++spins > 20000000U) {
            xscore_serial_write("[WARN] virtio-snd controlq timeout\n");
            return 0;
        }
        __asm__ volatile("pause");
    }
    q->last_used_idx = q->used->idx;
    copy_mem(resp, resp_buf, resp_len);
    if (extra && extra_len) copy_mem(extra, extra_buf, extra_len);
    return 1;
}

static void vsnd_reap_tx_locked(struct vsnd_state *s) {
    struct vsnd_queue *q = &s->q_tx;
    int freed = 0;
    while (q->used->idx != q->last_used_idx) {
        uint16_t u_slot = (uint16_t)(q->last_used_idx % q->size);
        uint32_t desc_head = q->used->ring[u_slot].id;
        q->last_used_idx = (uint16_t)(q->last_used_idx + 1U);
        if (desc_head % 3U == 0 && (desc_head / 3U) < VSND_TX_PERIODS) {
            uint32_t slot = desc_head / 3U;
            uint32_t bit = 1U << slot;
            if (!(s->tx_free_mask & bit)) {
                s->tx_free_mask |= bit;
                if (s->tx_in_flight > 0) --s->tx_in_flight;
                uint32_t fb = (uint32_t)(s->channels ? s->channels : 2U) * 2U;
                if (fb) g_vsnd_dev.frames_played += s->tx_slot_bytes[slot] / fb;
                s->tx_slot_bytes[slot] = 0;
                freed = 1;
            }
        }
    }
    /* Reclaim eventq buffers so host never stalls waiting for event descriptors. */
    struct vsnd_queue *eq = &s->q_evt;
    int evt_refill = 0;
    while (eq->used->idx != eq->last_used_idx) {
        uint16_t u_slot = (uint16_t)(eq->last_used_idx % eq->size);
        uint32_t id = eq->used->ring[u_slot].id;
        eq->last_used_idx = (uint16_t)(eq->last_used_idx + 1U);
        if (id < eq->size) {
            uint16_t aidx = eq->avail->idx;
            eq->avail->ring[aidx % eq->size] = (uint16_t)id;
            eq->avail->idx = (uint16_t)(aidx + 1U);
            evt_refill = 1;
        }
    }
    if (evt_refill) vsnd_notify(s, eq, VIRTIO_SND_VQ_EVENT);
    if (freed) xscore_audio_notify_space();
}

static int vsnd_submit_period_locked(struct vsnd_state *s, const uint8_t *pcm,
                                     uint32_t bytes) {
    if (bytes == 0 || bytes > VSND_PERIOD_BYTES) return 0;
    if (s->tx_free_mask == 0) return 0;
    uint32_t slot = 0;
    while (slot < VSND_TX_PERIODS && !(s->tx_free_mask & (1U << slot))) ++slot;
    if (slot >= VSND_TX_PERIODS) return 0;

    uint8_t *buf = (uint8_t *)(uintptr_t)(s->tx_dma_phys + (uint64_t)slot * VSND_PERIOD_BYTES);
    struct virtio_snd_pcm_xfer *xfer =
        (struct virtio_snd_pcm_xfer *)(uintptr_t)(s->tx_meta_phys + slot * 32U);
    struct virtio_snd_pcm_status *st =
        (struct virtio_snd_pcm_status *)(uintptr_t)(s->tx_meta_phys + slot * 32U + 16U);

    xfer->stream_id = s->tx_stream_id;
    st->status = 0;
    st->latency_bytes = 0;

    /* Apply software volume scaling & mute cleanly (no wraparound). */
    if (g_vsnd_dev.muted || g_vsnd_dev.volume == 0) {
        zero_mem(buf, bytes);
    } else if (g_vsnd_dev.volume >= 100U) {
        copy_mem(buf, pcm, bytes);
    } else {
        const int16_t *src = (const int16_t *)pcm;
        int16_t *dst = (int16_t *)buf;
        uint32_t samples = bytes / 2U;
        int32_t vol = (int32_t)g_vsnd_dev.volume;
        for (uint32_t i = 0; i < samples; ++i) {
            int32_t v = ((int32_t)src[i] * vol) / 100;
            if (v > 32767) v = 32767;
            if (v < -32768) v = -32768;
            dst[i] = (int16_t)v;
        }
    }

    uint16_t d0 = (uint16_t)(slot * 3U);
    uint16_t d1 = (uint16_t)(d0 + 1U);
    uint16_t d2 = (uint16_t)(d0 + 2U);
    struct vsnd_queue *q = &s->q_tx;

    q->desc[d0].addr = s->tx_meta_phys + slot * 32U;
    q->desc[d0].len = sizeof(struct virtio_snd_pcm_xfer);
    q->desc[d0].flags = VIRTQ_DESC_F_NEXT;
    q->desc[d0].next = d1;

    q->desc[d1].addr = s->tx_dma_phys + (uint64_t)slot * VSND_PERIOD_BYTES;
    q->desc[d1].len = bytes;
    q->desc[d1].flags = VIRTQ_DESC_F_NEXT;
    q->desc[d1].next = d2;

    q->desc[d2].addr = s->tx_meta_phys + slot * 32U + 16U;
    q->desc[d2].len = sizeof(struct virtio_snd_pcm_status);
    q->desc[d2].flags = VIRTQ_DESC_F_WRITE;
    q->desc[d2].next = 0;

    s->tx_free_mask &= ~(1U << slot);
    s->tx_slot_bytes[slot] = bytes;
    ++s->tx_in_flight;

    uint16_t aidx = q->avail->idx;
    q->avail->ring[aidx % q->size] = d0;
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    q->avail->idx = (uint16_t)(aidx + 1U);
    vsnd_notify(s, q, VIRTIO_SND_VQ_TX);
    return 1;
}

static int vsnd_stream_cmd(struct vsnd_state *s, uint32_t code, uint32_t sid) {
    struct virtio_snd_pcm_hdr req;
    struct virtio_snd_hdr resp;
    zero_mem(&req, sizeof(req));
    req.hdr.code = code;
    req.stream_id = sid;
    return vsnd_ctrl_xfer(s, &req, sizeof(req), &resp, sizeof(resp), 0, 0) &&
           resp.code == VIRTIO_SND_S_OK;
}

static int vsnd_init_stream(struct xscore_audio_device *dev, uint32_t rate,
                            uint16_t channels, uint16_t bits) {
    struct vsnd_state *s = (struct vsnd_state *)dev->priv;
    if (!s || !s->has_tx || bits != 16U || (channels != 1U && channels != 2U)) {
        return 0;
    }
    uint8_t rate_id = 0;
    if (rate == 48000U) rate_id = VIRTIO_SND_PCM_RATE_48000;
    else if (rate == 44100U) rate_id = VIRTIO_SND_PCM_RATE_44100;
    else return 0;

    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    if (s->started) {
        (void)vsnd_stream_cmd(s, VIRTIO_SND_R_PCM_STOP, s->tx_stream_id);
        s->started = 0;
    }
    if (s->prepared) {
        (void)vsnd_stream_cmd(s, VIRTIO_SND_R_PCM_RELEASE, s->tx_stream_id);
        s->prepared = 0;
    }
    vsnd_reap_tx_locked(s);

    struct virtio_snd_pcm_set_params params;
    struct virtio_snd_hdr resp;
    zero_mem(&params, sizeof(params));
    params.hdr.hdr.code = VIRTIO_SND_R_PCM_SET_PARAMS;
    params.hdr.stream_id = s->tx_stream_id;
    params.buffer_bytes = VSND_BUFFER_BYTES;
    params.period_bytes = VSND_PERIOD_BYTES;
    params.features = 0;
    params.channels = (uint8_t)channels;
    params.format = VIRTIO_SND_PCM_FMT_S16;
    params.rate = rate_id;

    int ok = vsnd_ctrl_xfer(s, &params, sizeof(params), &resp, sizeof(resp), 0, 0) &&
             resp.code == VIRTIO_SND_S_OK;
    if (ok) ok = vsnd_stream_cmd(s, VIRTIO_SND_R_PCM_PREPARE, s->tx_stream_id);
    if (ok) {
        s->prepared = 1;
        s->rate = rate;
        s->channels = channels;
        s->tx_stage_len = 0;
        dev->rate = rate;
        dev->channels = channels;
        dev->bits = 16U;
    }
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return ok;
}

static int64_t vsnd_write(struct xscore_audio_device *dev, const void *pcm,
                          uint64_t frames) {
    struct vsnd_state *s = (struct vsnd_state *)dev->priv;
    if (!s || !pcm || frames == 0 || !s->has_tx) return -AKAOS_ENODEV;
    uint32_t fb = (uint32_t)(s->channels ? s->channels : 2U) * 2U;
    if (frames > UINT64_MAX / fb) return -AKAOS_EINVAL;
    uint64_t total_bytes64 = frames * fb;
    if (total_bytes64 > 65536U) total_bytes64 = 65536U;
    uint32_t total_bytes = (uint32_t)total_bytes64;
    const uint8_t *src = (const uint8_t *)pcm;
    uint32_t consumed = 0;

    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    if (!s->prepared) {
        xscore_spin_unlock_irqrestore(&dev->lock, flags);
        if (!vsnd_init_stream(dev, dev->rate ? dev->rate : 48000U,
                              dev->channels ? dev->channels : 2U, 16U)) {
            return -AKAOS_EIO;
        }
        flags = xscore_spin_lock_irqsave(&dev->lock);
    }
    vsnd_reap_tx_locked(s);

    while (consumed < total_bytes) {
        uint32_t rem = total_bytes - consumed;
        uint32_t space = VSND_PERIOD_BYTES - s->tx_stage_len;
        uint32_t take = rem < space ? rem : space;
        if (take > 0 && s->tx_free_mask != 0) {
            copy_mem(s->tx_stage + s->tx_stage_len, src + consumed, take);
            s->tx_stage_len += take;
            consumed += take;
        }
        if (s->tx_stage_len >= VSND_PERIOD_BYTES ||
            (s->tx_stage_len >= fb && s->tx_in_flight < 2U)) {
            if (!vsnd_submit_period_locked(s, s->tx_stage, s->tx_stage_len)) {
                break;
            }
            s->tx_stage_len = 0;
            if (!s->started && s->tx_in_flight >= 2U) {
                if (vsnd_stream_cmd(s, VIRTIO_SND_R_PCM_START, s->tx_stream_id)) {
                    s->started = 1;
                    __atomic_store_n(&dev->running, 1, __ATOMIC_RELEASE);
                }
            }
        } else if (s->tx_free_mask == 0) {
            break;
        }
    }
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    if (consumed == 0) return -AKAOS_EAGAIN;
    return (int64_t)(consumed / fb);
}

static uint32_t vsnd_avail(struct xscore_audio_device *dev) {
    struct vsnd_state *s = (struct vsnd_state *)dev->priv;
    if (!s) return 0;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    vsnd_reap_tx_locked(s);
    uint32_t free_slots = 0;
    for (uint32_t i = 0; i < VSND_TX_PERIODS; ++i) {
        if (s->tx_free_mask & (1U << i)) ++free_slots;
    }
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return free_slots * VSND_PERIOD_BYTES;
}

static uint64_t vsnd_get_pos(struct xscore_audio_device *dev) {
    struct vsnd_state *s = (struct vsnd_state *)dev->priv;
    if (!s) return 0;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    vsnd_reap_tx_locked(s);
    uint64_t p = dev->frames_played;
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return p;
}

static int vsnd_set_volume(struct xscore_audio_device *dev, uint32_t percent) {
    (void)dev;
    (void)percent;
    return 0;
}

static int vsnd_set_mute(struct xscore_audio_device *dev, int muted) {
    (void)dev;
    (void)muted;
    return 0;
}

static void vsnd_stop(struct xscore_audio_device *dev) {
    struct vsnd_state *s = (struct vsnd_state *)dev->priv;
    if (!s) return;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    if (s->started) {
        (void)vsnd_stream_cmd(s, VIRTIO_SND_R_PCM_STOP, s->tx_stream_id);
        s->started = 0;
    }
    __atomic_store_n(&dev->running, 0, __ATOMIC_RELEASE);
    s->tx_stage_len = 0;
    vsnd_reap_tx_locked(s);
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
}

static void vsnd_release(struct xscore_audio_device *dev) {
    struct vsnd_state *s = (struct vsnd_state *)dev->priv;
    if (!s) return;
    vsnd_stop(dev);
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    if (s->prepared) {
        (void)vsnd_stream_cmd(s, VIRTIO_SND_R_PCM_RELEASE, s->tx_stream_id);
        s->prepared = 0;
    }
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
}

static void vsnd_poll_irq(struct xscore_audio_device *dev) {
    struct vsnd_state *s = (struct vsnd_state *)dev->priv;
    if (!s) return;
    if (s->q_tx.used->idx != s->q_tx.last_used_idx ||
        s->q_evt.used->idx != s->q_evt.last_used_idx) {
        uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
        vsnd_reap_tx_locked(s);
        xscore_spin_unlock_irqrestore(&dev->lock, flags);
    }
}

void xscore_virtio_snd_interrupt(void) {
    if (!g_vsnd_present) return;
    if (!g_vsnd.irq_seen) {
        g_vsnd.irq_seen = 1;
        xscore_serial_write("[INFO] Audio IRQ received (virtio-snd)\n");
    }
    if (!g_vsnd.use_msix && g_vsnd.isr) {
        (void)*g_vsnd.isr;
    }
    uintptr_t flags = xscore_spin_lock_irqsave(&g_vsnd_dev.lock);
    vsnd_reap_tx_locked(&g_vsnd);
    xscore_spin_unlock_irqrestore(&g_vsnd_dev.lock, flags);
}

void xscore_virtio_snd_initialize(void) {
#if defined(__x86_64__) || defined(__i386__)
    const struct xscore_pci_device *dev =
        xscore_pci_find(VIRTIO_VENDOR_ID, VIRTIO_SND_DEVICE_ID);
    if (!dev) return;
    if (!xscore_pci_enable_bus_master(dev)) return;

    zero_mem(&g_vsnd, sizeof(g_vsnd));
    zero_mem(&g_vsnd_dev, sizeof(g_vsnd_dev));
    g_vsnd.pci = dev;
    g_vsnd.tx_free_mask = (1U << VSND_TX_PERIODS) - 1U;

    if (!parse_virtio_caps(&g_vsnd, dev)) {
        xscore_serial_write("[WARN] virtio-snd: missing modern PCI capabilities\n");
        return;
    }

    /* Reset device. */
    g_vsnd.common->device_status = 0;
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    g_vsnd.common->device_status = VIRTIO_STATUS_ACK | VIRTIO_STATUS_DRIVER;

    /* Negotiate VIRTIO_F_VERSION_1 (bit 32). */
    g_vsnd.common->device_feature_select = 1U;
    uint32_t f1 = g_vsnd.common->device_feature;
    g_vsnd.common->driver_feature_select = 0U;
    g_vsnd.common->driver_feature = 0U;
    g_vsnd.common->driver_feature_select = 1U;
    g_vsnd.common->driver_feature = f1 & 1U;
    g_vsnd.common->device_status =
        VIRTIO_STATUS_ACK | VIRTIO_STATUS_DRIVER | VIRTIO_STATUS_FEAT_OK;
    if (!(g_vsnd.common->device_status & VIRTIO_STATUS_FEAT_OK)) {
        xscore_serial_write("[WARN] virtio-snd: FEATURES_OK rejected\n");
        g_vsnd.common->device_status = VIRTIO_STATUS_FAILED;
        return;
    }

    /* Prefer MSI-X vector 45; fall back to INTx GSI routed to vector 45. */
    g_vsnd.use_msix = xscore_pci_enable_msix(dev, XSCORE_IRQ_VIRTIO_SND);
    if (g_vsnd.use_msix) {
        g_vsnd.common->msix_config = 0xffffU;
    } else {
        uint32_t il = xscore_pci_read32(dev->bus, dev->slot, dev->function, 0x3c);
        g_vsnd.irq_line = (uint8_t)(il & 0xffU);
        if (g_vsnd.irq_line > 0 && g_vsnd.irq_line < 32) {
            (void)xscore_irq_route_gsi(g_vsnd.irq_line, XSCORE_IRQ_VIRTIO_SND, 1, 1);
        }
    }

    /* Configure all 4 virtqueues per VirtIO 1.2 §5.14. */
    if (!vsnd_setup_queue(&g_vsnd, VIRTIO_SND_VQ_CONTROL, &g_vsnd.q_ctrl, VSND_CTRL_QSIZE) ||
        !vsnd_setup_queue(&g_vsnd, VIRTIO_SND_VQ_EVENT, &g_vsnd.q_evt, VSND_EVT_QSIZE) ||
        !vsnd_setup_queue(&g_vsnd, VIRTIO_SND_VQ_TX, &g_vsnd.q_tx, VSND_TX_QSIZE) ||
        !vsnd_setup_queue(&g_vsnd, VIRTIO_SND_VQ_RX, &g_vsnd.q_rx, VSND_RX_QSIZE)) {
        xscore_serial_write("[WARN] virtio-snd: virtqueue setup failed\n");
        g_vsnd.common->device_status = VIRTIO_STATUS_FAILED;
        return;
    }

    g_vsnd.ctrl_dma_phys = xscore_pmm_allocate_zone(ZONE_DMA32, 0);
    g_vsnd.evt_dma_phys = xscore_pmm_allocate_zone(ZONE_DMA32, 0);
    g_vsnd.tx_dma_phys = xscore_pmm_allocate_zone(ZONE_DMA32, 3); /* 32 KiB */
    g_vsnd.tx_meta_phys = xscore_pmm_allocate_zone(ZONE_DMA32, 0);
    if (!g_vsnd.ctrl_dma_phys || !g_vsnd.evt_dma_phys ||
        !g_vsnd.tx_dma_phys || !g_vsnd.tx_meta_phys) {
        xscore_serial_write("[WARN] virtio-snd: DMA allocation failed\n");
        g_vsnd.common->device_status = VIRTIO_STATUS_FAILED;
        return;
    }
    zero_mem((void *)(uintptr_t)g_vsnd.ctrl_dma_phys, 4096U);
    zero_mem((void *)(uintptr_t)g_vsnd.evt_dma_phys, 4096U);
    zero_mem((void *)(uintptr_t)g_vsnd.tx_dma_phys, VSND_BUFFER_BYTES);
    zero_mem((void *)(uintptr_t)g_vsnd.tx_meta_phys, 4096U);

    /* Post eventq buffers. */
    for (uint16_t i = 0; i < g_vsnd.q_evt.size; ++i) {
        g_vsnd.q_evt.desc[i].addr = g_vsnd.evt_dma_phys + i * 16U;
        g_vsnd.q_evt.desc[i].len = sizeof(struct virtio_snd_event);
        g_vsnd.q_evt.desc[i].flags = VIRTQ_DESC_F_WRITE;
        g_vsnd.q_evt.desc[i].next = 0;
        g_vsnd.q_evt.avail->ring[i] = i;
    }
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    g_vsnd.q_evt.avail->idx = g_vsnd.q_evt.size;

    g_vsnd.common->device_status =
        VIRTIO_STATUS_ACK | VIRTIO_STATUS_DRIVER |
        VIRTIO_STATUS_FEAT_OK | VIRTIO_STATUS_DRIVER_OK;
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    vsnd_notify(&g_vsnd, &g_vsnd.q_evt, VIRTIO_SND_VQ_EVENT);

    uint32_t streams = g_vsnd.dev_cfg->streams;
    if (streams == 0) {
        xscore_serial_write("[INFO] virtio-snd: zero PCM streams exposed\n");
        return;
    }
    if (streams > VSND_MAX_STREAMS) streams = VSND_MAX_STREAMS;

    struct virtio_snd_query_info qinfo;
    struct virtio_snd_hdr resp;
    struct virtio_snd_pcm_info infos[VSND_MAX_STREAMS];
    zero_mem(&qinfo, sizeof(qinfo));
    zero_mem(infos, sizeof(infos));
    qinfo.hdr.code = VIRTIO_SND_R_PCM_INFO;
    qinfo.start_id = 0;
    qinfo.count = streams;
    qinfo.size = sizeof(struct virtio_snd_pcm_info);

    if (!vsnd_ctrl_xfer(&g_vsnd, &qinfo, sizeof(qinfo), &resp, sizeof(resp),
                        infos, streams * (uint32_t)sizeof(struct virtio_snd_pcm_info)) ||
        resp.code != VIRTIO_SND_S_OK) {
        xscore_serial_write("[WARN] virtio-snd: PCM_INFO failed\n");
        return;
    }

    uint32_t caps = 0;
    for (uint32_t i = 0; i < streams; ++i) {
        if (infos[i].direction == VIRTIO_SND_D_OUTPUT && !g_vsnd.has_tx) {
            if (infos[i].formats & (UINT64_C(1) << VIRTIO_SND_PCM_FMT_S16)) {
                g_vsnd.tx_stream_id = i;
                g_vsnd.has_tx = 1;
                caps |= AKAOS_AUDIO_CAP_PLAYBACK;
                if (infos[i].rates & (UINT64_C(1) << VIRTIO_SND_PCM_RATE_48000)) {
                    caps |= AKAOS_AUDIO_CAP_RATE_48000;
                }
                if (infos[i].rates & (UINT64_C(1) << VIRTIO_SND_PCM_RATE_44100)) {
                    caps |= AKAOS_AUDIO_CAP_RATE_44100;
                }
            }
        } else if (infos[i].direction == VIRTIO_SND_D_INPUT && !g_vsnd.has_rx) {
            g_vsnd.rx_stream_id = i;
            g_vsnd.has_rx = 1;
            caps |= AKAOS_AUDIO_CAP_CAPTURE;
        }
    }
    if (!g_vsnd.has_tx) {
        xscore_serial_write("[WARN] virtio-snd: no S16LE playback stream\n");
        return;
    }

    uint32_t pref_rate = (caps & AKAOS_AUDIO_CAP_RATE_48000) ? 48000U : 44100U;
    copy_str(g_vsnd_dev.name, sizeof(g_vsnd_dev.name), "VirtIO Sound Device");
    copy_str(g_vsnd_dev.driver_name, sizeof(g_vsnd_dev.driver_name), "virtio-snd");
    g_vsnd_dev.driver_type = AKAOS_AUDIO_DRV_VIRTIO_SND;
    g_vsnd_dev.caps = caps;
    g_vsnd_dev.priority = XSCORE_AUDIO_PRIO_VIRTIO;
    g_vsnd_dev.rate = pref_rate;
    g_vsnd_dev.channels = 2U;
    g_vsnd_dev.bits = 16U;
    g_vsnd_dev.priv = &g_vsnd;
    g_vsnd_dev.init = vsnd_init_stream;
    g_vsnd_dev.write = vsnd_write;
    g_vsnd_dev.read = 0; /* Capture gated/disabled until explicitly enabled */
    g_vsnd_dev.set_volume = vsnd_set_volume;
    g_vsnd_dev.set_mute = vsnd_set_mute;
    g_vsnd_dev.get_pos = vsnd_get_pos;
    g_vsnd_dev.avail = vsnd_avail;
    g_vsnd_dev.stop = vsnd_stop;
    g_vsnd_dev.suspend = vsnd_release;
    g_vsnd_dev.release = vsnd_release;
    g_vsnd_dev.poll_irq = vsnd_poll_irq;

    g_vsnd_present = 1;
    (void)vsnd_init_stream(&g_vsnd_dev, pref_rate, 2U, 16U);
    (void)xscore_audio_register_device(&g_vsnd_dev);
#endif
}
