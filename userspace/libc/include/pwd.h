#ifndef AKAOS_LIBC_PWD_H
#define AKAOS_LIBC_PWD_H

#include <features.h>
#include <sys/types.h>
#include <stddef.h>
#include <stdio.h>

struct passwd {
    char *pw_name;
    char *pw_passwd;
    uid_t pw_uid;
    gid_t pw_gid;
    char *pw_gecos;
    char *pw_dir;
    char *pw_shell;
};

#ifdef __cplusplus
extern "C" {
#endif

void setpwent(void);
struct passwd *getpwent(void);
void endpwent(void);
struct passwd *getpwnam(const char *name);
struct passwd *getpwuid(uid_t uid);
int getpwnam_r(const char *name, struct passwd *entry, char *buffer,
               size_t buffer_size, struct passwd **result);
int getpwuid_r(uid_t uid, struct passwd *entry, char *buffer,
               size_t buffer_size, struct passwd **result);
struct passwd *fgetpwent(FILE *stream);
int putpwent(const struct passwd *p, FILE *stream);

#ifdef __cplusplus
}
#endif

#endif
