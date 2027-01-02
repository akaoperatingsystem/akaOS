#include <xscore/audio.h>
#include <xscore/sound.h>
#include <xscore/pci.h>
#include <xscore/serial.h>
#include <stddef.h>
#include <stdint.h>

static struct xscore_sound_device g_sound_cards[XSCORE_AUDIO_MAX_DEVICES];
static uint32_t g_sound_count = 0;
static int g_sound_probed = 0;

static void copy_str(char *dst, size_t max, const char *src) {
    size_t i = 0;
    while (src && src[i] && i + 1 < max) {
        dst[i] = src[i];
        ++i;
    }
    dst[i] = '\0';
}

void xscore_sound_initialize(void) {
    if (g_sound_probed) return;
    g_sound_probed = 1;
    g_sound_count = 0;

    xscore_audio_initialize();

    /* Probe and initialize real DMA-backed audio controllers in priority order:
     * VirtIO-Sound > Intel HDA > AC97. Zero fake stubs, zero PC-speaker cards. */
#if defined(__x86_64__) || defined(__i386__)
    xscore_virtio_snd_initialize();
    xscore_intel_hda_initialize();
    xscore_ac97_initialize();
#endif

    uint32_t registered = xscore_audio_device_count();
    if (registered == 0) {
        xscore_serial_write("[INFO] Audio: no supported audio device detected (silent mode)\n");
    } else {
        /* Mirror registered HAL devices for legacy xscore_sound_get() callers. */
        struct akaos_audio_device_list list;
        if (xscore_audio_ioctl(AKAOS_AUDIO_LIST_DEVICES, &list) == 0) {
            for (uint32_t i = 0; i < list.count && i < XSCORE_AUDIO_MAX_DEVICES; ++i) {
                struct xscore_sound_device *s = &g_sound_cards[g_sound_count++];
                copy_str(s->driver_name, sizeof(s->driver_name), list.devices[i].driver);
                copy_str(s->chipset_name, sizeof(s->chipset_name), list.devices[i].name);
                s->sample_rates = list.devices[i].rate;
                s->channels = (uint8_t)list.devices[i].channels;
                s->bits_per_sample = (uint8_t)list.devices[i].bits;
                s->is_active = (int)list.devices[i].active;
                s->vendor_id = 0;
                s->device_id = 0;
                s->io_base = 0;
                s->mmio_base = 0;
                s->irq = 0;
            }
        }
    }

    /* Log unsupported PCI audio controllers honestly (never fake OK). */
    uint32_t pci_total = xscore_pci_device_count();
    for (uint32_t i = 0; i < pci_total; ++i) {
        const struct xscore_pci_device *dev = xscore_pci_get_device(i);
        if (!dev || dev->class_code != 0x04) continue;
        int is_known = (dev->vendor_id == 0x1af4 && dev->device_id == 0x1059) ||
                       (dev->subclass == 0x03) ||
                       (dev->subclass == 0x01);
        if (!is_known) {
            xscore_serial_write("[INFO] Audio: unsupported PCI multimedia controller skipped\n");
        }
    }
}

uint32_t xscore_sound_count(void) {
    return g_sound_count;
}

const struct xscore_sound_device *xscore_sound_get(uint32_t index) {
    if (index < g_sound_count) return &g_sound_cards[index];
    return 0;
}

size_t xscore_sound_format_proc_asound(char *buf, size_t max_size) {
    if (!buf || max_size == 0) return 0;
    if (!g_sound_probed) xscore_sound_initialize();
    return xscore_audio_format_proc_cards(buf, max_size);
}
