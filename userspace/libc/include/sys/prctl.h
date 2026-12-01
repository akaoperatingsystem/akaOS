#ifndef _SYS_PRCTL_H
#define _SYS_PRCTL_H

#include <features.h>

#define PR_SET_PDEATHSIG 1
#define PR_GET_PDEATHSIG 2
#define PR_GET_DUMPABLE  3
#define PR_SET_DUMPABLE  4
#define PR_SET_NAME      15
#define PR_GET_NAME      16
#define PR_GET_SECCOMP   21
#define PR_SET_SECCOMP   22
#define PR_SET_KEEPCAPS  8
#define PR_SET_TIMING    14
#define PR_CAPBSET_READ  23
#define PR_CAPBSET_DROP  24
#define PR_CAP_AMBIENT   47
#define PR_CAP_AMBIENT_IS_SET 1
#define PR_CAP_AMBIENT_RAISE  2
#define PR_CAP_AMBIENT_LOWER  3
#define PR_GET_TIMING    13
#define PR_SET_MM        35
#define PR_SET_MM_START_CODE   1
#define PR_SET_MM_END_CODE     2
#define PR_SET_MM_START_DATA   3
#define PR_SET_MM_END_DATA     4
#define PR_SET_MM_START_STACK  5
#define PR_SET_MM_START_BRK    6
#define PR_SET_MM_BRK          7
#define PR_SET_MM_ARG_START    8
#define PR_SET_MM_ARG_END      9
#define PR_SET_MM_ENV_START    10
#define PR_SET_MM_ENV_END      11
#define PR_SET_MM_AUXV         12
#define PR_SET_MM_EXE_FILE     13
#define PR_SET_MM_MAP          14
#define PR_SET_MM_MAP_SIZE     15
#define PR_SET_CHILD_SUBREAPER 36
#define PR_GET_CHILD_SUBREAPER 37
#define PR_SET_NO_NEW_PRIVS 38
#define PR_GET_NO_NEW_PRIVS 39
#define PR_SET_PTRACER   0x59616d61

#ifdef __cplusplus
extern "C" {
#endif

int prctl(int option, ...);

#ifdef __cplusplus
}
#endif

#endif /* _SYS_PRCTL_H */
