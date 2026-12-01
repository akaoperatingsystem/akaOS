#ifndef AKAOS_LIBC_SYS_RANDOM_H
#define AKAOS_LIBC_SYS_RANDOM_H

#include <stddef.h>
#include <sys/types.h>

#define GRND_NONBLOCK 0x0001U
#define GRND_RANDOM 0x0002U

#ifdef __cplusplus
extern "C" {
#endif

ssize_t getrandom(void *buffer, size_t length, unsigned int flags);
int getentropy(void *buffer, size_t length);

#ifdef __cplusplus
}
#endif

#endif
