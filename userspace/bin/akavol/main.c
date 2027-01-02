#include <akaos/aka_audio.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void usage(void) {
    puts("Usage: akavol [COMMAND]\n"
         "  (none)            Show current audio state\n"
         "  <0..100>          Set master volume percent\n"
         "  mute | unmute     Mute or unmute master output\n"
         "  toggle            Toggle master mute\n"
         "  list              List discovered audio output devices\n"
         "  device <id>       Switch active audio output device\n"
         "  chime on|off|play Control or play Onyx startup chime\n"
         "  capture mute|unmute Gate or allow microphone capture");
}

int main(int argc, char **argv) {
    if (argc >= 2 && (strcmp(argv[1], "-h") == 0 || strcmp(argv[1], "--help") == 0)) {
        usage();
        return 0;
    }

    aka_audio_client_t *c = aka_audio_connect(NULL);
    if (!c) {
        fprintf(stderr, "akavol: cannot connect to aka-audiod\n");
        return 1;
    }

    struct aka_audio_ipc_state st;
    if (aka_audio_get_state(c, &st) != 0) {
        fprintf(stderr, "akavol: failed to query audio state\n");
        aka_audio_disconnect(c);
        return 1;
    }

    if (argc == 1) {
        printf("Device: %s (%s)\nVolume: %u%% %s\nCapture: %s\nChime: %s\n",
               st.has_device ? st.active_name : "No Output Device",
               st.has_device ? st.active_driver : "none",
               st.volume,
               st.muted ? "[muted]" : "",
               st.capture_muted ? "muted" : "enabled",
               st.chime_enabled ? "on" : "off");
        aka_audio_disconnect(c);
        return 0;
    }

    int rc = 0;
    if (strcmp(argv[1], "list") == 0) {
        struct akaos_audio_device_list list;
        if (aka_audio_list_devices(c, &list) != 0) {
            fprintf(stderr, "akavol: failed to list devices\n");
            rc = 1;
        } else if (list.count == 0) {
            puts("No audio output devices detected.");
        } else {
            for (uint32_t i = 0; i < list.count; ++i) {
                const struct akaos_audio_device_info *d = &list.devices[i];
                printf("%c %u: %s [%s] %uHz %uch %ubit\n",
                       d->active ? '*' : ' ', d->id, d->name, d->driver,
                       d->rate, d->channels, d->bits);
            }
        }
    } else if (strcmp(argv[1], "mute") == 0) {
        rc = aka_audio_set_mute(c, 1) == 0 ? 0 : 1;
    } else if (strcmp(argv[1], "unmute") == 0) {
        rc = aka_audio_set_mute(c, 0) == 0 ? 0 : 1;
    } else if (strcmp(argv[1], "toggle") == 0) {
        rc = aka_audio_set_mute(c, !st.muted) == 0 ? 0 : 1;
    } else if (strcmp(argv[1], "device") == 0 && argc >= 3) {
        char *end = NULL;
        long id = strtol(argv[2], &end, 10);
        if (!end || *end != '\0' || id < 0 || id >= AKAOS_AUDIO_DEVICE_MAX) {
            fprintf(stderr, "akavol: invalid device id '%s'\n", argv[2]);
            rc = 2;
        } else {
            rc = aka_audio_set_active_device(c, (uint32_t)id) == 0 ? 0 : 1;
        }
    } else if (strcmp(argv[1], "chime") == 0 && argc >= 3) {
        if (strcmp(argv[2], "on") == 0) rc = aka_audio_set_chime_enabled(c, 1) == 0 ? 0 : 1;
        else if (strcmp(argv[2], "off") == 0) rc = aka_audio_set_chime_enabled(c, 0) == 0 ? 0 : 1;
        else if (strcmp(argv[2], "play") == 0) rc = aka_audio_play_chime(c) == 0 ? 0 : 1;
        else { usage(); rc = 2; }
    } else if (strcmp(argv[1], "capture") == 0 && argc >= 3) {
        if (strcmp(argv[2], "mute") == 0) rc = aka_audio_set_capture_mute(c, 1) == 0 ? 0 : 1;
        else if (strcmp(argv[2], "unmute") == 0) rc = aka_audio_set_capture_mute(c, 0) == 0 ? 0 : 1;
        else { usage(); rc = 2; }
    } else {
        char *end = NULL;
        long val = strtol(argv[1], &end, 10);
        if (!end || *end != '\0' || val < 0 || val > 100) {
            usage();
            rc = 2;
        } else {
            rc = aka_audio_set_volume(c, (uint32_t)val) == 0 ? 0 : 1;
        }
    }

    aka_audio_disconnect(c);
    return rc;
}
