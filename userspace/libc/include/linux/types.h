#ifndef _LINUX_TYPES_H
#define _LINUX_TYPES_H

#include <stddef.h>
#include <stdint.h>

#ifndef _SHIM_LINUX_TYPES_H
#define _SHIM_LINUX_TYPES_H
#endif
#ifndef AKAOS_LIBINPUT_LINUX_TYPES_H
#define AKAOS_LIBINPUT_LINUX_TYPES_H
#endif

typedef uint8_t  __u8;
typedef uint16_t __u16;
typedef uint32_t __u32;
typedef uint64_t __u64;
typedef int8_t   __s8;
typedef int16_t  __s16;
typedef int32_t  __s32;
typedef int64_t  __s64;

typedef uint16_t __le16;
typedef uint32_t __le32;
typedef uint64_t __le64;
typedef uint16_t __be16;
typedef uint32_t __be32;
typedef uint64_t __be64;

typedef __UINTPTR_TYPE__ __kernel_size_t;
typedef long __kernel_long_t;
typedef unsigned long __kernel_ulong_t;
typedef int __kernel_pid_t;
typedef unsigned short __kernel_sa_family_t;

#if defined(__x86_64__) && !defined(__BITS_PER_LONG)
#define __BITS_PER_LONG 64
#elif defined(__i386__) && !defined(__BITS_PER_LONG)
#define __BITS_PER_LONG 32
#endif

#ifndef __bitwise
#define __bitwise
#endif
#ifndef __aligned_u64
#define __aligned_u64 __u64 __attribute__((aligned(8)))
#endif

#endif
