#ifndef AKAOS_LIBC_STRINGS_H
#define AKAOS_LIBC_STRINGS_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

int strcasecmp(const char *left, const char *right);
int strncasecmp(const char *left, const char *right, size_t maximum_length);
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

#ifdef __cplusplus
}
#endif

#endif
