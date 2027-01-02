/*
 * akaplay — hardened RIFF/WAVE PCM player via aka-audiod (or --direct kernel HAL)
 */
#include <akaos/aka_audio.h>
#include <akaos/audio.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define MAX_WAV_DATA_BYTES (64U * 1024U * 1024U)

static uint16_t rd_le16(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static uint32_t rd_le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

int main(int argc, char **argv) {
    int direct = 0;
    const char *path = NULL;
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--direct") == 0) direct = 1;
        else if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
            puts("Usage: akaplay [--direct] <file.wav>");
            return 0;
        } else if (!path) {
            path = argv[i];
        } else {
            fprintf(stderr, "akaplay: unexpected argument: %s\n", argv[i]);
            return 2;
        }
    }
    if (!path) {
        fprintf(stderr, "Usage: akaplay [--direct] <file.wav>\n");
        return 2;
    }

    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        fprintf(stderr, "akaplay: cannot open '%s'\n", path);
        return 1;
    }

    uint8_t riff[12];
    if (read(fd, riff, sizeof(riff)) != (ssize_t)sizeof(riff) ||
        memcmp(riff, "RIFF", 4) != 0 ||
        memcmp(riff + 8, "WAVE", 4) != 0) {
        fprintf(stderr, "akaplay: invalid RIFF/WAVE header\n");
        close(fd);
        return 1;
    }

    int have_fmt = 0, have_data = 0;
    uint16_t audio_fmt = 0, channels = 0, bits = 0;
    uint32_t rate = 0, data_size = 0;

    for (int chunks = 0; chunks < 32; ++chunks) {
        uint8_t ch[8];
        if (read(fd, ch, sizeof(ch)) != (ssize_t)sizeof(ch)) break;
        uint32_t csize = rd_le32(ch + 4);
        if (csize > MAX_WAV_DATA_BYTES) {
            fprintf(stderr, "akaplay: chunk too large (%u bytes)\n", csize);
            close(fd);
            return 1;
        }
        if (memcmp(ch, "fmt ", 4) == 0) {
            if (csize < 16U || csize > 4096U) {
                fprintf(stderr, "akaplay: invalid fmt chunk size\n");
                close(fd);
                return 1;
            }
            uint8_t fmtbuf[40];
            uint32_t to_read = csize < sizeof(fmtbuf) ? csize : (uint32_t)sizeof(fmtbuf);
            if (read(fd, fmtbuf, to_read) != (ssize_t)to_read) {
                fprintf(stderr, "akaplay: truncated fmt chunk\n");
                close(fd);
                return 1;
            }
            if (csize > to_read) lseek(fd, (off_t)(csize - to_read + (csize & 1U)), SEEK_CUR);
            else if (csize & 1U) lseek(fd, 1, SEEK_CUR);
            audio_fmt = rd_le16(fmtbuf);
            channels = rd_le16(fmtbuf + 2);
            rate = rd_le32(fmtbuf + 4);
            bits = rd_le16(fmtbuf + 14);
            have_fmt = 1;
        } else if (memcmp(ch, "data", 4) == 0) {
            data_size = csize;
            have_data = 1;
            break;
        } else {
            off_t skip = (off_t)csize + (off_t)(csize & 1U);
            if (lseek(fd, skip, SEEK_CUR) < 0) break;
        }
    }

    if (!have_fmt || !have_data || audio_fmt != 1U ||
        bits != 16U || (channels != 1U && channels != 2U) ||
        rate < 8000U || rate > 96000U) {
        fprintf(stderr, "akaplay: unsupported or malformed PCM WAV format\n");
        close(fd);
        return 1;
    }

    uint32_t fb = (uint32_t)channels * 2U;
    data_size -= data_size % fb;
    if (data_size == 0) {
        fprintf(stderr, "akaplay: empty audio data\n");
        close(fd);
        return 1;
    }

    uint8_t buf[4096];
    uint32_t remaining = data_size;
    int rc = 0;

    if (direct) {
        int afd = open(SND_DEVICE_AUDIO0, O_WRONLY);
        if (afd < 0) afd = open(SND_DEVICE_AUDIO, O_WRONLY);
        if (afd < 0) {
            fprintf(stderr, "akaplay: cannot open audio device\n");
            close(fd);
            return 1;
        }
        audio_params_t p = {rate, channels, AKAOS_AUDIO_FMT_S16LE};
        if (ioctl(afd, AKAOS_AUDIO_SET_PARAMS, &p) != 0) {
            fprintf(stderr, "akaplay: hardware rejected %uHz %uch S16LE\n", rate, channels);
            close(afd);
            close(fd);
            return 1;
        }
        while (remaining > 0) {
            uint32_t want = remaining < sizeof(buf) ? remaining : (uint32_t)sizeof(buf);
            want -= want % fb;
            if (want == 0) break;
            ssize_t n = read(fd, buf, want);
            if (n <= 0) break;
            uint32_t off = 0;
            uint32_t len = (uint32_t)n;
            len -= len % fb;
            while (off < len) {
                ssize_t w = write(afd, buf + off, len - off);
                if (w < 0) {
                    if (errno == EAGAIN) { usleep(5000); continue; }
                    rc = 1;
                    break;
                }
                off += (uint32_t)w;
            }
            if (rc != 0) break;
            remaining -= len;
        }
        uint32_t z = 0;
        (void)ioctl(afd, AKAOS_AUDIO_DRAIN, &z);
        close(afd);
    } else {
        aka_audio_client_t *c = aka_audio_connect(NULL);
        if (!c) {
            fprintf(stderr, "akaplay: cannot connect to aka-audiod\n");
            close(fd);
            return 1;
        }
        uint32_t sid = 0;
        if (aka_audio_stream_open(c, rate, channels, 16U, 100U, 0, "akaplay", &sid) != 0) {
            fprintf(stderr, "akaplay: failed to open daemon stream\n");
            aka_audio_disconnect(c);
            close(fd);
            return 1;
        }
        while (remaining > 0) {
            uint32_t want = remaining < sizeof(buf) ? remaining : (uint32_t)sizeof(buf);
            want -= want % fb;
            if (want == 0) break;
            ssize_t n = read(fd, buf, want);
            if (n <= 0) break;
            uint32_t len = (uint32_t)n;
            len -= len % fb;
            if (aka_audio_stream_write(c, sid, buf, len) != 0) {
                rc = 1;
                break;
            }
            remaining -= len;
        }
        (void)aka_audio_stream_drain(c, sid);
        (void)aka_audio_stream_close(c, sid);
        aka_audio_disconnect(c);
    }

    close(fd);
    return rc;
}
