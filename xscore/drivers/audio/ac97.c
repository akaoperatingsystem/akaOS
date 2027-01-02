#include <akaos/errno.h>
#include <xscore/audio.h>
#include <xscore/apic.h>
#include <xscore/memory.h>
#include <xscore/pci.h>
#include <xscore/serial.h>
#include <xscore/smp.h>
#include <stddef.h>
#include <stdint.h>

/* Intel ICH / AC97 Audio Controller — PCI class 0x04, subclass 0x01
 * Register layout per Intel AC97 2.3 / OSDev Wiki. */
#define AC97_NAM_RESET          0x00U
#define AC97_NAM_MASTER_VOL     0x02U
#define AC97_NAM_PCM_OUT_VOL    0x18U
#define AC97_NAM_EXT_AUDIO_ID   0x28U
#define AC97_NAM_EXT_AUDIO_CTRL 0x2aU
#define AC97_NAM_PCM_FRONT_RATE 0x2cU

#define AC97_NABM_PO_BDBAR      0x10U
#define AC97_NABM_PO_CIV        0x14U
#define AC97_NABM_PO_LVI        0x15U
#define AC97_NABM_PO_SR         0x16U
#define AC97_NABM_PO_PICB       0x18U
#define AC97_NABM_PO_CR         0x1bU
#define AC97_NABM_GLOB_CNT      0x2cU
#define AC97_NABM_GLOB_STA      0x30U

#define AC97_CR_RPBM            (1U << 0)
#define AC97_CR_RR              (1U << 1)
#define AC97_CR_LVBIE           (1U << 3)
#define AC97_CR_IOCE            (1U << 4)
#define AC97_SR_LVBCI           (1U << 2)
#define AC97_SR_BCIS            (1U << 3)
#define AC97_SR_FIFOE           (1U << 4)
#define AC97_GLOB_COLD_RESET    (1U << 1)
#define AC97_GLOB_PCR           (1U << 8)

#define AC97_BDL_COUNT          32U
#define AC97_ENTRY_BYTES        4096U
#define AC97_ENTRY_SAMPLES      (AC97_ENTRY_BYTES / 2U) /* 16-bit samples */
#define AC97_RING_BYTES         (AC97_BDL_COUNT * AC97_ENTRY_BYTES) /* 128 KiB */
#define AC97_BDL_IOC            (1U << 15)

struct ac97_bdl_entry {
    uint32_t phys_addr;
    uint16_t samples;
    uint16_t flags;
} __attribute__((packed));

struct ac97_state {
    uint16_t nam_base;
    uint16_t nabm_base;
    uint64_t bdl_phys;
    uint64_t pcm_phys;
    int has_vra;
    uint32_t write_pos;
    uint32_t last_hw_pos;
    uint32_t buffered;
    uint32_t rate;
    uint16_t channels;
    int started;
    int irq_seen;
};

static struct ac97_state g_ac97;
static struct xscore_audio_device g_ac97_dev;
static int g_ac97_present = 0;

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

#if defined(__x86_64__) || defined(__i386__)
static inline void outb_p(uint16_t p, uint8_t v) { __asm__ volatile("outb %0, %1" : : "a"(v), "Nd"(p)); }
static inline void outw_p(uint16_t p, uint16_t v) { __asm__ volatile("outw %0, %1" : : "a"(v), "Nd"(p)); }
static inline void outl_p(uint16_t p, uint32_t v) { __asm__ volatile("outl %0, %1" : : "a"(v), "Nd"(p)); }
static inline uint8_t inb_p(uint16_t p) { uint8_t v; __asm__ volatile("inb %1, %0" : "=a"(v) : "Nd"(p)); return v; }
static inline uint16_t inw_p(uint16_t p) { uint16_t v; __asm__ volatile("inw %1, %0" : "=a"(v) : "Nd"(p)); return v; }
static inline uint32_t inl_p(uint16_t p) { uint32_t v; __asm__ volatile("inl %1, %0" : "=a"(v) : "Nd"(p)); return v; }
#else
static inline void outb_p(uint16_t p, uint8_t v) { (void)p; (void)v; }
static inline void outw_p(uint16_t p, uint16_t v) { (void)p; (void)v; }
static inline void outl_p(uint16_t p, uint32_t v) { (void)p; (void)v; }
static inline uint8_t inb_p(uint16_t p) { (void)p; return 0; }
static inline uint16_t inw_p(uint16_t p) { (void)p; return 0; }
static inline uint32_t inl_p(uint16_t p) { (void)p; return 0; }
#endif

static void ac97_apply_volume(struct ac97_state *a, uint32_t vol, int muted) {
    if (muted || vol == 0) {
        outw_p((uint16_t)(a->nam_base + AC97_NAM_MASTER_VOL), 0x8000U);
        outw_p((uint16_t)(a->nam_base + AC97_NAM_PCM_OUT_VOL), 0x8008U);
        return;
    }
    if (vol > 100U) vol = 100U;
    uint16_t atten = (uint16_t)(((100U - vol) * 31U + 50U) / 100U);
    uint16_t reg = (uint16_t)((atten << 8) | atten);
    outw_p((uint16_t)(a->nam_base + AC97_NAM_MASTER_VOL), reg);
    outw_p((uint16_t)(a->nam_base + AC97_NAM_PCM_OUT_VOL), 0x0808U); /* 0 dB */
}

static uint32_t ac97_hw_pos(struct ac97_state *a) {
    uint8_t civ = 0, civ2 = 1;
    uint16_t picb = 0;
    for (int tries = 0; tries < 8; ++tries) {
        civ = (uint8_t)(inb_p((uint16_t)(a->nabm_base + AC97_NABM_PO_CIV)) & 31U);
        picb = inw_p((uint16_t)(a->nabm_base + AC97_NABM_PO_PICB));
        civ2 = (uint8_t)(inb_p((uint16_t)(a->nabm_base + AC97_NABM_PO_CIV)) & 31U);
        if (civ == civ2) break;
    }
    uint32_t done_samples = (picb > 0 && picb <= AC97_ENTRY_SAMPLES)
        ? (AC97_ENTRY_SAMPLES - picb) : 0U;
    return (uint32_t)civ * AC97_ENTRY_BYTES + done_samples * 2U;
}

static void ac97_sync_locked(struct ac97_state *a) {
    if (!a->started) return;
    uint32_t hw = ac97_hw_pos(a);
    if (hw >= AC97_RING_BYTES) hw %= AC97_RING_BYTES;
    uint32_t delta = (hw >= a->last_hw_pos)
        ? (hw - a->last_hw_pos)
        : (AC97_RING_BYTES - a->last_hw_pos + hw);
    /* Ignore zero movement or transient backward PICB jitter on descriptor boundary. */
    if (delta == 0 || delta > AC97_RING_BYTES / 2U) return;

    /* Clear played slots behind playhead to avoid stale loop buzz on underrun. */
    uint8_t *ring = (uint8_t *)(uintptr_t)a->pcm_phys;
    uint32_t zpos = a->last_hw_pos;
    uint32_t zleft = delta;
    while (zleft > 0) {
        uint32_t chunk = AC97_RING_BYTES - zpos;
        if (chunk > zleft) chunk = zleft;
        zero_mem(ring + zpos, chunk);
        zpos = (zpos + chunk) % AC97_RING_BYTES;
        zleft -= chunk;
    }

    a->last_hw_pos = hw;
    uint32_t fb = (uint32_t)(a->channels ? a->channels : 2U) * 2U;
    if (fb) g_ac97_dev.frames_played += delta / fb;

    if (delta >= a->buffered) {
        if (a->buffered > 0) ++g_ac97_dev.xruns;
        a->buffered = 0;
        a->write_pos = hw;
    } else {
        a->buffered -= delta;
    }

    if (a->started) {
        uint8_t civ = (uint8_t)(inb_p((uint16_t)(a->nabm_base + AC97_NABM_PO_CIV)) & 31U);
        uint8_t lvi = (uint8_t)((civ + AC97_BDL_COUNT - 2U) & 31U);
        outb_p((uint16_t)(a->nabm_base + AC97_NABM_PO_LVI), lvi);
    }
    xscore_audio_notify_space();
}

static int ac97_init_stream(struct xscore_audio_device *dev, uint32_t rate,
                            uint16_t channels, uint16_t bits) {
    struct ac97_state *a = (struct ac97_state *)dev->priv;
    if (!a || bits != 16U || channels != 2U) return 0;
    if (rate != 48000U && rate != 44100U) return 0;
    if (rate != 48000U && !a->has_vra) return 0;

    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    outb_p((uint16_t)(a->nabm_base + AC97_NABM_PO_CR), AC97_CR_RR);
    for (uint32_t i = 0; i < 100000U; ++i) {
        if (!(inb_p((uint16_t)(a->nabm_base + AC97_NABM_PO_CR)) & AC97_CR_RR)) break;
        __asm__ volatile("pause");
    }
    outw_p((uint16_t)(a->nabm_base + AC97_NABM_PO_SR),
           AC97_SR_LVBCI | AC97_SR_BCIS | AC97_SR_FIFOE);

    if (a->has_vra) {
        outw_p((uint16_t)(a->nam_base + AC97_NAM_EXT_AUDIO_CTRL), 0x0001U);
        outw_p((uint16_t)(a->nam_base + AC97_NAM_PCM_FRONT_RATE), (uint16_t)rate);
        uint16_t actual = inw_p((uint16_t)(a->nam_base + AC97_NAM_PCM_FRONT_RATE));
        if (actual == 48000U || actual == 44100U) rate = actual;
    } else {
        rate = 48000U;
    }

    zero_mem((void *)(uintptr_t)a->pcm_phys, AC97_RING_BYTES);
    struct ac97_bdl_entry *bdl = (struct ac97_bdl_entry *)(uintptr_t)a->bdl_phys;
    for (uint32_t i = 0; i < AC97_BDL_COUNT; ++i) {
        bdl[i].phys_addr = (uint32_t)(a->pcm_phys + (uint64_t)i * AC97_ENTRY_BYTES);
        bdl[i].samples = (uint16_t)AC97_ENTRY_SAMPLES;
        bdl[i].flags = AC97_BDL_IOC; /* Continuous ring: NO BUP stop flag */
    }
    outl_p((uint16_t)(a->nabm_base + AC97_NABM_PO_BDBAR),
           (uint32_t)(a->bdl_phys & 0xffffffffU));
    outb_p((uint16_t)(a->nabm_base + AC97_NABM_PO_LVI), (uint8_t)(AC97_BDL_COUNT - 2U));

    ac97_apply_volume(a, dev->volume, (int)dev->muted);

    a->rate = rate;
    a->channels = 2U;
    a->write_pos = 0;
    a->last_hw_pos = 0;
    a->buffered = 0;
    a->started = 0;
    dev->rate = rate;
    dev->channels = 2U;
    dev->bits = 16U;
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return 1;
}

static int64_t ac97_write(struct xscore_audio_device *dev, const void *pcm,
                          uint64_t frames) {
    struct ac97_state *a = (struct ac97_state *)dev->priv;
    if (!a || !pcm || frames == 0) return -AKAOS_ENODEV;
    uint32_t fb = 4U;
    if (frames > UINT64_MAX / fb) return -AKAOS_EINVAL;
    uint64_t total_bytes = frames * fb;
    const uint8_t *src = (const uint8_t *)pcm;
    uint8_t *ring = (uint8_t *)(uintptr_t)a->pcm_phys;

    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    ac97_sync_locked(a);

    /* Cap effective software latency to 48 KiB (~256 ms) for smooth playback. */
    const uint32_t max_queued = 49152U;
    uint32_t free_bytes = (a->buffered < max_queued) ? (max_queued - a->buffered) : 0U;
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
        uint32_t chunk = AC97_RING_BYTES - a->write_pos;
        if (chunk > take - off) chunk = take - off;
        for (uint32_t i = 0; i < chunk; ++i) ring[a->write_pos + i] = src[off + i];
        a->write_pos = (a->write_pos + chunk) % AC97_RING_BYTES;
        off += chunk;
    }
    a->buffered += take;

    if (!a->started && a->buffered >= 8192U) {
        uint8_t civ = (uint8_t)(inb_p((uint16_t)(a->nabm_base + AC97_NABM_PO_CIV)) & 31U);
        a->last_hw_pos = (uint32_t)civ * AC97_ENTRY_BYTES;
        outb_p((uint16_t)(a->nabm_base + AC97_NABM_PO_LVI),
               (uint8_t)((civ + AC97_BDL_COUNT - 2U) & 31U));
        outb_p((uint16_t)(a->nabm_base + AC97_NABM_PO_CR),
               AC97_CR_RPBM | AC97_CR_IOCE | AC97_CR_LVBIE);
        a->started = 1;
        __atomic_store_n(&dev->running, 1, __ATOMIC_RELEASE);
    }
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return (int64_t)(take / fb);
}

static uint32_t ac97_avail(struct xscore_audio_device *dev) {
    struct ac97_state *a = (struct ac97_state *)dev->priv;
    if (!a) return 0;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    ac97_sync_locked(a);
    const uint32_t max_queued = 49152U;
    uint32_t free_bytes = (a->buffered < max_queued) ? (max_queued - a->buffered) : 0U;
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return free_bytes;
}

static uint64_t ac97_get_pos(struct xscore_audio_device *dev) {
    struct ac97_state *a = (struct ac97_state *)dev->priv;
    if (!a) return 0;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    ac97_sync_locked(a);
    uint64_t p = dev->frames_played;
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return p;
}

static int ac97_set_volume(struct xscore_audio_device *dev, uint32_t percent) {
    struct ac97_state *a = (struct ac97_state *)dev->priv;
    if (!a) return -1;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    ac97_apply_volume(a, percent, (int)dev->muted);
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return 0;
}

static int ac97_set_mute(struct xscore_audio_device *dev, int muted) {
    struct ac97_state *a = (struct ac97_state *)dev->priv;
    if (!a) return -1;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    ac97_apply_volume(a, dev->volume, muted);
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
    return 0;
}

static void ac97_stop(struct xscore_audio_device *dev) {
    struct ac97_state *a = (struct ac97_state *)dev->priv;
    if (!a) return;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    outb_p((uint16_t)(a->nabm_base + AC97_NABM_PO_CR), 0);
    outw_p((uint16_t)(a->nabm_base + AC97_NABM_PO_SR),
           AC97_SR_LVBCI | AC97_SR_BCIS | AC97_SR_FIFOE);
    a->started = 0;
    a->buffered = 0;
    __atomic_store_n(&dev->running, 0, __ATOMIC_RELEASE);
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
}

static void ac97_poll_irq(struct xscore_audio_device *dev) {
    struct ac97_state *a = (struct ac97_state *)dev->priv;
    if (!a) return;
    uintptr_t flags = xscore_spin_lock_irqsave(&dev->lock);
    ac97_sync_locked(a);
    xscore_spin_unlock_irqrestore(&dev->lock, flags);
}

void xscore_ac97_interrupt(void) {
    if (!g_ac97_present) return;
    if (!g_ac97.irq_seen) {
        g_ac97.irq_seen = 1;
        xscore_serial_write("[INFO] Audio IRQ received (ac97)\n");
    }
    uint16_t sr = inw_p((uint16_t)(g_ac97.nabm_base + AC97_NABM_PO_SR));
    if (sr & (AC97_SR_LVBCI | AC97_SR_BCIS | AC97_SR_FIFOE)) {
        outw_p((uint16_t)(g_ac97.nabm_base + AC97_NABM_PO_SR),
               sr & (AC97_SR_LVBCI | AC97_SR_BCIS | AC97_SR_FIFOE));
    }
    uintptr_t flags = xscore_spin_lock_irqsave(&g_ac97_dev.lock);
    ac97_sync_locked(&g_ac97);
    xscore_spin_unlock_irqrestore(&g_ac97_dev.lock, flags);
}

void xscore_ac97_initialize(void) {
#if defined(__x86_64__) || defined(__i386__)
    const struct xscore_pci_device *dev = 0;
    uint32_t pci_total = xscore_pci_device_count();
    for (uint32_t i = 0; i < pci_total; ++i) {
        const struct xscore_pci_device *cand = xscore_pci_get_device(i);
        if (!cand || cand->class_code != 0x04 || cand->subclass != 0x01) continue;
        if (cand->vendor_id == 0x1af4U) continue; /* VirtIO-Sound is not AC97 */
        dev = cand;
        break;
    }
    if (!dev) return;
    if (!dev->bar_is_io[0] || !dev->bars[0] || !dev->bar_is_io[1] || !dev->bars[1]) {
        return;
    }

    /* Enable PCI I/O space (bit 0) + Bus Master (bit 2), clear INTx disable (bit 10). */
    uint32_t cmd = xscore_pci_read32(dev->bus, dev->slot, dev->function, 0x04);
    cmd = (cmd | 0x0005U) & ~(1U << 10);
    xscore_pci_write32(dev->bus, dev->slot, dev->function, 0x04, cmd);

    zero_mem(&g_ac97, sizeof(g_ac97));
    zero_mem(&g_ac97_dev, sizeof(g_ac97_dev));
    g_ac97.nam_base = (uint16_t)dev->bars[0];
    g_ac97.nabm_base = (uint16_t)dev->bars[1];

    /* Cold reset & wait boundedly for primary codec ready (PCR). */
    outl_p((uint16_t)(g_ac97.nabm_base + AC97_NABM_GLOB_CNT), AC97_GLOB_COLD_RESET);
    uint32_t wait = 0;
    while (!(inl_p((uint16_t)(g_ac97.nabm_base + AC97_NABM_GLOB_STA)) & AC97_GLOB_PCR)) {
        if (++wait > 500000U) {
            xscore_serial_write("[WARN] ac97: codec ready timeout\n");
            return;
        }
        __asm__ volatile("pause");
    }

    /* Reset NAM mixer registers. */
    outw_p((uint16_t)(g_ac97.nam_base + AC97_NAM_RESET), 0x0000U);
    uint16_t ext_id = inw_p((uint16_t)(g_ac97.nam_base + AC97_NAM_EXT_AUDIO_ID));
    g_ac97.has_vra = (ext_id & 1U) != 0;

    /* Allocate 32-bit physical BDL + 128 KiB contiguous PCM ring. */
    g_ac97.bdl_phys = xscore_pmm_allocate_zone(ZONE_DMA32, 0);
    g_ac97.pcm_phys = xscore_pmm_allocate_zone(ZONE_DMA32, 5); /* 128 KiB */
    if (!g_ac97.bdl_phys || !g_ac97.pcm_phys) {
        xscore_serial_write("[WARN] ac97: DMA allocation failed\n");
        return;
    }
    zero_mem((void *)(uintptr_t)g_ac97.bdl_phys, 4096U);
    zero_mem((void *)(uintptr_t)g_ac97.pcm_phys, AC97_RING_BYTES);

    uint32_t il = xscore_pci_read32(dev->bus, dev->slot, dev->function, 0x3c);
    uint8_t irq = (uint8_t)(il & 0xffU);
    if (irq > 0 && irq < 32) {
        (void)xscore_irq_route_gsi(irq, XSCORE_IRQ_AC97, 1, 1);
    }

    copy_str(g_ac97_dev.name, sizeof(g_ac97_dev.name), "Intel AC97 Audio Controller");
    copy_str(g_ac97_dev.driver_name, sizeof(g_ac97_dev.driver_name), "ac97");
    g_ac97_dev.driver_type = AKAOS_AUDIO_DRV_AC97;
    g_ac97_dev.caps = AKAOS_AUDIO_CAP_PLAYBACK |
                       AKAOS_AUDIO_CAP_HW_VOLUME |
                       AKAOS_AUDIO_CAP_HW_MUTE |
                       AKAOS_AUDIO_CAP_RATE_48000 |
                       (g_ac97.has_vra ? AKAOS_AUDIO_CAP_RATE_44100 : 0U);
    g_ac97_dev.priority = XSCORE_AUDIO_PRIO_AC97;
    g_ac97_dev.rate = 48000U;
    g_ac97_dev.channels = 2U;
    g_ac97_dev.bits = 16U;
    g_ac97_dev.priv = &g_ac97;
    g_ac97_dev.init = ac97_init_stream;
    g_ac97_dev.write = ac97_write;
    g_ac97_dev.read = 0;
    g_ac97_dev.set_volume = ac97_set_volume;
    g_ac97_dev.set_mute = ac97_set_mute;
    g_ac97_dev.get_pos = ac97_get_pos;
    g_ac97_dev.avail = ac97_avail;
    g_ac97_dev.stop = ac97_stop;
    g_ac97_dev.suspend = ac97_stop;
    g_ac97_dev.release = ac97_stop;
    g_ac97_dev.poll_irq = ac97_poll_irq;

    g_ac97_present = 1;
    (void)ac97_init_stream(&g_ac97_dev, 48000U, 2U, 16U);
    (void)xscore_audio_register_device(&g_ac97_dev);
#endif
}
