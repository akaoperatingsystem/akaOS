#ifndef AKAOS_ASSERT_H
#define AKAOS_ASSERT_H

#if !defined(__cplusplus) && !defined(static_assert)
#define static_assert _Static_assert
#endif

#include <stdlib.h>

#ifdef __cplusplus
extern "C" {
#endif

void __assert_fail(const char *assertion, const char *file,
                   unsigned int line, const char *function) __attribute__((__noreturn__));

#ifdef __cplusplus
}
#endif

#endif /* AKAOS_ASSERT_H */

#undef assert
#ifndef NDEBUG
#define assert(expression) ((expression) ? (void)0 : __assert_fail(#expression, __FILE__, __LINE__, __func__))
#else
#define assert(expression) ((void)0)
#endif
