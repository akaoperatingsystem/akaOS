/* SPDX-License-Identifier: MIT */
#include <systemd/sd-bus.h>

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define SERVICE "org.akaos.SdBusCompatSmoke"
#define PATH "/org/akaos/SdBusCompatSmoke"
#define INTERFACE "org.akaos.SdBusCompatSmoke"

#define CHECK(condition) do { \
        if (!(condition)) { \
                fprintf(stderr, "smoke failed at line %d: %s (errno %d)\n", \
                        __LINE__, #condition, errno); \
                state->failed = 1; \
                return 0; \
        } \
} while (0)

struct smoke_state {
        sd_bus *server;
        int property_value;
        int echo_done;
        int bytes_done;
        int types_done;
        int fd_done;
        int error_done;
        int short_done;
        int get_done;
        int set_done;
        int all_done;
        int signal_done;
        int changed_done;
        int failed;
};

static int method_echo(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        const char *text = NULL;
        (void)userdata;
        (void)error;
        if (sd_bus_message_read(message, "s", &text) <= 0)
                return -EINVAL;
        return sd_bus_reply_method_return(message, "s", text);
}

static int method_bytes(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        const void *bytes = NULL;
        size_t size = 0;
        sd_bus_message *reply = NULL;
        int r;
        (void)userdata;
        (void)error;
        r = sd_bus_message_read_array(message, 'y', &bytes, &size);
        if (r <= 0)
                return -EINVAL;
        r = sd_bus_message_new_method_return(message, &reply);
        if (r >= 0)
                r = sd_bus_message_append_array(reply, 'y', bytes, size);
        if (r >= 0)
                r = sd_bus_send(NULL, reply, NULL);
        sd_bus_message_unref(reply);
        return r < 0 ? r : 1;
}

static int method_types(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        uint8_t y = 0;
        int16_t n = 0;
        uint16_t q = 0;
        int32_t i = 0;
        uint32_t u = 0;
        int64_t x = 0;
        uint64_t t = 0;
        double d = 0;
        sd_bus_message *reply = NULL;
        int r;
        (void)userdata;
        (void)error;
        r = sd_bus_message_read(message, "ynqiuxtd", &y, &n, &q, &i, &u, &x, &t, &d);
        if (r <= 0)
                return -EINVAL;
        r = sd_bus_message_new_method_return(message, &reply);
        if (r >= 0)
                r = sd_bus_message_append(reply, "ynqiuxtd", &y, &n, &q, &i, &u, &x, &t, &d);
        if (r >= 0)
                r = sd_bus_send(NULL, reply, NULL);
        sd_bus_message_unref(reply);
        return r < 0 ? r : 1;
}

static int method_fd(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        int fd = -1;
        (void)userdata;
        (void)error;
        if (sd_bus_message_read(message, "h", &fd) <= 0)
                return -EINVAL;
        return sd_bus_reply_method_return(message, "h", fd);
}

static int method_fail(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        (void)message;
        (void)userdata;
        return sd_bus_error_set(error, SD_BUS_ERROR_INVALID_ARGS, "smoke failure");
}

static int property_get_value(sd_bus *bus, const char *path, const char *interface,
                              const char *property, sd_bus_message *reply,
                              void *userdata, sd_bus_error *error)
{
        struct smoke_state *state = userdata;
        (void)bus;
        (void)path;
        (void)interface;
        (void)property;
        (void)error;
        return sd_bus_message_append_basic(reply, 'i', &state->property_value);
}

static int property_set_value(sd_bus *bus, const char *path, const char *interface,
                              const char *property, sd_bus_message *value,
                              void *userdata, sd_bus_error *error)
{
        struct smoke_state *state = userdata;
        int32_t number = 0;
        (void)bus;
        (void)path;
        (void)interface;
        (void)property;
        (void)error;
        if (sd_bus_message_read(value, "i", &number) <= 0)
                return -EINVAL;
        state->property_value = number;
        return 1;
}

static int handle_short(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        const char *text = NULL;
        (void)userdata;
        (void)error;
        if (!sd_bus_message_is_method_call(message, INTERFACE, "Short"))
                return 0;
        if (sd_bus_message_read(message, "s", &text) <= 0)
                return 0;
        return sd_bus_reply_method_return(message, "s", text);
}

static const sd_bus_vtable vtable[] = {
        SD_BUS_VTABLE_START(0),
        SD_BUS_METHOD("Echo", "s", "s", method_echo, SD_BUS_VTABLE_UNPRIVILEGED),
        SD_BUS_METHOD("Bytes", "ay", "ay", method_bytes, SD_BUS_VTABLE_UNPRIVILEGED),
        SD_BUS_METHOD("Types", "ynqiuxtd", "ynqiuxtd", method_types, SD_BUS_VTABLE_UNPRIVILEGED),
        SD_BUS_METHOD("Fd", "h", "h", method_fd, SD_BUS_VTABLE_UNPRIVILEGED),
        SD_BUS_METHOD("Fail", "", "", method_fail, SD_BUS_VTABLE_UNPRIVILEGED),
        SD_BUS_WRITABLE_PROPERTY("Value", "i", property_get_value, property_set_value, 0,
                                 SD_BUS_VTABLE_PROPERTY_EMITS_CHANGE),
        SD_BUS_SIGNAL("Changed", "i", SD_BUS_VTABLE_UNPRIVILEGED),
        SD_BUS_VTABLE_END,
};

static int on_echo(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        struct smoke_state *state = userdata;
        const char *text = NULL;
        (void)error;
        CHECK(!sd_bus_message_is_method_error(message, NULL));
        CHECK(sd_bus_message_read(message, "s", &text) > 0);
        CHECK(text && !strcmp(text, "hello"));
        state->echo_done = 1;
        return 0;
}

static int on_bytes(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        struct smoke_state *state = userdata;
        const void *bytes = NULL;
        size_t size = 0;
        (void)error;
        CHECK(sd_bus_message_read_array(message, 'y', &bytes, &size) > 0);
        CHECK(size == 5);
        CHECK(!memcmp(bytes, "akaOS", 5));
        state->bytes_done = 1;
        return 0;
}

static int on_types(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        struct smoke_state *state = userdata;
        uint8_t y = 0;
        int16_t n = 0;
        uint16_t q = 0;
        int32_t i = 0;
        uint32_t u = 0;
        int64_t x = 0;
        uint64_t t = 0;
        double d = 0;
        (void)error;
        CHECK(sd_bus_message_read(message, "ynqiuxtd", &y, &n, &q, &i, &u, &x, &t, &d) > 0);
        CHECK(y == 1 && n == -2 && q == 3 && i == -4 && u == 5 && x == -6 && t == 7 && d == 0.5);
        state->types_done = 1;
        return 0;
}

static int on_fd(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        struct smoke_state *state = userdata;
        int fd = -1;
        char byte = 'x';
        (void)error;
        CHECK(sd_bus_message_read(message, "h", &fd) > 0);
        CHECK(fd >= 0);
        CHECK(write(fd, &byte, 1) == 1);
        close(fd);
        state->fd_done = 1;
        return 0;
}

static int on_error(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        struct smoke_state *state = userdata;
        const sd_bus_error *message_error;
        (void)error;
        CHECK(sd_bus_message_is_method_error(message, SD_BUS_ERROR_INVALID_ARGS));
        message_error = sd_bus_message_get_error(message);
        CHECK(message_error && message_error->message && !strcmp(message_error->message, "smoke failure"));
        state->error_done = 1;
        return 0;
}

static int on_short(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        struct smoke_state *state = userdata;
        const char *text = NULL;
        (void)error;
        CHECK(sd_bus_message_read(message, "s", &text) > 0);
        CHECK(text && !strcmp(text, "short"));
        state->short_done = 1;
        return 0;
}

static int on_get(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        struct smoke_state *state = userdata;
        int value = 0;
        (void)error;
        CHECK(sd_bus_message_enter_container(message, 'v', "i") > 0);
        CHECK(sd_bus_message_read(message, "i", &value) > 0);
        CHECK(value == 41);
        CHECK(sd_bus_message_exit_container(message) >= 0);
        state->get_done = 1;
        return 0;
}

static int on_set(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        struct smoke_state *state = userdata;
        (void)error;
        CHECK(!sd_bus_message_is_method_error(message, NULL));
        CHECK(sd_bus_message_at_end(message, 1));
        state->set_done = 1;
        return 0;
}

static int on_get_all(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        struct smoke_state *state = userdata;
        int found = 0;
        (void)error;
        CHECK(sd_bus_message_enter_container(message, 'a', "{sv}") > 0);
        while (sd_bus_message_enter_container(message, 'e', "sv") > 0) {
                const char *name = NULL;
                CHECK(sd_bus_message_read(message, "s", &name) > 0);
                CHECK(sd_bus_message_enter_container(message, 'v', "i") > 0);
                if (name && !strcmp(name, "Value")) {
                        int value = 0;
                        CHECK(sd_bus_message_read(message, "i", &value) > 0);
                        CHECK(value == 42);
                        found = 1;
                } else {
                        CHECK(sd_bus_message_skip(message, "i") > 0);
                }
                CHECK(sd_bus_message_exit_container(message) >= 0);
                CHECK(sd_bus_message_exit_container(message) >= 0);
        }
        CHECK(found);
        CHECK(sd_bus_message_exit_container(message) >= 0);
        state->all_done = 1;
        return 0;
}

static int on_signal(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        struct smoke_state *state = userdata;
        int value = 0;
        (void)error;
        CHECK(sd_bus_message_is_signal(message, INTERFACE, "Changed"));
        CHECK(sd_bus_message_read(message, "i", &value) > 0);
        CHECK(value == 7);
        state->signal_done = 1;
        return 0;
}

static int on_properties_changed(sd_bus_message *message, void *userdata, sd_bus_error *error)
{
        struct smoke_state *state = userdata;
        const char *interface = NULL;
        const char **names = NULL;
        size_t count = 0;
        (void)error;
        CHECK(sd_bus_message_read(message, "sas", &interface, &names, &count) > 0);
        CHECK(interface && !strcmp(interface, INTERFACE));
        CHECK(count == 1 && names && names[0] && !strcmp(names[0], "Value"));
        for (size_t i = 0; i < count; i++)
                free((void *)names[i]);
        free(names);
        state->changed_done = 1;
        return 0;
}

static int pump_until(struct smoke_state *state, sd_bus *client, int (*done)(struct smoke_state *))
{
        for (unsigned i = 0; i < 20000; i++) {
                int r = sd_bus_process(state->server, NULL);
                if (r < 0)
                        return -1;
                r = sd_bus_process(client, NULL);
                if (r < 0)
                        return -1;
                if (done(state))
                        return state->failed ? -1 : 1;
                if (r == 0) {
                        if (sd_bus_wait(client, 1000) < 0)
                                return -1;
                        if (sd_bus_wait(state->server, 1000) < 0)
                                return -1;
                }
        }
        return -1;
}

#define DONE(field) static int done_##field(struct smoke_state *state) { return state->field; }
DONE(echo_done)
DONE(bytes_done)
DONE(types_done)
DONE(fd_done)
DONE(error_done)
DONE(short_done)
DONE(get_done)
DONE(set_done)
DONE(all_done)
DONE(signal_done)
DONE(changed_done)

int main(void)
{
        struct smoke_state state = {0};
        sd_bus *client = NULL;
        sd_bus_slot *object_slot = NULL, *short_slot = NULL;
        sd_bus_slot *signal_slot = NULL, *changed_slot = NULL, *call_slot = NULL;
        const char *unique = NULL;
        uint64_t timeout = UINT64_MAX;
        int fd = -1, events = -1, r;

        r = sd_bus_open_user(&state.server);
        if (r < 0) {
                fprintf(stderr, "sd_bus_open_user(server): %d\n", r);
                return 1;
        }
        r = sd_bus_open_user(&client);
        if (r < 0) {
                fprintf(stderr, "sd_bus_open_user(client): %d\n", r);
                return 1;
        }
        fd = sd_bus_get_fd(client);
        events = sd_bus_get_events(client);
        if (fd < 0 || events < 0 || sd_bus_get_timeout(client, &timeout) < 0 ||
            sd_bus_get_unique_name(client, &unique) < 0 || !unique) {
                fprintf(stderr, "bus descriptor/event/timeout/name query failed\n");
                return 1;
        }
        if (sd_bus_request_name(state.server, SERVICE, 0) <= 0 ||
            sd_bus_request_name(state.server, SERVICE, 0) != -EALREADY) {
                fprintf(stderr, "name ownership failed\n");
                return 1;
        }
        if (sd_bus_add_object_vtable(state.server, &object_slot, PATH, INTERFACE, vtable, &state) < 0 ||
            sd_bus_add_object(state.server, &short_slot, PATH, handle_short, &state) < 0) {
                fprintf(stderr, "object registration failed\n");
                return 1;
        }
        if (sd_bus_match_signal_async(client, &signal_slot, SERVICE, PATH, INTERFACE, "Changed",
                                      on_signal, NULL, &state) < 0 ||
            sd_bus_match_signal_async(client, &changed_slot, SERVICE, PATH,
                                      "org.freedesktop.DBus.Properties", "PropertiesChanged",
                                      on_properties_changed, NULL, &state) < 0) {
                fprintf(stderr, "match registration failed\n");
                return 1;
        }

        r = sd_bus_call_method_async(client, &call_slot, SERVICE, PATH, INTERFACE, "Echo",
                                     on_echo, &state, "s", "hello");
        if (r < 0 || pump_until(&state, client, done_echo_done) < 0)
                goto fail;
        sd_bus_slot_unref(call_slot);
        call_slot = NULL;

        {
                static const char bytes[] = "akaOS";
                r = sd_bus_call_method_async(client, &call_slot, SERVICE, PATH, INTERFACE, "Bytes",
                                             on_bytes, &state, "ay", bytes, sizeof(bytes) - 1);
        }
        if (r < 0 || pump_until(&state, client, done_bytes_done) < 0)
                goto fail;
        sd_bus_slot_unref(call_slot);
        call_slot = NULL;

        {
                uint8_t y = 1;
                int16_t n = -2;
                uint16_t q = 3;
                int32_t i = -4;
                uint32_t u = 5;
                int64_t x = -6;
                uint64_t t = 7;
                double d = 0.5;
                r = sd_bus_call_method_async(client, &call_slot, SERVICE, PATH, INTERFACE, "Types",
                                             on_types, &state, "ynqiuxtd",
                                             &y, &n, &q, &i, &u, &x, &t, &d);
        }
        if (r < 0 || pump_until(&state, client, done_types_done) < 0)
                goto fail;
        sd_bus_slot_unref(call_slot);
        call_slot = NULL;

        {
                int pipes[2];
                if (pipe(pipes) < 0)
                        goto fail;
                r = sd_bus_call_method_async(client, &call_slot, SERVICE, PATH, INTERFACE, "Fd",
                                             on_fd, &state, "h", &pipes[1]);
                if (r >= 0)
                        r = pump_until(&state, client, done_fd_done);
                {
                        char byte = 0;
                        if (r > 0)
                                r = read(pipes[0], &byte, 1) == 1 && byte == 'x' ? 0 : -1;
                }
                close(pipes[0]);
                close(pipes[1]);
                if (r < 0)
                        goto fail;
        }
        sd_bus_slot_unref(call_slot);
        call_slot = NULL;

        r = sd_bus_call_method_async(client, &call_slot, SERVICE, PATH, INTERFACE, "Fail",
                                     on_error, &state, NULL);
        if (r < 0 || pump_until(&state, client, done_error_done) < 0)
                goto fail;
        sd_bus_slot_unref(call_slot);
        call_slot = NULL;

        r = sd_bus_call_method_async(client, &call_slot, SERVICE, PATH, INTERFACE, "Short",
                                     on_short, &state, "s", "short");
        if (r < 0 || pump_until(&state, client, done_short_done) < 0)
                goto fail;
        sd_bus_slot_unref(call_slot);
        call_slot = NULL;

        r = sd_bus_call_method_async(client, &call_slot, SERVICE, PATH,
                                     "org.freedesktop.DBus.Properties", "Get",
                                     on_get, &state, "ss", INTERFACE, "Value");
        if (r < 0 || pump_until(&state, client, done_get_done) < 0)
                goto fail;
        sd_bus_slot_unref(call_slot);
        call_slot = NULL;

        {
                int32_t value = 42;
                sd_bus_message *set_call = NULL;
                r = sd_bus_message_new_method_call(client, &set_call, SERVICE, PATH,
                                                   "org.freedesktop.DBus.Properties", "Set");
                if (r >= 0)
                        r = sd_bus_message_append(set_call, "ss", INTERFACE, "Value");
                if (r >= 0)
                        r = sd_bus_message_open_container(set_call, 'v', "i");
                if (r >= 0)
                        r = sd_bus_message_append_basic(set_call, 'i', &value);
                if (r >= 0)
                        r = sd_bus_message_close_container(set_call);
                if (r >= 0)
                        r = sd_bus_call_async(client, &call_slot, set_call, on_set, &state, 2000000);
                sd_bus_message_unref(set_call);
        }
        if (r < 0 || pump_until(&state, client, done_set_done) < 0 || state.property_value != 42)
                goto fail;
        sd_bus_slot_unref(call_slot);
        call_slot = NULL;

        r = sd_bus_call_method_async(client, &call_slot, SERVICE, PATH,
                                     "org.freedesktop.DBus.Properties", "GetAll",
                                     on_get_all, &state, "s", INTERFACE);
        if (r < 0 || pump_until(&state, client, done_all_done) < 0)
                goto fail;
        sd_bus_slot_unref(call_slot);
        call_slot = NULL;

        {
                sd_bus_message *signal = NULL;
                int32_t value = 7;
                r = sd_bus_message_new_signal(state.server, &signal, PATH, INTERFACE, "Changed");
                if (r >= 0)
                        r = sd_bus_message_append_basic(signal, 'i', &value);
                if (r >= 0)
                        r = sd_bus_send(state.server, signal, NULL);
                sd_bus_message_unref(signal);
        }
        if (r < 0 || pump_until(&state, client, done_signal_done) < 0)
                goto fail;

        {
                char value_name[] = "Value";
                char *names[] = { value_name, NULL };
                r = sd_bus_emit_properties_changed_strv(state.server, PATH, INTERFACE, names);
        }
        if (r < 0 || pump_until(&state, client, done_changed_done) < 0)
                goto fail;

        {
                sd_bus_message *call = NULL, *reply = NULL;
                sd_bus_error error = SD_BUS_ERROR_NULL;
                const char *owner = NULL;
                const char *server_unique = NULL;
                pid_t pid = 0;
                r = sd_bus_message_new_method_call(client, &call, "org.freedesktop.DBus",
                                                   "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                                   "GetNameOwner");
                if (r >= 0)
                        r = sd_bus_message_append(call, "s", SERVICE);
                if (r >= 0)
                        r = sd_bus_call(client, call, 2000000, &error, &reply);
                if (r >= 0)
                        r = sd_bus_message_read(reply, "s", &owner);
                if (r > 0 && sd_bus_get_unique_name(state.server, &server_unique) < 0)
                        r = -1;
                if (r > 0 && (!owner || !server_unique || strcmp(owner, server_unique)))
                        r = -1;
                if (r >= 0)
                        r = sd_bus_get_process(client, SERVICE, &pid);
                if (r < 0 || pid <= 0) {
                        sd_bus_error_free(&error);
                        sd_bus_message_unref(reply);
                        sd_bus_message_unref(call);
                        goto fail;
                }
                sd_bus_error_free(&error);
                sd_bus_message_unref(reply);
                sd_bus_message_unref(call);
        }

        if (sd_bus_release_name(state.server, SERVICE) < 0)
                goto fail;
        sd_bus_slot_unref(call_slot);
        sd_bus_slot_unref(signal_slot);
        sd_bus_slot_unref(changed_slot);
        sd_bus_slot_unref(short_slot);
        sd_bus_slot_unref(object_slot);
        sd_bus_flush_close_unref(client);
        sd_bus_flush_close_unref(state.server);
        puts("sd-bus-compat-smoke-ok");
        return 0;

fail:
        fprintf(stderr, "sd-bus compatibility smoke failed (r=%d, errno=%d)\n", r, errno);
        sd_bus_slot_unref(call_slot);
        sd_bus_slot_unref(signal_slot);
        sd_bus_slot_unref(changed_slot);
        sd_bus_slot_unref(short_slot);
        sd_bus_slot_unref(object_slot);
        sd_bus_flush_close_unref(client);
        sd_bus_flush_close_unref(state.server);
        return 1;
}
