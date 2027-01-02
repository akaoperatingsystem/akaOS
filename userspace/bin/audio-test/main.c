/*
 * audio-test — repeatable 440 Hz stereo sine generator & L/R channel sweep
 */
#include <akaos/aka_audio.h>
#include <akaos/audio.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

int main(int argc, char **argv) {
    uint32_t freq = 440U;
    uint32_t duration_ms = 1200U;
    uint32_t rate = 48000U;
    int sweep = 0;
    int direct = 0;
    int amp = 16000;

    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--freq") == 0 && i + 1 < argc) {
            freq = (uint32_t)atoi(argv[++i]);
        } else if (strcmp(argv[i], "--duration") == 0 && i + 1 < argc) {
            duration_ms = (uint32_t)atoi(argv[++i]);
        } else if (strcmp(argv[i], "--rate") == 0 && i + 1 < argc) {
            rate = (uint32_t)atoi(argv[++i]);
        } else if (strcmp(argv[i], "--sweep") == 0) {
            sweep = 1;
        } else if (strcmp(argv[i], "--direct") == 0) {
            direct = 1;
        } else if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            puts("Usage: audio-test [--freq HZ] [--duration MS] [--rate HZ] [--sweep] [--direct]");
            return 0;
        }
    }

    if (freq < 50U || freq > 16000U) freq = 440U;
    if (duration_ms < 50U || duration_ms > 15000U) duration_ms = 1200U;
    if (rate != 48000U && rate != 44100U) rate = 48000U;

    uint32_t total_frames = (rate * duration_ms) / 1000U;
    uint32_t third = total_frames / 3U;
    const uint32_t chunk_frames = 2048U;
    int16_t buf[2048 * 2];

    int afd = -1;
    aka_audio_client_t *c = NULL;
    uint32_t sid = 0;

    if (direct) {
        afd = open(SND_DEVICE_AUDIO0, O_WRONLY);
        if (afd < 0) afd = open(SND_DEVICE_AUDIO, O_WRONLY);
        if (afd < 0) {
            fprintf(stderr, "audio-test: cannot open /dev/audio0\n");
            return 1;
        }
        audio_params_t p = {rate, 2U, AKAOS_AUDIO_FMT_S16LE};
        if (ioctl(afd, AKAOS_AUDIO_SET_PARAMS, &p) != 0) {
            fprintf(stderr, "audio-test: hardware rejected params\n");
            close(afd);
            return 1;
        }
    } else {
        c = aka_audio_connect(NULL);
        if (!c) {
            fprintf(stderr, "audio-test: cannot connect to aka-audiod\n");
            return 1;
        }
        if (aka_audio_stream_open(c, rate, 2U, 16U, 100U, 0, "audio-test", &sid) != 0) {
            fprintf(stderr, "audio-test: stream open failed\n");
            aka_audio_disconnect(c);
            return 1;
        }
    }

    uint32_t frame = 0;
    const double two_pi = 6.28318530717958647692;
    while (frame < total_frames) {
        uint32_t n = total_frames - frame;
        if (n > chunk_frames) n = chunk_frames;
        for (uint32_t i = 0; i < n; ++i) {
            uint32_t f = frame + i;
            double s = sin(two_pi * (double)freq * (double)f / (double)rate);
            int16_t sample = (int16_t)(s * (double)amp);
            int16_t l = sample, r = sample;
            if (sweep) {
                if (f < third) {
                    l = sample;
                    r = 0;
                } else if (f < third * 2U) {
                    l = 0;
                    r = sample;
                }
            }
            buf[i * 2U] = l;
            buf[i * 2U + 1U] = r;
        }
        uint32_t bytes = n * 4U;
        if (direct) {
            uint32_t off = 0;
            while (off < bytes) {
                ssize_t w = write(afd, (const uint8_t *)buf + off, bytes - off);
                if (w < 0) {
                    if (errno == EAGAIN) { usleep(5000); continue; }
                    fprintf(stderr, "audio-test: write failed (%d)\n", errno);
                    close(afd);
                    return 1;
                }
                off += (uint32_t)w;
            }
        } else {
            if (aka_audio_stream_write(c, sid, buf, bytes) != 0) {
                fprintf(stderr, "audio-test: stream write failed\n");
                aka_audio_stream_close(c, sid);
                aka_audio_disconnect(c);
                return 1;
            }
        }
        frame += n;
    }

    if (direct) {
        uint32_t z = 0;
        (void)ioctl(afd, AKAOS_AUDIO_DRAIN, &z);
        close(afd);
    } else {
        (void)aka_audio_stream_drain(c, sid);
        (void)aka_audio_stream_close(c, sid);
        aka_audio_disconnect(c);
    }
    printf("audio-test: played %u ms (%u Hz, %s, %s)\n",
           duration_ms, freq, sweep ? "L/R/both" : "stereo",
           direct ? "direct" : "daemon");
    return 0;
}
