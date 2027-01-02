#include <akaos/errno.h>
#include <xscore/audio.h>
#include <xscore/serial.h>
#include <xscore/smp.h>
#include <xscore/syscall.h>
#include <xscore/thread.h>
#include <xscore/timer.h>
#include <stddef.h>
#include <stdint.h>

static struct xscore_audio_device *g_devices[XSCORE_AUDIO_MAX_DEVICES];
static uint32_t g_device_count = 0;
static uint32_t g_active_id = 0;
static int g_has_active = 0;
static xscore_spinlock_t g_audio_reg_lock = XSCORE_SPINLOCK_INIT;
static int g_audio_initialized = 0;

static inline void outb_p(uint16_t port, uint8_t val) {
#if defined(__x86_64__) || defined(__i386__)
    __asm__ volatile("outb %0, %1" : : "a"(val), "Nd"(port));
#else
    (void)port;
    (void)val;
#endif
}

static inline uint8_t inb_p(uint16_t port) {
#if defined(__x86_64__) || defined(__i386__)
    uint8_t val;
    __asm__ volatile("inb %1, %0" : "=a"(val) : "Nd"(port));
    return val;
#else
    (void)port;
    return 0;
#endif
}

static void zero_bytes(void *ptr, size_t n) {
    uint8_t *p = (uint8_t *)ptr;
    for (size_t i = 0; i < n; ++i) p[i] = 0;
}

static void copy_str(char *dst, size_t cap, const char *src) {
    if (!dst || cap == 0) return;
    size_t i = 0;
    if (src) {
        while (src[i] && i + 1 < cap) {
            dst[i] = src[i];
            ++i;
        }
    }
    dst[i] = '\0';
}

static int valid_pcm_params(const struct xscore_audio_device *dev,
                            uint32_t rate, uint16_t channels, uint16_t bits) {
    (void)dev;
    if (bits != 16U) return 0;
    if (channels != 1U && channels != 2U) return 0;
    if (rate != 48000U && rate != 44100U) return 0;
    return 1;
}

void xscore_audio_initialize(void) {
    uintptr_t flags = xscore_spin_lock_irqsave(&g_audio_reg_lock);
    if (!g_audio_initialized) {
        g_device_count = 0;
        g_active_id = 0;
        g_has_active = 0;
        for (uint32_t i = 0; i < XSCORE_AUDIO_MAX_DEVICES; ++i) g_devices[i] = 0;
        g_audio_initialized = 1;
    }
    xscore_spin_unlock_irqrestore(&g_audio_reg_lock, flags);
    xscore_audio_stop();
}

int xscore_audio_register_device(struct xscore_audio_device *dev) {
    if (!dev || !dev->init || !dev->write) return 0;
    uintptr_t flags = xscore_spin_lock_irqsave(&g_audio_reg_lock);
    if (g_device_count >= XSCORE_AUDIO_MAX_DEVICES) {
        xscore_spin_unlock_irqrestore(&g_audio_reg_lock, flags);
        return 0;
    }
    xscore_spinlock_init(&dev->lock);
    dev->id = g_device_count;
    dev->volume = 100U;
    dev->muted = 0U;
    dev->running = 0;
    dev->frames_played = 0;
    dev->xruns = 0;
    if (dev->rate == 0) dev->rate = AKAOS_AUDIO_DEFAULT_RATE;
    if (dev->channels == 0) dev->channels = AKAOS_AUDIO_DEFAULT_CHANNELS;
    if (dev->bits == 0) dev->bits = AKAOS_AUDIO_DEFAULT_BITS;
    g_devices[g_device_count++] = dev;

    if (!g_has_active ||
        (g_active_id < g_device_count - 1 &&
         g_devices[g_active_id] &&
         dev->priority > g_devices[g_active_id]->priority)) {
        if (g_has_active && g_devices[g_active_id]) {
            g_devices[g_active_id]->active = 0;
        }
        g_active_id = dev->id;
        g_has_active = 1;
        dev->active = 1;
    } else {
        dev->active = 0;
    }
    xscore_spin_unlock_irqrestore(&g_audio_reg_lock, flags);

    xscore_serial_write("[INFO] Audio HAL registered: ");
    xscore_serial_write(dev->name);
    xscore_serial_write(" (");
    xscore_serial_write(dev->driver_name);
    xscore_serial_write(")\n");
    return 1;
}

uint32_t xscore_audio_device_count(void) {
    uintptr_t flags = xscore_spin_lock_irqsave(&g_audio_reg_lock);
    uint32_t n = g_device_count;
    xscore_spin_unlock_irqrestore(&g_audio_reg_lock, flags);
    return n;
}

struct xscore_audio_device *xscore_audio_active_device(void) {
    uintptr_t flags = xscore_spin_lock_irqsave(&g_audio_reg_lock);
    struct xscore_audio_device *dev =
        (g_has_active && g_active_id < g_device_count) ? g_devices[g_active_id] : 0;
    xscore_spin_unlock_irqrestore(&g_audio_reg_lock, flags);
    return dev;
}

void xscore_audio_notify_space(void) {
    xscore_syscall_poll_wake_filtered(XSCORE_POLL_KIND_AUDIO,
                                      XSCORE_POLL_BIT_AUDIO);
}

void xscore_audio_timer_tick(void) {
    struct xscore_audio_device *dev = xscore_audio_active_device();
    if (!dev || !dev->poll_irq) return;
    if (__atomic_load_n(&dev->running, __ATOMIC_RELAXED)) {
        dev->poll_irq(dev);
    }
}

void xscore_audio_play_tone(uint32_t freq_hz, uint32_t duration_ms) {
    if (freq_hz == 0) {
        xscore_audio_stop();
        return;
    }
#if defined(__x86_64__) || defined(__i386__)
    uint32_t divisor = 1193180U / freq_hz;
    if (divisor > 65535U) divisor = 65535U;
    if (divisor < 1U) divisor = 1U;
    outb_p(0x43, 0xb6);
    outb_p(0x42, (uint8_t)(divisor & 0xff));
    outb_p(0x42, (uint8_t)((divisor >> 8) & 0xff));
    uint8_t tmp = inb_p(0x61);
    if ((tmp & 3U) != 3U) outb_p(0x61, (uint8_t)(tmp | 3U));
#endif
    if (duration_ms > 0) {
        uint64_t ticks = duration_ms / 10U;
        if (ticks == 0) ticks = 1;
        uint64_t start = xscore_timer_ticks();
        while (xscore_timer_ticks() - start < ticks) {
            xscore_thread_yield();
        }
        xscore_audio_stop();
    }
}

void xscore_audio_stop(void) {
#if defined(__x86_64__) || defined(__i386__)
    uint8_t tmp = (uint8_t)(inb_p(0x61) & 0xfcU);
    outb_p(0x61, tmp);
#endif
}

int64_t xscore_audio_write(const void *buf, uint64_t count) {
    if (!buf || count == 0) return 0;
    if (count > 65536U) count = 65536U;
    struct xscore_audio_device *dev = xscore_audio_active_device();
    if (!dev || !dev->write) return -AKAOS_ENODEV;

    uint32_t channels = dev->channels ? dev->channels : 2U;
    uint32_t bytes_per_sample = (dev->bits ? dev->bits : 16U) / 8U;
    uint32_t frame_bytes = channels * bytes_per_sample;
    if (frame_bytes == 0 || frame_bytes > 16U) return -AKAOS_EINVAL;
    uint64_t frames = (uint32_t)count / frame_bytes;
    if (frames == 0) return -AKAOS_EINVAL;

    int64_t written_frames = dev->write(dev, buf, frames);
    if (written_frames < 0) return written_frames;
    if ((uint64_t)written_frames > UINT64_MAX / frame_bytes) {
        return -AKAOS_EINVAL;
    }
    return written_frames * (int64_t)frame_bytes;
}

int64_t xscore_audio_read(void *buf, uint64_t count) {
    if (!buf || count == 0) return 0;
    if (count > 65536U) count = 65536U;
    struct xscore_audio_device *dev = xscore_audio_active_device();
    if (!dev || !dev->read) return -AKAOS_ENODEV;

    uint32_t channels = dev->channels ? dev->channels : 2U;
    uint32_t bytes_per_sample = (dev->bits ? dev->bits : 16U) / 8U;
    uint32_t frame_bytes = channels * bytes_per_sample;
    if (frame_bytes == 0 || frame_bytes > 16U) return -AKAOS_EINVAL;
    uint64_t frames = (uint32_t)count / frame_bytes;
    if (frames == 0) return -AKAOS_EINVAL;

    int64_t read_frames = dev->read(dev, buf, frames);
    if (read_frames < 0) return read_frames;
    if ((uint64_t)read_frames > UINT64_MAX / frame_bytes) {
        return -AKAOS_EINVAL;
    }
    return read_frames * (int64_t)frame_bytes;
}

int xscore_audio_poll_write_ready(void) {
    struct xscore_audio_device *dev = xscore_audio_active_device();
    if (!dev) return 0;
    if (dev->avail) return dev->avail(dev) >= 64U;
    return 1;
}

int xscore_audio_poll_read_ready(void) {
    struct xscore_audio_device *dev = xscore_audio_active_device();
    if (!dev || !dev->read) return 0;
    return 1;
}

static void fill_device_info(const struct xscore_audio_device *dev,
                             struct akaos_audio_device_info *info) {
    zero_bytes(info, sizeof(*info));
    info->id = dev->id;
    info->driver_type = dev->driver_type;
    info->caps = dev->caps;
    info->priority = dev->priority;
    info->active = dev->active ? 1U : 0U;
    info->volume = dev->volume;
    info->muted = dev->muted;
    info->rate = dev->rate;
    info->channels = dev->channels;
    info->bits = dev->bits;
    copy_str(info->name, sizeof(info->name), dev->name);
    copy_str(info->driver, sizeof(info->driver), dev->driver_name);
}

int64_t xscore_audio_ioctl(uint32_t request, void *arg) {
    if (!arg) return -AKAOS_EINVAL;

    if (request == AKAOS_AUDIO_LIST_DEVICES) {
        struct akaos_audio_device_list *list = (struct akaos_audio_device_list *)arg;
        zero_bytes(list, sizeof(*list));
        uintptr_t flags = xscore_spin_lock_irqsave(&g_audio_reg_lock);
        list->count = g_device_count;
        list->active_id = g_has_active ? g_active_id : 0U;
        for (uint32_t i = 0; i < g_device_count && i < AKAOS_AUDIO_DEVICE_MAX; ++i) {
            if (g_devices[i]) fill_device_info(g_devices[i], &list->devices[i]);
        }
        xscore_spin_unlock_irqrestore(&g_audio_reg_lock, flags);
        return 0;
    }

    if (request == AKAOS_AUDIO_SET_ACTIVE) {
        uint32_t target = *(const uint32_t *)arg;
        struct xscore_audio_device *old_dev = 0;
        struct xscore_audio_device *new_dev = 0;
        uintptr_t flags = xscore_spin_lock_irqsave(&g_audio_reg_lock);
        if (target >= g_device_count || !g_devices[target]) {
            xscore_spin_unlock_irqrestore(&g_audio_reg_lock, flags);
            return -AKAOS_ENODEV;
        }
        if (g_has_active && g_active_id != target && g_devices[g_active_id]) {
            old_dev = g_devices[g_active_id];
            old_dev->active = 0;
        }
        g_active_id = target;
        g_has_active = 1;
        new_dev = g_devices[target];
        new_dev->active = 1;
        xscore_spin_unlock_irqrestore(&g_audio_reg_lock, flags);
        if (old_dev && old_dev->stop) old_dev->stop(old_dev);
        if (new_dev->init) {
            (void)new_dev->init(new_dev, new_dev->rate, new_dev->channels, new_dev->bits);
        }
        return 0;
    }

    struct xscore_audio_device *dev = xscore_audio_active_device();
    if (!dev) return -AKAOS_ENODEV;

    switch (request) {
    case AKAOS_AUDIO_GET_CAPS:
        fill_device_info(dev, (struct akaos_audio_device_info *)arg);
        return 0;
    case AKAOS_AUDIO_GET_ACTIVE:
        *(uint32_t *)arg = dev->id;
        return 0;
    case SND_GET_PARAMS:
    case AKAOS_AUDIO_GET_PARAMS: {
        audio_params_t *p = (audio_params_t *)arg;
        zero_bytes(p, sizeof(*p));
        p->rate = dev->rate;
        p->channels = dev->channels;
        p->format = AKAOS_AUDIO_FMT_S16LE;
        return 0;
    }
    case SND_SET_PARAMS:
    case AKAOS_AUDIO_SET_PARAMS: {
        const audio_params_t *p = (const audio_params_t *)arg;
        if (p->format != 0 && p->format != AKAOS_AUDIO_FMT_S16LE && p->format != 16U) {
            return -AKAOS_EINVAL;
        }
        uint32_t rate = p->rate ? p->rate : AKAOS_AUDIO_DEFAULT_RATE;
        uint16_t ch = p->channels ? p->channels : AKAOS_AUDIO_DEFAULT_CHANNELS;
        if (!valid_pcm_params(dev, rate, ch, 16U)) return -AKAOS_EINVAL;
        if (dev->init && !dev->init(dev, rate, ch, 16U)) {
            if (rate == 48000U && (dev->caps & AKAOS_AUDIO_CAP_RATE_44100)) {
                if (!dev->init(dev, 44100U, ch, 16U)) return -AKAOS_EIO;
                rate = 44100U;
            } else {
                return -AKAOS_EIO;
            }
        }
        dev->rate = rate;
        dev->channels = ch;
        dev->bits = 16U;
        return 0;
    }
    case AKAOS_AUDIO_SET_VOLUME: {
        uint32_t vol = *(const uint32_t *)arg;
        if (vol > 100U) vol = 100U;
        dev->volume = vol;
        if (dev->set_volume) (void)dev->set_volume(dev, vol);
        return 0;
    }
    case AKAOS_AUDIO_GET_VOLUME:
        *(uint32_t *)arg = dev->volume;
        return 0;
    case AKAOS_AUDIO_SET_MUTE: {
        int muted = *(const uint32_t *)arg ? 1 : 0;
        dev->muted = (uint32_t)muted;
        if (dev->set_mute) (void)dev->set_mute(dev, muted);
        return 0;
    }
    case AKAOS_AUDIO_GET_MUTE:
        *(uint32_t *)arg = dev->muted;
        return 0;
    case AKAOS_AUDIO_GET_POS: {
        struct akaos_audio_pos *pos = (struct akaos_audio_pos *)arg;
        zero_bytes(pos, sizeof(*pos));
        pos->frames_played = dev->get_pos ? dev->get_pos(dev) : dev->frames_played;
        pos->avail_bytes = dev->avail ? dev->avail(dev) : 0U;
        pos->buffer_bytes = XSCORE_AUDIO_BUFFER_SIZE;
        pos->xruns = dev->xruns;
        pos->running = dev->running ? 1U : 0U;
        return 0;
    }
    case AKAOS_AUDIO_STOP:
        if (dev->stop) dev->stop(dev);
        return 0;
    case AKAOS_AUDIO_DRAIN: {
        /* Wait boundedly until queued DMA data finishes draining (~250ms max). */
        uint64_t start = xscore_timer_ticks();
        while (dev->avail && dev->running &&
               dev->avail(dev) + 256U < XSCORE_AUDIO_BUFFER_SIZE &&
               xscore_timer_ticks() - start < 30U) {
            xscore_thread_yield();
        }
        return 0;
    }
    default:
        return -AKAOS_EINVAL;
    }
}

void xscore_audio_suspend_all(void) {
    uintptr_t flags = xscore_spin_lock_irqsave(&g_audio_reg_lock);
    uint32_t n = g_device_count;
    xscore_spin_unlock_irqrestore(&g_audio_reg_lock, flags);
    for (uint32_t i = 0; i < n; ++i) {
        struct xscore_audio_device *dev = g_devices[i];
        if (!dev) continue;
        if (dev->set_mute) (void)dev->set_mute(dev, 1);
        if (dev->suspend) dev->suspend(dev);
        else if (dev->stop) dev->stop(dev);
    }
}

void xscore_audio_shutdown_all(void) {
    uintptr_t flags = xscore_spin_lock_irqsave(&g_audio_reg_lock);
    uint32_t n = g_device_count;
    xscore_spin_unlock_irqrestore(&g_audio_reg_lock, flags);
    for (uint32_t i = 0; i < n; ++i) {
        struct xscore_audio_device *dev = g_devices[i];
        if (!dev) continue;
        if (dev->set_mute) (void)dev->set_mute(dev, 1);
        if (dev->stop) dev->stop(dev);
        if (dev->release) dev->release(dev);
    }
    xscore_audio_stop();
}

static size_t append_str(char *buf, size_t max, size_t off, const char *s) {
    if (off >= max) return off;
    while (*s && off + 1 < max) buf[off++] = *s++;
    buf[off] = '\0';
    return off;
}

static size_t append_u32(char *buf, size_t max, size_t off, uint32_t v) {
    char tmp[12];
    int i = 0;
    if (v == 0) tmp[i++] = '0';
    else {
        while (v > 0) {
            tmp[i++] = (char)('0' + (v % 10U));
            v /= 10U;
        }
    }
    while (i > 0 && off + 1 < max) buf[off++] = tmp[--i];
    buf[off] = '\0';
    return off;
}

size_t xscore_audio_format_proc_cards(char *buf, size_t max_size) {
    if (!buf || max_size == 0) return 0;
    buf[0] = '\0';
    uintptr_t flags = xscore_spin_lock_irqsave(&g_audio_reg_lock);
    uint32_t n = g_device_count;
    if (n == 0) {
        xscore_spin_unlock_irqrestore(&g_audio_reg_lock, flags);
        return append_str(buf, max_size, 0, "--- no soundcards ---\n");
    }
    size_t off = 0;
    for (uint32_t i = 0; i < n && i < XSCORE_AUDIO_MAX_DEVICES; ++i) {
        const struct xscore_audio_device *d = g_devices[i];
        if (!d) continue;
        off = append_str(buf, max_size, off, " ");
        off = append_u32(buf, max_size, off, d->id);
        off = append_str(buf, max_size, off, " [");
        off = append_str(buf, max_size, off, d->driver_name);
        off = append_str(buf, max_size, off, d->active ? " *]: " : "]: ");
        off = append_str(buf, max_size, off, d->name);
        off = append_str(buf, max_size, off, "\n                      Rate: ");
        off = append_u32(buf, max_size, off, d->rate);
        off = append_str(buf, max_size, off, " Hz, Channels: ");
        off = append_u32(buf, max_size, off, d->channels);
        off = append_str(buf, max_size, off, ", Bits: ");
        off = append_u32(buf, max_size, off, d->bits);
        off = append_str(buf, max_size, off, ", Volume: ");
        off = append_u32(buf, max_size, off, d->volume);
        off = append_str(buf, max_size, off, d->muted ? "% (muted)\n" : "%\n");
    }
    xscore_spin_unlock_irqrestore(&g_audio_reg_lock, flags);
    return off;
}
