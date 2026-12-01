#ifndef AKAOS_LIBC_SYS_TYPES_H
#define AKAOS_LIBC_SYS_TYPES_H

#include <stdint.h>
#include <stddef.h>

typedef long ssize_t;
typedef long off_t;
typedef uint64_t dev_t;
typedef uint64_t ino_t;
typedef uint64_t nlink_t;
typedef long blksize_t;
typedef long long blkcnt_t;
typedef uint64_t fsblkcnt_t;
typedef uint64_t fsfilcnt_t;
typedef uint32_t uid_t;
typedef uint32_t gid_t;
typedef uint32_t id_t;
typedef uint32_t mode_t;
typedef int pid_t;
typedef uint32_t useconds_t;
#ifndef SSIZE_MAX
#define SSIZE_MAX __LONG_MAX__
#endif
typedef long time_t;
#ifndef _CLOCK_T_DEFINED
#define _CLOCK_T_DEFINED
typedef long clock_t;
#endif
typedef long suseconds_t;
typedef char *caddr_t;
typedef unsigned short ushort;
typedef unsigned int uint;
typedef unsigned long ulong;
typedef unsigned char u_char;
typedef unsigned short u_short;
typedef unsigned int u_int;
typedef unsigned long u_long;

#ifndef _PTHREAD_T_DEFINED
#define _PTHREAD_T_DEFINED
typedef uint32_t pthread_t;
#endif
#ifndef _PTHREAD_TYPES_DEFINED
#define _PTHREAD_TYPES_DEFINED
typedef uint32_t pthread_key_t;
typedef struct {
    volatile uint32_t state;
    pthread_t owner;
    uint32_t recursion;
    int type;
    int pshared;
} pthread_mutex_t;
typedef struct {
    volatile uint32_t sequence;
    int pshared;
    int clock_id;
} pthread_cond_t;
typedef struct { volatile uint32_t state; } pthread_once_t;
typedef struct {
    volatile uint32_t state;
    uint32_t trip_count;
    volatile uint32_t generation;
    int pshared;
} pthread_barrier_t;
typedef struct {
    uint32_t flags;
    size_t stack_size;
    int detach_state;
} pthread_attr_t;
typedef struct { int type; int pshared; } pthread_mutexattr_t;
typedef struct { int pshared; int clock_id; } pthread_condattr_t;
typedef struct { int pshared; } pthread_rwlockattr_t;
typedef struct { int pshared; } pthread_barrierattr_t;
typedef struct {
    volatile uint32_t state;
    int pshared;
} pthread_rwlock_t;
#endif

#include <sys/wait.h>

#endif
