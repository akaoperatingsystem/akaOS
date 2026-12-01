#ifndef AKAOS_LIBC_SYS_SYSCALL_H
#define AKAOS_LIBC_SYS_SYSCALL_H

#include <akaos/syscall.h>
#include <unistd.h>

#define SYS_gettid            186
#define SYS_capset            126
#define SYS_renameat2         316
#define SYS_pidfd_send_signal 424
#define SYS_pidfd_open        434
#define SYS_close_range       436
#define SYS_statx             332

#ifdef __cplusplus
extern "C" {
#endif
long syscall(long number, ...);
#ifdef __cplusplus
}
#endif

#endif
