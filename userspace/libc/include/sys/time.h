#ifndef AKAOS_LIBC_SYS_TIME_H
#define AKAOS_LIBC_SYS_TIME_H

#include <time.h>
#include <sys/select.h>

#ifndef timercmp
#define timercmp(left, right, operation) \
    (((left)->tv_sec == (right)->tv_sec) \
        ? ((left)->tv_usec operation (right)->tv_usec) \
        : ((left)->tv_sec operation (right)->tv_sec))
#endif
#ifndef timerisset
#define timerisset(tvp) ((tvp)->tv_sec || (tvp)->tv_usec)
#endif
#ifndef timerclear
#define timerclear(tvp) ((tvp)->tv_sec = (tvp)->tv_usec = 0)
#endif
#ifndef timeradd
#define timeradd(a, b, result) do { \
    (result)->tv_sec = (a)->tv_sec + (b)->tv_sec; \
    (result)->tv_usec = (a)->tv_usec + (b)->tv_usec; \
    if ((result)->tv_usec >= 1000000L) { \
        ++(result)->tv_sec; \
        (result)->tv_usec -= 1000000L; \
    } \
} while (0)
#endif
#ifndef timersub
#define timersub(a, b, result) do { \
    (result)->tv_sec = (a)->tv_sec - (b)->tv_sec; \
    (result)->tv_usec = (a)->tv_usec - (b)->tv_usec; \
    if ((result)->tv_usec < 0) { \
        --(result)->tv_sec; \
        (result)->tv_usec += 1000000L; \
    } \
} while (0)
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define ITIMER_REAL    0
#define ITIMER_VIRTUAL 1
#define ITIMER_PROF    2

struct itimerval {
    struct timeval it_interval;
    struct timeval it_value;
};

/* timeval is shared with time.h in the current libc ABI. */
int utimes(const char *path, const struct timeval times[2]);
int getitimer(int which, struct itimerval *curr_value);
int setitimer(int which, const struct itimerval *new_value,
              struct itimerval *old_value);

#ifdef __cplusplus
}
#endif

#endif
