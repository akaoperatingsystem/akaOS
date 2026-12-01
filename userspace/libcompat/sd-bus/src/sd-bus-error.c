/* SPDX-License-Identifier: MIT */
#include "sd-bus-internal.h"

#include <errno.h>
#include <stdlib.h>
#include <string.h>

const char *sd_bus_compat_strerror(int number)
{
        const char *message;
        if (number < 0)
                number = -number;
        message = strerror(number);
        return message ? message : "Unknown error";
}

void sd_bus_error_free(sd_bus_error *error)
{
        if (!error)
                return;
        if (error->need_free) {
                free((void *)error->name);
                free((void *)error->message);
        }
        *error = SD_BUS_ERROR_NULL;
}

int sd_bus_error_set(sd_bus_error *error, const char *name, const char *message)
{
        char *name_copy, *message_copy;

        if (!error || !name)
                return -EINVAL;
        if (!message)
                message = "";
        name_copy = strdup(name);
        message_copy = strdup(message);
        if (!name_copy || !message_copy) {
                free(name_copy);
                free(message_copy);
                return -ENOMEM;
        }
        sd_bus_error_free(error);
        error->name = name_copy;
        error->message = message_copy;
        error->need_free = 1;
        return 0;
}

int sd_bus_error_set_const(sd_bus_error *error, const char *name, const char *message)
{
        if (!error || !name)
                return -EINVAL;
        sd_bus_error_free(error);
        error->name = name;
        error->message = message ? message : "";
        error->need_free = 0;
        return 0;
}

int sd_bus_error_set_errno(sd_bus_error *error, int error_number)
{
        const char *name;
        if (!error)
                return -EINVAL;
        if (error_number == 0)
                error_number = EINVAL;
        if (error_number > 0)
                error_number = -error_number;

        switch (-error_number) {
        case ENOMEM: name = SD_BUS_ERROR_NO_MEMORY; break;
        case EINVAL:
        case EFAULT: name = SD_BUS_ERROR_INVALID_ARGS; break;
        case ENOSYS:
        case EOPNOTSUPP: name = SD_BUS_ERROR_NOT_SUPPORTED; break;
        case ETIMEDOUT: name = SD_BUS_ERROR_TIMEOUT; break;
        case ECONNREFUSED:
        case ENOENT: name = SD_BUS_ERROR_NO_SERVER; break;
        case EACCES:
        case EPERM: name = SD_BUS_ERROR_ACCESS_DENIED; break;
        case EEXIST:
        case EADDRINUSE: name = SD_BUS_ERROR_ADDRESS_IN_USE; break;
        case ECONNRESET:
        case ECONNABORTED:
        case ENOTCONN:
        case EPIPE:
        case ESHUTDOWN: name = SD_BUS_ERROR_DISCONNECTED; break;
        case EBADF:
        case EIO: name = SD_BUS_ERROR_IO_ERROR; break;
        case E2BIG:
        case EMFILE:
        case ENFILE:
        case ENOBUFS: name = SD_BUS_ERROR_LIMITS_EXCEEDED; break;
        default: name = SD_BUS_ERROR_FAILED; break;
        }
        return sd_bus_error_set(error, name, sd_bus_compat_strerror(error_number));
}

int sd_bus_error_get_errno(const sd_bus_error *error)
{
        if (!sd_bus_error_is_set(error))
                return 0;
        if (!strcmp(error->name, SD_BUS_ERROR_NO_MEMORY)) return -ENOMEM;
        if (!strcmp(error->name, SD_BUS_ERROR_INVALID_ARGS)) return -EINVAL;
        if (!strcmp(error->name, SD_BUS_ERROR_NOT_SUPPORTED)) return -EOPNOTSUPP;
        if (!strcmp(error->name, SD_BUS_ERROR_LIMITS_EXCEEDED)) return -EMFILE;
        if (!strcmp(error->name, SD_BUS_ERROR_ACCESS_DENIED)) return -EACCES;
        if (!strcmp(error->name, SD_BUS_ERROR_AUTH_FAILED)) return -EACCES;
        if (!strcmp(error->name, SD_BUS_ERROR_NO_SERVER)) return -ECONNREFUSED;
        if (!strcmp(error->name, SD_BUS_ERROR_NO_REPLY)) return -ETIMEDOUT;
        if (!strcmp(error->name, SD_BUS_ERROR_TIMEOUT)) return -ETIMEDOUT;
        if (!strcmp(error->name, SD_BUS_ERROR_SERVICE_UNKNOWN)) return -EHOSTUNREACH;
        if (!strcmp(error->name, SD_BUS_ERROR_NAME_HAS_NO_OWNER)) return -ESRCH;
        if (!strcmp(error->name, SD_BUS_ERROR_DISCONNECTED)) return -ECONNRESET;
        if (!strcmp(error->name, SD_BUS_ERROR_ADDRESS_IN_USE)) return -EADDRINUSE;
        if (!strcmp(error->name, SD_BUS_ERROR_FILE_EXISTS)) return -EEXIST;
        if (!strcmp(error->name, SD_BUS_ERROR_FILE_NOT_FOUND)) return -ENOENT;
        if (!strcmp(error->name, SD_BUS_ERROR_IO_ERROR)) return -EIO;
        if (!strcmp(error->name, SD_BUS_ERROR_FAILED)) return -EIO;
        return -EIO;
}

int sd_bus_error_is_set(const sd_bus_error *error)
{
        return error && error->name != NULL;
}

int sd_bus_error_has_name(const sd_bus_error *error, const char *name)
{
        return error && name && error->name && !strcmp(error->name, name);
}

int sd_bus_compat_error_from_dbus(DBusError *source, sd_bus_error *dest)
{
        if (!dest)
                return -EINVAL;
        if (!source || !dbus_error_is_set(source))
                return sd_bus_error_set(dest, SD_BUS_ERROR_IO_ERROR, "D-Bus operation failed");
        return sd_bus_error_set(dest, source->name ? source->name : SD_BUS_ERROR_FAILED,
                                source->message ? source->message : "");
}

int sd_bus_error_copy(sd_bus_error *dest, const sd_bus_error *source)
{
        char *name, *message;
        if (!dest || !source)
                return -EINVAL;
        if (dest == source)
                return 0;
        if (!sd_bus_error_is_set(source)) {
                sd_bus_error_free(dest);
                return 0;
        }
        name = strdup(source->name);
        message = strdup(source->message ? source->message : "");
        if (!name || !message) {
                free(name);
                free(message);
                return -ENOMEM;
        }
        sd_bus_error_free(dest);
        dest->name = name;
        dest->message = message;
        dest->need_free = 1;
        return 0;
}

int sd_bus_error_move(sd_bus_error *dest, sd_bus_error *source)
{
        if (!dest || !source)
                return -EINVAL;
        if (dest == source)
                return 0;
        sd_bus_error_free(dest);
        *dest = *source;
        *source = SD_BUS_ERROR_NULL;
        return 0;
}
