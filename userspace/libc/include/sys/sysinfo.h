#ifndef AKAOS_LIBC_SYS_SYSINFO_H
#define AKAOS_LIBC_SYS_SYSINFO_H

#include <stdint.h>

struct sysinfo {
    long uptime;
    unsigned long loads[3];
    unsigned long totalram;
    unsigned long freeram;
    unsigned long sharedram;
    unsigned long bufferram;
    unsigned long totalswap;
    unsigned long freeswap;
    uint16_t procs;
    uint16_t pad;
    unsigned long totalhigh;
    unsigned long freehigh;
    uint32_t mem_unit;
    char _f[20 - 2 * sizeof(unsigned long) - sizeof(uint32_t)];
};

#ifdef __cplusplus
extern "C" {
#endif
int sysinfo(struct sysinfo *info);
int get_nprocs_conf(void);
int get_nprocs(void);
long int get_phys_pages(void);
long int get_avphys_pages(void);
#ifdef __cplusplus
}
#endif

#endif
