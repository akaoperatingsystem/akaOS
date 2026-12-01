#ifndef AKAOS_LIBC_SHADOW_H
#define AKAOS_LIBC_SHADOW_H

#include <features.h>
#include <stddef.h>
#include <stdio.h>

struct spwd {
    char *sp_namp;
    char *sp_pwdp;
    long sp_lstchg;
    long sp_min;
    long sp_max;
    long sp_warn;
    long sp_inact;
    long sp_expire;
    unsigned long sp_flag;
};

#ifdef __cplusplus
extern "C" {
#endif

void setspent(void);
void endspent(void);
struct spwd *getspent(void);
struct spwd *getspnam(const char *name);
int getspnam_r(const char *name, struct spwd *spbuf, char *buf,
               size_t buflen, struct spwd **spbufp);
struct spwd *fgetspent(FILE *stream);
int putspent(const struct spwd *p, FILE *stream);

#ifdef __cplusplus
}
#endif

#endif
