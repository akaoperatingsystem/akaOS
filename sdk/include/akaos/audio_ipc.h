/*
 * akaOS Audio Daemon IPC Protocol (AF_UNIX stream, zero network listeners)
 */
#ifndef AKAOS_AUDIO_IPC_H
#define AKAOS_AUDIO_IPC_H

#include <akaos/audio.h>
#include <stdint.h>

#define AKA_AUDIOD_SOCKET_PATH    "/run/aka-audiod.sock"
#define AKA_AUDIOD_CONFIG_PATH    "/var/lib/aka-audiod/config"
#define AKA_AUDIOD_IPC_MAGIC      UINT32_C(0x41554431) /* "AUD1" */
#define AKA_AUDIOD_IPC_VERSION    1U
#define AKA_AUDIOD_MAX_PAYLOAD    65536U
#define AKA_AUDIOD_MAX_STREAMS    16U

enum aka_audiod_msg_type {
    AKA_AUDIO_MSG_GET_STATE    = 1,
    AKA_AUDIO_MSG_STATE_REPLY  = 2,
    AKA_AUDIO_MSG_LIST_DEVICES = 3,
    AKA_AUDIO_MSG_DEVICES_REPLY= 4,
    AKA_AUDIO_MSG_SET_VOLUME   = 5,
    AKA_AUDIO_MSG_SET_MUTE     = 6,
    AKA_AUDIO_MSG_SET_ACTIVE   = 7,
    AKA_AUDIO_MSG_SET_CHIME    = 8,
    AKA_AUDIO_MSG_PLAY_CHIME   = 9,
    AKA_AUDIO_MSG_OPEN_STREAM  = 10,
    AKA_AUDIO_MSG_STREAM_DATA  = 11,
    AKA_AUDIO_MSG_STREAM_VOL   = 12,
    AKA_AUDIO_MSG_STREAM_MUTE  = 13,
    AKA_AUDIO_MSG_CLOSE_STREAM = 14,
    AKA_AUDIO_MSG_ACK          = 15,
    AKA_AUDIO_MSG_ERR          = 16,
    AKA_AUDIO_MSG_EVENT        = 17,
    AKA_AUDIO_MSG_SUBSCRIBE    = 18,
    AKA_AUDIO_MSG_DRAIN_STREAM = 19,
    AKA_AUDIO_MSG_SET_CAP_MUTE = 20,
    AKA_AUDIO_MSG_TEST_SOUND   = 21,
};

#define AKA_AUDIO_STREAM_FLAG_CAPTURE (1U << 0)

struct aka_audio_ipc_hdr {
    uint32_t magic;
    uint16_t version;
    uint16_t type;
    uint32_t stream_id;
    uint32_t payload_len;
};

struct aka_audio_ipc_state {
    uint32_t has_device;
    uint32_t active_id;
    uint32_t device_count;
    uint32_t volume;         /* 0..100 */
    uint32_t muted;          /* 0 or 1 */
    uint32_t capture_muted;  /* 0 or 1 (default 1: gated!) */
    uint32_t chime_enabled;  /* 0 or 1 */
    uint32_t rate;
    uint32_t active_streams;
    uint32_t peak_level;     /* 0..1000 */
    char active_name[AKAOS_AUDIO_NAME_MAX];
    char active_driver[AKAOS_AUDIO_DRIVER_MAX];
};

struct aka_audio_ipc_u32 {
    uint32_t value;
};

struct aka_audio_ipc_open {
    uint32_t rate;
    uint16_t channels;
    uint16_t bits;
    uint32_t volume;         /* 0..100 */
    uint32_t flags;          /* AKA_AUDIO_STREAM_FLAG_* */
    char app_name[32];
};

struct aka_audio_ipc_ack {
    int32_t status;          /* 0 or negative errno */
    uint32_t stream_id;
    uint32_t avail_bytes;    /* free ring bytes for STREAM_DATA pacing */
};

#endif /* AKAOS_AUDIO_IPC_H */
