/* SPDX-License-Identifier: MIT */
#include "sd-bus-internal.h"

#include <errno.h>
#include <limits.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>

static int is_basic_type(char type)
{
        return type && strchr("ybnqiuxtdsogh", type) != NULL;
}

static int is_fixed_type(char type)
{
        return type && strchr("ybnqiuxd", type) != NULL;
}

static size_t basic_size(char type)
{
        switch (type) {
        case 'y': return sizeof(uint8_t);
        case 'b': return sizeof(dbus_bool_t);
        case 'n': return sizeof(int16_t);
        case 'q': return sizeof(uint16_t);
        case 'i': case 'h': return sizeof(int32_t);
        case 'u': return sizeof(uint32_t);
        case 'x': case 't': case 'd': return sizeof(uint64_t);
        default: return 0;
        }
}

static int signature_item_length(const char *signature, size_t position, size_t *length)
{
        char type;
        unsigned depth = 0;

        if (!signature || !length)
                return -EINVAL;
        position += strspn(signature + position, " \t\r\n");
        type = signature[position];
        if (!type)
                return -EINVAL;

        if (is_basic_type(type)) {
                *length = 1;
                return 0;
        }
        if (type == 'a') {
                size_t child_length;
                int r = signature_item_length(signature, position + 1, &child_length);
                if (r < 0)
                        return r;
                *length = child_length + 1;
                return 0;
        }
        if (type == '(' || type == '{') {
                char close = type == '(' ? ')' : '}';
                size_t i = position + 1;
                *length = 1;
                for (;;) {
                        size_t child_length;
                        int r;
                        i += strspn(signature + i, " \t\r\n");
                        if (signature[i] == close) {
                                *length += 1;
                                return 0;
                        }
                        if (!signature[i] || ++depth > SD_BUS_MAX_CONTAINERS)
                                return -EINVAL;
                        r = signature_item_length(signature, i, &child_length);
                        if (r < 0)
                                return r;
                        i += child_length;
                        *length += child_length;
                }
        }
        return -EINVAL;
}

static int valid_contents(const char *contents, int single)
{
        size_t position = 0;
        unsigned count = 0;

        if (!contents || !*contents)
                return single ? -EINVAL : 0;
        while (contents[position]) {
                size_t length;
                int r = signature_item_length(contents, position, &length);
                if (r < 0)
                        return r;
                position += length;
                if (++count > SD_BUS_MAX_CONTAINERS)
                        return -EINVAL;
        }
        return single && count != 1 ? -EINVAL : 0;
}

static void clear_array(sd_bus_message *message)
{
        free(message->array_buffer);
        message->array_buffer = NULL;
        message->array_buffer_size = 0;
}

static int ensure_read(sd_bus_message *message)
{
        if (!message || !message->dbus)
                return -EINVAL;
        if (!message->sealed)
                return -EBUSY;
        if (!message->read_initialized) {
                dbus_message_iter_init(message->dbus, &message->read_iter);
                message->read_initialized = 1;
                message->read_depth = 0;
        }
        return 0;
}

static int ensure_append(sd_bus_message *message)
{
        if (!message || !message->dbus)
                return -EINVAL;
        if (message->sealed)
                return -EBUSY;
        if (!message->append_initialized) {
                dbus_message_iter_init_append(message->dbus, &message->append_iter);
                message->append_initialized = 1;
                message->append_depth = 0;
        }
        return 0;
}

sd_bus_message *sd_bus_compat_message_wrap(sd_bus *bus, DBusMessage *dbus, int sealed)
{
        sd_bus_message *message;

        if (!bus || !dbus) {
                if (dbus)
                        dbus_message_unref(dbus);
                return NULL;
        }
        message = calloc(1, sizeof(*message));
        if (!message) {
                dbus_message_unref(dbus);
                return NULL;
        }
        message->refs = 1;
        message->bus = bus;
        message->dbus = dbus;
        message->sealed = sealed != 0;
        sd_bus_compat_bus_ref(bus);
        return message;
}

sd_bus_message *sd_bus_message_ref(sd_bus_message *message)
{
        if (message)
                message->refs++;
        return message;
}

sd_bus_message *sd_bus_message_unref(sd_bus_message *message)
{
        if (!message)
                return NULL;
        if (--message->refs > 0)
                return NULL;

        clear_array(message);
        free(message->peek_contents);
        free(message->signature_cache);
        sd_bus_error_free(&message->error);
        dbus_message_unref(message->dbus);
        sd_bus_compat_bus_unref(message->bus);
        free(message);
        return NULL;
}

int sd_bus_compat_message_child(sd_bus_message *parent, sd_bus_message **ret)
{
        sd_bus_message *child;
        int r;

        if (!ret || !parent)
                return -EINVAL;
        *ret = NULL;
        r = ensure_read(parent);
        if (r < 0)
                return r;
        if (dbus_message_iter_get_arg_type(&parent->read_iter) == DBUS_TYPE_INVALID)
                return -ENXIO;

        child = sd_bus_compat_message_wrap(parent->bus, dbus_message_ref(parent->dbus), 1);
        if (!child)
                return -ENOMEM;
        child->child = 1;
        child->read_iter = parent->read_iter;
        if (dbus_message_iter_get_arg_type(&child->read_iter) == DBUS_TYPE_ARRAY ||
            dbus_message_iter_get_arg_type(&child->read_iter) == DBUS_TYPE_VARIANT ||
            dbus_message_iter_get_arg_type(&child->read_iter) == DBUS_TYPE_STRUCT ||
            dbus_message_iter_get_arg_type(&child->read_iter) == DBUS_TYPE_DICT_ENTRY) {
                DBusMessageIter inside;
                dbus_message_iter_recurse(&child->read_iter, &inside);
                child->read_iter = inside;
        }
        child->read_initialized = 1;
        *ret = child;
        return 0;
}

void sd_bus_compat_message_clear_error(sd_bus_message *message)
{
        if (message)
                sd_bus_error_free(&message->error);
}

int sd_bus_message_new_method_call(sd_bus *bus, sd_bus_message **ret,
                                   const char *destination, const char *path,
                                   const char *interface, const char *member)
{
        DBusMessage *dbus;
        sd_bus_message *message;

        if (!ret || !bus || bus->closed || !path || !member)
                return -EINVAL;
        *ret = NULL;
        dbus = dbus_message_new_method_call(destination, path, interface, member);
        if (!dbus)
                return -ENOMEM;
        message = sd_bus_compat_message_wrap(bus, dbus, 0);
        if (!message)
                return -ENOMEM;
        *ret = message;
        return 0;
}

int sd_bus_message_new_method_return(sd_bus_message *call, sd_bus_message **ret)
{
        DBusMessage *dbus;
        sd_bus_message *message;

        if (!ret || !call || !call->bus || call->bus->closed)
                return -EINVAL;
        *ret = NULL;
        if (dbus_message_get_type(call->dbus) != DBUS_MESSAGE_TYPE_METHOD_CALL)
                return -EINVAL;
        dbus = dbus_message_new_method_return(call->dbus);
        if (!dbus)
                return -ENOMEM;
        message = sd_bus_compat_message_wrap(call->bus, dbus, 0);
        if (!message)
                return -ENOMEM;
        *ret = message;
        return 0;
}

int sd_bus_message_new_signal(sd_bus *bus, sd_bus_message **ret,
                              const char *path, const char *interface, const char *member)
{
        DBusMessage *dbus;
        sd_bus_message *message;

        if (!ret || !bus || bus->closed || !path || !interface || !member)
                return -EINVAL;
        *ret = NULL;
        dbus = dbus_message_new_signal(path, interface, member);
        if (!dbus)
                return -EINVAL;
        message = sd_bus_compat_message_wrap(bus, dbus, 0);
        if (!message)
                return -ENOMEM;
        *ret = message;
        return 0;
}

int sd_bus_message_rewind(sd_bus_message *message, int complete)
{
        int r;

        if (!message)
                return -EINVAL;
        r = ensure_read(message);
        if (r < 0)
                return r;
        clear_array(message);
        free(message->peek_contents);
        message->peek_contents = NULL;

        if (complete || message->read_depth == 0) {
                dbus_message_iter_init(message->dbus, &message->read_iter);
                message->read_depth = 0;
        } else {
                message->read_iter = message->read_container_start[message->read_depth];
        }
        return 0;
}

int sd_bus_message_peek_type(sd_bus_message *message, char *ret_type,
                             const char **ret_contents)
{
        char *signature = NULL;
        char type;
        int r;

        if (ret_type)
                *ret_type = 0;
        if (ret_contents)
                *ret_contents = NULL;
        r = ensure_read(message);
        if (r < 0)
                return r;
        type = (char)dbus_message_iter_get_arg_type(&message->read_iter);
        if (type == DBUS_TYPE_INVALID)
                return 0;
        if (ret_type)
                *ret_type = type;

        signature = dbus_message_iter_get_signature(&message->read_iter);
        if (!signature)
                return -ENOMEM;
        free(message->peek_contents);
        message->peek_contents = NULL;
        if (ret_contents) {
                if (type == DBUS_TYPE_ARRAY) {
                        message->peek_contents = strdup(signature + 1);
                } else if (type == DBUS_TYPE_VARIANT) {
                        message->peek_contents = strdup(signature);
                } else if (type == DBUS_TYPE_STRUCT || type == DBUS_TYPE_DICT_ENTRY) {
                        size_t length = strlen(signature);
                        if (length >= 2)
                                message->peek_contents = strndup(signature + 1, length - 2);
                        else
                                message->peek_contents = strdup("");
                }
                if ((type == DBUS_TYPE_ARRAY || type == DBUS_TYPE_VARIANT ||
                     type == DBUS_TYPE_STRUCT || type == DBUS_TYPE_DICT_ENTRY) &&
                    !message->peek_contents) {
                        dbus_free(signature);
                        return -ENOMEM;
                }
                *ret_contents = message->peek_contents;
        }
        dbus_free(signature);
        return 1;
}

int sd_bus_message_enter_container(sd_bus_message *message, char type,
                                   const char *contents)
{
        char actual = 0;
        const char *actual_contents = NULL;
        int r;

        r = sd_bus_message_peek_type(message, &actual, &actual_contents);
        if (r <= 0)
                return r;
        if (actual != type)
                return 0;
        if (contents && (!actual_contents || strcmp(contents, actual_contents)))
                return 0;
        if (message->read_depth >= SD_BUS_MAX_CONTAINERS)
                return -E2BIG;

        message->read_stack[message->read_depth] = message->read_iter;
        {
                DBusMessageIter inside;
                dbus_message_iter_recurse(&message->read_iter, &inside);
                message->read_iter = inside;
        }
        message->read_depth++;
        message->read_container_start[message->read_depth] = message->read_iter;
        clear_array(message);
        return 1;
}

int sd_bus_message_exit_container(sd_bus_message *message)
{
        if (!message)
                return -EINVAL;
        if (ensure_read(message) < 0)
                return -EBUSY;
        if (message->read_depth == 0)
                return -EINVAL;
        clear_array(message);
        message->read_depth--;
        message->read_iter = message->read_stack[message->read_depth];
        dbus_message_iter_next(&message->read_iter);
        return 0;
}

int sd_bus_message_read_basic(sd_bus_message *message, char type, void *ret)
{
        char actual;
        int r;

        if (!ret)
                return -EINVAL;
        r = ensure_read(message);
        if (r < 0)
                return r;
        actual = (char)dbus_message_iter_get_arg_type(&message->read_iter);
        if (actual == DBUS_TYPE_INVALID)
                return 0;
        if (actual != type || !is_basic_type(type))
                return -EBADF;

        clear_array(message);
        if (type == 's' || type == 'o' || type == 'g') {
                const char *value = NULL;
                dbus_message_iter_get_basic(&message->read_iter, &value);
                *(const char **)ret = value;
        } else if (type == 'b') {
                dbus_bool_t value = 0;
                dbus_message_iter_get_basic(&message->read_iter, &value);
                *(int *)ret = value != 0;
        } else {
                dbus_message_iter_get_basic(&message->read_iter, ret);
        }
        dbus_message_iter_next(&message->read_iter);
        return 1;
}

int sd_bus_message_read_array(sd_bus_message *message, char type,
                              const void **ret_ptr, size_t *ret_size)
{
        DBusMessageIter array;
        size_t element_size, count, i;
        unsigned char *buffer = NULL;
        int r;

        if (!ret_ptr || !ret_size)
                return -EINVAL;
        *ret_ptr = NULL;
        *ret_size = 0;
        r = ensure_read(message);
        if (r < 0)
                return r;
        if (dbus_message_iter_get_arg_type(&message->read_iter) == DBUS_TYPE_INVALID)
                return 0;
        if (dbus_message_iter_get_arg_type(&message->read_iter) != DBUS_TYPE_ARRAY ||
            dbus_message_iter_get_element_type(&message->read_iter) != type ||
            !is_fixed_type(type))
                return -EBADF;

        element_size = basic_size(type);
        count = (size_t)dbus_message_iter_get_element_count(&message->read_iter);
        if (count > SIZE_MAX / element_size)
                return -EOVERFLOW;
        clear_array(message);
        buffer = malloc(count ? count * element_size : 1);
        if (!buffer)
                return -ENOMEM;

        dbus_message_iter_recurse(&message->read_iter, &array);
        for (i = 0; i < count; i++) {
                if (type == 'b') {
                        dbus_bool_t value = 0;
                        dbus_message_iter_get_basic(&array, &value);
                        *(int *)(void *)(buffer + i * element_size) = value != 0;
                } else {
                        dbus_message_iter_get_basic(&array, buffer + i * element_size);
                }
                dbus_message_iter_next(&array);
        }
        dbus_message_iter_next(&message->read_iter);
        message->array_buffer = buffer;
        message->array_buffer_size = count * element_size;
        *ret_ptr = buffer;
        *ret_size = message->array_buffer_size;
        return 1;
}

int sd_bus_message_append_basic(sd_bus_message *message, char type, const void *value)
{
        int r;

        if (!value)
                return -EINVAL;
        r = ensure_append(message);
        if (r < 0)
                return r;
        if (!is_basic_type(type))
                return -EBADF;
        if (type == 's' || type == 'o' || type == 'g') {
                const char *string = (const char *)value;
                if (!string)
                        return -EINVAL;
                if (!dbus_message_iter_append_basic(&message->append_iter, type, &string))
                        return -ENOMEM;
        } else if (type == 'b') {
                dbus_bool_t boolean = *(const int *)value != 0;
                if (!dbus_message_iter_append_basic(&message->append_iter, type, &boolean))
                        return -ENOMEM;
        } else if (!dbus_message_iter_append_basic(&message->append_iter, type, value)) {
                return -ENOMEM;
        }
        return 0;
}

int sd_bus_message_append_array(sd_bus_message *message, char type,
                                const void *value, size_t size)
{
        size_t element_size, count;
        int r;

        r = ensure_append(message);
        if (r < 0)
                return r;
        if (!is_fixed_type(type))
                return -EBADF;
        element_size = basic_size(type);
        if (!element_size || size % element_size)
                return -EINVAL;
        count = size / element_size;
        if (count > INT_MAX || size > DBUS_MAXIMUM_ARRAY_LENGTH)
                return -EMSGSIZE;
        if (count && !value)
                return -EINVAL;
        if (!dbus_message_iter_append_fixed_array(&message->append_iter, type, value, (int)count))
                return -ENOMEM;
        return 0;
}

int sd_bus_message_open_container(sd_bus_message *message, char type, const char *contents)
{
        int r;

        r = ensure_append(message);
        if (r < 0)
                return r;
        if (message->append_depth >= SD_BUS_MAX_CONTAINERS)
                return -E2BIG;
        if (type == DBUS_TYPE_ARRAY || type == DBUS_TYPE_VARIANT) {
                r = valid_contents(contents, 1);
                if (r < 0)
                        return r;
        } else if (type == DBUS_TYPE_STRUCT || type == DBUS_TYPE_DICT_ENTRY) {
                r = valid_contents(contents, 0);
                if (r < 0)
                        return r;
        } else {
                return -EINVAL;
        }

        {
                DBusMessageIter inside;
                const char *dbus_contents =
                        (type == DBUS_TYPE_STRUCT || type == DBUS_TYPE_DICT_ENTRY)
                                ? NULL : contents;
                if (!dbus_message_iter_open_container(&message->append_iter, type, dbus_contents, &inside))
                        return -ENOMEM;
                message->append_stack[message->append_depth] = message->append_iter;
                message->append_iter = inside;
        }
        message->append_depth++;
        return 0;
}

int sd_bus_message_close_container(sd_bus_message *message)
{
        int r;

        r = ensure_append(message);
        if (r < 0)
                return r;
        if (message->append_depth == 0)
                return -EINVAL;
        message->append_depth--;
        if (!dbus_message_iter_close_container(&message->append_stack[message->append_depth],
                                               &message->append_iter))
                return -ENOMEM;
        message->append_iter = message->append_stack[message->append_depth];
        return 0;
}

int sd_bus_compat_message_appendv(sd_bus_message *message, const char *types, va_list ap)
{
        size_t position = 0;
        int r;

        if (!message || !types)
                return -EINVAL;
        r = ensure_append(message);
        if (r < 0)
                return r;
        while (types[position]) {
                char type = types[position];
                if (type == 'a') {
                        char element = types[position + 1];
                        if (element == 's') {
                                const char **strings = va_arg(ap, const char **);
                                size_t count = va_arg(ap, size_t);
                                r = sd_bus_message_open_container(message, 'a', "s");
                                if (r >= 0 && count && !strings)
                                        r = -EINVAL;
                                for (size_t i = 0; r >= 0 && i < count; i++)
                                        r = sd_bus_message_append_basic(message, 's', strings[i]);
                                if (r >= 0)
                                        r = sd_bus_message_close_container(message);
                                position += 2;
                        } else if (is_fixed_type(element)) {
                                const void *values = va_arg(ap, const void *);
                                size_t size = va_arg(ap, size_t);
                                r = sd_bus_message_append_array(message, element, values, size);
                                position += 2;
                        } else {
                                r = -ENOTSUP;
                                break;
                        }
                } else if (type == 's' || type == 'o' || type == 'g') {
                        const char *string = va_arg(ap, const char *);
                        r = sd_bus_message_append_basic(message, type, string);
                        position++;
                } else if (is_basic_type(type)) {
                        void *value = va_arg(ap, void *);
                        r = sd_bus_message_append_basic(message, type, value);
                        position++;
                } else {
                        r = -ENOTSUP;
                        break;
                }
                if (r < 0)
                        break;
        }
        return r;
}

int sd_bus_message_append(sd_bus_message *message, const char *types, ...)
{
        va_list ap;
        int r;
        va_start(ap, types);
        r = sd_bus_compat_message_appendv(message, types, ap);
        va_end(ap);
        return r;
}

int sd_bus_message_read(sd_bus_message *message, const char *types, ...)
{
        va_list ap;
        size_t position = 0;
        int r;

        if (!message || !types)
                return -EINVAL;
        r = ensure_read(message);
        if (r < 0)
                return r;
        va_start(ap, types);
        while (types[position]) {
                char type = types[position];
                if (type == 'a') {
                        char element = types[position + 1];
                        if (element == 's') {
                                const char ***strings_ret = va_arg(ap, const char ***);
                                size_t *count_ret = va_arg(ap, size_t *);
                                const char **strings = NULL;
                                size_t count = 0;
                                if (!strings_ret || !count_ret) {
                                        r = -EINVAL;
                                        break;
                                }
                                *strings_ret = NULL;
                                *count_ret = 0;
                                r = sd_bus_message_enter_container(message, 'a', "s");
                                if (r < 0)
                                        break;
                                count = (size_t)dbus_message_iter_get_element_count(&message->read_iter);
                                strings = calloc(count + 1, sizeof(*strings));
                                if (!strings) {
                                        r = -ENOMEM;
                                        break;
                                }
                                for (size_t i = 0; i < count; i++) {
                                        r = sd_bus_message_read_basic(message, 's', &strings[i]);
                                        if (r <= 0)
                                                break;
                                        strings[i] = strdup(strings[i]);
                                        if (!strings[i]) {
                                                r = -ENOMEM;
                                                break;
                                        }
                                }
                                if (r > 0)
                                        r = sd_bus_message_exit_container(message);
                                if (r < 0) {
                                        for (size_t i = 0; i < count; i++)
                                                free((void *)strings[i]);
                                        free(strings);
                                        break;
                                }
                                *strings_ret = strings;
                                *count_ret = count;
                                position += 2;
                        } else if (is_fixed_type(element)) {
                                const void **values_ret = va_arg(ap, const void **);
                                size_t *size_ret = va_arg(ap, size_t *);
                                r = sd_bus_message_read_array(message, element, values_ret, size_ret);
                                position += 2;
                        } else {
                                r = -ENOTSUP;
                                break;
                        }
                } else if (type == 's' || type == 'o' || type == 'g') {
                        const char **string_ret = va_arg(ap, const char **);
                        r = sd_bus_message_read_basic(message, type, string_ret);
                        position++;
                } else if (is_basic_type(type)) {
                        void *value_ret = va_arg(ap, void *);
                        r = sd_bus_message_read_basic(message, type, value_ret);
                        position++;
                } else {
                        r = -ENOTSUP;
                        break;
                }
                if (r <= 0)
                        break;
        }
        va_end(ap);
        return r;
}

int sd_bus_message_skip(sd_bus_message *message, const char *types)
{
        size_t position = 0;
        int r;

        if (!message || !types)
                return -EINVAL;
        r = ensure_read(message);
        if (r < 0)
                return r;
        while (types[position]) {
                size_t expected_length, actual_length;
                char *actual;
                int item_r = signature_item_length(types, position, &expected_length);
                if (item_r < 0)
                        return item_r;
                if (dbus_message_iter_get_arg_type(&message->read_iter) == DBUS_TYPE_INVALID)
                        return 0;
                actual = dbus_message_iter_get_signature(&message->read_iter);
                if (!actual)
                        return -ENOMEM;
                actual_length = strlen(actual);
                dbus_free(actual);
                if (actual_length != expected_length || strncmp(types + position, actual, expected_length))
                        return -EBADF;
                clear_array(message);
                dbus_message_iter_next(&message->read_iter);
                position += expected_length;
        }
        return position ? 1 : 0;
}

int sd_bus_message_at_end(sd_bus_message *message, int complete)
{
        int r = ensure_read(message);
        if (r < 0)
                return r;
        if (dbus_message_iter_get_arg_type(&message->read_iter) != DBUS_TYPE_INVALID)
                return 0;
        return !complete || message->read_depth == 0;
}

const char *sd_bus_message_get_path(sd_bus_message *message)
{
        return message && message->dbus ? dbus_message_get_path(message->dbus) : NULL;
}

const char *sd_bus_message_get_interface(sd_bus_message *message)
{
        return message && message->dbus ? dbus_message_get_interface(message->dbus) : NULL;
}

const char *sd_bus_message_get_member(sd_bus_message *message)
{
        return message && message->dbus ? dbus_message_get_member(message->dbus) : NULL;
}

const char *sd_bus_message_get_sender(sd_bus_message *message)
{
        return message && message->dbus ? dbus_message_get_sender(message->dbus) : NULL;
}

const char *sd_bus_message_get_signature(sd_bus_message *message, int complete)
{
        char *signature;

        if (!message || !message->dbus)
                return NULL;
        if (!message->child && complete)
                return dbus_message_get_signature(message->dbus);
        if (!message->read_initialized)
                return dbus_message_get_signature(message->dbus);
        if (dbus_message_iter_get_arg_type(&message->read_iter) == DBUS_TYPE_INVALID) {
                free(message->signature_cache);
                message->signature_cache = strdup("");
                return message->signature_cache;
        }
        signature = dbus_message_iter_get_signature(&message->read_iter);
        if (!signature)
                return NULL;
        free(message->signature_cache);
        message->signature_cache = strdup(signature);
        dbus_free(signature);
        return message->signature_cache;
}

int sd_bus_message_get_type(sd_bus_message *message, uint8_t *ret)
{
        if (!message || !message->dbus)
                return -EINVAL;
        if (ret)
                *ret = (uint8_t)dbus_message_get_type(message->dbus);
        return 0;
}

const sd_bus_error *sd_bus_message_get_error(sd_bus_message *message)
{
        const char *name;
        const char *text = "";
        DBusMessageIter iter;

        if (!message || !message->dbus ||
            dbus_message_get_type(message->dbus) != DBUS_MESSAGE_TYPE_ERROR)
                return NULL;
        if (sd_bus_error_is_set(&message->error))
                return &message->error;

        name = dbus_message_get_error_name(message->dbus);
        if (!name)
                name = SD_BUS_ERROR_FAILED;
        dbus_message_iter_init(message->dbus, &iter);
        if (dbus_message_iter_get_arg_type(&iter) == DBUS_TYPE_STRING)
                dbus_message_iter_get_basic(&iter, &text);
        if (sd_bus_error_set(&message->error, name, text ? text : "") < 0)
                return NULL;
        return &message->error;
}

int sd_bus_message_is_method_error(sd_bus_message *message, const char *name)
{
        if (!message || !message->dbus ||
            dbus_message_get_type(message->dbus) != DBUS_MESSAGE_TYPE_ERROR)
                return 0;
        return !name || !strcmp(dbus_message_get_error_name(message->dbus), name);
}

int sd_bus_message_is_method_call(sd_bus_message *message, const char *interface, const char *member)
{
        if (!message || !message->dbus ||
            dbus_message_get_type(message->dbus) != DBUS_MESSAGE_TYPE_METHOD_CALL)
                return 0;
        if (interface && strcmp(dbus_message_get_interface(message->dbus), interface))
                return 0;
        if (member && strcmp(dbus_message_get_member(message->dbus), member))
                return 0;
        return 1;
}

int sd_bus_message_is_signal(sd_bus_message *message, const char *interface, const char *member)
{
        if (!message || !message->dbus || dbus_message_get_type(message->dbus) != DBUS_MESSAGE_TYPE_SIGNAL)
                return 0;
        if (interface && strcmp(dbus_message_get_interface(message->dbus), interface))
                return 0;
        if (member && strcmp(dbus_message_get_member(message->dbus), member))
                return 0;
        return 1;
}

int sd_bus_message_get_expect_reply(sd_bus_message *message)
{
        if (!message || !message->dbus ||
            dbus_message_get_type(message->dbus) != DBUS_MESSAGE_TYPE_METHOD_CALL)
                return 0;
        return !dbus_message_get_no_reply(message->dbus);
}

int sd_bus_message_set_expect_reply(sd_bus_message *message, int expect_reply)
{
        if (!message || message->sealed ||
            dbus_message_get_type(message->dbus) != DBUS_MESSAGE_TYPE_METHOD_CALL)
                return -EBUSY;
        dbus_message_set_no_reply(message->dbus, !expect_reply);
        return 0;
}

int sd_bus_message_get_allow_interactive_authorization(sd_bus_message *message)
{
        return message && message->dbus &&
               dbus_message_get_allow_interactive_authorization(message->dbus) != 0;
}

int sd_bus_message_set_allow_interactive_authorization(sd_bus_message *message, int allow)
{
        if (!message || message->sealed)
                return -EBUSY;
        dbus_message_set_allow_interactive_authorization(message->dbus, allow != 0);
        return 0;
}

int sd_bus_message_set_auto_start(sd_bus_message *message, int auto_start)
{
        if (!message || message->sealed)
                return -EBUSY;
        dbus_message_set_auto_start(message->dbus, auto_start != 0);
        return 0;
}
