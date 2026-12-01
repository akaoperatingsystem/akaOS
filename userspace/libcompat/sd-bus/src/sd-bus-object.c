/* SPDX-License-Identifier: MIT */
#include "sd-bus-internal.h"

#include <errno.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

const unsigned sd_bus_object_vtable_format = 19;

static int object_path_matches(const sd_bus_slot *slot, const char *path)
{
        size_t length;
        if (!slot || !slot->path || !path)
                return 0;
        if (!slot->fallback)
                return !strcmp(slot->path, path);
        length = strlen(slot->path);
        if (!strcmp(slot->path, "/"))
                return path[0] == '/';
        return !strncmp(slot->path, path, length) &&
               (path[length] == '\0' || path[length] == '/' || slot->path[length - 1] == '/');
}

static const sd_bus_vtable *find_method(sd_bus_slot *slot, sd_bus_message *message)
{
        const char *interface = sd_bus_message_get_interface(message);
        const char *member = sd_bus_message_get_member(message);
        const char *signature = sd_bus_message_get_signature(message, 1);
        const sd_bus_vtable *entry;
        if (!slot->vtable || !interface || !member || strcmp(interface, slot->interface))
                return NULL;
        for (entry = slot->vtable; entry->type != _SD_BUS_VTABLE_END; entry++) {
                const char *expected;
                if (entry->type != _SD_BUS_VTABLE_METHOD ||
                    strcmp(entry->x.method.member, member))
                        continue;
                expected = entry->x.method.signature ? entry->x.method.signature : "";
                if (!strcmp(signature ? signature : "", expected)) {
                        return entry;
                }
        }
        return NULL;
}

int sd_bus_compat_find_property(sd_bus *bus, const char *path,
                                const char *interface, const char *property,
                                sd_bus_slot **ret_slot, const sd_bus_vtable **ret_entry)
{
        if (ret_slot)
                *ret_slot = NULL;
        if (ret_entry)
                *ret_entry = NULL;
        if (!bus || !path || !interface || !property)
                return -EINVAL;
        for (sd_bus_slot *slot = bus->slots; slot; slot = slot->next) {
                const sd_bus_vtable *entry;
                if (!slot->active || !slot->linked || slot->kind != SD_BUS_SLOT_OBJECT ||
                    slot->fallback || !slot->vtable || strcmp(slot->path, path) ||
                    strcmp(slot->interface, interface))
                        continue;
                for (entry = slot->vtable; entry->type != _SD_BUS_VTABLE_END; entry++) {
                        if ((entry->type == _SD_BUS_VTABLE_PROPERTY ||
                             entry->type == _SD_BUS_VTABLE_WRITABLE_PROPERTY) &&
                            !strcmp(entry->x.property.member, property)) {
                                if (ret_slot)
                                        *ret_slot = slot;
                                if (ret_entry)
                                        *ret_entry = entry;
                                return 1;
                        }
                }
        }
        return 0;
}

static int invoke_handler(sd_bus *bus, sd_bus_slot *slot, sd_bus_message *message,
                          sd_bus_error *error)
{
        sd_bus_slot *old_slot = bus->current_slot;
        sd_bus_message *old_message = bus->current_message;
        int old_processing = bus->processing;
        int r;
        sd_bus_slot_ref(slot);
        slot->current++;
        bus->current_slot = slot;
        bus->current_message = message;
        bus->processing = 1;
        r = slot->callback(message, slot->userdata, error);
        bus->processing = old_processing;
        bus->current_slot = old_slot;
        bus->current_message = old_message;
        slot->current--;
        sd_bus_slot_unref(slot);
        return r;
}

static int reply_if_needed(sd_bus_message *call, int suppress)
{
        sd_bus_message *reply = NULL;
        int r;
        if (call->replied || suppress || !sd_bus_message_get_expect_reply(call))
                return 0;
        r = sd_bus_message_new_method_return(call, &reply);
        if (r < 0)
                return r;
        r = sd_bus_send(NULL, reply, NULL);
        if (r >= 0)
                call->replied = 1;
        sd_bus_message_unref(reply);
        return r;
}

int sd_bus_compat_reply_error(sd_bus_message *call, const char *name, const char *message)
{
        sd_bus_message *reply;
        int r;
        if (!call || call->replied)
                return 0;
        if (!name)
                name = SD_BUS_ERROR_FAILED;
        if (!message)
                message = "";
        reply = sd_bus_compat_message_wrap(call->bus,
                                           dbus_message_new_error(call->dbus, name, message), 0);
        if (!reply)
                return -ENOMEM;
        r = sd_bus_send(NULL, reply, NULL);
        if (r >= 0)
                call->replied = 1;
        sd_bus_message_unref(reply);
        return r;
}

int sd_bus_reply_method_return(sd_bus_message *call, const char *types, ...)
{
        sd_bus_message *reply = NULL;
        va_list ap;
        int r;
        if (!call)
                return -EINVAL;
        if (call->replied)
                return -EALREADY;
        if (!sd_bus_message_get_expect_reply(call)) {
                call->replied = 1;
                return 0;
        }
        r = sd_bus_message_new_method_return(call, &reply);
        if (r < 0)
                return r;
        va_start(ap, types);
        r = types && *types ? sd_bus_compat_message_appendv(reply, types, ap) : 0;
        va_end(ap);
        if (r >= 0)
                r = sd_bus_send(NULL, reply, NULL);
        if (r >= 0)
                call->replied = 1;
        sd_bus_message_unref(reply);
        return r;
}

int sd_bus_reply_method_errorf(sd_bus_message *call, const char *name, const char *format, ...)
{
        va_list ap, copy;
        char *message = NULL;
        int length, r;
        if (!call || !name || !format)
                return -EINVAL;
        va_start(ap, format);
        va_copy(copy, ap);
        length = vsnprintf(NULL, 0, format, copy);
        va_end(copy);
        if (length < 0) {
                va_end(ap);
                return -EINVAL;
        }
        message = malloc((size_t)length + 1);
        if (!message) {
                va_end(ap);
                return -ENOMEM;
        }
        vsnprintf(message, (size_t)length + 1, format, ap);
        va_end(ap);
        r = sd_bus_compat_reply_error(call, name, message);
        free(message);
        return r;
}

int sd_bus_add_object_vtable(sd_bus *bus, sd_bus_slot **ret_slot,
                             const char *path, const char *interface,
                             const sd_bus_vtable *vtable, void *userdata)
{
        sd_bus_slot *slot;
        const sd_bus_vtable *entry;
        if (ret_slot)
                *ret_slot = NULL;
        if (!bus || bus->closed || !path || path[0] != '/' || !interface || !vtable)
                return -EINVAL;
        if (vtable[0].type != _SD_BUS_VTABLE_START)
                return -EINVAL;
        for (entry = vtable + 1; entry->type != _SD_BUS_VTABLE_END; entry++) {
                if (entry->type != _SD_BUS_VTABLE_METHOD &&
                    entry->type != _SD_BUS_VTABLE_SIGNAL &&
                    entry->type != _SD_BUS_VTABLE_PROPERTY &&
                    entry->type != _SD_BUS_VTABLE_WRITABLE_PROPERTY)
                        return -EINVAL;
                if ((uintptr_t)entry - (uintptr_t)vtable > 1024 * sizeof(*vtable))
                        return -EINVAL;
        }
        if (entry->type != _SD_BUS_VTABLE_END)
                return -EINVAL;
        slot = sd_bus_compat_slot_new(bus, SD_BUS_SLOT_OBJECT);
        if (!slot)
                return -ENOMEM;
        slot->path = strdup(path);
        slot->interface = strdup(interface);
        if (!slot->path || !slot->interface) {
                sd_bus_slot_unref(slot);
                return -ENOMEM;
        }
        slot->vtable = vtable;
        slot->userdata = userdata;
        sd_bus_compat_slot_link(slot);
        if (ret_slot)
                *ret_slot = slot;
        else
                sd_bus_compat_slot_set_internal(slot, 1);
        return 0;
}

static int add_object(int fallback, sd_bus *bus, sd_bus_slot **ret_slot,
                      const char *path, sd_bus_message_handler_t callback, void *userdata)
{
        sd_bus_slot *slot;
        if (ret_slot)
                *ret_slot = NULL;
        if (!bus || bus->closed || !path || path[0] != '/' || !callback)
                return -EINVAL;
        slot = sd_bus_compat_slot_new(bus, SD_BUS_SLOT_OBJECT);
        if (!slot)
                return -ENOMEM;
        slot->path = strdup(path);
        if (!slot->path) {
                sd_bus_slot_unref(slot);
                return -ENOMEM;
        }
        slot->fallback = fallback != 0;
        slot->callback = callback;
        slot->userdata = userdata;
        sd_bus_compat_slot_link(slot);
        if (ret_slot)
                *ret_slot = slot;
        else
                sd_bus_compat_slot_set_internal(slot, 1);
        return 0;
}

int sd_bus_add_object(sd_bus *bus, sd_bus_slot **ret_slot, const char *path,
                      sd_bus_message_handler_t callback, void *userdata)
{
        return add_object(0, bus, ret_slot, path, callback, userdata);
}

int sd_bus_add_fallback(sd_bus *bus, sd_bus_slot **ret_slot, const char *path,
                        sd_bus_message_handler_t callback, void *userdata)
{
        return add_object(1, bus, ret_slot, path, callback, userdata);
}

static int get_property(sd_bus_message *call, sd_bus_slot *slot,
                        const sd_bus_vtable *entry, sd_bus_message *reply,
                        sd_bus_error *error)
{
        int r;
        if (!entry->x.property.get)
                return sd_bus_error_set(error, SD_BUS_ERROR_NOT_SUPPORTED,
                                        "Property has no getter");
        r = sd_bus_message_open_container(reply, 'v', entry->x.property.signature);
        if (r < 0)
                return r;
        r = entry->x.property.get(slot->bus, sd_bus_message_get_path(call), slot->interface,
                                  entry->x.property.member, reply, slot->userdata, error);
        if (r < 0)
                return r;
        return sd_bus_message_close_container(reply);
}

static int handle_property_get(sd_bus_message *call, sd_bus_slot *slot, sd_bus_error *error)
{
        sd_bus_message *reply = NULL;
        sd_bus_slot *property_slot = NULL;
        const sd_bus_vtable *entry = NULL;
        const char *interface = NULL, *property = NULL;
        int r = sd_bus_message_rewind(call, 1);
        if (r >= 0)
                r = sd_bus_message_read(call, "ss", &interface, &property);
        if (r >= 0)
                r = sd_bus_compat_find_property(slot->bus, sd_bus_message_get_path(call),
                                                interface, property, &property_slot, &entry);
        if (r == 0) {
                sd_bus_error_set(error, SD_BUS_ERROR_UNKNOWN_PROPERTY, "Unknown property");
                r = -ENOENT;
        }
        if (r < 0)
                return r;
        r = sd_bus_message_new_method_return(call, &reply);
        if (r >= 0)
                r = get_property(call, property_slot, entry, reply, error);
        if (r >= 0)
                r = sd_bus_send(NULL, reply, NULL);
        if (r >= 0)
                call->replied = 1;
        sd_bus_message_unref(reply);
        return r;
}

static int handle_property_get_all(sd_bus_message *call, sd_bus_slot *slot, sd_bus_error *error)
{
        sd_bus_message *reply = NULL;
        const char *interface = NULL;
        const sd_bus_vtable *entry;
        int r = sd_bus_message_rewind(call, 1);
        if (r >= 0)
                r = sd_bus_message_read(call, "s", &interface);
        if (r >= 0 && strcmp(interface, slot->interface)) {
                sd_bus_error_set(error, SD_BUS_ERROR_UNKNOWN_INTERFACE, "Unknown interface");
                r = -ENOENT;
        }
        if (r < 0)
                return r;
        r = sd_bus_message_new_method_return(call, &reply);
        if (r < 0)
                return r;
        r = sd_bus_message_open_container(reply, 'a', "{sv}");
        for (entry = slot->vtable; r >= 0 && entry->type != _SD_BUS_VTABLE_END; entry++) {
                if ((entry->type != _SD_BUS_VTABLE_PROPERTY &&
                     entry->type != _SD_BUS_VTABLE_WRITABLE_PROPERTY) ||
                    (entry->flags & SD_BUS_VTABLE_HIDDEN))
                        continue;
                r = sd_bus_message_open_container(reply, 'e', "sv");
                if (r >= 0)
                        r = sd_bus_message_append(reply, "s", entry->x.property.member);
                if (r >= 0)
                        r = get_property(call, slot, entry, reply, error);
                if (r >= 0)
                        r = sd_bus_message_close_container(reply);
        }
        if (r >= 0)
                r = sd_bus_message_close_container(reply);
        if (r >= 0)
                r = sd_bus_send(NULL, reply, NULL);
        if (r >= 0)
                call->replied = 1;
        sd_bus_message_unref(reply);
        return r;
}

static int handle_property_set(sd_bus_message *call, sd_bus_slot *slot, sd_bus_error *error)
{
        sd_bus_message *reply = NULL, *value = NULL;
        sd_bus_slot *property_slot = NULL;
        const sd_bus_vtable *entry = NULL;
        const char *interface = NULL, *property = NULL, *signature;
        int r = sd_bus_message_rewind(call, 1);
        if (r >= 0)
                r = sd_bus_message_read(call, "ss", &interface, &property);
        if (r >= 0)
                r = sd_bus_compat_find_property(slot->bus, sd_bus_message_get_path(call),
                                                interface, property, &property_slot, &entry);
        if (r == 0) {
                sd_bus_error_set(error, SD_BUS_ERROR_UNKNOWN_PROPERTY, "Unknown property");
                r = -ENOENT;
        } else if (r > 0 && !entry->x.property.set) {
                sd_bus_error_set(error, SD_BUS_ERROR_PROPERTY_READ_ONLY, "Read-only property");
                r = -EPERM;
        }
        if (r < 0)
                return r;
        r = sd_bus_compat_message_child(call, &value);
        if (r < 0)
                return r;
        signature = sd_bus_message_get_signature(value, 1);
        if (!signature || strcmp(signature, entry->x.property.signature)) {
                sd_bus_error_set(error, SD_BUS_ERROR_INVALID_ARGS, "Property value has the wrong type");
                r = -EINVAL;
        } else {
                r = entry->x.property.set(slot->bus, sd_bus_message_get_path(call), interface,
                                          property, value, slot->userdata, error);
                if (r >= 0 && !sd_bus_message_at_end(value, 1)) {
                        sd_bus_error_set(error, SD_BUS_ERROR_INVALID_ARGS,
                                         "Property setter did not consume its value");
                        r = -EINVAL;
                }
        }
        sd_bus_message_unref(value);
        if (r < 0)
                return r;
        r = sd_bus_message_new_method_return(call, &reply);
        if (r >= 0)
                r = sd_bus_send(NULL, reply, NULL);
        if (r >= 0)
                call->replied = 1;
        sd_bus_message_unref(reply);
        return r;
}

int sd_bus_compat_object_dispatch(sd_bus_slot *slot, sd_bus_message *message)
{
        const char *member, *interface, *signature;
        const sd_bus_vtable *entry;
        sd_bus_error error = SD_BUS_ERROR_NULL;
        int r;

        if (!slot || !slot->active || !slot->vtable || slot->fallback ||
            !sd_bus_message_is_method_call(message, NULL, NULL) ||
            strcmp(slot->path, sd_bus_message_get_path(message)))
                return 0;
        interface = sd_bus_message_get_interface(message);
        member = sd_bus_message_get_member(message);
        signature = sd_bus_message_get_signature(message, 1);
        if (!interface || !member)
                return 0;

        if (!strcmp(interface, "org.freedesktop.DBus.Properties")) {
                int handled = 1;
                if (!strcmp(member, "Get") && !strcmp(signature, "ss"))
                        r = handle_property_get(message, slot, &error);
                else if (!strcmp(member, "GetAll") && !strcmp(signature, "s"))
                        r = handle_property_get_all(message, slot, &error);
                else if (!strcmp(member, "Set") && !strcmp(signature, "ssv"))
                        r = handle_property_set(message, slot, &error);
                else {
                        handled = 0;
                }
                if (!handled)
                        return 0;
                if (r < 0 && !message->replied) {
                        if (!sd_bus_error_is_set(&error))
                                sd_bus_error_set_errno(&error, r);
                        sd_bus_compat_reply_error(message,
                                                  sd_bus_error_is_set(&error) ? error.name : SD_BUS_ERROR_FAILED,
                                                  sd_bus_error_is_set(&error) ? error.message : "Property request failed");
                        sd_bus_error_free(&error);
                        return 1;
                }
                sd_bus_error_free(&error);
                return 1;
        }
        if (strcmp(interface, slot->interface))
                return 0;
        entry = find_method(slot, message);
        if (!entry)
                return 0;
        if (!entry->x.method.handler) {
                sd_bus_error_set(&error, SD_BUS_ERROR_NOT_SUPPORTED, "Method has no handler");
                r = -ENOTSUP;
        } else {
                sd_bus_message_rewind(message, 1);
                r = entry->x.method.handler(message, slot->userdata, &error);
        }
        if (r < 0) {
                if (!sd_bus_error_is_set(&error))
                        sd_bus_error_set_errno(&error, r);
                sd_bus_compat_reply_error(message, error.name, error.message);
        } else {
                reply_if_needed(message, (entry->flags & SD_BUS_VTABLE_METHOD_NO_REPLY) != 0);
        }
        sd_bus_error_free(&error);
        return 1;
}

int sd_bus_compat_dispatch_object(sd_bus *bus, sd_bus_message *message)
{
        int exact_path = 0;
        if (!bus || !sd_bus_message_is_method_call(message, NULL, NULL))
                return 0;

        for (sd_bus_slot *slot = bus->slots; slot; slot = slot->next) {
                sd_bus_error error = SD_BUS_ERROR_NULL;
                int r;
                if (!slot->active || !slot->linked || slot->kind != SD_BUS_SLOT_OBJECT ||
                    !object_path_matches(slot, sd_bus_message_get_path(message)))
                        continue;
                if (!slot->fallback)
                        exact_path = 1;
                if (slot->vtable)
                        continue;
                r = invoke_handler(bus, slot, message, &error);
                if (r != 0) {
                        if (r < 0) {
                                if (!sd_bus_error_is_set(&error))
                                        sd_bus_error_set_errno(&error, r);
                                sd_bus_compat_reply_error(message, error.name, error.message);
                        } else {
                                reply_if_needed(message, 0);
                        }
                        sd_bus_error_free(&error);
                        return 1;
                }
                sd_bus_error_free(&error);
        }

        for (sd_bus_slot *slot = bus->slots; slot; slot = slot->next) {
                int r;
                if (!slot->active || !slot->linked || slot->kind != SD_BUS_SLOT_OBJECT ||
                    !slot->vtable || strcmp(slot->path, sd_bus_message_get_path(message)))
                        continue;
                exact_path = 1;
                r = sd_bus_compat_object_dispatch(slot, message);
                if (r != 0)
                        return r;
        }

        if (sd_bus_message_get_expect_reply(message)) {
                if (exact_path)
                        sd_bus_compat_reply_error(message, SD_BUS_ERROR_UNKNOWN_METHOD, "Unknown method");
                else
                        sd_bus_compat_reply_error(message, SD_BUS_ERROR_UNKNOWN_OBJECT, "Unknown object");
        }
        return 1;
}

int sd_bus_emit_properties_changed_strv(sd_bus *bus, const char *path,
                                        const char *interface, char **names)
{
        sd_bus_message *signal = NULL;
        size_t count = 0;
        int r;
        if (!bus || bus->closed || !path || !interface)
                return -EINVAL;
        r = sd_bus_message_new_signal(bus, &signal, path, "org.freedesktop.DBus.Properties",
                                      "PropertiesChanged");
        if (r < 0)
                return r;
        r = sd_bus_message_append(signal, "s", interface);
        if (r >= 0)
                r = sd_bus_message_open_container(signal, 'a', "{sv}");
        if (r >= 0)
                r = sd_bus_message_close_container(signal);
        if (r >= 0)
                r = sd_bus_message_open_container(signal, 'a', "s");
        if (names) {
                while (names[count])
                        count++;
        }
        for (size_t i = 0; r >= 0 && i < count; i++)
                r = sd_bus_message_append_basic(signal, 's', names[i]);
        if (r >= 0)
                r = sd_bus_message_close_container(signal);
        if (r >= 0)
                r = sd_bus_send(bus, signal, NULL);
        sd_bus_message_unref(signal);
        return r;
}
