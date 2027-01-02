#include <akaos/aka_audio.h>
#include <errno.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

struct aka_audio_client {
    int fd;
    aka_audio_event_cb event_cb;
    void *event_userdata;
    struct aka_audio_ipc_state pending_event;
    int has_pending_event;
};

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

static int send_packet(aka_audio_client_t *c, uint16_t type, uint32_t stream_id,
                       const void *payload, uint32_t len) {
    if (!c || c->fd < 0 || len > AKA_AUDIOD_MAX_PAYLOAD) return -1;
    struct aka_audio_ipc_hdr hdr;
    hdr.magic = AKA_AUDIOD_IPC_MAGIC;
    hdr.version = AKA_AUDIOD_IPC_VERSION;
    hdr.type = type;
    hdr.stream_id = stream_id;
    hdr.payload_len = len;
    if (send_all(c->fd, &hdr, sizeof(hdr)) != 0) return -1;
    if (len > 0 && payload && send_all(c->fd, payload, len) != 0) return -1;
    return 0;
}

static int recv_packet(aka_audio_client_t *c, struct aka_audio_ipc_hdr *hdr,
                       void *payload, uint32_t cap) {
    if (!c || c->fd < 0) return -1;
    for (;;) {
        if (recv_all(c->fd, hdr, sizeof(*hdr)) != 0) return -1;
        if (hdr->magic != AKA_AUDIOD_IPC_MAGIC ||
            hdr->version != AKA_AUDIOD_IPC_VERSION ||
            hdr->payload_len > AKA_AUDIOD_MAX_PAYLOAD) {
            return -1;
        }
        if (hdr->type == AKA_AUDIO_MSG_EVENT &&
            hdr->payload_len == sizeof(struct aka_audio_ipc_state)) {
            struct aka_audio_ipc_state ev;
            if (recv_all(c->fd, &ev, sizeof(ev)) != 0) return -1;
            if (c->event_cb) {
                c->event_cb(&ev, c->event_userdata);
            } else {
                c->pending_event = ev;
                c->has_pending_event = 1;
            }
            continue;
        }
        if (hdr->payload_len > cap) {
            /* Drain oversized unexpected payload cleanly. */
            uint8_t discard[256];
            uint32_t rem = hdr->payload_len;
            while (rem > 0) {
                uint32_t chunk = rem < sizeof(discard) ? rem : (uint32_t)sizeof(discard);
                if (recv_all(c->fd, discard, chunk) != 0) return -1;
                rem -= chunk;
            }
            return -1;
        }
        if (hdr->payload_len > 0 && payload) {
            if (recv_all(c->fd, payload, hdr->payload_len) != 0) return -1;
        }
        return 0;
    }
}

aka_audio_client_t *aka_audio_connect(const char *socket_path) {
    const char *path = (socket_path && socket_path[0]) ? socket_path : AKA_AUDIOD_SOCKET_PATH;
    if (strlen(path) >= sizeof(((struct sockaddr_un *)0)->sun_path)) return NULL;

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return NULL;

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strcpy(addr.sun_path, path);

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return NULL;
    }

    aka_audio_client_t *c = (aka_audio_client_t *)calloc(1, sizeof(*c));
    if (!c) {
        close(fd);
        return NULL;
    }
    c->fd = fd;
    return c;
}

void aka_audio_disconnect(aka_audio_client_t *client) {
    if (!client) return;
    if (client->fd >= 0) close(client->fd);
    client->fd = -1;
    free(client);
}

int aka_audio_fd(const aka_audio_client_t *client) {
    return client ? client->fd : -1;
}

int aka_audio_is_connected(const aka_audio_client_t *client) {
    return client && client->fd >= 0;
}

int aka_audio_subscribe(aka_audio_client_t *client,
                        aka_audio_event_cb cb, void *userdata) {
    if (!client || client->fd < 0) return -1;
    client->event_cb = cb;
    client->event_userdata = userdata;
    if (client->has_pending_event && cb) {
        client->has_pending_event = 0;
        cb(&client->pending_event, userdata);
    }
    struct aka_audio_ipc_u32 req = {cb ? 1U : 0U};
    if (send_packet(client, AKA_AUDIO_MSG_SUBSCRIBE, 0, &req, sizeof(req)) != 0) {
        return -1;
    }
    struct aka_audio_ipc_hdr hdr;
    struct aka_audio_ipc_ack ack;
    if (recv_packet(client, &hdr, &ack, sizeof(ack)) != 0) return -1;
    return (hdr.type == AKA_AUDIO_MSG_ACK && ack.status == 0) ? 0 : -1;
}

int aka_audio_dispatch(aka_audio_client_t *client) {
    if (!client || client->fd < 0) return -1;
    for (;;) {
        struct pollfd pfd;
        pfd.fd = client->fd;
        pfd.events = POLLIN;
        pfd.revents = 0;
        int rc = poll(&pfd, 1, 0);
        if (rc < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (rc == 0) return 0;
        if (pfd.revents & (POLLHUP | POLLERR | POLLNVAL)) return -1;

        struct aka_audio_ipc_hdr hdr;
        if (recv_all(client->fd, &hdr, sizeof(hdr)) != 0) return -1;
        if (hdr.magic != AKA_AUDIOD_IPC_MAGIC ||
            hdr.version != AKA_AUDIOD_IPC_VERSION ||
            hdr.payload_len > AKA_AUDIOD_MAX_PAYLOAD) {
            return -1;
        }
        if (hdr.type == AKA_AUDIO_MSG_EVENT &&
            hdr.payload_len == sizeof(struct aka_audio_ipc_state)) {
            struct aka_audio_ipc_state ev;
            if (recv_all(client->fd, &ev, sizeof(ev)) != 0) return -1;
            if (client->event_cb) client->event_cb(&ev, client->event_userdata);
        } else {
            uint8_t discard[256];
            uint32_t rem = hdr.payload_len;
            while (rem > 0) {
                uint32_t chunk = rem < sizeof(discard) ? rem : (uint32_t)sizeof(discard);
                if (recv_all(client->fd, discard, chunk) != 0) return -1;
                rem -= chunk;
            }
        }
    }
}

int aka_audio_get_state(aka_audio_client_t *client,
                        struct aka_audio_ipc_state *out_state) {
    if (!client || !out_state) return -1;
    if (send_packet(client, AKA_AUDIO_MSG_GET_STATE, 0, NULL, 0) != 0) return -1;
    struct aka_audio_ipc_hdr hdr;
    if (recv_packet(client, &hdr, out_state, sizeof(*out_state)) != 0) return -1;
    return (hdr.type == AKA_AUDIO_MSG_STATE_REPLY &&
            hdr.payload_len == sizeof(*out_state)) ? 0 : -1;
}

int aka_audio_list_devices(aka_audio_client_t *client,
                           struct akaos_audio_device_list *out_list) {
    if (!client || !out_list) return -1;
    if (send_packet(client, AKA_AUDIO_MSG_LIST_DEVICES, 0, NULL, 0) != 0) return -1;
    struct aka_audio_ipc_hdr hdr;
    if (recv_packet(client, &hdr, out_list, sizeof(*out_list)) != 0) return -1;
    return (hdr.type == AKA_AUDIO_MSG_DEVICES_REPLY &&
            hdr.payload_len == sizeof(*out_list)) ? 0 : -1;
}

static int send_u32_cmd(aka_audio_client_t *c, uint16_t type,
                        uint32_t stream_id, uint32_t value) {
    struct aka_audio_ipc_u32 req = {value};
    if (send_packet(c, type, stream_id, &req, sizeof(req)) != 0) return -1;
    struct aka_audio_ipc_hdr hdr;
    struct aka_audio_ipc_ack ack;
    if (recv_packet(c, &hdr, &ack, sizeof(ack)) != 0) return -1;
    return (hdr.type == AKA_AUDIO_MSG_ACK && ack.status == 0) ? 0 : ack.status;
}

int aka_audio_set_volume(aka_audio_client_t *c, uint32_t percent) {
    if (percent > 100U) percent = 100U;
    return send_u32_cmd(c, AKA_AUDIO_MSG_SET_VOLUME, 0, percent);
}

int aka_audio_set_mute(aka_audio_client_t *c, int muted) {
    return send_u32_cmd(c, AKA_AUDIO_MSG_SET_MUTE, 0, muted ? 1U : 0U);
}

int aka_audio_set_capture_mute(aka_audio_client_t *c, int muted) {
    return send_u32_cmd(c, AKA_AUDIO_MSG_SET_CAP_MUTE, 0, muted ? 1U : 0U);
}

int aka_audio_set_active_device(aka_audio_client_t *c, uint32_t id) {
    return send_u32_cmd(c, AKA_AUDIO_MSG_SET_ACTIVE, 0, id);
}

int aka_audio_set_chime_enabled(aka_audio_client_t *c, int enabled) {
    return send_u32_cmd(c, AKA_AUDIO_MSG_SET_CHIME, 0, enabled ? 1U : 0U);
}

int aka_audio_play_chime(aka_audio_client_t *c) {
    return send_u32_cmd(c, AKA_AUDIO_MSG_PLAY_CHIME, 0, 1U);
}

int aka_audio_play_test_sound(aka_audio_client_t *c) {
    return send_u32_cmd(c, AKA_AUDIO_MSG_TEST_SOUND, 0, 1U);
}

int aka_audio_stream_open(aka_audio_client_t *c, uint32_t rate,
                          uint16_t channels, uint16_t bits,
                          uint32_t volume, uint32_t flags,
                          const char *app_name, uint32_t *out_stream_id) {
    if (!c || !out_stream_id) return -1;
    struct aka_audio_ipc_open req;
    memset(&req, 0, sizeof(req));
    req.rate = rate;
    req.channels = channels;
    req.bits = bits;
    req.volume = volume > 100U ? 100U : volume;
    req.flags = flags;
    if (app_name) {
        size_t n = strlen(app_name);
        if (n >= sizeof(req.app_name)) n = sizeof(req.app_name) - 1U;
        memcpy(req.app_name, app_name, n);
    }
    if (send_packet(c, AKA_AUDIO_MSG_OPEN_STREAM, 0, &req, sizeof(req)) != 0) {
        return -1;
    }
    struct aka_audio_ipc_hdr hdr;
    struct aka_audio_ipc_ack ack;
    if (recv_packet(c, &hdr, &ack, sizeof(ack)) != 0) return -1;
    if (hdr.type != AKA_AUDIO_MSG_ACK || ack.status != 0) {
        return ack.status ? ack.status : -1;
    }
    *out_stream_id = ack.stream_id;
    return 0;
}

int aka_audio_stream_write(aka_audio_client_t *c, uint32_t stream_id,
                           const void *pcm, size_t bytes) {
    if (!c || (!pcm && bytes > 0)) return -1;
    const uint8_t *p = (const uint8_t *)pcm;
    size_t sent = 0;
    while (sent < bytes) {
        size_t chunk = bytes - sent;
        if (chunk > 8192U) chunk = 8192U;
        for (;;) {
            if (send_packet(c, AKA_AUDIO_MSG_STREAM_DATA, stream_id,
                            p + sent, (uint32_t)chunk) != 0) {
                return -1;
            }
            struct aka_audio_ipc_hdr hdr;
            struct aka_audio_ipc_ack ack;
            if (recv_packet(c, &hdr, &ack, sizeof(ack)) != 0) return -1;
            if (hdr.type != AKA_AUDIO_MSG_ACK) return -1;
            if (ack.status == -EAGAIN) {
                usleep(5000);
                continue;
            }
            if (ack.status != 0) return ack.status;
            break;
        }
        sent += chunk;
    }
    return 0;
}

int aka_audio_stream_set_volume(aka_audio_client_t *c, uint32_t stream_id,
                                uint32_t percent) {
    if (percent > 100U) percent = 100U;
    return send_u32_cmd(c, AKA_AUDIO_MSG_STREAM_VOL, stream_id, percent);
}

int aka_audio_stream_set_mute(aka_audio_client_t *c, uint32_t stream_id,
                              int muted) {
    return send_u32_cmd(c, AKA_AUDIO_MSG_STREAM_MUTE, stream_id, muted ? 1U : 0U);
}

int aka_audio_stream_drain(aka_audio_client_t *c, uint32_t stream_id) {
    for (int i = 0; i < 200; ++i) {
        int rc = send_u32_cmd(c, AKA_AUDIO_MSG_DRAIN_STREAM, stream_id, 0);
        if (rc == 0) return 0;
        if (rc != -EAGAIN) return rc;
        usleep(10000);
    }
    return 0;
}

int aka_audio_stream_close(aka_audio_client_t *c, uint32_t stream_id) {
    return send_u32_cmd(c, AKA_AUDIO_MSG_CLOSE_STREAM, stream_id, 0);
}
