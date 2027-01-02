/*
 * libaka_audio — lightweight C client library for aka-audiod
 */
#ifndef AKAOS_AKA_AUDIO_H
#define AKAOS_AKA_AUDIO_H

#include <akaos/audio.h>
#include <akaos/audio_ipc.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct aka_audio_client aka_audio_client_t;

typedef void (*aka_audio_event_cb)(const struct aka_audio_ipc_state *state,
                                   void *userdata);

aka_audio_client_t *aka_audio_connect(const char *socket_path);
void aka_audio_disconnect(aka_audio_client_t *client);
int aka_audio_fd(const aka_audio_client_t *client);
int aka_audio_is_connected(const aka_audio_client_t *client);

int aka_audio_subscribe(aka_audio_client_t *client,
                        aka_audio_event_cb cb, void *userdata);
/* Process pending event notifications without blocking (0=ok, -1=disconnected). */
int aka_audio_dispatch(aka_audio_client_t *client);

int aka_audio_get_state(aka_audio_client_t *client,
                        struct aka_audio_ipc_state *out_state);
int aka_audio_list_devices(aka_audio_client_t *client,
                           struct akaos_audio_device_list *out_list);

int aka_audio_set_volume(aka_audio_client_t *client, uint32_t percent);
int aka_audio_set_mute(aka_audio_client_t *client, int muted);
int aka_audio_set_capture_mute(aka_audio_client_t *client, int muted);
int aka_audio_set_active_device(aka_audio_client_t *client, uint32_t id);
int aka_audio_set_chime_enabled(aka_audio_client_t *client, int enabled);
int aka_audio_play_chime(aka_audio_client_t *client);
int aka_audio_play_test_sound(aka_audio_client_t *client);

int aka_audio_stream_open(aka_audio_client_t *client, uint32_t rate,
                          uint16_t channels, uint16_t bits,
                          uint32_t volume, uint32_t flags,
                          const char *app_name, uint32_t *out_stream_id);
int aka_audio_stream_write(aka_audio_client_t *client, uint32_t stream_id,
                           const void *pcm, size_t bytes);
int aka_audio_stream_set_volume(aka_audio_client_t *client, uint32_t stream_id,
                                uint32_t percent);
int aka_audio_stream_set_mute(aka_audio_client_t *client, uint32_t stream_id,
                              int muted);
int aka_audio_stream_drain(aka_audio_client_t *client, uint32_t stream_id);
int aka_audio_stream_close(aka_audio_client_t *client, uint32_t stream_id);

#ifdef __cplusplus
}
#endif

#endif /* AKAOS_AKA_AUDIO_H */
