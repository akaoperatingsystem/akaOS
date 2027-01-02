#include <akaos/account.h>
#include <akaos/audio_ipc.h>
#include <akaos/dbus.h>
#include <akaos/display.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/reboot.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#define ONYX_DM_RUN_DIR "/run/onyx-dm"
#define ONYX_DM_GREETD_SOCK "/run/onyx-dm/greetd.sock"
#define ONYX_DM_STATE_DIR "/var/lib/onyx-dm"
#define ONYX_DM_STATE_PATH "/var/lib/onyx-dm/state.conf"
#define ONYX_DM_BG_DIR "/var/lib/onyx-dm/backgrounds"
#define ONYX_DM_COMPOSITOR_BIN "/usr/bin/onyx-compositor"
#define ONYX_DM_SESSION_BIN "/usr/bin/onyx-session"
#define ONYX_DM_DBUS_BIN "/bin/dbus-daemon"
#define ONYX_DM_MAX_CLIENTS 8U
#define ONYX_DM_MAX_JSON 16384U
#define ONYX_DM_DBUS_MAX_FRAME 8192U
#define ONYX_DM_SESSION_PATH "/org/freedesktop/login1/session/_1"

enum greetd_phase {
    GREETD_IDLE = 0,
    GREETD_NEED_SECRET = 1,
    GREETD_AUTHENTICATED = 2,
};

enum power_action_kind {
    POWER_NONE = 0,
    POWER_REBOOT = 1,
    POWER_POWEROFF = 2,
};

struct greetd_client {
    int fd;
    enum greetd_phase phase;
    int authenticated;
    char username[AKAOS_ACCOUNT_NAME_MAX + 1];
    struct akaos_account account;
};

static const char *const kSeatDevices[] = {
    "/dev/fb0",
    "/dev/dri/card0",
    "/dev/input/event0",
    "/dev/tty1",
};

static int g_pending_login = 0;
static struct akaos_account g_pending_account;
static char g_pending_session_id[64] = "onyx-wayland";
static int g_pending_power = POWER_NONE;
static int g_sysbus_fd = -1;
static uint32_t g_dbus_serial = 1U;
static int g_inhibit_null_fd = -1;

static uint32_t read_le32(const unsigned char *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void write_le32(unsigned char *p, uint32_t v) {
    p[0] = (unsigned char)v;
    p[1] = (unsigned char)(v >> 8);
    p[2] = (unsigned char)(v >> 16);
    p[3] = (unsigned char)(v >> 24);
}

static size_t align8(size_t value) { return (value + 7U) & ~((size_t)7U); }

static int write_all(int fd, const void *buf, size_t len) {
    const unsigned char *p = (const unsigned char *)buf;
    size_t sent = 0U;
    while (sent < len) {
        ssize_t n = write(fd, p + sent, len - sent);
        if (n < 0) {
            if (errno == EINTR) continue;
            return 0;
        }
        if (n == 0) return 0;
        sent += (size_t)n;
    }
    return 1;
}

static int read_exact(int fd, void *buf, size_t len) {
    unsigned char *p = (unsigned char *)buf;
    size_t got = 0U;
    while (got < len) {
        ssize_t n = read(fd, p + got, len - got);
        if (n < 0) {
            if (errno == EINTR) continue;
            return 0;
        }
        if (n == 0) return 0;
        got += (size_t)n;
    }
    return 1;
}

static int read_line_crlf(int fd, char *buf, size_t cap) {
    size_t used = 0U;
    while (used + 1U < cap) {
        char c = '\0';
        ssize_t n = read(fd, &c, 1U);
        if (n < 0) {
            if (errno == EINTR) continue;
            return 0;
        }
        if (n == 0) return 0;
        buf[used++] = c;
        if (used >= 2U && buf[used - 2U] == '\r' && buf[used - 1U] == '\n') {
            buf[used - 2U] = '\0';
            return 1;
        }
    }
    return 0;
}

static void ensure_dir(const char *path, mode_t mode) {
    struct stat st;
    if (stat(path, &st) != 0) {
        (void)mkdir(path, mode);
    } else if (S_ISDIR(st.st_mode)) {
        (void)chmod(path, mode);
    }
}

static void ensure_dir_owned(const char *path, mode_t mode, uid_t uid, gid_t gid) {
    struct stat st;
    if (stat(path, &st) != 0)
        (void)mkdir(path, mode);
    (void)chmod(path, mode);
    (void)chown(path, uid, gid);
}

static void trigger_startup_chime(void) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return;
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strcpy(addr.sun_path, AKA_AUDIOD_SOCKET_PATH);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
        struct aka_audio_ipc_hdr hdr;
        hdr.magic = AKA_AUDIOD_IPC_MAGIC;
        hdr.version = AKA_AUDIOD_IPC_VERSION;
        hdr.type = AKA_AUDIO_MSG_PLAY_CHIME;
        hdr.stream_id = 0;
        hdr.payload_len = 0;
        (void)send(fd, &hdr, sizeof(hdr), 0);
    }
    close(fd);
}

static void transfer_seat_devices(uid_t uid, gid_t gid) {
    for (size_t i = 0U; i < sizeof(kSeatDevices) / sizeof(kSeatDevices[0]); ++i) {
        struct stat st;
        if (stat(kSeatDevices[i], &st) == 0)
            (void)chown(kSeatDevices[i], uid, gid);
    }
}

static void clear_framebuffer(void) {
    int fd = open(AKAOS_FRAMEBUFFER_PATH, O_RDWR | O_CLOEXEC);
    if (fd < 0) return;
    struct akaos_display_info info;
    if (read(fd, &info, sizeof(info)) == (ssize_t)sizeof(info) && info.byte_size > 0U) {
        uint8_t zeros[4096];
        memset(zeros, 0, sizeof(zeros));
        uint64_t remaining = info.byte_size;
        off_t offset = 0;
        while (remaining > 0U) {
            size_t chunk = remaining > sizeof(zeros) ? sizeof(zeros) : (size_t)remaining;
            ssize_t written = pwrite(fd, zeros, chunk, offset);
            if (written <= 0) break;
            offset += written;
            remaining -= (uint64_t)written;
        }
    }
    (void)close(fd);
}

static void save_dm_state(const char *username, const char *session_id) {
    if (!username || !username[0]) return;
    ensure_dir("/var", 0755);
    ensure_dir("/var/lib", 0755);
    ensure_dir(ONYX_DM_STATE_DIR, 0755);
    ensure_dir(ONYX_DM_BG_DIR, 0755);

    int fd = open(ONYX_DM_STATE_PATH, O_CREAT | O_WRONLY | O_TRUNC, 0644);
    if (fd < 0) return;
    char buf[256];
    int n = snprintf(buf, sizeof(buf),
                     "[Last]\nUser=%s\n\n[Sessions]\n%s=%s\n",
                     username, username,
                     (session_id && session_id[0]) ? session_id : "onyx-wayland");
    if (n > 0 && (size_t)n < sizeof(buf))
        (void)write_all(fd, buf, (size_t)n);
    (void)close(fd);
    (void)chmod(ONYX_DM_STATE_PATH, 0644);
}

static void perform_power_action(int action) {
    sync();
    if (action == POWER_REBOOT) {
        puts("onyx-dm: restarting system");
        fflush(stdout);
        (void)reboot(RB_AUTOBOOT);
    } else if (action == POWER_POWEROFF) {
        puts("onyx-dm: shutting down system");
        fflush(stdout);
        (void)reboot(RB_POWER_OFF);
    }
}

static void terminate_child(pid_t pid) {
    if (pid <= 0) return;
    int status = 0;
    pid_t done = waitpid(pid, &status, WNOHANG);
    if (done == pid || done < 0) return;
    (void)kill(pid, SIGTERM);
    for (int i = 0; i < 80; ++i) {
        done = waitpid(pid, &status, WNOHANG);
        if (done == pid || done < 0) return;
        (void)usleep(50000);
    }
    (void)kill(pid, SIGKILL);
    (void)waitpid(pid, &status, 0);
}

/* Minimal JSON string parser/escaper bounded to greetd messages. */
static const char *skip_ws(const char *p, const char *end) {
    while (p < end && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n'))
        ++p;
    return p;
}

static int decode_json_string(const char **cursor, const char *end,
                              char *out, size_t cap) {
    const char *p = *cursor;
    if (p >= end || *p != '"') return 0;
    ++p;
    size_t used = 0U;
    while (p < end && *p != '"') {
        unsigned char c = (unsigned char)*p++;
        if (c == '\\') {
            if (p >= end) return 0;
            char esc = *p++;
            switch (esc) {
            case '"': case '\\': case '/': c = (unsigned char)esc; break;
            case 'b': c = '\b'; break;
            case 'f': c = '\f'; break;
            case 'n': c = '\n'; break;
            case 'r': c = '\r'; break;
            case 't': c = '\t'; break;
            case 'u': {
                unsigned code = 0U;
                if (p + 4 > end) return 0;
                for (int i = 0; i < 4; ++i) {
                    char h = *p++;
                    code <<= 4;
                    if (h >= '0' && h <= '9') code |= (unsigned)(h - '0');
                    else if (h >= 'a' && h <= 'f') code |= (unsigned)(h - 'a' + 10);
                    else if (h >= 'A' && h <= 'F') code |= (unsigned)(h - 'A' + 10);
                    else return 0;
                }
                c = (code < 0x80U) ? (unsigned char)code : '?';
                break;
            }
            default: return 0;
            }
        }
        if (out && used + 1U < cap) out[used++] = (char)c;
    }
    if (p >= end || *p != '"') return 0;
    if (out && cap > 0U) out[used] = '\0';
    *cursor = p + 1;
    return 1;
}

static int json_extract_string(const char *json, size_t len, const char *key,
                               char *out, size_t cap) {
    const char *p = json;
    const char *end = json + len;
    char current_key[64];
    int depth = 0;
    while (p < end) {
        p = skip_ws(p, end);
        if (p >= end) break;
        char ch = *p;
        if (ch == '{' || ch == '[') {
            ++depth;
            ++p;
            continue;
        }
        if (ch == '}' || ch == ']') {
            --depth;
            ++p;
            continue;
        }
        if (ch == '"') {
            const char *before = p;
            if (!decode_json_string(&p, end, current_key, sizeof(current_key)))
                return 0;
            const char *after_key = skip_ws(p, end);
            if (depth == 1 && after_key < end && *after_key == ':') {
                const char *val = skip_ws(after_key + 1, end);
                if (strcmp(current_key, key) == 0 && val < end && *val == '"')
                    return decode_json_string(&val, end, out, cap);
                p = val;
                continue;
            }
            (void)before;
            continue;
        }
        ++p;
    }
    return 0;
}

static void json_extract_session_id(const char *json, size_t len,
                                    char *out, size_t cap) {
    static const char needle[] = "ONYX_SESSION_ID=";
    const size_t nlen = sizeof(needle) - 1U;
    for (size_t i = 0U; i + nlen < len; ++i) {
        if (memcmp(json + i, needle, nlen) == 0) {
            size_t j = 0U;
            size_t pos = i + nlen;
            while (pos < len && json[pos] != '"' && json[pos] != '\\' &&
                   j + 1U < cap) {
                out[j++] = json[pos++];
            }
            if (j > 0U) {
                out[j] = '\0';
                return;
            }
        }
    }
}

static int send_greetd_json(int fd, const char *json) {
    size_t len = strlen(json);
    unsigned char hdr[4];
    write_le32(hdr, (uint32_t)len);
    return write_all(fd, hdr, sizeof(hdr)) && write_all(fd, json, len);
}

static void reset_greetd_client(struct greetd_client *client) {
    client->phase = GREETD_IDLE;
    client->authenticated = 0;
    explicit_bzero(client->username, sizeof(client->username));
    explicit_bzero(&client->account, sizeof(client->account));
}

static void close_greetd_client(struct greetd_client *client) {
    if (client->fd >= 0) {
        (void)close(client->fd);
        client->fd = -1;
    }
    reset_greetd_client(client);
}

static void handle_greetd_message(struct greetd_client *client) {
    unsigned char hdr[4];
    ssize_t first = read(client->fd, hdr, sizeof(hdr));
    if (first <= 0) {
        if (first < 0 && (errno == EAGAIN || errno == EINTR)) return;
        close_greetd_client(client);
        return;
    }
    if ((size_t)first < sizeof(hdr) &&
        !read_exact(client->fd, hdr + (size_t)first, sizeof(hdr) - (size_t)first)) {
        close_greetd_client(client);
        return;
    }
    uint32_t length = read_le32(hdr);
    if (length == 0U || length > ONYX_DM_MAX_JSON) {
        close_greetd_client(client);
        return;
    }
    char json[ONYX_DM_MAX_JSON + 1U];
    if (!read_exact(client->fd, json, length)) {
        close_greetd_client(client);
        return;
    }
    json[length] = '\0';

    char type[64] = {0};
    if (!json_extract_string(json, length, "type", type, sizeof(type))) {
        explicit_bzero(json, sizeof(json));
        (void)send_greetd_json(client->fd,
            "{\"type\":\"error\",\"error_type\":\"error\","
            "\"description\":\"Invalid request\"}");
        return;
    }

    if (strcmp(type, "create_session") == 0) {
        reset_greetd_client(client);
        char username[AKAOS_ACCOUNT_NAME_MAX + 1] = {0};
        if (!json_extract_string(json, length, "username", username,
                                 sizeof(username)) || !username[0]) {
            (void)send_greetd_json(client->fd,
                "{\"type\":\"error\",\"error_type\":\"error\","
                "\"description\":\"Username required\"}");
            explicit_bzero(json, sizeof(json));
            return;
        }
        snprintf(client->username, sizeof(client->username), "%s", username);
        client->phase = GREETD_NEED_SECRET;
        (void)send_greetd_json(client->fd,
            "{\"type\":\"auth_message\",\"auth_message_type\":\"secret\","
            "\"auth_message\":\"Password:\"}");
    } else if (strcmp(type, "post_auth_message_response") == 0) {
        if (client->phase != GREETD_NEED_SECRET) {
            (void)send_greetd_json(client->fd,
                "{\"type\":\"error\",\"error_type\":\"error\","
                "\"description\":\"No active authentication challenge\"}");
            explicit_bzero(json, sizeof(json));
            return;
        }
        char secret[AKAOS_PASSWORD_MAX + 64] = {0};
        int has_response = json_extract_string(json, length, "response", secret,
                                               sizeof(secret));
        explicit_bzero(json, sizeof(json));
        struct akaos_account acct;
        memset(&acct, 0, sizeof(acct));
        int ok = has_response && secret[0] != '\0' &&
                 strlen(secret) <= AKAOS_PASSWORD_MAX &&
                 akaos_account_by_name(client->username, &acct) &&
                 akaos_account_verify(&acct, secret);
        explicit_bzero(secret, sizeof(secret));
        if (ok) {
            client->authenticated = 1;
            client->phase = GREETD_AUTHENTICATED;
            client->account = acct;
            explicit_bzero(&acct, sizeof(acct));
            (void)send_greetd_json(client->fd, "{\"type\":\"success\"}");
        } else {
            fprintf(stderr, "onyx-dm: authentication failed for %s\n",
                    client->username[0] ? client->username : "(unknown)");
            explicit_bzero(&acct, sizeof(acct));
            reset_greetd_client(client);
            (void)send_greetd_json(client->fd,
                "{\"type\":\"error\",\"error_type\":\"auth_error\","
                "\"description\":\"Authentication failed\"}");
        }
        return;
    } else if (strcmp(type, "start_session") == 0) {
        if (!client->authenticated) {
            (void)send_greetd_json(client->fd,
                "{\"type\":\"error\",\"error_type\":\"auth_error\","
                "\"description\":\"Session is not authenticated\"}");
            explicit_bzero(json, sizeof(json));
            return;
        }
        if (access(ONYX_DM_SESSION_BIN, X_OK) != 0) {
            (void)send_greetd_json(client->fd,
                "{\"type\":\"error\",\"error_type\":\"error\","
                "\"description\":\"Onyx session executable missing\"}");
            explicit_bzero(json, sizeof(json));
            return;
        }
        snprintf(g_pending_session_id, sizeof(g_pending_session_id), "%s",
                 "onyx-wayland");
        json_extract_session_id(json, length, g_pending_session_id,
                                sizeof(g_pending_session_id));
        g_pending_account = client->account;
        g_pending_login = 1;
        (void)send_greetd_json(client->fd, "{\"type\":\"success\"}");
    } else if (strcmp(type, "cancel_session") == 0) {
        reset_greetd_client(client);
        (void)send_greetd_json(client->fd, "{\"type\":\"success\"}");
    } else if (strcmp(type, "power_action") == 0) {
        char action[32] = {0};
        if (!json_extract_string(json, length, "action", action, sizeof(action))) {
            (void)send_greetd_json(client->fd,
                "{\"type\":\"error\",\"error_type\":\"error\","
                "\"description\":\"Missing power action\"}");
        } else if (strcmp(action, "reboot") == 0) {
            (void)send_greetd_json(client->fd, "{\"type\":\"success\"}");
            g_pending_power = POWER_REBOOT;
        } else if (strcmp(action, "poweroff") == 0) {
            (void)send_greetd_json(client->fd, "{\"type\":\"success\"}");
            g_pending_power = POWER_POWEROFF;
        } else if (strcmp(action, "suspend") == 0) {
            (void)send_greetd_json(client->fd, "{\"type\":\"success\"}");
        } else {
            (void)send_greetd_json(client->fd,
                "{\"type\":\"error\",\"error_type\":\"error\","
                "\"description\":\"Unsupported power action\"}");
        }
    } else {
        (void)send_greetd_json(client->fd,
            "{\"type\":\"error\",\"error_type\":\"error\","
            "\"description\":\"Unsupported greetd request\"}");
    }
    explicit_bzero(json, sizeof(json));
}

static int create_greetd_listener(void) {
    ensure_dir("/run", 0755);
    ensure_dir(ONYX_DM_RUN_DIR, 0755);
    (void)unlink(ONYX_DM_GREETD_SOCK);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", ONYX_DM_GREETD_SOCK);
    if (bind(fd, (const struct sockaddr *)&addr, sizeof(addr)) < 0 ||
        listen(fd, 8) < 0) {
        (void)close(fd);
        return -1;
    }
    (void)chmod(ONYX_DM_GREETD_SOCK, 0660);
    return fd;
}

/* System D-Bus server registration (`org.onyx.DisplayManager`, `org.freedesktop.login1`). */
static size_t append_dbus_string_field(unsigned char *fields, size_t offset,
                                       unsigned char code, char sig,
                                       const char *text) {
    offset = align8(offset);
    size_t len = strlen(text);
    fields[offset++] = code;
    fields[offset++] = 1U;
    fields[offset++] = (unsigned char)sig;
    fields[offset++] = 0U;
    write_le32(fields + offset, (uint32_t)len);
    offset += 4U;
    memcpy(fields + offset, text, len + 1U);
    return offset + len + 1U;
}

static size_t append_dbus_uint32_field(unsigned char *fields, size_t offset,
                                       unsigned char code, uint32_t value) {
    offset = align8(offset);
    fields[offset++] = code;
    fields[offset++] = 1U;
    fields[offset++] = 'u';
    fields[offset++] = 0U;
    write_le32(fields + offset, value);
    return offset + 4U;
}

static size_t append_dbus_sig_field(unsigned char *fields, size_t offset,
                                    const char *sig) {
    offset = align8(offset);
    size_t len = strlen(sig);
    fields[offset++] = 8U;
    fields[offset++] = 1U;
    fields[offset++] = 'g';
    fields[offset++] = 0U;
    fields[offset++] = (unsigned char)len;
    memcpy(fields + offset, sig, len + 1U);
    return offset + len + 1U;
}

static int find_header_string(const unsigned char *fields, size_t fields_len,
                              unsigned char wanted, char *out, size_t cap) {
    size_t offset = 0U;
    out[0] = '\0';
    while (offset < fields_len) {
        offset = align8(offset);
        if (offset + 4U > fields_len) break;
        unsigned char code = fields[offset];
        unsigned char sig_len = fields[offset + 1U];
        char vtype = (char)fields[offset + 2U];
        size_t pos = offset + 3U + (size_t)sig_len;
        if (pos > fields_len) break;
        if (vtype == 's' || vtype == 'o') {
            pos = (pos + 3U) & ~((size_t)3U);
            if (pos + 4U > fields_len) break;
            uint32_t slen = read_le32(fields + pos);
            pos += 4U;
            if (pos + slen + 1U > fields_len) break;
            if (code == wanted) {
                size_t copy = slen < cap - 1U ? slen : cap - 1U;
                memcpy(out, fields + pos, copy);
                out[copy] = '\0';
                return 1;
            }
            offset = pos + slen + 1U;
        } else if (vtype == 'g') {
            if (pos + 1U > fields_len) break;
            uint8_t glen = fields[pos];
            pos += 1U;
            if (pos + glen + 1U > fields_len) break;
            if (code == wanted) {
                size_t copy = glen < cap - 1U ? glen : cap - 1U;
                memcpy(out, fields + pos, copy);
                out[copy] = '\0';
                return 1;
            }
            offset = pos + glen + 1U;
        } else if (vtype == 'u') {
            pos = (pos + 3U) & ~((size_t)3U);
            if (pos + 4U > fields_len) break;
            offset = pos + 4U;
        } else {
            break;
        }
    }
    return 0;
}

static int read_dbus_frame_with_fds(int fd, unsigned char *frame, size_t cap,
                                    size_t *len_out, int *fds, size_t *fd_count) {
    *len_out = 0U;
    *fd_count = 0U;
    for (size_t i = 0U; i < AKAOS_DBUS_MAX_UNIX_FDS; ++i) fds[i] = -1;

    struct iovec iov = {frame, 16U};
    unsigned char ctrl[CMSG_SPACE(AKAOS_DBUS_MAX_UNIX_FDS * sizeof(int))];
    memset(ctrl, 0, sizeof(ctrl));
    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1U;
    msg.msg_control = ctrl;
    msg.msg_controllen = sizeof(ctrl);

    ssize_t n = recvmsg(fd, &msg, 0);
    if (n <= 0) return 0;
    for (struct cmsghdr *cm = CMSG_FIRSTHDR(&msg); cm; cm = CMSG_NXTHDR(&msg, cm)) {
        if (cm->cmsg_level == SOL_SOCKET && cm->cmsg_type == SCM_RIGHTS &&
            cm->cmsg_len >= CMSG_LEN(0U)) {
            size_t cnt = (cm->cmsg_len - CMSG_LEN(0U)) / sizeof(int);
            const int *arr = (const int *)CMSG_DATA(cm);
            for (size_t i = 0U; i < cnt; ++i) {
                if (*fd_count < AKAOS_DBUS_MAX_UNIX_FDS) fds[(*fd_count)++] = arr[i];
                else (void)close(arr[i]);
            }
        }
    }
    if ((size_t)n < 16U && !read_exact(fd, frame + (size_t)n, 16U - (size_t)n))
        goto fail;
    int bo = frame[0];
    if (bo != AKAOS_DBUS_BYTE_ORDER_LITTLE_ENDIAN &&
        bo != AKAOS_DBUS_BYTE_ORDER_BIG_ENDIAN)
        goto fail;
    uint32_t body_len = (bo == 'B')
        ? (((uint32_t)frame[4] << 24) | ((uint32_t)frame[5] << 16) |
           ((uint32_t)frame[6] << 8) | (uint32_t)frame[7])
        : read_le32(frame + 4);
    uint32_t hdr_len = (bo == 'B')
        ? (((uint32_t)frame[12] << 24) | ((uint32_t)frame[13] << 16) |
           ((uint32_t)frame[14] << 8) | (uint32_t)frame[15])
        : read_le32(frame + 12);
    size_t tail = align8(hdr_len) + body_len;
    if (hdr_len > cap - 16U || tail > cap - 16U) goto fail;
    if (!read_exact(fd, frame + 16U, tail)) goto fail;
    *len_out = 16U + tail;
    if (akaos_dbus_message_normalize_little_endian(frame, *len_out) != 0)
        goto fail;
    return 1;
fail:
    for (size_t i = 0U; i < *fd_count; ++i) {
        if (fds[i] >= 0) (void)close(fds[i]);
        fds[i] = -1;
    }
    *fd_count = 0U;
    return 0;
}

static int send_dbus_reply_raw(int fd, uint32_t reply_serial,
                               const char *dest, const char *sig,
                               const unsigned char *body, size_t body_len,
                               const int *fds, size_t fd_count) {
    unsigned char frame[ONYX_DM_DBUS_MAX_FRAME];
    memset(frame, 0, sizeof(frame));
    frame[0] = 'l';
    frame[1] = 2U; /* METHOD_RETURN */
    frame[3] = 1U;
    size_t flen = append_dbus_uint32_field(frame + 16U, 0U, 5U, reply_serial);
    if (dest && dest[0])
        flen = append_dbus_string_field(frame + 16U, flen, 6U, 's', dest);
    if (fd_count > 0U)
        flen = append_dbus_uint32_field(frame + 16U, flen, 9U, (uint32_t)fd_count);
    if (sig && sig[0])
        flen = append_dbus_sig_field(frame + 16U, flen, sig);
    size_t padded = align8(flen);
    if (padded > sizeof(frame) - 16U ||
        body_len > sizeof(frame) - 16U - padded)
        return 0;
    if (body_len > 0U) memcpy(frame + 16U + padded, body, body_len);
    write_le32(frame + 4U, (uint32_t)body_len);
    write_le32(frame + 8U, g_dbus_serial++);
    write_le32(frame + 12U, (uint32_t)flen);
    size_t total = 16U + padded + body_len;
    if (fd_count == 0U) return write_all(fd, frame, total);

    struct iovec iov = {frame, total};
    unsigned char ctrl[CMSG_SPACE(AKAOS_DBUS_MAX_UNIX_FDS * sizeof(int))];
    memset(ctrl, 0, sizeof(ctrl));
    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1U;
    msg.msg_control = ctrl;
    msg.msg_controllen = CMSG_SPACE(fd_count * sizeof(int));
    struct cmsghdr *cm = CMSG_FIRSTHDR(&msg);
    cm->cmsg_level = SOL_SOCKET;
    cm->cmsg_type = SCM_RIGHTS;
    cm->cmsg_len = CMSG_LEN(fd_count * sizeof(int));
    memcpy(CMSG_DATA(cm), fds, fd_count * sizeof(int));
    ssize_t sent = sendmsg(fd, &msg, 0);
    if (sent <= 0) return 0;
    return (size_t)sent == total ||
           write_all(fd, frame + (size_t)sent, total - (size_t)sent);
}

static int send_dbus_error_raw(int fd, uint32_t reply_serial,
                               const char *dest, const char *err_name,
                               const char *msg_text) {
    unsigned char frame[1024];
    memset(frame, 0, sizeof(frame));
    frame[0] = 'l';
    frame[1] = 3U; /* ERROR */
    frame[3] = 1U;
    size_t flen = append_dbus_uint32_field(frame + 16U, 0U, 5U, reply_serial);
    if (dest && dest[0])
        flen = append_dbus_string_field(frame + 16U, flen, 6U, 's', dest);
    flen = append_dbus_string_field(frame + 16U, flen, 4U, 's', err_name);
    flen = append_dbus_sig_field(frame + 16U, flen, "s");
    size_t padded = align8(flen);
    size_t mlen = strlen(msg_text);
    if (padded + 5U + mlen > sizeof(frame) - 16U) return 0;
    unsigned char *body = frame + 16U + padded;
    write_le32(body, (uint32_t)mlen);
    memcpy(body + 4U, msg_text, mlen + 1U);
    write_le32(frame + 4U, (uint32_t)(mlen + 5U));
    write_le32(frame + 8U, g_dbus_serial++);
    write_le32(frame + 12U, (uint32_t)flen);
    return write_all(fd, frame, 16U + padded + mlen + 5U);
}

static int dbus_sync_bus_call(int fd, const char *member, const char *sig,
                              const unsigned char *body, size_t body_len) {
    unsigned char frame[1024];
    memset(frame, 0, sizeof(frame));
    uint32_t serial = g_dbus_serial++;
    frame[0] = 'l';
    frame[1] = 1U;
    frame[3] = 1U;
    size_t flen = append_dbus_string_field(frame + 16U, 0U, 1U, 'o', "/org/freedesktop/DBus");
    flen = append_dbus_string_field(frame + 16U, flen, 2U, 's', "org.freedesktop.DBus");
    flen = append_dbus_string_field(frame + 16U, flen, 3U, 's', member);
    flen = append_dbus_string_field(frame + 16U, flen, 6U, 's', "org.freedesktop.DBus");
    if (sig && sig[0])
        flen = append_dbus_sig_field(frame + 16U, flen, sig);
    size_t padded = align8(flen);
    if (padded + body_len > sizeof(frame) - 16U) return 0;
    if (body_len > 0U) memcpy(frame + 16U + padded, body, body_len);
    write_le32(frame + 4U, (uint32_t)body_len);
    write_le32(frame + 8U, serial);
    write_le32(frame + 12U, (uint32_t)flen);
    if (!write_all(fd, frame, 16U + padded + body_len)) return 0;

    unsigned char rx[ONYX_DM_DBUS_MAX_FRAME];
    int fds[AKAOS_DBUS_MAX_UNIX_FDS];
    size_t fd_count = 0U;
    for (int iter = 0; iter < 16; ++iter) {
        size_t rx_len = 0U;
        if (!read_dbus_frame_with_fds(fd, rx, sizeof(rx), &rx_len, fds, &fd_count))
            return 0;
        for (size_t i = 0U; i < fd_count; ++i)
            if (fds[i] >= 0) (void)close(fds[i]);
        if (rx[1] == 2U || rx[1] == 3U) {
            return rx[1] == 2U;
        }
    }
    return 0;
}

static void sysbus_try_connect(void) {
    if (g_sysbus_fd >= 0) return;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return;
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", AKAOS_DBUS_SYSTEM_ENDPOINT);
    if (connect(fd, (const struct sockaddr *)&addr, sizeof(addr)) < 0) {
        (void)close(fd);
        return;
    }

    char uid_text[16];
    snprintf(uid_text, sizeof(uid_text), "%u", (unsigned)geteuid());
    static const char hex[] = "0123456789abcdef";
    char auth_buf[64];
    unsigned char nul = 0U;
    size_t used = 0U;
    memcpy(auth_buf, "AUTH EXTERNAL ", 14U);
    used = 14U;
    for (size_t i = 0U; uid_text[i] && used + 4U < sizeof(auth_buf); ++i) {
        unsigned char b = (unsigned char)uid_text[i];
        auth_buf[used++] = hex[b >> 4];
        auth_buf[used++] = hex[b & 15U];
    }
    auth_buf[used++] = '\r';
    auth_buf[used++] = '\n';

    char reply[128];
    if (!write_all(fd, &nul, 1U) || !write_all(fd, auth_buf, used) ||
        !read_line_crlf(fd, reply, sizeof(reply)) || strncmp(reply, "OK ", 3U) != 0) {
        (void)close(fd);
        return;
    }
    if (write_all(fd, "NEGOTIATE_UNIX_FD\r\n", 19U)) {
        (void)read_line_crlf(fd, reply, sizeof(reply));
    }
    if (!write_all(fd, "BEGIN\r\n", 7U)) {
        (void)close(fd);
        return;
    }

    if (!dbus_sync_bus_call(fd, "Hello", NULL, NULL, 0U)) {
        (void)close(fd);
        return;
    }
    static const char *const names[] = {
        "org.onyx.DisplayManager",
        "org.freedesktop.login1",
    };
    for (size_t i = 0U; i < sizeof(names) / sizeof(names[0]); ++i) {
        unsigned char req[80];
        size_t nlen = strlen(names[i]);
        write_le32(req, (uint32_t)nlen);
        memcpy(req + 4U, names[i], nlen + 1U);
        if (!dbus_sync_bus_call(fd, "RequestName", "s", req, nlen + 5U)) {
            (void)close(fd);
            return;
        }
    }
    g_sysbus_fd = fd;
}

static void handle_sysbus_traffic(void) {
    if (g_sysbus_fd < 0) return;
    unsigned char frame[ONYX_DM_DBUS_MAX_FRAME];
    size_t frame_len = 0U;
    int fds[AKAOS_DBUS_MAX_UNIX_FDS];
    size_t fd_count = 0U;
    if (!read_dbus_frame_with_fds(g_sysbus_fd, frame, sizeof(frame), &frame_len,
                                  fds, &fd_count)) {
        (void)close(g_sysbus_fd);
        g_sysbus_fd = -1;
        return;
    }
    for (size_t i = 0U; i < fd_count; ++i) {
        if (fds[i] >= 0) (void)close(fds[i]);
    }
    if (frame[1] != 1U) return; /* Ignore signals/returns */

    uint32_t serial = read_le32(frame + 8U);
    uint32_t flen = read_le32(frame + 12U);
    char member[64] = {0};
    char iface[96] = {0};
    char path[96] = {0};
    char sender[64] = {0};
    char sig[32] = {0};
    (void)find_header_string(frame + 16U, flen, 1U, path, sizeof(path));
    (void)find_header_string(frame + 16U, flen, 2U, iface, sizeof(iface));
    (void)find_header_string(frame + 16U, flen, 3U, member, sizeof(member));
    (void)find_header_string(frame + 16U, flen, 7U, sender, sizeof(sender));
    (void)find_header_string(frame + 16U, flen, 8U, sig, sizeof(sig));
    (void)sig;

    if (strcmp(iface, "org.freedesktop.DBus.Peer") == 0) {
        if (strcmp(member, "Ping") == 0) {
            (void)send_dbus_reply_raw(g_sysbus_fd, serial, sender, NULL, NULL, 0U, NULL, 0U);
            return;
        }
    } else if (strcmp(iface, "org.freedesktop.DBus.Introspectable") == 0 &&
               strcmp(member, "Introspect") == 0) {
        static const char xml[] = "<node/>";
        unsigned char body[32];
        size_t xlen = sizeof(xml) - 1U;
        write_le32(body, (uint32_t)xlen);
        memcpy(body + 4U, xml, xlen + 1U);
        (void)send_dbus_reply_raw(g_sysbus_fd, serial, sender, "s", body, xlen + 5U, NULL, 0U);
        return;
    } else if (strcmp(iface, "org.freedesktop.DBus.Properties") == 0) {
        if (strcmp(member, "GetAll") == 0) {
            unsigned char body[4] = {0, 0, 0, 0};
            (void)send_dbus_reply_raw(g_sysbus_fd, serial, sender, "a{sv}", body, 4U, NULL, 0U);
            return;
        }
        if (strcmp(member, "Get") == 0) {
            /* Return empty string variant as conservative default property. */
            unsigned char body[16];
            body[0] = 1U;
            body[1] = 's';
            body[2] = '\0';
            body[3] = 0U;
            write_le32(body + 4U, 0U);
            body[8] = '\0';
            (void)send_dbus_reply_raw(g_sysbus_fd, serial, sender, "v", body, 9U, NULL, 0U);
            return;
        }
    } else if (strcmp(iface, "org.onyx.DisplayManager") == 0) {
        if (strcmp(member, "SwitchToGreeter") == 0 ||
            strcmp(member, "SetLanguage") == 0 ||
            strcmp(member, "SetBackgroundPicture") == 0 ||
            strcmp(member, "SetBackgroundColor") == 0) {
            (void)send_dbus_reply_raw(g_sysbus_fd, serial, sender, NULL, NULL, 0U, NULL, 0U);
            return;
        }
    } else if (strcmp(iface, "org.freedesktop.login1.Manager") == 0) {
        if (strcmp(member, "CanReboot") == 0 ||
            strcmp(member, "CanPowerOff") == 0 ||
            strcmp(member, "CanSuspend") == 0) {
            unsigned char body[16];
            write_le32(body, 3U);
            memcpy(body + 4U, "yes", 4U);
            (void)send_dbus_reply_raw(g_sysbus_fd, serial, sender, "s", body, 8U, NULL, 0U);
            return;
        }
        if (strcmp(member, "Reboot") == 0) {
            (void)send_dbus_reply_raw(g_sysbus_fd, serial, sender, NULL, NULL, 0U, NULL, 0U);
            g_pending_power = POWER_REBOOT;
            return;
        }
        if (strcmp(member, "PowerOff") == 0) {
            (void)send_dbus_reply_raw(g_sysbus_fd, serial, sender, NULL, NULL, 0U, NULL, 0U);
            g_pending_power = POWER_POWEROFF;
            return;
        }
        if (strcmp(member, "Suspend") == 0) {
            (void)send_dbus_reply_raw(g_sysbus_fd, serial, sender, NULL, NULL, 0U, NULL, 0U);
            return;
        }
        if (strcmp(member, "GetSessionByPID") == 0) {
            unsigned char body[64];
            size_t plen = strlen(ONYX_DM_SESSION_PATH);
            write_le32(body, (uint32_t)plen);
            memcpy(body + 4U, ONYX_DM_SESSION_PATH, plen + 1U);
            (void)send_dbus_reply_raw(g_sysbus_fd, serial, sender, "o", body, plen + 5U, NULL, 0U);
            return;
        }
        if (strcmp(member, "Inhibit") == 0) {
            if (g_inhibit_null_fd < 0)
                g_inhibit_null_fd = open("/dev/null", O_RDONLY);
            if (g_inhibit_null_fd >= 0) {
                unsigned char body[4] = {0, 0, 0, 0};
                (void)send_dbus_reply_raw(g_sysbus_fd, serial, sender, "h", body, 4U,
                                          &g_inhibit_null_fd, 1U);
                return;
            }
        }
    } else if (strcmp(iface, "org.freedesktop.login1.Session") == 0) {
        if (strcmp(member, "SetIdleHint") == 0 ||
            strcmp(member, "SetLockedHint") == 0) {
            (void)send_dbus_reply_raw(g_sysbus_fd, serial, sender, NULL, NULL, 0U, NULL, 0U);
            return;
        }
    }
    (void)send_dbus_error_raw(g_sysbus_fd, serial, sender,
                              "org.freedesktop.DBus.Error.UnknownMethod",
                              "Unsupported D-Bus method");
}

static pid_t spawn_greeter(int *ready_read_fd) {
    *ready_read_fd = -1;
    ensure_dir(ONYX_DM_RUN_DIR, 0755);
    ensure_dir("/var", 0755);
    ensure_dir("/var/lib", 0755);
    ensure_dir(ONYX_DM_STATE_DIR, 0755);
    ensure_dir(ONYX_DM_BG_DIR, 0755);

    int pipe_fds[2] = {-1, -1};
    if (pipe(pipe_fds) != 0) return -1;

    pid_t pid = fork();
    if (pid < 0) {
        (void)close(pipe_fds[0]);
        (void)close(pipe_fds[1]);
        return -1;
    }
    if (pid == 0) {
        (void)close(pipe_fds[0]);
        int devnull = open("/dev/null", O_RDONLY);
        if (devnull >= 0) {
            (void)dup2(devnull, STDIN_FILENO);
            if (devnull > STDERR_FILENO) (void)close(devnull);
        }
        char fd_arg[16];
        snprintf(fd_arg, sizeof(fd_arg), "%d", pipe_fds[1]);
        (void)setenv("HOME", ONYX_DM_STATE_DIR, 1);
        (void)setenv("USER", "root", 1);
        (void)setenv("LOGNAME", "root", 1);
        (void)setenv("PATH", "/usr/local/bin:/usr/bin:/bin", 1);
        (void)setenv("XDG_RUNTIME_DIR", ONYX_DM_RUN_DIR, 1);
        (void)setenv("XDG_DATA_DIRS", "/usr/local/share:/usr/share", 1);
        (void)setenv("XDG_CONFIG_DIRS", "/etc/xdg:/usr/local/etc/xdg", 1);
        (void)setenv("DBUS_SYSTEM_BUS_ADDRESS",
                     "unix:path=/run/dbus/system_bus_socket", 1);
        (void)unsetenv("DBUS_SESSION_BUS_ADDRESS");
        (void)unsetenv("DISPLAY");
        (void)unsetenv("XAUTHORITY");
        (void)unsetenv("WAYLAND_DISPLAY");
        (void)setenv("GREETD_SOCK", ONYX_DM_GREETD_SOCK, 1);
        (void)setenv("QT_QPA_PLATFORMTHEME", "onyx", 1);
        (void)setenv("QT_PLUGIN_PATH", "/usr/local/plugins", 1);
        (void)setenv("GSETTINGS_BACKEND", "keyfile", 1);
        char *argv[] = {
            (char *)ONYX_DM_COMPOSITOR_BIN,
            (char *)"--login",
            (char *)"--ready-fd",
            fd_arg,
            NULL,
        };
        execv(ONYX_DM_COMPOSITOR_BIN, argv);
        _exit(127);
    }

    (void)close(pipe_fds[1]);
    *ready_read_fd = pipe_fds[0];
    return pid;
}

static int run_greeter_phase(void) {
    g_pending_login = 0;
    g_pending_power = POWER_NONE;
    transfer_seat_devices(0, 0);

    int listen_fd = create_greetd_listener();
    if (listen_fd < 0) return -1;

    int ready_fd = -1;
    pid_t greeter_pid = spawn_greeter(&ready_fd);
    if (greeter_pid < 0) {
        (void)close(listen_fd);
        return -1;
    }

    struct greetd_client clients[ONYX_DM_MAX_CLIENTS];
    for (size_t i = 0U; i < ONYX_DM_MAX_CLIENTS; ++i) {
        clients[i].fd = -1;
        reset_greetd_client(&clients[i]);
    }

    int greeter_failed = 0;
    int ready_logged = 0;
    while (!g_pending_login && g_pending_power == POWER_NONE) {
        sysbus_try_connect();

        int status = 0;
        pid_t exited = waitpid(greeter_pid, &status, WNOHANG);
        if (exited == greeter_pid) {
            greeter_failed = 1;
            greeter_pid = -1;
            break;
        }

        struct pollfd pfds[3U + ONYX_DM_MAX_CLIENTS];
        nfds_t nfds = 0U;
        int idx_listen = -1, idx_ready = -1, idx_sysbus = -1;
        int idx_client[ONYX_DM_MAX_CLIENTS];
        for (size_t i = 0U; i < ONYX_DM_MAX_CLIENTS; ++i) idx_client[i] = -1;

        idx_listen = (int)nfds;
        pfds[nfds].fd = listen_fd;
        pfds[nfds].events = POLLIN;
        pfds[nfds++].revents = 0;

        if (ready_fd >= 0) {
            idx_ready = (int)nfds;
            pfds[nfds].fd = ready_fd;
            pfds[nfds].events = POLLIN;
            pfds[nfds++].revents = 0;
        }
        if (g_sysbus_fd >= 0) {
            idx_sysbus = (int)nfds;
            pfds[nfds].fd = g_sysbus_fd;
            pfds[nfds].events = POLLIN;
            pfds[nfds++].revents = 0;
        }
        for (size_t i = 0U; i < ONYX_DM_MAX_CLIENTS; ++i) {
            if (clients[i].fd >= 0) {
                idx_client[i] = (int)nfds;
                pfds[nfds].fd = clients[i].fd;
                pfds[nfds].events = POLLIN;
                pfds[nfds++].revents = 0;
            }
        }

        int ready = poll(pfds, nfds, 200);
        if (ready < 0) {
            if (errno == EINTR) continue;
            break;
        }

        if (idx_ready >= 0 && (pfds[idx_ready].revents & (POLLIN | POLLHUP | POLLERR))) {
            char ch = 0;
            ssize_t r = read(ready_fd, &ch, 1U);
            if (!ready_logged && r > 0) {
                ready_logged = 1;
                puts("onyx-dm: graphical login ready");
                fflush(stdout);
            }
            (void)close(ready_fd);
            ready_fd = -1;
        }
        if (idx_sysbus >= 0 && (pfds[idx_sysbus].revents & (POLLIN | POLLHUP | POLLERR))) {
            handle_sysbus_traffic();
        }
        if (idx_listen >= 0 && (pfds[idx_listen].revents & POLLIN)) {
            int accepted = accept(listen_fd, NULL, NULL);
            if (accepted >= 0) {
                int placed = 0;
                for (size_t i = 0U; i < ONYX_DM_MAX_CLIENTS; ++i) {
                    if (clients[i].fd < 0) {
                        reset_greetd_client(&clients[i]);
                        clients[i].fd = accepted;
                        placed = 1;
                        break;
                    }
                }
                if (!placed) (void)close(accepted);
            }
        }
        for (size_t i = 0U; i < ONYX_DM_MAX_CLIENTS; ++i) {
            int slot = idx_client[i];
            if (slot >= 0 && clients[i].fd >= 0 &&
                (pfds[slot].revents & (POLLIN | POLLHUP | POLLERR))) {
                handle_greetd_message(&clients[i]);
            }
        }
    }

    if (g_pending_login && greeter_pid > 0) {
        for (size_t i = 0U; i < ONYX_DM_MAX_CLIENTS; ++i) {
            if (clients[i].fd >= 0)
                (void)shutdown(clients[i].fd, SHUT_WR);
        }
        /* Give the greeter a brief window to read start_session {"type":"success"}
         * so it closes cleanly instead of flashing an auth error during teardown. */
        int status = 0;
        for (int i = 0; i < 6; ++i) {
            pid_t done = waitpid(greeter_pid, &status, WNOHANG);
            if (done == greeter_pid || done < 0) {
                greeter_pid = -1;
                break;
            }
            (void)usleep(50000);
        }
    }
    for (size_t i = 0U; i < ONYX_DM_MAX_CLIENTS; ++i)
        close_greetd_client(&clients[i]);
    if (ready_fd >= 0) (void)close(ready_fd);
    (void)close(listen_fd);
    (void)unlink(ONYX_DM_GREETD_SOCK);
    if (greeter_pid > 0) terminate_child(greeter_pid);
    clear_framebuffer();
    return greeter_failed ? 1 : 0;
}

static int wait_for_unix_socket(const char *path, int timeout_ms) {
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", path);
    for (int elapsed = 0; elapsed < timeout_ms; elapsed += 25) {
        int probe = socket(AF_UNIX, SOCK_STREAM, 0);
        if (probe >= 0) {
            int ok = connect(probe, (const struct sockaddr *)&addr, sizeof(addr)) == 0;
            (void)close(probe);
            if (ok) return 1;
        }
        (void)usleep(25000);
    }
    return 0;
}

static pid_t spawn_user_dbus(const struct akaos_account *acct,
                             const char *runtime_dir,
                             const char *bus_path) {
    char bus_addr[96];
    char addr_arg[112];
    snprintf(bus_addr, sizeof(bus_addr), "unix:path=%s", bus_path);
    snprintf(addr_arg, sizeof(addr_arg), "--address=%s", bus_addr);

    pid_t pid = fork();
    if (pid < 0) return -1;
    if (pid == 0) {
        int devnull = open("/dev/null", O_RDONLY);
        if (devnull >= 0) {
            (void)dup2(devnull, STDIN_FILENO);
            if (devnull > STDERR_FILENO) (void)close(devnull);
        }
        if (setgid(acct->gid) != 0 || setuid(acct->uid) != 0) _exit(126);
        (void)setenv("HOME", acct->home[0] ? acct->home : "/tmp", 1);
        (void)setenv("USER", acct->name, 1);
        (void)setenv("LOGNAME", acct->name, 1);
        (void)setenv("XDG_RUNTIME_DIR", runtime_dir, 1);
        (void)setenv("DBUS_SESSION_BUS_ADDRESS", bus_addr, 1);
        (void)setenv("PATH", "/usr/local/bin:/usr/bin:/bin", 1);
        char *argv[] = {
            (char *)ONYX_DM_DBUS_BIN,
            (char *)"--session",
            addr_arg,
            NULL,
        };
        execv(ONYX_DM_DBUS_BIN, argv);
        _exit(127);
    }
    int bus_ready = wait_for_unix_socket(bus_path, 2000);
    if (!bus_ready)
        fprintf(stderr, "onyx-dm: timed out waiting for user D-Bus at %s\n", bus_path);
    return pid;
}

static void run_user_session(const struct akaos_account *acct) {
    char runtime_dir[64];
    char bus_path[80];
    char bus_addr[96];
    snprintf(runtime_dir, sizeof(runtime_dir), "/run/user/%u", (unsigned)acct->uid);
    snprintf(bus_path, sizeof(bus_path), "%s/bus", runtime_dir);
    snprintf(bus_addr, sizeof(bus_addr), "unix:path=%s", bus_path);

    ensure_dir("/run", 0755);
    ensure_dir("/run/user", 0755);
    ensure_dir_owned(runtime_dir, 0700, acct->uid, acct->gid);
    if (acct->home[0] == '/') {
        ensure_dir_owned(acct->home, acct->uid == 0 ? 0700 : 0755,
                         acct->uid, acct->gid);
    }
    save_dm_state(acct->name, g_pending_session_id);
    transfer_seat_devices(acct->uid, acct->gid);

    pid_t user_dbus_pid = -1;
    if (acct->uid != 0 && access(ONYX_DM_DBUS_BIN, X_OK) == 0) {
        (void)unlink(bus_path);
        user_dbus_pid = spawn_user_dbus(acct, runtime_dir, bus_path);
    }

    pid_t session_pid = fork();
    if (session_pid == 0) {
        (void)setsid();
        int devnull = open("/dev/null", O_RDONLY);
        if (devnull >= 0) {
            (void)dup2(devnull, STDIN_FILENO);
            if (devnull > STDERR_FILENO) (void)close(devnull);
        }
        if (setgid(acct->gid) != 0 || setuid(acct->uid) != 0) _exit(126);
        const char *home = acct->home[0] ? acct->home : (acct->uid == 0 ? "/root" : "/tmp");
        if (chdir(home) != 0) (void)chdir("/");

        (void)setenv("HOME", home, 1);
        (void)setenv("USER", acct->name, 1);
        (void)setenv("LOGNAME", acct->name, 1);
        (void)setenv("SHELL", acct->shell[0] ? acct->shell : "/bin/akash", 1);
        (void)setenv("PATH", "/usr/local/bin:/usr/bin:/bin", 1);
        (void)setenv("XDG_RUNTIME_DIR", runtime_dir, 1);
        (void)setenv("DBUS_SYSTEM_BUS_ADDRESS",
                     "unix:path=/run/dbus/system_bus_socket", 1);
        (void)setenv("DBUS_SESSION_BUS_ADDRESS", bus_addr, 1);
        (void)setenv("XDG_DATA_DIRS", "/usr/local/share:/usr/share", 1);
        (void)setenv("XDG_CONFIG_DIRS", "/etc/xdg:/usr/local/etc/xdg", 1);
        (void)setenv("XDG_CURRENT_DESKTOP", "Onyx", 1);
        (void)setenv("XDG_SESSION_DESKTOP", "onyx", 1);
        (void)setenv("QT_QPA_PLATFORM", "wayland", 1);
        (void)setenv("QT_QPA_PLATFORMTHEME", "onyx", 1);
        (void)setenv("QT_PLUGIN_PATH", "/usr/local/plugins", 1);
        (void)setenv("GSETTINGS_BACKEND", "keyfile", 1);
        (void)unsetenv("GREETD_SOCK");
        (void)unsetenv("DISPLAY");
        (void)unsetenv("XAUTHORITY");
        (void)unsetenv("WAYLAND_DISPLAY");

        char *argv[] = {(char *)ONYX_DM_SESSION_BIN, NULL};
        execv(ONYX_DM_SESSION_BIN, argv);
        _exit(127);
    }

    if (session_pid > 0) {
        trigger_startup_chime();
        printf("onyx-dm: session started for %s (uid=%u)\n",
               acct->name, (unsigned)acct->uid);
        fflush(stdout);
        while (g_pending_power == POWER_NONE) {
            sysbus_try_connect();
            int status = 0;
            pid_t exited = waitpid(session_pid, &status, WNOHANG);
            if (exited == session_pid || exited < 0) break;
            if (g_sysbus_fd >= 0) {
                struct pollfd pfd = {g_sysbus_fd, POLLIN, 0};
                if (poll(&pfd, 1, 100) > 0 &&
                    (pfd.revents & (POLLIN | POLLHUP | POLLERR))) {
                    handle_sysbus_traffic();
                }
            } else {
                (void)usleep(100000);
            }
        }
        if (g_pending_power != POWER_NONE) terminate_child(session_pid);
    }

    if (user_dbus_pid > 0) {
        terminate_child(user_dbus_pid);
        (void)unlink(bus_path);
        char addr_file[96];
        snprintf(addr_file, sizeof(addr_file), "%s.address", bus_path);
        (void)unlink(addr_file);
    }
    transfer_seat_devices(0, 0);
    clear_framebuffer();
    printf("onyx-dm: session ended for %s\n", acct->name);
    fflush(stdout);
}

int main(int argc, char **argv) {
    if (argc == 2 && (strcmp(argv[1], "--help") == 0 || strcmp(argv[1], "-h") == 0)) {
        puts("Usage: onyx-dm\nNative akaOS graphical display manager for Onyx.");
        return 0;
    }
    if (argc == 2 && strcmp(argv[1], "--version") == 0) {
        puts("onyx-dm (akaOS native display manager)");
        return 0;
    }
    if (argc != 1) {
        fprintf(stderr, "onyx-dm: unexpected argument '%s'\n", argv[1]);
        return 2;
    }
    if (access(ONYX_DM_COMPOSITOR_BIN, X_OK) != 0) {
        fprintf(stderr, "onyx-dm: missing %s\n", ONYX_DM_COMPOSITOR_BIN);
        return 1;
    }

    int failures = 0;
    for (;;) {
        int rc = run_greeter_phase();
        if (g_pending_power != POWER_NONE) {
            perform_power_action(g_pending_power);
            return 0;
        }
        if (g_pending_login) {
            failures = 0;
            struct akaos_account acct = g_pending_account;
            explicit_bzero(&g_pending_account, sizeof(g_pending_account));
            run_user_session(&acct);
            explicit_bzero(&acct, sizeof(acct));
            if (g_pending_power != POWER_NONE) {
                perform_power_action(g_pending_power);
                return 0;
            }
            continue;
        }
        if (rc != 0) {
            if (++failures >= 3) {
                fprintf(stderr, "onyx-dm: greeter exited repeatedly, aborting\n");
                return 1;
            }
            (void)usleep(200000);
        }
    }
}
