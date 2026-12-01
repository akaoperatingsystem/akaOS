#ifndef _LINUX_FS_H
#define _LINUX_FS_H

#include <linux/ioctl.h>
#include <linux/types.h>

#ifndef RENAME_NOREPLACE
#define RENAME_NOREPLACE (1U << 0)
#define RENAME_EXCHANGE  (1U << 1)
#define RENAME_WHITEOUT  (1U << 2)
#endif

struct file_clone_range {
    __s64 src_fd;
    __u64 src_offset;
    __u64 src_length;
    __u64 dest_offset;
};

#define FICLONE      _IOW(0x94, 9, int)
#define FICLONERANGE _IOW(0x94, 13, struct file_clone_range)
#define BLKROGET     _IO(0x12, 94)
#define BLKSSZGET    _IO(0x12, 104)
#define BLKGETSIZE64 _IOR(0x12, 114, size_t)

#endif
