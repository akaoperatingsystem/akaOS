#ifndef AKAOS_LIBC_FCNTL_H
#define AKAOS_LIBC_FCNTL_H

#include <akaos/syscall.h>
#include <sys/types.h>

#define O_RDONLY  0
#define O_WRONLY  1
#define O_RDWR    2
#define O_ACCMODE 3
#define O_CREAT  0x40
#define O_EXCL   0x80
#define O_TRUNC  0x200
#define O_NOCTTY 0x100
#define O_APPEND 0x400
#define O_NONBLOCK 0x800
#define O_NDELAY   O_NONBLOCK
#define O_DIRECTORY 0x10000
#define O_NOFOLLOW 0x20000
#define O_CLOEXEC 0x80000
#define O_NOATIME 0x40000
#define O_PATH 0x200000
#define O_TMPFILE 0x410000
#ifndef O_LARGEFILE
#define O_LARGEFILE 0
#endif

#define F_DUPFD 0
#define F_GETFD 1
#define F_SETFD 2
#define F_GETFL 3
#define F_SETFL 4
#define F_GETLK 5
#define F_SETLK 6
#define F_SETLKW 7
#define F_OFD_GETLK 36
#define F_OFD_SETLK 37
#define F_OFD_SETLKW 38
#define F_ADD_SEALS AKAOS_F_ADD_SEALS
#define F_GET_SEALS AKAOS_F_GET_SEALS
#define F_DUPFD_CLOEXEC 1030
#define FD_CLOEXEC 1

#define F_SEAL_SEAL AKAOS_F_SEAL_SEAL
#define F_SEAL_SHRINK AKAOS_F_SEAL_SHRINK
#define F_SEAL_GROW AKAOS_F_SEAL_GROW
#define F_SEAL_WRITE AKAOS_F_SEAL_WRITE
#define F_SEAL_FUTURE_WRITE AKAOS_F_SEAL_FUTURE_WRITE

#define F_RDLCK 0
#define F_WRLCK 1
#define F_UNLCK 2

struct flock {
    short l_type;
    short l_whence;
    off_t l_start;
    off_t l_len;
    pid_t l_pid;
};

#ifndef AT_FDCWD
#define AT_FDCWD (-100)
#endif
#ifndef AT_SYMLINK_NOFOLLOW
#define AT_SYMLINK_NOFOLLOW 0x100
#endif
#ifndef AT_REMOVEDIR
#define AT_REMOVEDIR 0x200
#endif
#ifndef AT_EACCESS
#define AT_EACCESS 0x200
#endif
#ifndef AT_SYMLINK_FOLLOW
#define AT_SYMLINK_FOLLOW AKAOS_AT_SYMLINK_FOLLOW
#endif
#ifndef AT_NO_AUTOMOUNT
#define AT_NO_AUTOMOUNT 0x800
#endif
#ifndef AT_EMPTY_PATH
#define AT_EMPTY_PATH 0x1000
#endif
#ifndef AT_RECURSIVE
#define AT_RECURSIVE 0x8000
#endif

#ifdef __cplusplus
extern "C" {
#endif

int open(const char *path, int flags, ...);
int openat(int directory, const char *path, int flags, ...);
int creat(const char *path, mode_t mode);
#define SYNC_FILE_RANGE_WAIT_BEFORE 1U
#define SYNC_FILE_RANGE_WRITE       2U
#define SYNC_FILE_RANGE_WAIT_AFTER  4U

#define POSIX_FADV_NORMAL     0
#define POSIX_FADV_RANDOM     1
#define POSIX_FADV_SEQUENTIAL 2
#define POSIX_FADV_WILLNEED   3
#define POSIX_FADV_DONTNEED   4
#define POSIX_FADV_NOREUSE    5

int fcntl(int descriptor, int command, ...);
int posix_fallocate(int fd, off_t offset, off_t len);
int posix_fadvise(int fd, off_t offset, off_t len, int advice);
int sync_file_range(int fd, off_t offset, off_t nbytes, unsigned int flags);

#ifdef __cplusplus
}
#endif

#endif
