#ifndef AKAOS_LIBC_SCHED_H
#define AKAOS_LIBC_SCHED_H

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define SCHED_OTHER 0
#define SCHED_FIFO  1
#define SCHED_RR    2
#define SCHED_BATCH 3
#define SCHED_IDLE  5

#define CLONE_VM             0x00000100
#define CLONE_FS             0x00000200
#define CLONE_FILES          0x00000400
#define CLONE_SIGHAND        0x00000800
#define CLONE_VFORK          0x00004000
#define CLONE_PARENT         0x00008000
#define CLONE_THREAD         0x00010000
#define CLONE_SYSVSEM        0x00040000
#define CLONE_SETTLS         0x00080000
#define CLONE_PARENT_SETTID  0x00100000
#define CLONE_CHILD_CLEARTID 0x00200000
#define CLONE_CHILD_SETTID   0x01000000

struct sched_param {
    int sched_priority;
};

#ifndef CPU_SETSIZE
#define CPU_SETSIZE 1024
typedef struct {
    unsigned long __bits[CPU_SETSIZE / (8 * sizeof(unsigned long))];
} cpu_set_t;
#define CPU_ZERO(set) memset((set), 0, sizeof(*(set)))
#define CPU_SET(cpu, set) do {     size_t __cpu = (size_t)(cpu);     if (__cpu < (size_t)CPU_SETSIZE) {         (set)->__bits[__cpu / (8U * sizeof(unsigned long))] |=             (1UL << (__cpu % (8U * sizeof(unsigned long))));     } } while (0)
#define CPU_CLR(cpu, set) do {     size_t __cpu = (size_t)(cpu);     if (__cpu < (size_t)CPU_SETSIZE) {         (set)->__bits[__cpu / (8U * sizeof(unsigned long))] &=             ~(1UL << (__cpu % (8U * sizeof(unsigned long))));     } } while (0)
#define CPU_ISSET(cpu, set)     (((size_t)(cpu) < (size_t)CPU_SETSIZE) &&      (((set)->__bits[(size_t)(cpu) / (8U * sizeof(unsigned long))] &        (1UL << ((size_t)(cpu) % (8U * sizeof(unsigned long))))) != 0UL))
static inline int __akaos_cpu_count(const cpu_set_t *__set) {
    int __count = 0;
    for (size_t __i = 0; __i < CPU_SETSIZE / (8U * sizeof(unsigned long)); ++__i) {
        __count += __builtin_popcountl(__set->__bits[__i]);
    }
    return __count;
}
#define CPU_COUNT(set) __akaos_cpu_count(set)
#endif

#ifdef __cplusplus
extern "C" {
#endif

int sched_yield(void);
int sched_get_priority_min(int policy);
int sched_get_priority_max(int policy);
int clone(int (*fn)(void *), void *stack, int flags, void *arg, ...);

#ifdef __cplusplus
}
#endif

#endif
