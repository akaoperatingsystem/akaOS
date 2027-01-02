#ifndef XSCORE_AUDIO_H
#define XSCORE_AUDIO_H

#include <akaos/audio.h>
#include <xscore/smp.h>
#include <stddef.h>
#include <stdint.h>

#define XSCORE_AUDIO_BUFFER_SIZE   32768U
#define XSCORE_AUDIO_MAX_DEVICES   AKAOS_AUDIO_DEVICE_MAX

#define XSCORE_AUDIO_PRIO_VIRTIO   300
#define XSCORE_AUDIO_PRIO_HDA      200
#define XSCORE_AUDIO_PRIO_AC97     100

struct xscore_audio_device {
    char name[AKAOS_AUDIO_NAME_MAX];
    char driver_name[AKAOS_AUDIO_DRIVER_MAX];
    uint32_t driver_type;
    uint32_t caps;
    int32_t priority;
    uint32_t rate;
    uint16_t channels;
    uint16_t bits;
    uint32_t volume;          /* 0..100 */
    uint32_t muted;           /* 0 or 1 */
    uint32_t id;
    int active;
    int running;
    uint64_t frames_played;
    uint32_t xruns;
    void *priv;
    xscore_spinlock_t lock;

    int (*init)(struct xscore_audio_device *dev, uint32_t rate,
                uint16_t channels, uint16_t bits);
    int64_t (*write)(struct xscore_audio_device *dev, const void *pcm,
                     uint64_t frames);
    int64_t (*read)(struct xscore_audio_device *dev, void *pcm,
                    uint64_t frames);
    int (*set_volume)(struct xscore_audio_device *dev, uint32_t percent);
    int (*set_mute)(struct xscore_audio_device *dev, int muted);
    uint64_t (*get_pos)(struct xscore_audio_device *dev);
    uint32_t (*avail)(struct xscore_audio_device *dev);
    void (*stop)(struct xscore_audio_device *dev);
    void (*suspend)(struct xscore_audio_device *dev);
    void (*release)(struct xscore_audio_device *dev);
    void (*poll_irq)(struct xscore_audio_device *dev);
} __attribute__((aligned(64)));

typedef struct xscore_audio_device audio_device_t;

void xscore_audio_initialize(void);
void xscore_audio_play_tone(uint32_t freq_hz, uint32_t duration_ms);
void xscore_audio_stop(void);
int64_t xscore_audio_write(const void *buf, uint64_t count);
int64_t xscore_audio_read(void *buf, uint64_t count);
int xscore_audio_poll_write_ready(void);
int xscore_audio_poll_read_ready(void);
int64_t xscore_audio_ioctl(uint32_t request, void *arg);

int xscore_audio_register_device(struct xscore_audio_device *dev);
uint32_t xscore_audio_device_count(void);
struct xscore_audio_device *xscore_audio_active_device(void);
void xscore_audio_notify_space(void);
void xscore_audio_timer_tick(void);
void xscore_audio_suspend_all(void);
void xscore_audio_shutdown_all(void);
size_t xscore_audio_format_proc_cards(char *buf, size_t max_size);

/* Hardware backend probes & IRQ entry points (xscore/drivers/audio/) */
void xscore_virtio_snd_initialize(void);
void xscore_virtio_snd_interrupt(void);
void xscore_intel_hda_initialize(void);
void xscore_intel_hda_interrupt(void);
void xscore_ac97_initialize(void);
void xscore_ac97_interrupt(void);

#endif /* XSCORE_AUDIO_H */
