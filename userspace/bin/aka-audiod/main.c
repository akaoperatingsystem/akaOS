/*
 * aka-audiod — lightweight, low-latency, hardened userspace audio mixing daemon
 * Communicates strictly over AF_UNIX (/run/aka-audiod.sock). Zero network listeners.
 */
#include <akaos/audio.h>
#include <akaos/audio_ipc.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#define MAX_CLIENTS       24
#define MIX_FRAMES        2048U         /* ~42.67 ms @ 48 kHz (matches IPC chunk) */
#define STREAM_RING_BYTES 65536U        /* 16384 stereo S16LE frames (~341 ms) */
#define PREBUFFER_BYTES   16384U        /* ~85 ms jitter buffer before DMA start */
#define SILENCE_SUSPEND_PASSES 150U     /* ~1.5 s idle -> stop DMA */
#define SINE_LUT_SIZE     256U

struct client_conn {
    int fd;
    int subscribed;
};

struct mix_stream {
    int in_use;
    int owner_idx;
    uint32_t id;
    uint32_t rate;
    uint16_t channels;
    uint16_t bits;
    uint32_t volume;    /* 0..100 */
    int muted;
    int is_synth;       /* built-in chime / test sound */
    int draining;
    uint32_t synth_pos;
    uint32_t synth_len;
    int synth_mode;     /* 1 = startup chime, 2 = test tone */
    uint64_t phase_q16;
    uint64_t step_q16;
    uint32_t read_pos;
    uint32_t write_pos;
    uint32_t count;
    int16_t prev_l;
    int16_t prev_r;
    uint8_t ring[STREAM_RING_BYTES];
    char app_name[32];
};

static volatile sig_atomic_t g_running = 1;
static int g_listen_fd = -1;
static int g_audio_fd = -1;
static struct client_conn g_clients[MAX_CLIENTS];
static struct mix_stream g_streams[AKA_AUDIOD_MAX_STREAMS];
static uint32_t g_next_stream_id = 1;

static uint32_t g_master_vol = 80U;
static int g_master_muted = 0;
static int g_capture_muted = 1; /* Gated & muted by default */
static int g_chime_enabled = 1;
static uint32_t g_hw_rate = AKAOS_AUDIO_DEFAULT_RATE;
static uint32_t g_hw_channels = 2U;
static uint32_t g_active_id = 0;
static int g_has_device = 0;
static int g_hw_playing = 0;
static uint32_t g_silence_passes = 0;
static uint32_t g_peak_level = 0;
static struct akaos_audio_device_list g_dev_list;
static int16_t g_sine_lut[SINE_LUT_SIZE];

static int32_t g_mix_acc[MIX_FRAMES * 2U];
static int16_t g_mix_out[MIX_FRAMES * 2U];
static uint32_t g_pending_off = 0;
static uint32_t g_pending_len = 0;

static void handle_sig(int sig) {
    (void)sig;
    g_running = 0;
}

static void init_sine_lut(void) {
    for (uint32_t i = 0; i < SINE_LUT_SIZE; ++i) {
        double s = sin((2.0 * 3.14159265358979323846 * (double)i) / (double)SINE_LUT_SIZE);
        g_sine_lut[i] = (int16_t)(s * 24000.0);
    }
}

static void load_config(void) {
    FILE *f = fopen(AKA_AUDIOD_CONFIG_PATH, "r");
    if (!f) return;
    char line[128];
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "volume=", 7) == 0) {
            int v = atoi(line + 7);
            if (v >= 0 && v <= 100) g_master_vol = (uint32_t)v;
        } else if (strncmp(line, "muted=", 6) == 0) {
            g_master_muted = atoi(line + 6) ? 1 : 0;
        } else if (strncmp(line, "chime=", 6) == 0) {
            g_chime_enabled = atoi(line + 6) ? 1 : 0;
        } else if (strncmp(line, "active=", 7) == 0) {
            int id = atoi(line + 7);
            if (id >= 0) g_active_id = (uint32_t)id;
        }
    }
    fclose(f);
}

static void save_config(void) {
    (void)mkdir("/var", 0755);
    (void)mkdir("/var/lib", 0755);
    (void)mkdir("/var/lib/aka-audiod", 0755);
    FILE *f = fopen(AKA_AUDIOD_CONFIG_PATH, "w");
    if (!f) return;
    fprintf(f, "volume=%u\nmuted=%d\nchime=%d\nactive=%u\n",
            g_master_vol, g_master_muted, g_chime_enabled, g_active_id);
    fclose(f);
}

static void refresh_hw_devices(void) {
    memset(&g_dev_list, 0, sizeof(g_dev_list));
    if (g_audio_fd < 0) {
        g_audio_fd = open(SND_DEVICE_AUDIO0, O_RDWR | O_NONBLOCK);
        if (g_audio_fd < 0) g_audio_fd = open(SND_DEVICE_AUDIO, O_RDWR | O_NONBLOCK);
    }
    if (g_audio_fd < 0) {
        g_has_device = 0;
        return;
    }
    if (ioctl(g_audio_fd, AKAOS_AUDIO_LIST_DEVICES, &g_dev_list) != 0 ||
        g_dev_list.count == 0) {
        g_has_device = 0;
        return;
    }
    g_has_device = 1;
    g_active_id = g_dev_list.active_id;
    audio_params_t p;
    memset(&p, 0, sizeof(p));
    if (ioctl(g_audio_fd, AKAOS_AUDIO_GET_PARAMS, &p) == 0 &&
        (p.rate == 48000U || p.rate == 44100U)) {
        g_hw_rate = p.rate;
        g_hw_channels = p.channels ? p.channels : 2U;
    }
    uint32_t hw_full = 100U;
    (void)ioctl(g_audio_fd, AKAOS_AUDIO_SET_VOLUME, &hw_full);
    uint32_t m = g_master_muted ? 1U : 0U;
    (void)ioctl(g_audio_fd, AKAOS_AUDIO_SET_MUTE, &m);
}

static int send_all(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = send(fd, p + sent, len - sent, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (n == 0) return -1;
        sent += (size_t)n;
    }
    return 0;
}

static int recv_all(int fd, void *buf, size_t len) {
    uint8_t *p = (uint8_t *)buf;
    size_t got = 0;
    while (got < len) {
        ssize_t n = recv(fd, p + got, len - got, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (n == 0) return -1;
        got += (size_t)n;
    }
    return 0;
}

static int send_pkt(int fd, uint16_t type, uint32_t stream_id,
                    const void *payload, uint32_t len) {
    struct aka_audio_ipc_hdr hdr;
    hdr.magic = AKA_AUDIOD_IPC_MAGIC;
    hdr.version = AKA_AUDIOD_IPC_VERSION;
    hdr.type = type;
    hdr.stream_id = stream_id;
    hdr.payload_len = len;
    if (send_all(fd, &hdr, sizeof(hdr)) != 0) return -1;
    if (len > 0 && payload && send_all(fd, payload, len) != 0) return -1;
    return 0;
}

static void send_ack(int fd, int32_t status, uint32_t stream_id, uint32_t avail) {
    struct aka_audio_ipc_ack ack;
    ack.status = status;
    ack.stream_id = stream_id;
    ack.avail_bytes = avail;
    (void)send_pkt(fd, AKA_AUDIO_MSG_ACK, stream_id, &ack, sizeof(ack));
}

static uint32_t active_stream_count(void) {
    uint32_t n = 0;
    for (uint32_t i = 0; i < AKA_AUDIOD_MAX_STREAMS; ++i) {
        if (g_streams[i].in_use) ++n;
    }
    return n;
}

static void fill_state(struct aka_audio_ipc_state *st) {
    memset(st, 0, sizeof(*st));
    st->has_device = g_has_device ? 1U : 0U;
    st->active_id = g_active_id;
    st->device_count = g_dev_list.count;
    st->volume = g_master_vol;
    st->muted = g_master_muted ? 1U : 0U;
    st->capture_muted = g_capture_muted ? 1U : 0U;
    st->chime_enabled = g_chime_enabled ? 1U : 0U;
    st->rate = g_hw_rate;
    st->active_streams = active_stream_count();
    st->peak_level = g_peak_level;
    if (g_has_device && g_active_id < g_dev_list.count) {
        memcpy(st->active_name, g_dev_list.devices[g_active_id].name, sizeof(st->active_name));
        memcpy(st->active_driver, g_dev_list.devices[g_active_id].driver, sizeof(st->active_driver));
    }
}

static void broadcast_state(void) {
    struct aka_audio_ipc_state st;
    fill_state(&st);
    for (int i = 0; i < MAX_CLIENTS; ++i) {
        if (g_clients[i].fd >= 0 && g_clients[i].subscribed) {
            (void)send_pkt(g_clients[i].fd, AKA_AUDIO_MSG_EVENT, 0, &st, sizeof(st));
        }
    }
}

static struct mix_stream *find_stream(uint32_t id, int owner_idx) {
    for (uint32_t i = 0; i < AKA_AUDIOD_MAX_STREAMS; ++i) {
        if (g_streams[i].in_use && g_streams[i].id == id &&
            g_streams[i].owner_idx == owner_idx) {
            return &g_streams[i];
        }
    }
    return NULL;
}

static void spawn_synth_stream(int mode) {
    if (!g_has_device || g_master_muted || g_master_vol == 0) return;
    if (mode == 1 && !g_chime_enabled) return;
    for (uint32_t i = 0; i < AKA_AUDIOD_MAX_STREAMS; ++i) {
        if (!g_streams[i].in_use) {
            struct mix_stream *st = &g_streams[i];
            memset(st, 0, sizeof(*st));
            st->in_use = 1;
            st->owner_idx = -1;
            st->id = g_next_stream_id++;
            st->rate = g_hw_rate;
            st->channels = 2U;
            st->bits = 16U;
            st->volume = 70U;
            st->is_synth = 1;
            st->synth_mode = mode;
            st->synth_len = (mode == 1) ? (g_hw_rate * 45U / 100U) : (g_hw_rate * 35U / 100U);
            return;
        }
    }
}

static void close_client(int idx) {
    if (idx < 0 || idx >= MAX_CLIENTS || g_clients[idx].fd < 0) return;
    close(g_clients[idx].fd);
    g_clients[idx].fd = -1;
    g_clients[idx].subscribed = 0;
    for (uint32_t i = 0; i < AKA_AUDIOD_MAX_STREAMS; ++i) {
        if (g_streams[i].in_use && g_streams[i].owner_idx == idx) {
            memset(&g_streams[i], 0, sizeof(g_streams[i]));
        }
    }
}

static void handle_client_msg(int idx) {
    int fd = g_clients[idx].fd;
    struct aka_audio_ipc_hdr hdr;
    if (recv_all(fd, &hdr, sizeof(hdr)) != 0) {
        close_client(idx);
        return;
    }
    if (hdr.magic != AKA_AUDIOD_IPC_MAGIC ||
        hdr.version != AKA_AUDIOD_IPC_VERSION ||
        hdr.payload_len > AKA_AUDIOD_MAX_PAYLOAD) {
        close_client(idx);
        return;
    }

    static uint8_t payload[AKA_AUDIOD_MAX_PAYLOAD];
    if (hdr.payload_len > 0) {
        if (recv_all(fd, payload, hdr.payload_len) != 0) {
            close_client(idx);
            return;
        }
    }

    switch (hdr.type) {
    case AKA_AUDIO_MSG_GET_STATE: {
        struct aka_audio_ipc_state st;
        fill_state(&st);
        (void)send_pkt(fd, AKA_AUDIO_MSG_STATE_REPLY, 0, &st, sizeof(st));
        break;
    }
    case AKA_AUDIO_MSG_LIST_DEVICES: {
        refresh_hw_devices();
        (void)send_pkt(fd, AKA_AUDIO_MSG_DEVICES_REPLY, 0, &g_dev_list, sizeof(g_dev_list));
        break;
    }
    case AKA_AUDIO_MSG_SUBSCRIBE: {
        if (hdr.payload_len != sizeof(struct aka_audio_ipc_u32)) {
            send_ack(fd, -EINVAL, 0, 0);
            break;
        }
        g_clients[idx].subscribed = ((const struct aka_audio_ipc_u32 *)payload)->value ? 1 : 0;
        send_ack(fd, 0, 0, 0);
        break;
    }
    case AKA_AUDIO_MSG_SET_VOLUME: {
        if (hdr.payload_len != sizeof(struct aka_audio_ipc_u32)) {
            send_ack(fd, -EINVAL, 0, 0);
            break;
        }
        uint32_t v = ((const struct aka_audio_ipc_u32 *)payload)->value;
        if (v > 100U) v = 100U;
        g_master_vol = v;
        if (g_has_device && g_audio_fd >= 0) {
            /* aka-audiod applies linear master volume in software; keep HW amp at 100%
             * to avoid double-attenuation across VirtIO/HDA/AC97 backends. */
            uint32_t hw_full = 100U;
            (void)ioctl(g_audio_fd, AKAOS_AUDIO_SET_VOLUME, &hw_full);
        }
        save_config();
        send_ack(fd, 0, 0, 0);
        broadcast_state();
        break;
    }
    case AKA_AUDIO_MSG_SET_MUTE: {
        if (hdr.payload_len != sizeof(struct aka_audio_ipc_u32)) {
            send_ack(fd, -EINVAL, 0, 0);
            break;
        }
        g_master_muted = ((const struct aka_audio_ipc_u32 *)payload)->value ? 1 : 0;
        if (g_has_device && g_audio_fd >= 0) {
            uint32_t m = g_master_muted ? 1U : 0U;
            (void)ioctl(g_audio_fd, AKAOS_AUDIO_SET_MUTE, &m);
        }
        save_config();
        send_ack(fd, 0, 0, 0);
        broadcast_state();
        break;
    }
    case AKA_AUDIO_MSG_SET_CAP_MUTE: {
        if (hdr.payload_len != sizeof(struct aka_audio_ipc_u32)) {
            send_ack(fd, -EINVAL, 0, 0);
            break;
        }
        g_capture_muted = ((const struct aka_audio_ipc_u32 *)payload)->value ? 1 : 0;
        send_ack(fd, 0, 0, 0);
        broadcast_state();
        break;
    }
    case AKA_AUDIO_MSG_SET_ACTIVE: {
        if (hdr.payload_len != sizeof(struct aka_audio_ipc_u32)) {
            send_ack(fd, -EINVAL, 0, 0);
            break;
        }
        uint32_t id = ((const struct aka_audio_ipc_u32 *)payload)->value;
        refresh_hw_devices();
        if (!g_has_device || g_audio_fd < 0 || id >= g_dev_list.count) {
            send_ack(fd, -ENODEV, 0, 0);
            break;
        }
        if (ioctl(g_audio_fd, AKAOS_AUDIO_SET_ACTIVE, &id) != 0) {
            send_ack(fd, -EIO, 0, 0);
            break;
        }
        g_active_id = id;
        refresh_hw_devices();
        save_config();
        send_ack(fd, 0, 0, 0);
        broadcast_state();
        break;
    }
    case AKA_AUDIO_MSG_SET_CHIME: {
        if (hdr.payload_len != sizeof(struct aka_audio_ipc_u32)) {
            send_ack(fd, -EINVAL, 0, 0);
            break;
        }
        g_chime_enabled = ((const struct aka_audio_ipc_u32 *)payload)->value ? 1 : 0;
        save_config();
        send_ack(fd, 0, 0, 0);
        broadcast_state();
        break;
    }
    case AKA_AUDIO_MSG_PLAY_CHIME:
        spawn_synth_stream(1);
        send_ack(fd, 0, 0, 0);
        break;
    case AKA_AUDIO_MSG_TEST_SOUND:
        spawn_synth_stream(2);
        send_ack(fd, 0, 0, 0);
        break;
    case AKA_AUDIO_MSG_OPEN_STREAM: {
        if (hdr.payload_len != sizeof(struct aka_audio_ipc_open)) {
            send_ack(fd, -EINVAL, 0, 0);
            break;
        }
        const struct aka_audio_ipc_open *req = (const struct aka_audio_ipc_open *)payload;
        if (req->flags & AKA_AUDIO_STREAM_FLAG_CAPTURE) {
            /* Capture is gated & muted by default for privacy. */
            if (g_capture_muted) {
                send_ack(fd, -EACCES, 0, 0);
                break;
            }
            send_ack(fd, -ENOTSUP, 0, 0);
            break;
        }
        if (req->rate < 8000U || req->rate > 96000U ||
            (req->channels != 1U && req->channels != 2U) ||
            req->bits != 16U) {
            send_ack(fd, -EINVAL, 0, 0);
            break;
        }
        struct mix_stream *slot = NULL;
        for (uint32_t i = 0; i < AKA_AUDIOD_MAX_STREAMS; ++i) {
            if (!g_streams[i].in_use) {
                slot = &g_streams[i];
                break;
            }
        }
        if (!slot) {
            send_ack(fd, -ENOSPC, 0, 0);
            break;
        }
        memset(slot, 0, sizeof(*slot));
        slot->in_use = 1;
        slot->owner_idx = idx;
        slot->id = g_next_stream_id++;
        slot->rate = req->rate;
        slot->channels = req->channels;
        slot->bits = req->bits;
        slot->volume = req->volume > 100U ? 100U : req->volume;
        slot->step_q16 = ((uint64_t)req->rate << 16) / (g_hw_rate ? g_hw_rate : 48000U);
        memcpy(slot->app_name, req->app_name, sizeof(slot->app_name));
        slot->app_name[sizeof(slot->app_name) - 1] = '\0';
        g_silence_passes = 0;
        send_ack(fd, 0, slot->id, STREAM_RING_BYTES);
        broadcast_state();
        break;
    }
    case AKA_AUDIO_MSG_STREAM_DATA: {
        struct mix_stream *st = find_stream(hdr.stream_id, idx);
        if (!st) {
            send_ack(fd, -ENOENT, hdr.stream_id, 0);
            break;
        }
        uint32_t fb = (uint32_t)st->channels * 2U;
        if (fb == 0 || (hdr.payload_len % fb) != 0) {
            send_ack(fd, -EINVAL, hdr.stream_id, STREAM_RING_BYTES - st->count);
            break;
        }
        uint32_t space = STREAM_RING_BYTES - st->count;
        if (hdr.payload_len > space) {
            send_ack(fd, -EAGAIN, hdr.stream_id, space);
            break;
        }
        uint32_t off = 0;
        while (off < hdr.payload_len) {
            uint32_t chunk = STREAM_RING_BYTES - st->write_pos;
            if (chunk > hdr.payload_len - off) chunk = hdr.payload_len - off;
            memcpy(st->ring + st->write_pos, payload + off, chunk);
            st->write_pos = (st->write_pos + chunk) % STREAM_RING_BYTES;
            off += chunk;
        }
        st->count += hdr.payload_len;
        g_silence_passes = 0;
        send_ack(fd, 0, hdr.stream_id, STREAM_RING_BYTES - st->count);
        break;
    }
    case AKA_AUDIO_MSG_STREAM_VOL: {
        struct mix_stream *st = find_stream(hdr.stream_id, idx);
        if (!st || hdr.payload_len != sizeof(struct aka_audio_ipc_u32)) {
            send_ack(fd, -EINVAL, hdr.stream_id, 0);
            break;
        }
        uint32_t v = ((const struct aka_audio_ipc_u32 *)payload)->value;
        st->volume = v > 100U ? 100U : v;
        send_ack(fd, 0, hdr.stream_id, 0);
        break;
    }
    case AKA_AUDIO_MSG_STREAM_MUTE: {
        struct mix_stream *st = find_stream(hdr.stream_id, idx);
        if (!st || hdr.payload_len != sizeof(struct aka_audio_ipc_u32)) {
            send_ack(fd, -EINVAL, hdr.stream_id, 0);
            break;
        }
        st->muted = ((const struct aka_audio_ipc_u32 *)payload)->value ? 1 : 0;
        send_ack(fd, 0, hdr.stream_id, 0);
        break;
    }
    case AKA_AUDIO_MSG_DRAIN_STREAM: {
        struct mix_stream *st = find_stream(hdr.stream_id, idx);
        if (!st) {
            send_ack(fd, -ENOENT, hdr.stream_id, 0);
            break;
        }
        st->draining = 1;
        if (g_has_device && st->count > 0) {
            send_ack(fd, -EAGAIN, hdr.stream_id, STREAM_RING_BYTES - st->count);
            break;
        }
        send_ack(fd, 0, hdr.stream_id, STREAM_RING_BYTES - st->count);
        break;
    }
    case AKA_AUDIO_MSG_CLOSE_STREAM: {
        struct mix_stream *st = find_stream(hdr.stream_id, idx);
        if (st) memset(st, 0, sizeof(*st));
        send_ack(fd, 0, hdr.stream_id, 0);
        broadcast_state();
        break;
    }
    default:
        send_ack(fd, -EINVAL, hdr.stream_id, 0);
        break;
    }
}

static inline void read_stream_frame(struct mix_stream *st, int16_t *l, int16_t *r) {
    uint32_t fb = (uint32_t)st->channels * 2U;
    if (st->count < fb) {
        *l = st->prev_l;
        *r = st->prev_r;
        return;
    }
    uint8_t raw[4];
    for (uint32_t i = 0; i < fb; ++i) {
        raw[i] = st->ring[(st->read_pos + i) % STREAM_RING_BYTES];
    }
    st->read_pos = (st->read_pos + fb) % STREAM_RING_BYTES;
    st->count -= fb;
    int16_t sl = (int16_t)((uint16_t)raw[0] | ((uint16_t)raw[1] << 8));
    int16_t sr = (st->channels == 2U)
        ? (int16_t)((uint16_t)raw[2] | ((uint16_t)raw[3] << 8))
        : sl;
    st->prev_l = sl;
    st->prev_r = sr;
    *l = sl;
    *r = sr;
}

static int mix_and_push(void) {
    /* Flush any unsent bytes from the previous mix pass before consuming more PCM! */
    if (g_pending_off < g_pending_len) {
        if (g_has_device && g_audio_fd >= 0) {
            const uint8_t *p = (const uint8_t *)g_mix_out;
            ssize_t w = write(g_audio_fd, p + g_pending_off, g_pending_len - g_pending_off);
            if (w > 0) {
                g_hw_playing = 1;
                g_pending_off += (uint32_t)w;
            } else if (w < 0 && errno != EAGAIN && errno != EINTR) {
                g_pending_off = g_pending_len = 0;
            }
        } else {
            g_pending_off = g_pending_len = 0;
        }
        if (g_pending_off < g_pending_len) return 2;
        g_pending_off = g_pending_len = 0;
    }

    int any_data = 0;
    uint32_t out_frames = 0;
    memset(g_mix_acc, 0, sizeof(g_mix_acc));

    for (uint32_t si = 0; si < AKA_AUDIOD_MAX_STREAMS; ++si) {
        struct mix_stream *st = &g_streams[si];
        if (!st->in_use) continue;

        if (st->is_synth) {
            if (st->synth_pos >= st->synth_len) {
                memset(st, 0, sizeof(*st));
                continue;
            }
            any_data = 1;
            uint32_t f1 = (st->synth_mode == 1) ? 523U : 440U;
            uint32_t f2 = (st->synth_mode == 1) ? 659U : 440U;
            uint32_t produced = 0;
            for (uint32_t i = 0; i < MIX_FRAMES && st->synth_pos < st->synth_len; ++i) {
                uint32_t pos = st->synth_pos++;
                uint32_t env = 100U;
                if (pos < 800U) env = (pos * 100U) / 800U;
                else if (st->synth_len - pos < 4000U) {
                    env = ((st->synth_len - pos) * 100U) / 4000U;
                }
                uint32_t idx1 = (uint32_t)(((uint64_t)pos * f1 * SINE_LUT_SIZE) / g_hw_rate) & (SINE_LUT_SIZE - 1U);
                uint32_t idx2 = (uint32_t)(((uint64_t)pos * f2 * SINE_LUT_SIZE) / g_hw_rate) & (SINE_LUT_SIZE - 1U);
                int32_t s = (int32_t)(g_sine_lut[idx1] + g_sine_lut[idx2]) / 2;
                s = (s * (int32_t)env * (int32_t)st->volume) / 10000;
                g_mix_acc[i * 2U] += s;
                g_mix_acc[i * 2U + 1U] += s;
                ++produced;
            }
            if (produced > out_frames) out_frames = produced;
            continue;
        }

        uint32_t fb = (uint32_t)st->channels * 2U;
        if (st->count < fb) continue;
        /* Hold a short ~85 ms jitter buffer before starting an idle DMA ring. */
        if (!g_hw_playing && !st->draining && st->count < PREBUFFER_BYTES) continue;
        any_data = 1;
        int32_t s_vol = st->muted ? 0 : (int32_t)st->volume;
        uint32_t produced = 0;
        for (uint32_t i = 0; i < MIX_FRAMES; ++i) {
            if (st->rate == g_hw_rate) {
                if (st->count < fb) break;
                int16_t l, r;
                read_stream_frame(st, &l, &r);
                g_mix_acc[i * 2U] += ((int32_t)l * s_vol) / 100;
                g_mix_acc[i * 2U + 1U] += ((int32_t)r * s_vol) / 100;
            } else {
                while (st->phase_q16 >= 65536U && st->count >= fb) {
                    int16_t l, r;
                    read_stream_frame(st, &l, &r);
                    st->phase_q16 -= 65536U;
                }
                g_mix_acc[i * 2U] += ((int32_t)st->prev_l * s_vol) / 100;
                g_mix_acc[i * 2U + 1U] += ((int32_t)st->prev_r * s_vol) / 100;
                st->phase_q16 += st->step_q16;
                if (st->count < fb && st->phase_q16 >= 65536U) {
                    ++produced;
                    break;
                }
            }
            ++produced;
        }
        if (produced > out_frames) out_frames = produced;
    }

    if (!any_data || out_frames == 0) {
        g_peak_level = 0;
        if (g_hw_playing && ++g_silence_passes >= SILENCE_SUSPEND_PASSES) {
            if (g_audio_fd >= 0) {
                uint32_t z = 0;
                (void)ioctl(g_audio_fd, AKAOS_AUDIO_STOP, &z);
            }
            g_hw_playing = 0;
        }
        return 0;
    }

    g_silence_passes = 0;
    int32_t peak = 0;
    int32_t m_vol = g_master_muted ? 0 : (int32_t)g_master_vol;
    uint32_t out_samples = out_frames * 2U;
    for (uint32_t i = 0; i < out_samples; ++i) {
        int32_t v = (g_mix_acc[i] * m_vol) / 100;
        if (v > 32767) v = 32767;
        if (v < -32768) v = -32768;
        g_mix_out[i] = (int16_t)v;
        int32_t av = v < 0 ? -v : v;
        if (av > peak) peak = av;
    }
    g_peak_level = (uint32_t)((peak * 1000) / 32768);

    if (g_has_device && g_audio_fd >= 0) {
        g_pending_off = 0;
        g_pending_len = out_frames * 4U;
        const uint8_t *p = (const uint8_t *)g_mix_out;
        ssize_t written = write(g_audio_fd, p, g_pending_len);
        if (written > 0) {
            g_hw_playing = 1;
            g_pending_off = (uint32_t)written;
            if (g_pending_off >= g_pending_len) {
                g_pending_off = g_pending_len = 0;
            }
        } else if (written < 0 && errno != EAGAIN && errno != EINTR) {
            g_pending_off = g_pending_len = 0;
            return 2;
        } else if (written < 0) {
            return 2;
        }
        if (g_pending_off < g_pending_len) return 2;
    }
    return 1;
}

int main(int argc, char **argv) {
    int play_chime_on_start = 0;
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--chime") == 0) play_chime_on_start = 1;
        else if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            puts("Usage: aka-audiod [--chime]");
            return 0;
        }
    }

    signal(SIGINT, handle_sig);
    signal(SIGTERM, handle_sig);
    signal(SIGPIPE, SIG_IGN);

    for (int i = 0; i < MAX_CLIENTS; ++i) g_clients[i].fd = -1;
    init_sine_lut();
    load_config();
    refresh_hw_devices();

    (void)mkdir("/run", 0755);
    (void)unlink(AKA_AUDIOD_SOCKET_PATH);

    g_listen_fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (g_listen_fd < 0) {
        fprintf(stderr, "aka-audiod: socket failed: %s\n", strerror(errno));
        return 1;
    }
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strcpy(addr.sun_path, AKA_AUDIOD_SOCKET_PATH);
    if (bind(g_listen_fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 ||
        listen(g_listen_fd, 16) != 0) {
        fprintf(stderr, "aka-audiod: bind/listen failed: %s\n", strerror(errno));
        close(g_listen_fd);
        return 1;
    }
    (void)chmod(AKA_AUDIOD_SOCKET_PATH, 0666);

    if (play_chime_on_start && g_chime_enabled) {
        spawn_synth_stream(1);
    }

    fprintf(stderr, "aka-audiod: ready (device=%s, vol=%u, muted=%d)\n",
            g_has_device ? g_dev_list.devices[g_active_id].driver : "none",
            g_master_vol, g_master_muted);

    while (g_running) {
        struct pollfd pfds[MAX_CLIENTS + 2];
        int map[MAX_CLIENTS + 2];
        nfds_t nfds = 0;

        pfds[nfds].fd = g_listen_fd;
        pfds[nfds].events = POLLIN;
        pfds[nfds].revents = 0;
        map[nfds] = -100;
        ++nfds;

        for (int i = 0; i < MAX_CLIENTS; ++i) {
            if (g_clients[i].fd >= 0) {
                pfds[nfds].fd = g_clients[i].fd;
                pfds[nfds].events = POLLIN;
                pfds[nfds].revents = 0;
                map[nfds] = i;
                ++nfds;
            }
        }

        int have_streams = (active_stream_count() > 0) || g_hw_playing;
        int timeout_ms = have_streams ? 8 : -1; /* Zero CPU spin when idle */
        if (have_streams && g_has_device && g_audio_fd >= 0) {
            pfds[nfds].fd = g_audio_fd;
            pfds[nfds].events = POLLOUT;
            pfds[nfds].revents = 0;
            map[nfds] = -200;
            ++nfds;
        }

        int rc = poll(pfds, nfds, timeout_ms);
        if (rc < 0) {
            if (errno == EINTR) continue;
            break;
        }

        for (nfds_t i = 0; i < nfds; ++i) {
            if (pfds[i].revents == 0) continue;
            if (map[i] == -100 && (pfds[i].revents & POLLIN)) {
                int cfd = accept(g_listen_fd, NULL, NULL);
                if (cfd >= 0) {
                    int placed = 0;
                    for (int c = 0; c < MAX_CLIENTS; ++c) {
                        if (g_clients[c].fd < 0) {
                            g_clients[c].fd = cfd;
                            g_clients[c].subscribed = 0;
                            placed = 1;
                            break;
                        }
                    }
                    if (!placed) close(cfd);
                }
            } else if (map[i] >= 0) {
                if (pfds[i].revents & (POLLHUP | POLLERR | POLLNVAL)) {
                    close_client(map[i]);
                } else if (pfds[i].revents & POLLIN) {
                    handle_client_msg(map[i]);
                }
            }
        }

        if (active_stream_count() > 0 || g_hw_playing || g_pending_off < g_pending_len) {
            for (int burst = 0; burst < 8; ++burst) {
                int pr = mix_and_push();
                if (pr != 1) break;
                if (!g_has_device || g_audio_fd < 0) break;
                int ready_more = 0;
                for (uint32_t si = 0; si < AKA_AUDIOD_MAX_STREAMS; ++si) {
                    struct mix_stream *st = &g_streams[si];
                    if (!st->in_use) continue;
                    if (st->is_synth && st->synth_pos < st->synth_len) {
                        ready_more = 1;
                        break;
                    }
                    uint32_t fb = (uint32_t)st->channels * 2U;
                    if (st->count >= fb) {
                        ready_more = 1;
                        break;
                    }
                }
                if (!ready_more) break;
            }
        }
    }

    if (g_audio_fd >= 0) {
        uint32_t z = 0;
        (void)ioctl(g_audio_fd, AKAOS_AUDIO_STOP, &z);
        close(g_audio_fd);
    }
    for (int i = 0; i < MAX_CLIENTS; ++i) close_client(i);
    if (g_listen_fd >= 0) close(g_listen_fd);
    (void)unlink(AKA_AUDIOD_SOCKET_PATH);
    return 0;
}
