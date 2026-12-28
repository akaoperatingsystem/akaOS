/* SPDX-License-Identifier: MIT */
#include "sd-bus-internal.h"

#include <errno.h>
#include <limits.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define DBUS_REQUEST_NAME_PRIMARY_OWNER 1
#define DBUS_REQUEST_NAME_IN_QUEUE 2
#define DBUS_REQUEST_NAME_EXISTS 3
#define DBUS_REQUEST_NAME_ALREADY_OWNER 4
#define DBUS_RELEASE_NAME_RELEASED 1
#define DBUS_RELEASE_NAME_NOT_OWNER 2

uint64_t sd_bus_compat_now_usec(void)
{
        struct timespec now;
        if (clock_gettime(CLOCK_MONOTONIC, &now) < 0)
                return 0;
        return (uint64_t)now.tv_sec * 1000000ULL + (uint64_t)now.tv_nsec / 1000ULL;
}

int sd_bus_compat_deadline(uint64_t now, uint64_t timeout, uint64_t *deadline)
{
        if (!deadline)
                return -EINVAL;
        if (timeout == UINT64_MAX || now > UINT64_MAX - timeout)
                *deadline = UINT64_MAX;
        else
                *deadline = now + timeout;
        return 0;
}

static void refresh_watch(sd_bus *bus)
{
        bus->watch_flags = 0;
        for (size_t index = 0; index < bus->watch_count; ++index) {
                DBusWatch *watch = bus->watches[index];
                if (!watch || !dbus_watch_get_enabled(watch))
                        continue;
                unsigned flags = dbus_watch_get_flags(watch);
                if (flags & DBUS_WATCH_READABLE)
                        bus->watch_flags |= POLLIN;
                if (flags & DBUS_WATCH_WRITABLE)
                        bus->watch_flags |= POLLOUT;
        }
}

static dbus_bool_t add_watch(DBusWatch *watch, void *data)
{
        sd_bus *bus = data;
        for (size_t index = 0; index < bus->watch_count; ++index) {
                if (bus->watches[index] == watch) {
                        refresh_watch(bus);
                        return TRUE;
                }
        }
        if (bus->watch_count >= sizeof(bus->watches) / sizeof(bus->watches[0]))
                return FALSE;
        bus->watches[bus->watch_count++] = watch;
        refresh_watch(bus);
        return TRUE;
}

static void remove_watch(DBusWatch *watch, void *data)
{
        sd_bus *bus = data;
        for (size_t index = 0; index < bus->watch_count; ++index) {
                if (bus->watches[index] == watch) {
                        bus->watches[index] = bus->watches[--bus->watch_count];
                        bus->watches[bus->watch_count] = NULL;
                        break;
                }
        }
        refresh_watch(bus);
}

static void toggle_watch(DBusWatch *watch, void *data)
{
        (void)watch;
        refresh_watch(data);
}

static void refresh_timeout(sd_bus *bus)
{
        uint64_t now = sd_bus_compat_now_usec();
        uint64_t earliest = UINT64_MAX;
        int enabled = 0;
        for (size_t index = 0; index < bus->timeout_count; ++index) {
                DBusTimeout *timeout = bus->timeouts[index];
                int interval;
                uint64_t deadline;
                if (!timeout || !dbus_timeout_get_enabled(timeout))
                        continue;
                interval = dbus_timeout_get_interval(timeout);
                if (interval < 0)
                        interval = INT_MAX;
                sd_bus_compat_deadline(now, (uint64_t)interval * 1000ULL, &deadline);
                if (!enabled || deadline < earliest)
                        earliest = deadline;
                enabled = 1;
        }
        bus->timeout_enabled = enabled;
        bus->timeout_deadline = earliest;
}

static dbus_bool_t add_timeout(DBusTimeout *timeout, void *data)
{
        sd_bus *bus = data;
        for (size_t index = 0; index < bus->timeout_count; ++index) {
                if (bus->timeouts[index] == timeout) {
                        refresh_timeout(bus);
                        return TRUE;
                }
        }
        if (bus->timeout_count >= sizeof(bus->timeouts) / sizeof(bus->timeouts[0]))
                return FALSE;
        bus->timeouts[bus->timeout_count++] = timeout;
        refresh_timeout(bus);
        return TRUE;
}

static void remove_timeout(DBusTimeout *timeout, void *data)
{
        sd_bus *bus = data;
        for (size_t index = 0; index < bus->timeout_count; ++index) {
                if (bus->timeouts[index] == timeout) {
                        bus->timeouts[index] = bus->timeouts[--bus->timeout_count];
                        bus->timeouts[bus->timeout_count] = NULL;
                        break;
                }
        }
        refresh_timeout(bus);
}

static void toggle_timeout(DBusTimeout *timeout, void *data)
{
        (void)timeout;
        refresh_timeout(data);
}

static void clear_events(sd_bus *bus)
{
        struct sd_bus_event *event = bus->events_head;
        while (event) {
                struct sd_bus_event *next = event->next;
                sd_bus_message_unref(event->message);
                free(event);
                event = next;
        }
        bus->events_head = NULL;
        bus->events_tail = NULL;
        bus->event_count = 0;
}

static void clear_requests(sd_bus *bus)
{
        struct sd_bus_request *request = bus->requests;
        while (request) {
                struct sd_bus_request *next = request->next;
                sd_bus_message_unref(request->reply);
                free(request);
                request = next;
        }
        bus->requests = NULL;
}

static void bus_disconnect(sd_bus *bus)
{
        if (bus->closed)
                return;
        bus->closed = 1;
        sd_bus_compat_fail_requests(bus, ECONNRESET);
        clear_events(bus);
        clear_requests(bus);
        sd_bus_message_unref(bus->pending_message);
        bus->pending_message = NULL;

        while (bus->slots) {
                sd_bus_slot *slot = bus->slots;
                sd_bus_compat_slot_detach(slot);
                if (slot->internal) {
                        slot->internal = 0;
                        if (--slot->refs == 0)
                                sd_bus_compat_slot_free(slot);
                }
        }

        if (bus->connection) {
                dbus_connection_close(bus->connection);
                dbus_connection_unref(bus->connection);
                bus->connection = NULL;
        }
        memset(bus->watches, 0, sizeof(bus->watches));
        bus->watch_count = 0;
        memset(bus->timeouts, 0, sizeof(bus->timeouts));
        bus->timeout_count = 0;
        bus->watch_flags = 0;
        bus->timeout_enabled = 0;
        bus->timeout_deadline = UINT64_MAX;
        free(bus->unique_name);
        bus->unique_name = NULL;
        while (bus->owners) {
                struct sd_bus_owner *owner = bus->owners;
                bus->owners = owner->next;
                free(owner->name);
                free(owner->unique);
                free(owner);
        }
        bus->owner_count = 0;
}

void sd_bus_compat_bus_ref(sd_bus *bus)
{
        if (bus)
                bus->refs++;
}

void sd_bus_compat_bus_unref(sd_bus *bus)
{
        if (!bus || --bus->refs > 0)
                return;
        bus_disconnect(bus);
        free(bus);
}

sd_bus_slot *sd_bus_compat_slot_new(sd_bus *bus, enum sd_bus_slot_kind kind)
{
        sd_bus_slot *slot = calloc(1, sizeof(*slot));
        if (!slot)
                return NULL;
        slot->bus = bus;
        slot->refs = 1;
        slot->active = 1;
        slot->kind = kind;
        slot->infinite_timeout = 1;
        slot->deadline = UINT64_MAX;
        slot->install_error = SD_BUS_ERROR_NULL;
        sd_bus_compat_bus_ref(bus);
        return slot;
}

void sd_bus_compat_slot_link(sd_bus_slot *slot)
{
        if (!slot || slot->linked)
                return;
        slot->next = slot->bus->slots;
        slot->bus->slots = slot;
        slot->linked = 1;
}

void sd_bus_compat_slot_set_internal(sd_bus_slot *slot, int internal)
{
        if (!slot)
                return;
        internal = !!internal;
        if (slot->internal == internal)
                return;
        slot->internal = internal;
        if (internal)
                slot->refs++;
        else if (slot->refs > 0)
                slot->refs--;
}

void sd_bus_compat_events_remove_slot(sd_bus *bus, sd_bus_slot *slot)
{
        struct sd_bus_event **link = &bus->events_head;
        while (*link) {
                struct sd_bus_event *event = *link;
                if (event->slot == slot) {
                        *link = event->next;
                        if (!event->next)
                                bus->events_tail = NULL;
                        bus->event_count--;
                        sd_bus_message_unref(event->message);
                        free(event);
                } else {
                        link = &event->next;
                }
        }
        if (!bus->events_head) {
                bus->events_tail = NULL;
        } else {
                struct sd_bus_event *tail = bus->events_head;
                while (tail->next)
                        tail = tail->next;
                bus->events_tail = tail;
        }
}

void sd_bus_compat_requests_remove_slot(sd_bus *bus, sd_bus_slot *slot)
{
        struct sd_bus_request **link = &bus->requests;
        while (*link) {
                struct sd_bus_request *request = *link;
                if (request->slot == slot) {
                        *link = request->next;
                        sd_bus_message_unref(request->reply);
                        free(request);
                } else {
                        link = &request->next;
                }
        }
}

void sd_bus_compat_slot_detach(sd_bus_slot *slot)
{
        sd_bus *bus;
        if (!slot || !slot->linked)
                return;
        bus = slot->bus;
        sd_bus_compat_events_remove_slot(bus, slot);
        sd_bus_compat_requests_remove_slot(bus, slot);

        if (slot->kind == SD_BUS_SLOT_MATCH && slot->rule && bus->connection &&
            !bus->closed) {
                DBusError error = DBUS_ERROR_INIT;
                dbus_bus_remove_match(bus->connection, slot->rule, &error);
                dbus_error_free(&error);
        }

        if (bus->slots == slot) {
                bus->slots = slot->next;
        } else {
                sd_bus_slot *it = bus->slots;
                while (it && it->next != slot)
                        it = it->next;
                if (it)
                        it->next = slot->next;
        }
        slot->next = NULL;
        slot->linked = 0;
        slot->active = 0;
}

void sd_bus_compat_slot_free(sd_bus_slot *slot)
{
        sd_bus_destroy_t destroy;
        void *userdata;
        if (!slot)
                return;
        sd_bus_compat_slot_detach(slot);
        sd_bus_message_unref(slot->reply);
        sd_bus_message_unref(slot->install_reply);
        sd_bus_error_free(&slot->install_error);
        free(slot->rule);
        free(slot->path);
        free(slot->interface);
        free(slot->match_type);
        free(slot->match_sender);
        free(slot->match_path);
        free(slot->match_path_namespace);
        free(slot->match_interface);
        free(slot->match_member);
        free(slot->match_arg0);
        destroy = slot->destroy_callback;
        userdata = slot->userdata;
        {
                sd_bus *bus = slot->bus;
                free(slot);
                if (destroy)
                        destroy(userdata);
                sd_bus_compat_bus_unref(bus);
        }
}

sd_bus_slot *sd_bus_slot_ref(sd_bus_slot *slot)
{
        if (slot)
                slot->refs++;
        return slot;
}

sd_bus_slot *sd_bus_slot_unref(sd_bus_slot *slot)
{
        if (!slot)
                return NULL;
        if (--slot->refs > 0)
                return NULL;
        sd_bus_compat_slot_free(slot);
        return NULL;
}

int sd_bus_slot_set_destroy_callback(sd_bus_slot *slot, sd_bus_destroy_t callback)
{
        if (!slot)
                return -EINVAL;
        slot->destroy_callback = callback;
        return 0;
}

int sd_bus_slot_set_floating(sd_bus_slot *slot, int floating)
{
        if (!slot)
                return -EINVAL;
        sd_bus_compat_slot_set_internal(slot, floating != 0);
        return 0;
}

int sd_bus_compat_queue_event(sd_bus *bus, enum sd_bus_event_kind kind,
                              sd_bus_slot *slot, sd_bus_message *message)
{
        struct sd_bus_event *event;
        if (!bus || !message || bus->event_count >= SD_BUS_MAX_EVENTS)
                return -ENOBUFS;
        event = calloc(1, sizeof(*event));
        if (!event)
                return -ENOMEM;
        event->kind = kind;
        event->slot = slot;
        event->message = sd_bus_message_ref(message);
        if (bus->events_tail)
                bus->events_tail->next = event;
        else
                bus->events_head = event;
        bus->events_tail = event;
        bus->event_count++;
        return 0;
}

static sd_bus_message *synthetic_error(sd_bus *bus, dbus_uint32_t serial,
                                       const char *name, const char *text)
{
        DBusMessage *dbus = dbus_message_new(DBUS_MESSAGE_TYPE_ERROR);
        DBusMessageIter iter;
        sd_bus_message *message;
        if (!dbus)
                return NULL;
        dbus_message_set_reply_serial(dbus, serial);
        dbus_message_set_error_name(dbus, name);
        dbus_message_iter_init_append(dbus, &iter);
        if (!dbus_message_iter_append_basic(&iter, DBUS_TYPE_STRING, &text)) {
                dbus_message_unref(dbus);
                return NULL;
        }
        message = sd_bus_compat_message_wrap(bus, dbus, 1);
        if (!message)
                return NULL;
        sd_bus_error_set(&message->error, name, text);
        return message;
}

int sd_bus_compat_add_request(sd_bus *bus, sd_bus_slot *slot,
                              dbus_uint32_t serial, uint64_t usec)
{
        struct sd_bus_request *request = calloc(1, sizeof(*request));
        if (!request)
                return -ENOMEM;
        request->serial = serial;
        request->slot = slot;
        slot->serial = serial;
        slot->infinite_timeout = usec == UINT64_MAX;
        sd_bus_compat_deadline(sd_bus_compat_now_usec(), usec, &slot->deadline);
        request->deadline = slot->deadline;
        request->next = bus->requests;
        bus->requests = request;
        return 0;
}

static struct sd_bus_request *take_request(sd_bus *bus, dbus_uint32_t serial)
{
        struct sd_bus_request **link = &bus->requests;
        while (*link) {
                struct sd_bus_request *request = *link;
                if (request->serial == serial) {
                        *link = request->next;
                        return request;
                }
                link = &request->next;
        }
        return NULL;
}

static void complete_slot(sd_bus *bus, sd_bus_slot *slot, sd_bus_message *message,
                          int local_errno)
{
        struct sd_bus_request *request = take_request(bus, slot->serial);
        if (request)
                free(request);
        slot->reply = message;
        slot->local_errno = local_errno;
        slot->completed = 1;
        slot->active = slot->kind == SD_BUS_SLOT_MATCH;

        if (slot->kind == SD_BUS_SLOT_MATCH && !slot->install_done) {
                const sd_bus_error *error = NULL;
                slot->install_done = 1;
                if (local_errno) {
                        slot->install_result = local_errno;
                        sd_bus_error_set_errno(&slot->install_error, local_errno);
                        error = &slot->install_error;
                } else if (sd_bus_message_is_method_error(message, NULL)) {
                        error = sd_bus_message_get_error(message);
                        slot->install_result = error ? sd_bus_error_get_errno(error) : -EIO;
                        if (slot->install_result >= 0)
                                slot->install_result = -EIO;
                        if (error)
                                sd_bus_error_copy(&slot->install_error, error);
                } else {
                        slot->install_result = 0;
                }
                slot->install_reply = sd_bus_message_ref(message);
                sd_bus_compat_queue_event(bus, SD_BUS_EVENT_MATCH_INSTALL, slot, message);
        } else {
                sd_bus_compat_queue_event(bus, SD_BUS_EVENT_CALL, slot, message);
        }
}

int sd_bus_compat_fail_requests(sd_bus *bus, int error_number)
{
        struct sd_bus_request *request = bus->requests;
        bus->requests = NULL;
        while (request) {
                struct sd_bus_request *next = request->next;
                sd_bus_slot *slot = request->slot;
                sd_bus_message *message;
                const char *name = SD_BUS_ERROR_DISCONNECTED;
                message = synthetic_error(bus, request->serial, name,
                                          sd_bus_compat_strerror(error_number));
                if (message)
                        complete_slot(bus, slot, message, error_number);
                free(request);
                request = next;
        }
        return 0;
}

int sd_bus_compat_expire(sd_bus *bus)
{
        uint64_t now = sd_bus_compat_now_usec();
        struct sd_bus_request **link = &bus->requests;
        while (*link) {
                struct sd_bus_request *request = *link;
                if (request->deadline != UINT64_MAX && now >= request->deadline) {
                        sd_bus_slot *slot = request->slot;
                        sd_bus_message *message;
                        *link = request->next;
                        message = synthetic_error(bus, request->serial,
                                                  slot->kind == SD_BUS_SLOT_MATCH ?
                                                          SD_BUS_ERROR_TIMEOUT : SD_BUS_ERROR_NO_REPLY,
                                                  slot->kind == SD_BUS_SLOT_MATCH ?
                                                          "Match installation timed out" : "Method call timed out");
                        if (message)
                                complete_slot(bus, slot, message, ETIMEDOUT);
                        free(request);
                } else {
                        link = &request->next;
                }
        }
        return 0;
}

int sd_bus_compat_process_requests(sd_bus *bus)
{
        return sd_bus_compat_expire(bus);
}

int sd_bus_compat_dispatch_event(sd_bus *bus)
{
        struct sd_bus_event *event = bus->events_head;
        sd_bus_slot *slot;
        sd_bus_message *message;
        enum sd_bus_event_kind kind;
        sd_bus_error error = SD_BUS_ERROR_NULL;
        int r = 1;

        if (!event)
                return 0;
        bus->events_head = event->next;
        if (!bus->events_head)
                bus->events_tail = NULL;
        bus->event_count--;
        slot = event->slot;
        message = event->message;
        kind = event->kind;
        free(event);

        if (slot && (!slot->active && kind != SD_BUS_EVENT_CALL &&
                     kind != SD_BUS_EVENT_MATCH_INSTALL)) {
                sd_bus_message_unref(message);
                return 1;
        }

        if (slot) {
                sd_bus_slot_ref(slot);
                slot->current++;
        }
        bus->current_message = message;
        bus->processing = 1;

        if (kind == SD_BUS_EVENT_OBJECT) {
                r = sd_bus_compat_dispatch_object(bus, message);
                if (r < 0)
                        r = -EIO;
        } else if (slot && kind == SD_BUS_EVENT_CALL) {
                if (slot->local_errno)
                        sd_bus_error_set_errno(&error, slot->local_errno);
                else if (sd_bus_message_is_method_error(message, NULL)) {
                        const sd_bus_error *message_error = sd_bus_message_get_error(message);
                        if (message_error)
                                sd_bus_error_copy(&error, message_error);
                }
                if (slot->callback)
                        r = slot->callback(message, slot->userdata, &error);
        } else if (slot && kind == SD_BUS_EVENT_MATCH) {
                if (slot->callback)
                        r = slot->callback(message, slot->userdata, &error);
        } else if (slot && kind == SD_BUS_EVENT_MATCH_INSTALL) {
                if (slot->install_callback)
                        r = slot->install_callback(slot->install_reply, slot->userdata,
                                                   sd_bus_error_is_set(&slot->install_error) ?
                                                           &slot->install_error : &error);
                if (slot->install_result >= 0 && slot->linked)
                        slot->active = 1;
                sd_bus_message_unref(slot->install_reply);
                slot->install_reply = NULL;
                sd_bus_error_free(&slot->install_error);
                if (slot->install_result < 0)
                        sd_bus_compat_slot_detach(slot);
        }

        bus->processing = 0;
        bus->current_message = NULL;
        sd_bus_error_free(&error);
        if (slot) {
                if (kind == SD_BUS_EVENT_CALL && slot->completed)
                        sd_bus_compat_slot_set_internal(slot, 0);
                slot->current--;
                sd_bus_slot_unref(slot);
        }
        sd_bus_message_unref(message);
        return r < 0 ? r : 1;
}

static int set_pending(sd_bus *bus, sd_bus_message *message)
{
        sd_bus_message_unref(bus->pending_message);
        bus->pending_message = message;
        return 1;
}

int sd_bus_compat_route_message(sd_bus *bus, sd_bus_message *message)
{
        int type = dbus_message_get_type(message->dbus);
        if (type == DBUS_MESSAGE_TYPE_METHOD_RETURN || type == DBUS_MESSAGE_TYPE_ERROR) {
                struct sd_bus_request *request = take_request(bus, dbus_message_get_reply_serial(message->dbus));
                if (request) {
                        sd_bus_slot *slot = request->slot;
                        free(request);
                        complete_slot(bus, slot, message, 0);
                        return 1;
                }
                return set_pending(bus, message);
        }

        if (type == DBUS_MESSAGE_TYPE_SIGNAL) {
                size_t matched = 0;
                if (!strcmp(dbus_message_get_interface(message->dbus), "org.freedesktop.DBus") &&
                    !strcmp(dbus_message_get_member(message->dbus), "NameOwnerChanged")) {
                        const char *name = NULL, *old_owner = NULL, *new_owner = NULL;
                        DBusMessageIter iter;
                        dbus_message_iter_init(message->dbus, &iter);
                        if (dbus_message_iter_get_arg_type(&iter) == DBUS_TYPE_STRING)
                                dbus_message_iter_get_basic(&iter, &name);
                        dbus_message_iter_next(&iter);
                        if (dbus_message_iter_get_arg_type(&iter) == DBUS_TYPE_STRING)
                                dbus_message_iter_get_basic(&iter, &old_owner);
                        dbus_message_iter_next(&iter);
                        if (dbus_message_iter_get_arg_type(&iter) == DBUS_TYPE_STRING)
                                dbus_message_iter_get_basic(&iter, &new_owner);
                        (void)old_owner;
                        if (name)
                                sd_bus_compat_owner_set(bus, name, new_owner);
                }
                for (sd_bus_slot *slot = bus->slots; slot; slot = slot->next) {
                        if (slot->kind == SD_BUS_SLOT_MATCH && slot->active && slot->linked &&
                            slot->install_done && slot->install_result >= 0 &&
                            sd_bus_compat_match_matches(slot, message)) {
                                if (sd_bus_compat_queue_event(bus, SD_BUS_EVENT_MATCH, slot, message) < 0)
                                        return -ENOBUFS;
                                matched++;
                        }
                }
                if (!matched)
                        return set_pending(bus, message);
                sd_bus_message_unref(message);
                return 1;
        }

        if (type == DBUS_MESSAGE_TYPE_METHOD_CALL) {
                if (sd_bus_compat_queue_event(bus, SD_BUS_EVENT_OBJECT, NULL, message) < 0)
                        return -ENOBUFS;
                return 1;
        }
        return set_pending(bus, message);
}

int sd_bus_compat_pump_io(sd_bus *bus, int timeout_milliseconds)
{
        size_t count = 0;
        if (!bus || bus->closed || !bus->connection)
                return -ENOTCONN;
        if (!dbus_connection_read_write(bus->connection, timeout_milliseconds)) {
                if (!dbus_connection_get_is_connected(bus->connection)) {
                        sd_bus_compat_fail_requests(bus, ECONNRESET);
                        return bus->event_count ? 1 : -ECONNRESET;
                }
                return 0;
        }
        while (count < SD_BUS_MAX_EVENTS) {
                DBusMessage *dbus = dbus_connection_pop_message(bus->connection);
                sd_bus_message *message;
                int r;
                if (!dbus)
                        break;
                message = sd_bus_compat_message_wrap(bus, dbus, 1);
                if (!message)
                        return -ENOMEM;
                r = sd_bus_compat_route_message(bus, message);
                if (r < 0)
                        return r;
                count++;
        }
        sd_bus_compat_expire(bus);
        return (int)count;
}

static int open_connection(int user, sd_bus **ret)
{
        DBusError error = DBUS_ERROR_INIT;
        DBusConnection *connection = NULL;
        const char *address = getenv("DBUS_SESSION_BUS_ADDRESS");
        sd_bus *bus;
        const char *unique;

        if (!ret)
                return -EINVAL;
        *ret = NULL;
        if (user && (!address || !*address)) {
                const char *runtime = getenv("XDG_RUNTIME_DIR");
                if (runtime && *runtime) {
                        size_t length = strlen(runtime) + sizeof("/bus");
                        char *runtime_address = malloc(length);
                        if (!runtime_address)
                                return -ENOMEM;
                        snprintf(runtime_address, length, "unix:path=%s/bus", runtime);
                        connection = dbus_connection_open_private(runtime_address, &error);
                        free(runtime_address);
                        if (connection && !dbus_bus_register(connection, &error)) {
                                dbus_connection_unref(connection);
                                connection = NULL;
                        }
                }
                if (!connection)
                        dbus_error_free(&error);
        }
        if (!connection) {
                connection = dbus_bus_get_private(user ? DBUS_BUS_SESSION : DBUS_BUS_SYSTEM, &error);
        }
        if (!connection) {
                sd_bus_error compat_error = SD_BUS_ERROR_NULL;
                int r = sd_bus_compat_error_from_dbus(&error, &compat_error);
                if (r >= 0)
                        r = sd_bus_error_get_errno(&compat_error);
                if (r >= 0)
                        r = -ECONNREFUSED;
                sd_bus_error_free(&compat_error);
                dbus_error_free(&error);
                return r;
        }
        dbus_error_free(&error);
        dbus_connection_set_exit_on_disconnect(connection, FALSE);

        bus = calloc(1, sizeof(*bus));
        if (!bus) {
                dbus_connection_unref(connection);
                return -ENOMEM;
        }
        bus->connection = connection;
        bus->refs = 1;
        bus->method_call_timeout = SD_BUS_DEFAULT_TIMEOUT_USEC;
        bus->timeout_deadline = UINT64_MAX;
        unique = dbus_bus_get_unique_name(connection);
        bus->unique_name = unique ? strdup(unique) : NULL;
        if (unique && !bus->unique_name) {
                dbus_connection_unref(connection);
                free(bus);
                return -ENOMEM;
        }
        if (!dbus_connection_set_watch_functions(connection, add_watch, remove_watch,
                                                  toggle_watch, bus, NULL) ||
            !dbus_connection_set_timeout_functions(connection, add_timeout, remove_timeout,
                                                   toggle_timeout, bus, NULL)) {
                dbus_connection_unref(connection);
                free(bus->unique_name);
                free(bus);
                return -ENOTSUP;
        }
        *ret = bus;
        return 0;
}

int sd_bus_open_user(sd_bus **ret)
{
        return open_connection(1, ret);
}

int sd_bus_open_system(sd_bus **ret)
{
        return open_connection(0, ret);
}

int sd_bus_flush(sd_bus *bus)
{
        if (!bus || bus->closed || !bus->connection)
                return -ENOTCONN;
        dbus_connection_flush(bus->connection);
        return dbus_connection_get_is_connected(bus->connection) ? 0 : -ECONNRESET;
}

int sd_bus_flush_close_unref(sd_bus *bus)
{
        int r;
        if (!bus)
                return -EINVAL;
        r = sd_bus_flush(bus);
        bus->user_closed = 1;
        bus_disconnect(bus);
        sd_bus_compat_bus_unref(bus);
        return r;
}

int sd_bus_get_fd(sd_bus *bus)
{
        int fd = -1;
        if (!bus || bus->closed || !bus->connection ||
            !dbus_connection_get_unix_fd(bus->connection, &fd))
                return -ENOTCONN;
        return fd;
}

int sd_bus_get_events(sd_bus *bus)
{
        if (!bus || bus->closed)
                return -ENOTCONN;
        return (int)bus->watch_flags;
}

int sd_bus_get_timeout(sd_bus *bus, uint64_t *ret)
{
        uint64_t deadline = UINT64_MAX;
        if (!bus || !ret || bus->closed)
                return -ENOTCONN;
        if (bus->event_count || bus->pending_message) {
                *ret = 0;
                return 0;
        }
        for (struct sd_bus_request *request = bus->requests; request; request = request->next)
                if (request->deadline < deadline)
                        deadline = request->deadline;
        if (bus->timeout_enabled && bus->timeout_deadline < deadline)
                deadline = bus->timeout_deadline;
        if (deadline != UINT64_MAX && deadline <= sd_bus_compat_now_usec())
                deadline = 0;
        *ret = deadline;
        return 0;
}

int sd_bus_get_unique_name(sd_bus *bus, const char **ret)
{
        if (!bus || !ret || bus->closed)
                return -ENOTCONN;
        *ret = bus->unique_name;
        return *ret ? 0 : -ENOTCONN;
}

int sd_bus_get_process(sd_bus *bus, const char *name, pid_t *ret)
{
        sd_bus_message *call = NULL, *reply = NULL;
        sd_bus_error error = SD_BUS_ERROR_NULL;
        uint32_t pid = 0;
        int r;

        if (!bus || !name || !ret)
                return -EINVAL;
        r = sd_bus_message_new_method_call(bus, &call, "org.freedesktop.DBus",
                                           "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                           "GetConnectionUnixProcessID");
        if (r < 0)
                return r;
        r = sd_bus_message_append(call, "s", name);
        if (r >= 0)
                r = sd_bus_call(bus, call, SD_BUS_DEFAULT_TIMEOUT_USEC, &error, &reply);
        if (r >= 0)
                r = sd_bus_message_read(reply, "u", &pid);
        if (r > 0) {
                if (pid > INT_MAX)
                        r = -EOVERFLOW;
                else {
                        *ret = (pid_t)pid;
                        r = 0;
                }
        }
        sd_bus_message_unref(reply);
        sd_bus_message_unref(call);
        sd_bus_error_free(&error);
        return r;
}

void sd_bus_compat_owner_set(sd_bus *bus, const char *name, const char *unique)
{
        struct sd_bus_owner *owner;
        if (!bus || !name)
                return;
        for (owner = bus->owners; owner; owner = owner->next)
                if (!strcmp(owner->name, name))
                        break;
        if (!unique || !*unique) {
                if (owner) {
                        if (bus->owners == owner)
                                bus->owners = owner->next;
                        else {
                                struct sd_bus_owner *it = bus->owners;
                                while (it->next != owner)
                                        it = it->next;
                                it->next = owner->next;
                        }
                        free(owner->name);
                        free(owner->unique);
                        free(owner);
                        bus->owner_count--;
                }
                return;
        }
        if (owner) {
                char *copy = strdup(unique);
                if (!copy)
                        return;
                free(owner->unique);
                owner->unique = copy;
                return;
        }
        if (bus->owner_count >= SD_BUS_MAX_NAME_CACHE)
                return;
        owner = calloc(1, sizeof(*owner));
        if (!owner)
                return;
        owner->name = strdup(name);
        owner->unique = strdup(unique);
        if (!owner->name || !owner->unique) {
                free(owner->name);
                free(owner->unique);
                free(owner);
                return;
        }
        owner->next = bus->owners;
        bus->owners = owner;
        bus->owner_count++;
}

const char *sd_bus_compat_owner_get(sd_bus *bus, const char *name)
{
        for (struct sd_bus_owner *owner = bus ? bus->owners : NULL; owner; owner = owner->next)
                if (!strcmp(owner->name, name))
                        return owner->unique;
        return NULL;
}

int sd_bus_request_name(sd_bus *bus, const char *name, uint64_t flags)
{
        unsigned dbus_flags = 0;
        int result;
        DBusError error = DBUS_ERROR_INIT;
        if (!bus || bus->closed || !name)
                return -EINVAL;
        if (flags & ~(SD_BUS_NAME_ALLOW_REPLACEMENT | SD_BUS_NAME_REPLACE_EXISTING | SD_BUS_NAME_QUEUE))
                return -EINVAL;
        if (flags & SD_BUS_NAME_ALLOW_REPLACEMENT)
                dbus_flags |= DBUS_NAME_FLAG_ALLOW_REPLACEMENT;
        if (flags & SD_BUS_NAME_REPLACE_EXISTING)
                dbus_flags |= DBUS_NAME_FLAG_REPLACE_EXISTING;
        if (!(flags & SD_BUS_NAME_QUEUE))
                dbus_flags |= DBUS_NAME_FLAG_DO_NOT_QUEUE;
        result = dbus_bus_request_name(bus->connection, name, dbus_flags, &error);
        if (dbus_error_is_set(&error)) {
                sd_bus_error compat_error = SD_BUS_ERROR_NULL;
                int r = sd_bus_compat_error_from_dbus(&error, &compat_error);
                if (r >= 0)
                        r = sd_bus_error_get_errno(&compat_error);
                dbus_error_free(&error);
                sd_bus_error_free(&compat_error);
                return r < 0 ? r : -EIO;
        }
        dbus_error_free(&error);
        switch (result) {
        case DBUS_REQUEST_NAME_PRIMARY_OWNER:
                sd_bus_compat_owner_set(bus, name, bus->unique_name);
                return 1;
        case DBUS_REQUEST_NAME_ALREADY_OWNER:
                sd_bus_compat_owner_set(bus, name, bus->unique_name);
                return -EALREADY;
        case DBUS_REQUEST_NAME_IN_QUEUE:
        case DBUS_REQUEST_NAME_EXISTS:
                return 0;
        default:
                return -EIO;
        }
}

int sd_bus_release_name(sd_bus *bus, const char *name)
{
        int result;
        DBusError error = DBUS_ERROR_INIT;
        if (!bus || bus->closed || !name)
                return -EINVAL;
        result = dbus_bus_release_name(bus->connection, name, &error);
        if (dbus_error_is_set(&error)) {
                sd_bus_error compat_error = SD_BUS_ERROR_NULL;
                int r = sd_bus_compat_error_from_dbus(&error, &compat_error);
                if (r >= 0)
                        r = sd_bus_error_get_errno(&compat_error);
                dbus_error_free(&error);
                sd_bus_error_free(&compat_error);
                return r < 0 ? r : -EIO;
        }
        dbus_error_free(&error);
        if (result == DBUS_RELEASE_NAME_RELEASED) {
                sd_bus_compat_owner_set(bus, name, NULL);
                return 0;
        }
        if (result == DBUS_RELEASE_NAME_NOT_OWNER)
                return -ESRCH;
        return -EIO;
}

int sd_bus_compat_send_raw(sd_bus *bus, sd_bus_message *message, dbus_uint32_t *ret_serial)
{
        dbus_uint32_t serial = 0;
        if (!bus || bus->closed || !bus->connection || !message || message->bus != bus)
                return -EINVAL;
        if (message->sealed)
                return -EBUSY;
        if (!dbus_connection_send(bus->connection, message->dbus, &serial))
                return -EIO;
        message->sealed = 1;
        if (ret_serial)
                *ret_serial = serial;
        return 0;
}

int sd_bus_send(sd_bus *bus, sd_bus_message *message, uint64_t *ret_cookie)
{
        dbus_uint32_t serial;
        int r;
        if (!message)
                return -EINVAL;
        if (!bus)
                bus = message->bus;
        r = sd_bus_compat_send_raw(bus, message, &serial);
        if (r < 0)
                return r;
        if (ret_cookie)
                *ret_cookie = ++bus->next_cookie;
        return 0;
}

int sd_bus_call(sd_bus *bus, sd_bus_message *message, uint64_t usec,
                sd_bus_error *ret_error, sd_bus_message **ret_reply)
{
        DBusError error = DBUS_ERROR_INIT;
        DBusMessage *reply;
        int timeout, r;
        if (ret_reply)
                *ret_reply = NULL;
        if (!bus || bus->closed || !message || message->bus != bus || !ret_reply)
                return -EINVAL;
        if (message->sealed)
                return -EBUSY;
        if (!sd_bus_message_get_expect_reply(message))
                return -EINVAL;
        if (!usec)
                usec = bus->method_call_timeout;
        if (usec == UINT64_MAX)
                timeout = -1;
        else if (usec > (uint64_t)INT_MAX * 1000ULL)
                timeout = INT_MAX;
        else
                timeout = (int)((usec + 999ULL) / 1000ULL);

        reply = dbus_connection_send_with_reply_and_block(bus->connection, message->dbus,
                                                          timeout, &error);
        message->sealed = 1;
        if (!reply) {
                sd_bus_error compat_error = SD_BUS_ERROR_NULL;
                r = sd_bus_compat_error_from_dbus(&error, &compat_error);
                if (ret_error)
                        sd_bus_error_copy(ret_error, &compat_error);
                if (r >= 0)
                        r = sd_bus_error_get_errno(&compat_error);
                if (r >= 0)
                        r = -EIO;
                sd_bus_error_free(&compat_error);
                dbus_error_free(&error);
                return r;
        }
        dbus_error_free(&error);
        if (dbus_message_get_type(reply) == DBUS_MESSAGE_TYPE_ERROR) {
                sd_bus_message *wrapped = sd_bus_compat_message_wrap(bus, reply, 1);
                const sd_bus_error *message_error = wrapped ? sd_bus_message_get_error(wrapped) : NULL;
                if (ret_error && message_error)
                        sd_bus_error_copy(ret_error, message_error);
                r = message_error ? sd_bus_error_get_errno(message_error) : -EIO;
                sd_bus_message_unref(wrapped);
                return r < 0 ? r : -EIO;
        }
        if (!ret_reply) {
                dbus_message_unref(reply);
                return -EINVAL;
        }
        *ret_reply = sd_bus_compat_message_wrap(bus, reply, 1);
        return *ret_reply ? 0 : -ENOMEM;
}

int sd_bus_call_async(sd_bus *bus, sd_bus_slot **ret_slot, sd_bus_message *message,
                      sd_bus_message_handler_t callback, void *userdata, uint64_t usec)
{
        sd_bus_slot *slot;
        dbus_uint32_t serial;
        int r;
        if (ret_slot)
                *ret_slot = NULL;
        if (!bus || bus->closed || !message || message->bus != bus)
                return -EINVAL;
        if (message->sealed)
                return -EBUSY;
        if (!sd_bus_message_get_expect_reply(message))
                return -EINVAL;
        if (!usec)
                usec = bus->method_call_timeout;
        slot = sd_bus_compat_slot_new(bus, SD_BUS_SLOT_CALL);
        if (!slot)
                return -ENOMEM;
        slot->callback = callback;
        slot->userdata = userdata;
        sd_bus_compat_slot_link(slot);
        r = sd_bus_compat_send_raw(bus, message, &serial);
        if (r >= 0)
                r = sd_bus_compat_add_request(bus, slot, serial, usec);
        if (r < 0) {
                sd_bus_slot_unref(slot);
                return r;
        }
        if (ret_slot)
                *ret_slot = slot;
        else
                sd_bus_compat_slot_set_internal(slot, 1);
        return 0;
}

int sd_bus_call_method_async(sd_bus *bus, sd_bus_slot **ret_slot,
                             const char *destination, const char *path,
                             const char *interface, const char *member,
                             sd_bus_message_handler_t callback,
                             void *userdata, const char *types, ...)
{
        sd_bus_message *message = NULL;
        va_list ap;
        int r;
        if (ret_slot)
                *ret_slot = NULL;
        r = sd_bus_message_new_method_call(bus, &message, destination, path, interface, member);
        if (r < 0)
                return r;
        va_start(ap, types);
        r = types && *types ? sd_bus_compat_message_appendv(message, types, ap) : 0;
        va_end(ap);
        if (r < 0) {
                sd_bus_message_unref(message);
                return r;
        }
        r = sd_bus_call_async(bus, ret_slot, message, callback, userdata, SD_BUS_DEFAULT_TIMEOUT_USEC);
        sd_bus_message_unref(message);
        return r;
}

static int append_rule_field(char **rule, const char *key, const char *value)
{
        size_t old_length, extra;
        char *next;
        if (!value)
                return 0;
        old_length = strlen(*rule);
        extra = strlen(key) + 2 * strlen(value) + 8;
        next = realloc(*rule, old_length + extra + 1);
        if (!next)
                return -ENOMEM;
        *rule = next;
        next += old_length;
        *next++ = ',';
        next += sprintf(next, "%s='", key);
        for (const char *p = value; *p; p++) {
                if (*p == '\\' || *p == '\'')
                        *next++ = '\\';
                *next++ = *p;
        }
        *next++ = '\'';
        *next = 0;
        return 0;
}

static int parse_match_value(const char **cursor, char **value)
{
        const char *p = *cursor;
        const char *quote;
        const char *end;
        char *result;
        size_t length = 0;

        while (*p == ' ' || *p == '\t')
                p++;
        if (*p != '=')
                return -EINVAL;
        p++;
        while (*p == ' ' || *p == '\t')
                p++;
        if (*p != '\'')
                return -EINVAL;
        quote = p++;
        end = p;
        while (*end && *end != '\'') {
                if (*end == '\\') {
                        end++;
                        if (!*end)
                                return -EINVAL;
                }
                length++;
                end++;
        }
        if (*end != '\'')
                return -EINVAL;
        result = malloc(length + 1);
        if (!result)
                return -ENOMEM;
        length = 0;
        while (p < end) {
                if (*p == '\\')
                        p++;
                result[length++] = *p++;
        }
        result[length] = 0;
        (void)quote;
        p = end + 1;
        while (*p == ' ' || *p == '\t')
                p++;
        *cursor = p;
        *value = result;
        return 0;
}

int sd_bus_compat_parse_match(sd_bus_slot *slot)
{
        const char *p = slot->rule;
        if (!p || strlen(p) > DBUS_MAXIMUM_MATCH_RULE_LENGTH)
                return -EINVAL;
        while (*p) {
                const char *start = p;
                char *key, *value = NULL;
                int r;
                while (*p && *p != '=' && *p != ',')
                        p++;
                if (p == start || *p != '=')
                        return -EINVAL;
                key = strndup(start, (size_t)(p - start));
                if (!key)
                        return -ENOMEM;
                r = parse_match_value(&p, &value);
                if (r < 0) {
                        free(key);
                        return r;
                }
                if (!strcmp(key, "type")) slot->match_type = value;
                else if (!strcmp(key, "sender")) slot->match_sender = value;
                else if (!strcmp(key, "path")) slot->match_path = value;
                else if (!strcmp(key, "path_namespace")) slot->match_path_namespace = value;
                else if (!strcmp(key, "interface")) slot->match_interface = value;
                else if (!strcmp(key, "member")) slot->match_member = value;
                else if (!strcmp(key, "arg0")) slot->match_arg0 = value;
                else free(value);
                free(key);
                while (*p == ' ' || *p == '\t')
                        p++;
                if (*p == ',')
                        p++;
                else if (*p)
                        return -EINVAL;
        }
        return 0;
}

int sd_bus_add_match_async(sd_bus *bus, sd_bus_slot **ret_slot, const char *rule,
                           sd_bus_message_handler_t callback,
                           sd_bus_message_handler_t install_callback, void *userdata)
{
        sd_bus_slot *slot;
        sd_bus_message *message = NULL;
        dbus_uint32_t serial;
        int r;
        if (ret_slot)
                *ret_slot = NULL;
        if (!bus || bus->closed || !rule)
                return -EINVAL;
        slot = sd_bus_compat_slot_new(bus, SD_BUS_SLOT_MATCH);
        if (!slot)
                return -ENOMEM;
        slot->rule = strdup(rule);
        if (!slot->rule) {
                sd_bus_slot_unref(slot);
                return -ENOMEM;
        }
        r = sd_bus_compat_parse_match(slot);
        if (r < 0) {
                sd_bus_slot_unref(slot);
                return r;
        }
        slot->callback = callback;
        slot->install_callback = install_callback;
        slot->userdata = userdata;
        sd_bus_compat_slot_link(slot);
        r = sd_bus_message_new_method_call(bus, &message, "org.freedesktop.DBus",
                                           "/org/freedesktop/DBus", "org.freedesktop.DBus", "AddMatch");
        if (r >= 0)
                r = sd_bus_message_append(message, "s", rule);
        if (r >= 0)
                r = sd_bus_compat_send_raw(bus, message, &serial);
        if (r >= 0)
                r = sd_bus_compat_add_request(bus, slot, serial, SD_BUS_DEFAULT_TIMEOUT_USEC);
        sd_bus_message_unref(message);
        if (r < 0) {
                sd_bus_slot_unref(slot);
                return r;
        }
        if (ret_slot)
                *ret_slot = slot;
        else
                sd_bus_compat_slot_set_internal(slot, 1);
        return 0;
}

int sd_bus_match_signal_async(sd_bus *bus, sd_bus_slot **ret_slot,
                              const char *sender, const char *path,
                              const char *interface, const char *member,
                              sd_bus_message_handler_t match_callback,
                              sd_bus_message_handler_t install_callback, void *userdata)
{
        char *rule = strdup("type='signal'");
        int r;
        if (!rule)
                return -ENOMEM;
        r = append_rule_field(&rule, "sender", sender);
        if (r >= 0) r = append_rule_field(&rule, "path", path);
        if (r >= 0) r = append_rule_field(&rule, "interface", interface);
        if (r >= 0) r = append_rule_field(&rule, "member", member);
        if (r >= 0)
                r = sd_bus_add_match_async(bus, ret_slot, rule, match_callback,
                                           install_callback, userdata);
        free(rule);
        return r;
}

int sd_bus_compat_match_matches(sd_bus_slot *slot, sd_bus_message *message)
{
        const char *path, *interface, *member, *sender;
        if (!slot || !message || dbus_message_get_type(message->dbus) != DBUS_MESSAGE_TYPE_SIGNAL)
                return 0;
        if (slot->match_type && strcmp(slot->match_type, "signal"))
                return 0;
        path = dbus_message_get_path(message->dbus);
        interface = dbus_message_get_interface(message->dbus);
        member = dbus_message_get_member(message->dbus);
        sender = dbus_message_get_sender(message->dbus);
        if (slot->match_path && (!path || strcmp(slot->match_path, path)))
                return 0;
        if (slot->match_path_namespace) {
                size_t length = strlen(slot->match_path_namespace);
                if (!path)
                        return 0;
                if (strcmp(slot->match_path_namespace, "/") &&
                    (strncmp(slot->match_path_namespace, path, length) ||
                     (path[length] && path[length] != '/' &&
                      slot->match_path_namespace[length - 1] != '/')))
                        return 0;
        }
        if (slot->match_interface && (!interface || strcmp(slot->match_interface, interface)))
                return 0;
        if (slot->match_member && (!member || strcmp(slot->match_member, member)))
                return 0;
        if (slot->match_sender && sender) {
                if (strcmp(slot->match_sender, sender)) {
                        if (slot->match_sender[0] == ':') {
                                const char *owner = sd_bus_compat_owner_get(slot->bus, slot->match_sender);
                                if (!owner || strcmp(owner, sender))
                                        return 0;
                        } else {
                                const char *owner = sd_bus_compat_owner_get(slot->bus, slot->match_sender);
                                if (owner && strcmp(owner, sender))
                                        return 0;
                        }
                }
        }
        if (slot->match_arg0) {
                const char *arg0 = NULL;
                DBusMessageIter iter;
                dbus_message_iter_init(message->dbus, &iter);
                if (dbus_message_iter_get_arg_type(&iter) == DBUS_TYPE_STRING)
                        dbus_message_iter_get_basic(&iter, &arg0);
                if (!arg0 || strcmp(slot->match_arg0, arg0))
                        return 0;
        }
        return 1;
}

int sd_bus_process(sd_bus *bus, sd_bus_message **ret)
{
        int r;
        if (ret)
                *ret = NULL;
        if (!bus)
                return -EINVAL;
        if (bus->closed)
                return -ENOTCONN;
        if (!bus->events_head && !bus->pending_message)
                (void)sd_bus_compat_pump_io(bus, 0);
        sd_bus_compat_expire(bus);
        if (bus->events_head)
                return sd_bus_compat_dispatch_event(bus);
        if (bus->pending_message) {
                if (ret) {
                        *ret = bus->pending_message;
                        bus->pending_message = NULL;
                } else {
                        sd_bus_message_unref(bus->pending_message);
                        bus->pending_message = NULL;
                }
                return 1;
        }
        r = sd_bus_compat_pump_io(bus, 0);
        if (r < 0 && !bus->event_count)
                return r;
        sd_bus_compat_expire(bus);
        if (bus->events_head)
                return sd_bus_compat_dispatch_event(bus);
        if (bus->pending_message) {
                if (ret) {
                        *ret = bus->pending_message;
                        bus->pending_message = NULL;
                } else {
                        sd_bus_message_unref(bus->pending_message);
                        bus->pending_message = NULL;
                }
                return 1;
        }
        return r > 0 ? 1 : 0;
}

int sd_bus_wait(sd_bus *bus, uint64_t timeout_usec)
{
        uint64_t deadline = UINT64_MAX, bus_deadline;
        uint64_t now;
        int timeout;
        if (!bus || bus->closed)
                return -ENOTCONN;
        if (bus->events_head || bus->pending_message)
                return 1;
        sd_bus_compat_expire(bus);
        if (bus->events_head)
                return 1;
        sd_bus_get_timeout(bus, &bus_deadline);
        now = sd_bus_compat_now_usec();
        if (timeout_usec != UINT64_MAX)
                sd_bus_compat_deadline(now, timeout_usec, &deadline);
        if (bus_deadline < deadline)
                deadline = bus_deadline;
        if (deadline == 0)
                timeout = 0;
        else if (deadline == UINT64_MAX)
                timeout = -1;
        else if (deadline <= now)
                timeout = 0;
        else if (deadline - now > (uint64_t)INT_MAX * 1000ULL)
                timeout = INT_MAX;
        else
                timeout = (int)((deadline - now + 999ULL) / 1000ULL);
        int r = sd_bus_compat_pump_io(bus, timeout);
        if (r < 0 && !bus->event_count)
                return r;
        return bus->event_count || bus->pending_message ? 1 : 0;
}
