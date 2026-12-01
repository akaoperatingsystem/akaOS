/* SPDX-License-Identifier: MIT */
#ifndef AKAOS_SD_BUS_COMPAT_H
#define AKAOS_SD_BUS_COMPAT_H

/*
 * A libdbus-backed subset of the sd-bus ABI used by akaOS/Cutefish.
 * This is intentionally source/ABI compatible for the declarations below;
 * it is not a replacement for the complete libsystemd API.
 */

#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(__GNUC__) || defined(__clang__)
#define SD_BUS_EXPORT __attribute__((visibility("default")))
#else
#define SD_BUS_EXPORT
#endif

typedef struct sd_bus sd_bus;
typedef struct sd_bus_message sd_bus_message;
typedef struct sd_bus_slot sd_bus_slot;
typedef struct sd_bus_vtable sd_bus_vtable;

typedef struct sd_bus_error {
        const char *name;
        const char *message;
        int need_free;
} sd_bus_error;

typedef int (*sd_bus_message_handler_t)(sd_bus_message *message, void *userdata,
                                        sd_bus_error *error);
typedef int (*sd_bus_property_get_t)(sd_bus *bus, const char *path,
                                     const char *interface, const char *property,
                                     sd_bus_message *reply, void *userdata,
                                     sd_bus_error *error);
typedef int (*sd_bus_property_set_t)(sd_bus *bus, const char *path,
                                     const char *interface, const char *property,
                                     sd_bus_message *value, void *userdata,
                                     sd_bus_error *error);
typedef void (*sd_bus_destroy_t)(void *userdata);

#define SD_BUS_ERROR_MAKE_CONST(name, message) \
        ((const sd_bus_error) { (name), (message), 0 })
#define SD_BUS_ERROR_NULL SD_BUS_ERROR_MAKE_CONST(NULL, NULL)

#define SD_BUS_ERROR_FAILED             "org.freedesktop.DBus.Error.Failed"
#define SD_BUS_ERROR_NO_MEMORY          "org.freedesktop.DBus.Error.NoMemory"
#define SD_BUS_ERROR_SERVICE_UNKNOWN    "org.freedesktop.DBus.Error.ServiceUnknown"
#define SD_BUS_ERROR_NAME_HAS_NO_OWNER  "org.freedesktop.DBus.Error.NameHasNoOwner"
#define SD_BUS_ERROR_NO_REPLY           "org.freedesktop.DBus.Error.NoReply"
#define SD_BUS_ERROR_IO_ERROR           "org.freedesktop.DBus.Error.IOError"
#define SD_BUS_ERROR_BAD_ADDRESS        "org.freedesktop.DBus.Error.BadAddress"
#define SD_BUS_ERROR_NOT_SUPPORTED      "org.freedesktop.DBus.Error.NotSupported"
#define SD_BUS_ERROR_LIMITS_EXCEEDED    "org.freedesktop.DBus.Error.LimitsExceeded"
#define SD_BUS_ERROR_ACCESS_DENIED      "org.freedesktop.DBus.Error.AccessDenied"
#define SD_BUS_ERROR_AUTH_FAILED        "org.freedesktop.DBus.Error.AuthFailed"
#define SD_BUS_ERROR_NO_SERVER          "org.freedesktop.DBus.Error.NoServer"
#define SD_BUS_ERROR_TIMEOUT            "org.freedesktop.DBus.Error.Timeout"
#define SD_BUS_ERROR_NO_NETWORK         "org.freedesktop.DBus.Error.NoNetwork"
#define SD_BUS_ERROR_ADDRESS_IN_USE     "org.freedesktop.DBus.Error.AddressInUse"
#define SD_BUS_ERROR_DISCONNECTED       "org.freedesktop.DBus.Error.Disconnected"
#define SD_BUS_ERROR_INVALID_ARGS       "org.freedesktop.DBus.Error.InvalidArgs"
#define SD_BUS_ERROR_FILE_NOT_FOUND     "org.freedesktop.DBus.Error.FileNotFound"
#define SD_BUS_ERROR_FILE_EXISTS        "org.freedesktop.DBus.Error.FileExists"
#define SD_BUS_ERROR_UNKNOWN_METHOD     "org.freedesktop.DBus.Error.UnknownMethod"
#define SD_BUS_ERROR_UNKNOWN_OBJECT     "org.freedesktop.DBus.Error.UnknownObject"
#define SD_BUS_ERROR_UNKNOWN_INTERFACE  "org.freedesktop.DBus.Error.UnknownInterface"
#define SD_BUS_ERROR_UNKNOWN_PROPERTY   "org.freedesktop.DBus.Error.UnknownProperty"
#define SD_BUS_ERROR_PROPERTY_READ_ONLY "org.freedesktop.DBus.Error.PropertyReadOnly"
#define SD_BUS_ERROR_INVALID_SIGNATURE  "org.freedesktop.DBus.Error.InvalidSignature"

#define SD_BUS_DEFAULT_TIMEOUT_USEC (25ULL * 1000000ULL)

enum {
        SD_BUS_MESSAGE_INVALID = 0,
        SD_BUS_MESSAGE_METHOD_CALL = 1,
        SD_BUS_MESSAGE_METHOD_RETURN = 2,
        SD_BUS_MESSAGE_METHOD_ERROR = 3,
        SD_BUS_MESSAGE_SIGNAL = 4,
};

#define SD_BUS_NAME_ALLOW_REPLACEMENT (1ULL << 0)
#define SD_BUS_NAME_REPLACE_EXISTING  (1ULL << 1)
#define SD_BUS_NAME_QUEUE             (1ULL << 2)

SD_BUS_EXPORT int sd_bus_open_user(sd_bus **ret);
SD_BUS_EXPORT int sd_bus_open_system(sd_bus **ret);
SD_BUS_EXPORT int sd_bus_flush(sd_bus *bus);
SD_BUS_EXPORT int sd_bus_flush_close_unref(sd_bus *bus);
SD_BUS_EXPORT int sd_bus_get_fd(sd_bus *bus);
SD_BUS_EXPORT int sd_bus_get_events(sd_bus *bus);
SD_BUS_EXPORT int sd_bus_get_timeout(sd_bus *bus, uint64_t *ret);
SD_BUS_EXPORT int sd_bus_get_unique_name(sd_bus *bus, const char **ret);
SD_BUS_EXPORT int sd_bus_get_process(sd_bus *bus, const char *name, pid_t *ret);
SD_BUS_EXPORT int sd_bus_process(sd_bus *bus, sd_bus_message **ret);
SD_BUS_EXPORT int sd_bus_wait(sd_bus *bus, uint64_t timeout_usec);

SD_BUS_EXPORT int sd_bus_request_name(sd_bus *bus, const char *name, uint64_t flags);
SD_BUS_EXPORT int sd_bus_release_name(sd_bus *bus, const char *name);

SD_BUS_EXPORT int sd_bus_message_new_method_call(sd_bus *bus, sd_bus_message **ret,
                                                  const char *destination,
                                                  const char *path,
                                                  const char *interface,
                                                  const char *member);
SD_BUS_EXPORT int sd_bus_message_new_method_return(sd_bus_message *call,
                                                    sd_bus_message **ret);
SD_BUS_EXPORT int sd_bus_message_new_signal(sd_bus *bus, sd_bus_message **ret,
                                             const char *path, const char *interface,
                                             const char *member);
SD_BUS_EXPORT sd_bus_message *sd_bus_message_ref(sd_bus_message *message);
SD_BUS_EXPORT sd_bus_message *sd_bus_message_unref(sd_bus_message *message);
SD_BUS_EXPORT int sd_bus_message_rewind(sd_bus_message *message, int complete);
SD_BUS_EXPORT int sd_bus_message_peek_type(sd_bus_message *message, char *ret_type,
                                           const char **ret_contents);
SD_BUS_EXPORT int sd_bus_message_enter_container(sd_bus_message *message, char type,
                                                 const char *contents);
SD_BUS_EXPORT int sd_bus_message_exit_container(sd_bus_message *message);
SD_BUS_EXPORT int sd_bus_message_read_basic(sd_bus_message *message, char type,
                                            void *ret);
SD_BUS_EXPORT int sd_bus_message_read_array(sd_bus_message *message, char type,
                                            const void **ret_ptr, size_t *ret_size);
SD_BUS_EXPORT int sd_bus_message_append_basic(sd_bus_message *message, char type,
                                              const void *value);
SD_BUS_EXPORT int sd_bus_message_append_array(sd_bus_message *message, char type,
                                              const void *value, size_t size);
SD_BUS_EXPORT int sd_bus_message_open_container(sd_bus_message *message, char type,
                                                const char *contents);
SD_BUS_EXPORT int sd_bus_message_close_container(sd_bus_message *message);
SD_BUS_EXPORT int sd_bus_message_append(sd_bus_message *message, const char *types, ...);
SD_BUS_EXPORT int sd_bus_message_read(sd_bus_message *message, const char *types, ...);
SD_BUS_EXPORT int sd_bus_message_skip(sd_bus_message *message, const char *types);
SD_BUS_EXPORT int sd_bus_message_at_end(sd_bus_message *message, int complete);
SD_BUS_EXPORT const char *sd_bus_message_get_path(sd_bus_message *message);
SD_BUS_EXPORT const char *sd_bus_message_get_interface(sd_bus_message *message);
SD_BUS_EXPORT const char *sd_bus_message_get_member(sd_bus_message *message);
SD_BUS_EXPORT const char *sd_bus_message_get_sender(sd_bus_message *message);
SD_BUS_EXPORT const char *sd_bus_message_get_signature(sd_bus_message *message, int complete);
SD_BUS_EXPORT int sd_bus_message_get_type(sd_bus_message *message, uint8_t *ret);
SD_BUS_EXPORT const sd_bus_error *sd_bus_message_get_error(sd_bus_message *message);
SD_BUS_EXPORT int sd_bus_message_is_method_error(sd_bus_message *message,
                                                 const char *name);
SD_BUS_EXPORT int sd_bus_message_get_expect_reply(sd_bus_message *message);
SD_BUS_EXPORT int sd_bus_message_set_expect_reply(sd_bus_message *message, int expect_reply);
SD_BUS_EXPORT int sd_bus_message_get_allow_interactive_authorization(sd_bus_message *message);
SD_BUS_EXPORT int sd_bus_message_set_allow_interactive_authorization(sd_bus_message *message,
                                                                     int allow);
SD_BUS_EXPORT int sd_bus_message_set_auto_start(sd_bus_message *message, int auto_start);
SD_BUS_EXPORT int sd_bus_message_is_method_call(sd_bus_message *message,
                                                const char *interface, const char *member);
SD_BUS_EXPORT int sd_bus_message_is_signal(sd_bus_message *message,
                                           const char *interface, const char *member);

SD_BUS_EXPORT int sd_bus_send(sd_bus *bus, sd_bus_message *message, uint64_t *ret_cookie);
SD_BUS_EXPORT int sd_bus_call(sd_bus *bus, sd_bus_message *message, uint64_t usec,
                              sd_bus_error *ret_error, sd_bus_message **ret_reply);
SD_BUS_EXPORT int sd_bus_call_async(sd_bus *bus, sd_bus_slot **ret_slot,
                                    sd_bus_message *message,
                                    sd_bus_message_handler_t callback,
                                    void *userdata, uint64_t usec);
SD_BUS_EXPORT int sd_bus_call_method_async(sd_bus *bus, sd_bus_slot **ret_slot,
                                           const char *destination, const char *path,
                                           const char *interface, const char *member,
                                           sd_bus_message_handler_t callback,
                                           void *userdata, const char *types, ...);
SD_BUS_EXPORT int sd_bus_reply_method_return(sd_bus_message *call, const char *types, ...);
SD_BUS_EXPORT int sd_bus_reply_method_errorf(sd_bus_message *call, const char *name,
                                             const char *format, ...);
SD_BUS_EXPORT int sd_bus_emit_properties_changed_strv(sd_bus *bus, const char *path,
                                                      const char *interface, char **names);

SD_BUS_EXPORT int sd_bus_add_match_async(sd_bus *bus, sd_bus_slot **ret_slot,
                                         const char *rule,
                                         sd_bus_message_handler_t callback,
                                         sd_bus_message_handler_t install_callback,
                                         void *userdata);
SD_BUS_EXPORT int sd_bus_match_signal_async(sd_bus *bus, sd_bus_slot **ret_slot,
                                            const char *sender, const char *path,
                                            const char *interface, const char *member,
                                            sd_bus_message_handler_t match_callback,
                                            sd_bus_message_handler_t install_callback,
                                            void *userdata);
SD_BUS_EXPORT int sd_bus_add_object_vtable(sd_bus *bus, sd_bus_slot **ret_slot,
                                           const char *path, const char *interface,
                                           const sd_bus_vtable *vtable, void *userdata);
SD_BUS_EXPORT int sd_bus_add_object(sd_bus *bus, sd_bus_slot **ret_slot,
                                    const char *path, sd_bus_message_handler_t callback,
                                    void *userdata);
SD_BUS_EXPORT int sd_bus_add_fallback(sd_bus *bus, sd_bus_slot **ret_slot,
                                      const char *path, sd_bus_message_handler_t callback,
                                      void *userdata);
SD_BUS_EXPORT sd_bus_slot *sd_bus_slot_ref(sd_bus_slot *slot);
SD_BUS_EXPORT sd_bus_slot *sd_bus_slot_unref(sd_bus_slot *slot);
SD_BUS_EXPORT int sd_bus_slot_set_destroy_callback(sd_bus_slot *slot,
                                                   sd_bus_destroy_t callback);
SD_BUS_EXPORT int sd_bus_slot_set_floating(sd_bus_slot *slot, int floating);

SD_BUS_EXPORT void sd_bus_error_free(sd_bus_error *error);
SD_BUS_EXPORT int sd_bus_error_set(sd_bus_error *error, const char *name,
                                   const char *message);
SD_BUS_EXPORT int sd_bus_error_set_const(sd_bus_error *error, const char *name,
                                         const char *message);
SD_BUS_EXPORT int sd_bus_error_set_errno(sd_bus_error *error, int error_number);
SD_BUS_EXPORT int sd_bus_error_get_errno(const sd_bus_error *error);
SD_BUS_EXPORT int sd_bus_error_is_set(const sd_bus_error *error);
SD_BUS_EXPORT int sd_bus_error_has_name(const sd_bus_error *error, const char *name);
SD_BUS_EXPORT int sd_bus_error_copy(sd_bus_error *dest, const sd_bus_error *source);
SD_BUS_EXPORT int sd_bus_error_move(sd_bus_error *dest, sd_bus_error *source);

/* vtable ABI and constants from the libsystemd sd-bus-vtable interface. */
enum {
        _SD_BUS_VTABLE_START = '<',
        _SD_BUS_VTABLE_END = '>',
        _SD_BUS_VTABLE_METHOD = 'M',
        _SD_BUS_VTABLE_SIGNAL = 'S',
        _SD_BUS_VTABLE_PROPERTY = 'P',
        _SD_BUS_VTABLE_WRITABLE_PROPERTY = 'W',
};

#define SD_BUS_VTABLE_DEPRECATED                  (1ULL << 0)
#define SD_BUS_VTABLE_HIDDEN                      (1ULL << 1)
#define SD_BUS_VTABLE_UNPRIVILEGED                (1ULL << 2)
#define SD_BUS_VTABLE_METHOD_NO_REPLY             (1ULL << 3)
#define SD_BUS_VTABLE_PROPERTY_CONST              (1ULL << 4)
#define SD_BUS_VTABLE_PROPERTY_EMITS_CHANGE       (1ULL << 5)
#define SD_BUS_VTABLE_PROPERTY_EMITS_INVALIDATION (1ULL << 6)
#define SD_BUS_VTABLE_PROPERTY_EXPLICIT           (1ULL << 7)
#define SD_BUS_VTABLE_SENSITIVE                   (1ULL << 8)
#define SD_BUS_VTABLE_ABSOLUTE_OFFSET             (1ULL << 9)
#define SD_BUS_VTABLE_CAPABILITY(x) \
        ((uint64_t) (((x) + 1) & 0xFFFF) << 40)
#define _SD_BUS_VTABLE_PARAM_NAMES (1 << 0)

SD_BUS_EXPORT extern const unsigned sd_bus_object_vtable_format;

struct sd_bus_vtable {
        uint8_t type : 8;
        uint64_t flags : 56;
        union {
                struct {
                        size_t element_size;
                        uint64_t features;
                        const unsigned *vtable_format_reference;
                } start;
                struct {
                        size_t _reserved;
                } end;
                struct {
                        const char *member;
                        const char *signature;
                        const char *result;
                        sd_bus_message_handler_t handler;
                        size_t offset;
                        const char *names;
                } method;
                struct {
                        const char *member;
                        const char *signature;
                        const char *names;
                } signal;
                struct {
                        const char *member;
                        const char *signature;
                        sd_bus_property_get_t get;
                        sd_bus_property_set_t set;
                        size_t offset;
                } property;
        } x;
};

#define SD_BUS_VTABLE_START(flg) \
        { .type = _SD_BUS_VTABLE_START, .flags = (flg), \
          .x = { .start = { .element_size = sizeof(sd_bus_vtable), \
                            .features = _SD_BUS_VTABLE_PARAM_NAMES, \
                            .vtable_format_reference = &sd_bus_object_vtable_format } } }
#define SD_BUS_PARAM(x) #x "\0"
#define SD_BUS_METHOD_WITH_NAMES_OFFSET(m, sig, in_names, res, out_names, cb, off, flg) \
        { .type = _SD_BUS_VTABLE_METHOD, .flags = (flg), \
          .x = { .method = { .member = (m), .signature = (sig), \
                             .result = (res), .handler = (cb), \
                             .offset = (off), .names = in_names out_names } } }
#define SD_BUS_METHOD_WITH_OFFSET(m, sig, res, cb, off, flg) \
        SD_BUS_METHOD_WITH_NAMES_OFFSET(m, sig, "", res, "", cb, off, flg)
#define SD_BUS_METHOD_WITH_NAMES(m, sig, in_names, res, out_names, cb, flg) \
        SD_BUS_METHOD_WITH_NAMES_OFFSET(m, sig, in_names, res, out_names, cb, 0, flg)
#define SD_BUS_METHOD(m, sig, res, cb, flg) \
        SD_BUS_METHOD_WITH_NAMES_OFFSET(m, sig, "", res, "", cb, 0, flg)
#define SD_BUS_SIGNAL_WITH_NAMES(m, sig, out_names, flg) \
        { .type = _SD_BUS_VTABLE_SIGNAL, .flags = (flg), \
          .x = { .signal = { .member = (m), .signature = (sig), \
                             .names = (out_names) } } }
#define SD_BUS_SIGNAL(m, sig, flg) \
        SD_BUS_SIGNAL_WITH_NAMES(m, sig, "", flg)
#define SD_BUS_PROPERTY(m, sig, getter, off, flg) \
        { .type = _SD_BUS_VTABLE_PROPERTY, .flags = (flg), \
          .x = { .property = { .member = (m), .signature = (sig), \
                               .get = (getter), .set = NULL, .offset = (off) } } }
#define SD_BUS_WRITABLE_PROPERTY(m, sig, getter, setter, off, flg) \
        { .type = _SD_BUS_VTABLE_WRITABLE_PROPERTY, .flags = (flg), \
          .x = { .property = { .member = (m), .signature = (sig), \
                               .get = (getter), .set = (setter), .offset = (off) } } }
#define SD_BUS_VTABLE_END \
        { .type = _SD_BUS_VTABLE_END, .flags = 0, .x = { .end = { ._reserved = 0 } } }

#ifdef __cplusplus
}
#endif

#endif /* AKAOS_SD_BUS_COMPAT_H */
