#ifndef AKAOS_LIBC_MALLOC_H
#define AKAOS_LIBC_MALLOC_H

#include <stddef.h>
#include <stdlib.h>

#define M_TRIM_THRESHOLD (-1)
#define M_MMAP_THRESHOLD (-3)
#define M_MMAP_MAX (-4)
#define M_ARENA_TEST (-7)
#define M_ARENA_MAX (-8)

struct mallinfo2 {
    size_t arena;
    size_t ordblks;
    size_t smblks;
    size_t hblks;
    size_t hblkhd;
    size_t usmblks;
    size_t fsmblks;
    size_t uordblks;
    size_t fordblks;
    size_t keepcost;
};

#ifdef __cplusplus
extern "C" {
#endif

struct mallinfo2 mallinfo2(void);
int mallopt(int param, int value);
int malloc_trim(size_t pad);
void *memalign(size_t alignment, size_t size);
size_t malloc_usable_size(void *ptr);

#ifdef __cplusplus
}
#endif

#endif
