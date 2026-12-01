/* SPDX-License-Identifier: MIT */
#ifndef AKAOS_SD_BUS_INTERNAL_H
#define AKAOS_SD_BUS_INTERNAL_H

#include "systemd/sd-bus.h"

#include <dbus/dbus.h>
#include <limits.h>
#include <time.h>

#define SD_BUS_MAX_CONTAINERS 32
#define SD_BUS_MAX_EVENTS 4096
#define SD_BUS_MAX_NAME_CACHE 128
#define SD_BUS_MAX_ERROR_MESSAGE 4096

enum sd_bus_slot_kind {
        SD_BUS_SLOT_CALL = 1,
        SD_BUS_SLOT_MATCH = 2,
        SD_BUS_SLOT_OBJECT = 3,
};

enum sd_bus_event_kind {
        SD_BUS_EVENT_CALL = 1,
        SD_BUS_EVENT_MATCH = 2,
        SD_BUS_EVENT_MATCH_INSTALL = 3,
        SD_BUS_EVENT_OBJECT = 4,
};

struct sd_bus_slot {
        struct sd_bus *bus;
        struct sd_bus_slot *next;
        unsigned refs;
        unsigned current;
        int linked;
        int active;
        int internal;
        enum sd_bus_slot_kind kind;

        sd_bus_message_handler_t callback;
        sd_bus_message_handler_t install_callback;
        sd_bus_destroy_t destroy_callback;
        void *userdata;

        dbus_uint32_t serial;
        uint64_t deadline;
        int infinite_timeout;
        int completed;
        int local_errno;
        sd_bus_message *reply;

        char *rule;
        char *path;
        char *interface;
        int fallback;
        const sd_bus_vtable *vtable;

        char *match_type;
        char *match_sender;
        char *match_path;
        char *match_path_namespace;
        char *match_interface;
        char *match_member;
        char *match_arg0;

        int install_done;
        int install_result;
        sd_bus_error install_error;
        sd_bus_message *install_reply;
};

struct sd_bus_event {
        struct sd_bus_event *next;
        enum sd_bus_event_kind kind;
        sd_bus_slot *slot;
        sd_bus_message *message;
};

struct sd_bus_request {
        struct sd_bus_request *next;
        dbus_uint32_t serial;
        uint64_t deadline;
        sd_bus_slot *slot;
        sd_bus_message *reply;
        int completed;
};

struct sd_bus_owner {
        struct sd_bus_owner *next;
        char *name;
        char *unique;
};

struct sd_bus_message {
        unsigned refs;
        sd_bus *bus;
        DBusMessage *dbus;
        int sealed;
        int replied;
        int child;

        DBusMessageIter read_iter;
        DBusMessageIter read_stack[SD_BUS_MAX_CONTAINERS + 1];
        DBusMessageIter read_container_start[SD_BUS_MAX_CONTAINERS + 1];
        unsigned read_depth;
        int read_initialized;

        DBusMessageIter append_iter;
        DBusMessageIter append_stack[SD_BUS_MAX_CONTAINERS + 1];
        unsigned append_depth;
        int append_initialized;

        char *peek_contents;
        char *signature_cache;
        void *array_buffer;
        size_t array_buffer_size;
        sd_bus_error error;
};

struct sd_bus {
        DBusConnection *connection;
        unsigned refs;
        int closed;
        int user_closed;
        int processing;
        uint64_t next_cookie;
        uint64_t method_call_timeout;

        sd_bus_slot *slots;
        struct sd_bus_event *events_head;
        struct sd_bus_event *events_tail;
        size_t event_count;
        struct sd_bus_request *requests;
        struct sd_bus_owner *owners;
        size_t owner_count;

        sd_bus_slot *current_slot;
        sd_bus_message *current_message;

        DBusWatch *watches[8];
        size_t watch_count;
        unsigned watch_flags;
        DBusTimeout *timeouts[8];
        size_t timeout_count;
        uint64_t timeout_deadline;
        int timeout_enabled;
        char *unique_name;
        sd_bus_message *pending_message;
};

const char *sd_bus_compat_strerror(int number);
int sd_bus_compat_error_from_dbus(DBusError *source, sd_bus_error *dest);
uint64_t sd_bus_compat_now_usec(void);
int sd_bus_compat_deadline(uint64_t now, uint64_t timeout, uint64_t *deadline);

void sd_bus_compat_bus_ref(sd_bus *bus);
void sd_bus_compat_bus_unref(sd_bus *bus);
sd_bus_message *sd_bus_compat_message_wrap(sd_bus *bus, DBusMessage *dbus, int sealed);
int sd_bus_compat_message_child(sd_bus_message *parent, sd_bus_message **ret);
void sd_bus_compat_message_clear_error(sd_bus_message *message);
int sd_bus_compat_message_appendv(sd_bus_message *message, const char *types, va_list ap);

sd_bus_slot *sd_bus_compat_slot_new(sd_bus *bus, enum sd_bus_slot_kind kind);
void sd_bus_compat_slot_link(sd_bus_slot *slot);
void sd_bus_compat_slot_detach(sd_bus_slot *slot);
void sd_bus_compat_slot_free(sd_bus_slot *slot);
void sd_bus_compat_slot_set_internal(sd_bus_slot *slot, int internal);

int sd_bus_compat_queue_event(sd_bus *bus, enum sd_bus_event_kind kind,
                              sd_bus_slot *slot, sd_bus_message *message);
void sd_bus_compat_events_remove_slot(sd_bus *bus, sd_bus_slot *slot);
void sd_bus_compat_requests_remove_slot(sd_bus *bus, sd_bus_slot *slot);

int sd_bus_compat_send_raw(sd_bus *bus, sd_bus_message *message,
                           dbus_uint32_t *ret_serial);
int sd_bus_compat_pump_io(sd_bus *bus, int timeout_milliseconds);
int sd_bus_compat_route_message(sd_bus *bus, sd_bus_message *message);
int sd_bus_compat_process_requests(sd_bus *bus);
int sd_bus_compat_expire(sd_bus *bus);
int sd_bus_compat_dispatch_event(sd_bus *bus);
int sd_bus_compat_fail_requests(sd_bus *bus, int error_number);
int sd_bus_compat_add_request(sd_bus *bus, sd_bus_slot *slot,
                              dbus_uint32_t serial, uint64_t usec);

int sd_bus_compat_object_dispatch(sd_bus_slot *slot, sd_bus_message *message);
int sd_bus_compat_dispatch_object(sd_bus *bus, sd_bus_message *message);
int sd_bus_compat_reply_error(sd_bus_message *call, const char *name,
                              const char *message);
int sd_bus_compat_find_property(sd_bus *bus, const char *path,
                                const char *interface, const char *property,
                                sd_bus_slot **ret_slot,
                                const sd_bus_vtable **ret_entry);
int sd_bus_compat_match_matches(sd_bus_slot *slot, sd_bus_message *message);
int sd_bus_compat_parse_match(sd_bus_slot *slot);
void sd_bus_compat_owner_set(sd_bus *bus, const char *name, const char *unique);
const char *sd_bus_compat_owner_get(sd_bus *bus, const char *name);

#endif /* AKAOS_SD_BUS_INTERNAL_H */
