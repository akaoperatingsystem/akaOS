/*
 * akaOS Audio Subsystem
 * Public PCM & Control ABI header (OSS-compatible legacy + HAL controls)
 */
#ifndef AKAOS_AUDIO_H
#define AKAOS_AUDIO_H

#include <stdint.h>

#define SND_DEVICE_AUDIO    "/dev/audio"
#define SND_DEVICE_AUDIO0   "/dev/audio0"
#define SND_DEVICE_DSP      "/dev/dsp"
#define SND_DEVICE_DSP0     "/dev/dsp0"
#define SND_DEVICE_AUDIOCTL "/dev/audioctl"

#define AKAOS_AUDIO_FMT_S16LE        1U
#define AKAOS_AUDIO_DEFAULT_RATE     48000U
#define AKAOS_AUDIO_ALT_RATE         44100U
#define AKAOS_AUDIO_DEFAULT_CHANNELS 2U
#define AKAOS_AUDIO_DEFAULT_BITS     16U

#define AKAOS_AUDIO_DEVICE_MAX       8U
#define AKAOS_AUDIO_NAME_MAX         48U
#define AKAOS_AUDIO_DRIVER_MAX       24U

#define AKAOS_AUDIO_CAP_PLAYBACK     (1U << 0)
#define AKAOS_AUDIO_CAP_CAPTURE      (1U << 1)
#define AKAOS_AUDIO_CAP_HW_VOLUME    (1U << 2)
#define AKAOS_AUDIO_CAP_HW_MUTE      (1U << 3)
#define AKAOS_AUDIO_CAP_RATE_44100   (1U << 4)
#define AKAOS_AUDIO_CAP_RATE_48000   (1U << 5)

#define AKAOS_AUDIO_DRV_NONE         0U
#define AKAOS_AUDIO_DRV_VIRTIO_SND   1U
#define AKAOS_AUDIO_DRV_INTEL_HDA    2U
#define AKAOS_AUDIO_DRV_AC97         3U

typedef struct {
    uint32_t rate;
    uint16_t channels;
    uint16_t format;
} audio_params_t;

struct akaos_audio_device_info {
    uint32_t id;
    uint32_t driver_type;
    uint32_t caps;
    int32_t  priority;
    uint32_t active;
    uint32_t volume;       /* 0..100 */
    uint32_t muted;        /* 0 or 1 */
    uint32_t rate;         /* Hz */
    uint16_t channels;
    uint16_t bits;
    char name[AKAOS_AUDIO_NAME_MAX];
    char driver[AKAOS_AUDIO_DRIVER_MAX];
};

struct akaos_audio_device_list {
    uint32_t count;
    uint32_t active_id;
    struct akaos_audio_device_info devices[AKAOS_AUDIO_DEVICE_MAX];
};

struct akaos_audio_pos {
    uint64_t frames_played;
    uint32_t avail_bytes;
    uint32_t buffer_bytes;
    uint32_t xruns;
    uint32_t running;
};

/* Legacy OSS-compatible IOCTL commands */
#define SND_SET_PARAMS 0x1001U
#define SND_GET_PARAMS 0x1002U

/* akaOS Audio HAL IOCTL commands */
#define AKAOS_AUDIO_GET_CAPS      0x4101U /* out: struct akaos_audio_device_info */
#define AKAOS_AUDIO_LIST_DEVICES  0x4102U /* out: struct akaos_audio_device_list */
#define AKAOS_AUDIO_GET_ACTIVE    0x4103U /* out: uint32_t */
#define AKAOS_AUDIO_SET_ACTIVE    0x4104U /* in:  uint32_t */
#define AKAOS_AUDIO_SET_PARAMS    0x4105U /* in:  audio_params_t */
#define AKAOS_AUDIO_GET_PARAMS    0x4106U /* out: audio_params_t */
#define AKAOS_AUDIO_SET_VOLUME    0x4107U /* in:  uint32_t (0..100) */
#define AKAOS_AUDIO_GET_VOLUME    0x4108U /* out: uint32_t (0..100) */
#define AKAOS_AUDIO_SET_MUTE      0x4109U /* in:  uint32_t (0 or 1) */
#define AKAOS_AUDIO_GET_MUTE      0x410AU /* out: uint32_t (0 or 1) */
#define AKAOS_AUDIO_GET_POS       0x410BU /* out: struct akaos_audio_pos */
#define AKAOS_AUDIO_STOP          0x410CU /* in:  uint32_t (unused) */
#define AKAOS_AUDIO_DRAIN         0x410DU /* in:  uint32_t (unused) */

#endif /* AKAOS_AUDIO_H */
