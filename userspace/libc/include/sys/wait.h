#ifndef AKAOS_LIBC_SYS_WAIT_H
#define AKAOS_LIBC_SYS_WAIT_H

#include <sys/types.h>

#define WIFEXITED(status) (((status) & 0x7f) == 0)
#define WEXITSTATUS(status) (((status) >> 8) & 0xff)
#define WIFSIGNALED(status) (((status) & 0x7f) != 0 && ((status) & 0x7f) != 0x7f)
#define WTERMSIG(status) ((status) & 0x7f)
#define WIFSTOPPED(status) (((status) & 0xff) == 0x7f)
#define WSTOPSIG(status) (((status) >> 8) & 0xff)
#define WIFCONTINUED(status) ((status) == 0xffff)

#define WNOHANG 1
#define WUNTRACED 2
#define WSTOPPED   2
#define WEXITED    4
#define WCONTINUED 8
#define WNOWAIT    0x01000000

typedef enum {
    P_ALL,
    P_PID,
    P_PGID,
    P_PIDFD
} idtype_t;

#ifdef __cplusplus
extern "C" {
#endif
struct rusage;
pid_t wait(int *status);
pid_t waitpid(pid_t pid, int *status, int options);
pid_t wait3(int *status, int options, struct rusage *rusage);
pid_t wait4(pid_t pid, int *status, int options, struct rusage *rusage);
#ifdef __cplusplus
}
#endif

#include <akaos/signal.h>
#ifndef _SIGINFO_T_DEFINED
#define _SIGINFO_T_DEFINED
typedef struct akaos_siginfo siginfo_t;
#endif
#ifdef __cplusplus
extern "C" {
#endif
int waitid(idtype_t idtype, id_t id, siginfo_t *infop, int options);
#ifdef __cplusplus
}
#endif

#include <signal.h>

#endif
