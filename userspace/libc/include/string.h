#ifndef AKAOS_LIBC_STRING_H
#define AKAOS_LIBC_STRING_H

#include <features.h>
#include <stddef.h>
#include <stdint.h>
#include <locale.h>

#ifdef __cplusplus
extern "C" {
#endif

size_t strlen(const char *text);
size_t strnlen(const char *text, size_t maximum_length);
size_t strspn(const char *text, const char *accept);
size_t strcspn(const char *text, const char *reject);
int strcmp(const char *left, const char *right);
int strncmp(const char *left, const char *right, size_t n);
int strcasecmp(const char *left, const char *right);
int strncasecmp(const char *left, const char *right, size_t n);
#undef bzero
void bzero(void *s, size_t n);
#undef bcopy
void bcopy(const void *src, void *dest, size_t n);
#undef bcmp
int bcmp(const void *s1, const void *s2, size_t n);
int ffs(int i);
int ffsl(long i);
int ffsll(long long i);
#undef index
char *index(const char *text, int character);
#undef rindex
char *rindex(const char *text, int character);
int strcoll(const char *left, const char *right);
size_t strxfrm(char *destination, const char *source, size_t count);
int strcoll_l(const char *left, const char *right, locale_t locale);
size_t strxfrm_l(char *destination, const char *source, size_t count,
                 locale_t locale);
char *strncpy(char *destination, const char *source, size_t n);
char *strcpy(char *destination, const char *source);
char *stpcpy(char *destination, const char *source);
char *stpncpy(char *destination, const char *source, size_t n);
char *strcat(char *destination, const char *source);
char *strncat(char *destination, const char *source, size_t n);
char *strdup(const char *source);
char *strndup(const char *source, size_t maximum_length);
char *strsep(char **stringp, const char *delimiters);
char *strtok(char *text, const char *delimiters);
char *strtok_r(char *text, const char *delimiters, char **save_pointer);

char *strchr(const char *text, int character);
char *strchrnul(const char *text, int character);
char *strrchr(const char *text, int character);
char *strstr(const char *haystack, const char *needle);
char *strcasestr(const char *haystack, const char *needle);
char *strpbrk(const char *text, const char *accept);
int memcmp(const void *left, const void *right, size_t length);

void *memcpy(void *destination, const void *source, size_t length);
void *mempcpy(void *destination, const void *source, size_t length);
void *memmove(void *destination, const void *source, size_t length);
void *memset(void *destination, int value, size_t length);
void explicit_bzero(void *destination, size_t length);
void *memchr(const void *s, int c, size_t n);
void *memmem(const void *haystack, size_t haystacklen, const void *needle, size_t needlelen);
char *strerror(int errnum);
int strerror_r(int errnum, char *buffer, size_t capacity);
const char *strsignal(int sig);

void *__memcpy_chk(void *dest, const void *src, size_t len, size_t destlen);
void *__memmove_chk(void *dest, const void *src, size_t len, size_t destlen);
void *__memset_chk(void *dest, int c, size_t len, size_t destlen);
char *__strcpy_chk(char *dest, const char *src, size_t destlen);
char *__strncpy_chk(char *dest, const char *src, size_t len, size_t destlen);
char *__strcat_chk(char *dest, const char *src, size_t destlen);
char *__strncat_chk(char *dest, const char *src, size_t len, size_t destlen);

#if defined(__clang__) && defined(_FORTIFY_SOURCE) && _FORTIFY_SOURCE > 0 && defined(__OPTIMIZE__) && __OPTIMIZE__ > 0 && !defined(AKAOS_LIBC_NO_FORTIFY)
#if _FORTIFY_SOURCE > 1
#define __AKAOS_STR_BOS(ptr) __builtin_object_size((ptr), 1)
#else
#define __AKAOS_STR_BOS(ptr) __builtin_object_size((ptr), 0)
#endif

static __inline__ __attribute__((__always_inline__, __overloadable__))
void *memcpy(void *const __attribute__((__pass_object_size__(0))) __akaos_dst,
             const void *__akaos_src, size_t __akaos_n) {
    size_t __akaos_sz = __builtin_object_size(__akaos_dst, 0);
    void *(*__akaos_raw)(void *, const void *, size_t) = memcpy;
    if (__akaos_sz != (size_t)-1)
        return __memcpy_chk(__akaos_dst, __akaos_src, __akaos_n, __akaos_sz);
    return __akaos_raw(__akaos_dst, __akaos_src, __akaos_n);
}

static __inline__ __attribute__((__always_inline__, __overloadable__))
void *memmove(void *const __attribute__((__pass_object_size__(0))) __akaos_dst,
              const void *__akaos_src, size_t __akaos_n) {
    size_t __akaos_sz = __builtin_object_size(__akaos_dst, 0);
    void *(*__akaos_raw)(void *, const void *, size_t) = memmove;
    if (__akaos_sz != (size_t)-1)
        return __memmove_chk(__akaos_dst, __akaos_src, __akaos_n, __akaos_sz);
    return __akaos_raw(__akaos_dst, __akaos_src, __akaos_n);
}

static __inline__ __attribute__((__always_inline__, __overloadable__))
void *memset(void *const __attribute__((__pass_object_size__(0))) __akaos_dst,
             int __akaos_c, size_t __akaos_n) {
    size_t __akaos_sz = __builtin_object_size(__akaos_dst, 0);
    void *(*__akaos_raw)(void *, int, size_t) = memset;
    if (__akaos_sz != (size_t)-1)
        return __memset_chk(__akaos_dst, __akaos_c, __akaos_n, __akaos_sz);
    return __akaos_raw(__akaos_dst, __akaos_c, __akaos_n);
}

static __inline__ __attribute__((__always_inline__, __overloadable__))
char *strcpy(char *const __attribute__((__pass_object_size__(_FORTIFY_SOURCE > 1 ? 1 : 0))) __akaos_dst,
             const char *__akaos_src) {
    size_t __akaos_sz = __AKAOS_STR_BOS(__akaos_dst);
    char *(*__akaos_raw)(char *, const char *) = strcpy;
    if (__akaos_sz != (size_t)-1)
        return __strcpy_chk(__akaos_dst, __akaos_src, __akaos_sz);
    return __akaos_raw(__akaos_dst, __akaos_src);
}

static __inline__ __attribute__((__always_inline__, __overloadable__))
char *strncpy(char *const __attribute__((__pass_object_size__(_FORTIFY_SOURCE > 1 ? 1 : 0))) __akaos_dst,
              const char *__akaos_src, size_t __akaos_n) {
    size_t __akaos_sz = __AKAOS_STR_BOS(__akaos_dst);
    char *(*__akaos_raw)(char *, const char *, size_t) = strncpy;
    if (__akaos_sz != (size_t)-1)
        return __strncpy_chk(__akaos_dst, __akaos_src, __akaos_n, __akaos_sz);
    return __akaos_raw(__akaos_dst, __akaos_src, __akaos_n);
}

static __inline__ __attribute__((__always_inline__, __overloadable__))
char *strcat(char *const __attribute__((__pass_object_size__(_FORTIFY_SOURCE > 1 ? 1 : 0))) __akaos_dst,
             const char *__akaos_src) {
    size_t __akaos_sz = __AKAOS_STR_BOS(__akaos_dst);
    char *(*__akaos_raw)(char *, const char *) = strcat;
    if (__akaos_sz != (size_t)-1)
        return __strcat_chk(__akaos_dst, __akaos_src, __akaos_sz);
    return __akaos_raw(__akaos_dst, __akaos_src);
}

static __inline__ __attribute__((__always_inline__, __overloadable__))
char *strncat(char *const __attribute__((__pass_object_size__(_FORTIFY_SOURCE > 1 ? 1 : 0))) __akaos_dst,
              const char *__akaos_src, size_t __akaos_n) {
    size_t __akaos_sz = __AKAOS_STR_BOS(__akaos_dst);
    char *(*__akaos_raw)(char *, const char *, size_t) = strncat;
    if (__akaos_sz != (size_t)-1)
        return __strncat_chk(__akaos_dst, __akaos_src, __akaos_n, __akaos_sz);
    return __akaos_raw(__akaos_dst, __akaos_src, __akaos_n);
}

#undef __AKAOS_STR_BOS
#endif

#ifdef __cplusplus
}
#endif

#endif
