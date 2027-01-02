#!/usr/bin/env bash
# Cross-build upstream systemd libudev for the akaOS x86_64 userspace.
set -Eeuo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
SOURCE_ROOT="$BUILD_DIR/upstream-source"
WORKROOT="${AKAOS_LIBUDEV_WORKROOT:-$HOME/.cache/akaos/libudev-259.9/x86_64-akaos}"
SOURCE_DIR="$WORKROOT/source"
ARCHIVE="$SOURCE_ROOT/systemd-259.9.tar.gz"
CACHE_ARCHIVE="${AKAOS_FILEMANAGER_SOURCE_CACHE:-$HOME/.cache/akaos/filemanager-sources}/systemd-259.9.tar.gz"
BUILD_TREE="$WORKROOT/build"
SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION=259.9
SHA256=6ac77a1baf0539b835193eec46cdb1c73abb42d7f87aa977009150e9d8375757
URL=https://github.com/systemd/systemd/releases/download/v259.9/systemd-259.9.tar.gz
PATCH_FILE="$ROOT_DIR/tools/libudev-akaos.patch"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_LIBUDEV_BUILD_JOBS:-2}"

fail() { printf '[libudev] %s\n' "$*" >&2; exit 1; }
fail_log() {
    local log="$1" label="$2"
    printf '[libudev] %s failed; see %s\n' "$label" "$log" >&2
    tail -n 140 "$log" >&2 || true
    exit 1
}
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_LIBUDEV_BUILD_JOBS must be a positive integer'
for tool in curl sha256sum tar patch meson ninja python3 clang ld.lld llvm-ar llvm-ranlib llvm-nm llvm-readelf pkg-config install; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for prerequisite in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" "$ROOT_DIR/tools/meson-akaos-x86_64.ini" "$PATCH_FILE"; do
    [[ -f "$prerequisite" ]] || fail "missing akaOS prerequisite: $prerequisite"
done
[[ -f "$LLVM_RESOURCE_DIR/stddef.h" ]] || fail "missing Clang resource headers: $LLVM_RESOURCE_DIR"
python3 -c 'import jinja2' >/dev/null 2>&1 || fail 'the host Python jinja2 module is required by systemd'
GPERF_ROOT="$HOME/.cache/akaos/host-tools/gperf/root"
if ! command -v gperf >/dev/null 2>&1; then
    if [[ ! -x "$GPERF_ROOT/usr/bin/gperf" ]]; then
        local_debs="$HOME/.cache/akaos/host-tools/gperf/debs"
        mkdir -p "$local_debs" "$GPERF_ROOT"
        (cd "$local_debs" && apt-get download gperf)
        dpkg-deb -x "$local_debs"/gperf_*.deb "$GPERF_ROOT"
    fi
    export PATH="$GPERF_ROOT/usr/bin:$PATH"
fi
command -v gperf >/dev/null 2>&1 || fail 'gperf is required to generate systemd tables'

mkdir -p "$SOURCE_ROOT" "$(dirname "$SOURCE_DIR")" "$BUILD_TREE" "$SYSROOT/usr/local/lib/pkgconfig" "$SYSROOT/usr/local/include"
if [[ ! -s "$ARCHIVE" ]]; then
    if [[ -s "$CACHE_ARCHIVE" ]]; then
        cp "$CACHE_ARCHIVE" "$ARCHIVE.part"
    else
        curl -fL --retry 3 --max-time 600 "$URL" -o "$ARCHIVE.part"
    fi
    mv "$ARCHIVE.part" "$ARCHIVE"
fi
printf '%s  %s\n' "$SHA256" "$ARCHIVE" | sha256sum -c - >/dev/null || fail 'archive checksum mismatch'
if [[ ! -f "$SOURCE_DIR/meson.build" || ! -f "$SOURCE_DIR/src/libudev/libudev.c" ]]; then
    rm -rf "$SOURCE_DIR"
    mkdir -p "$SOURCE_DIR"
    tar -xf "$ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
fi
touch "$SOURCE_DIR/.akaos-extracted"
grep -Fxq "$VERSION" "$SOURCE_DIR/meson.version" || fail 'systemd source version does not match the pinned version'
if (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 --reverse -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    :
elif (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    (cd "$SOURCE_DIR" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$PATCH_FILE")
else
    fail 'systemd source does not match tools/libudev-akaos.patch'
fi

# systemd selects several Linux-only paths from host_machine.system(), even
# though the resulting ABI is the akaOS Linux-like userspace ABI.
CROSS_FILE="$WORKROOT/akaos-linux.ini"
cat >"$CROSS_FILE" <<'EOF'
[binaries]
c = ['clang', '--target=x86_64-unknown-none-elf']
ar = 'llvm-ar'
strip = 'llvm-strip'
pkg-config = 'pkg-config'

[host_machine]
system = 'linux'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'

[properties]
needs_exe_wrapper = true
EOF

export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/local/share/pkgconfig:$SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
PRIVATE_INCLUDE="$WORKROOT/private-include"
mkdir -p "$PRIVATE_INCLUDE/linux" "$PRIVATE_INCLUDE/sys" "$PRIVATE_INCLUDE/asm"
cat >"$PRIVATE_INCLUDE/asm/byteorder.h" <<'EOF'
#ifndef AKAOS_UDEV_ASM_BYTEORDER_H
#define AKAOS_UDEV_ASM_BYTEORDER_H
#include <endian.h>
#include <linux/types.h>
#ifndef __LITTLE_ENDIAN
#define __LITTLE_ENDIAN 1234
#endif
#ifndef __LITTLE_ENDIAN_BITFIELD
#define __LITTLE_ENDIAN_BITFIELD
#endif
#define __constant_htons(x) ((__be16)__builtin_bswap16((uint16_t)(x)))
#define __constant_htonl(x) ((__be32)__builtin_bswap32((uint32_t)(x)))
#define __cpu_to_le16(x) ((__le16)(uint16_t)(x))
#define __le16_to_cpu(x) ((uint16_t)(__le16)(x))
#define __cpu_to_le32(x) ((__le32)(uint32_t)(x))
#define __le32_to_cpu(x) ((uint32_t)(__le32)(x))
#define __cpu_to_le64(x) ((__le64)(uint64_t)(x))
#define __le64_to_cpu(x) ((uint64_t)(__le64)(x))
#define __cpu_to_be16(x) ((__be16)__builtin_bswap16((uint16_t)(x)))
#define __be16_to_cpu(x) __builtin_bswap16((uint16_t)(__be16)(x))
#define __cpu_to_be32(x) ((__be32)__builtin_bswap32((uint32_t)(x)))
#define __be32_to_cpu(x) __builtin_bswap32((uint32_t)(__be32)(x))
#define __cpu_to_be64(x) ((__be64)__builtin_bswap64((uint64_t)(x)))
#define __be64_to_cpu(x) __builtin_bswap64((uint64_t)(__be64)(x))
#endif
EOF
cat >"$PRIVATE_INCLUDE/sys/xattr.h" <<'EOF'
#ifndef AKAOS_UDEV_SYS_XATTR_H
#define AKAOS_UDEV_SYS_XATTR_H
#include <sys/types.h>
#define XATTR_CREATE  0x1
#define XATTR_REPLACE 0x2
ssize_t getxattr(const char *path, const char *name, void *value, size_t size);
ssize_t lgetxattr(const char *path, const char *name, void *value, size_t size);
ssize_t fgetxattr(int fd, const char *name, void *value, size_t size);
int setxattr(const char *path, const char *name, const void *value, size_t size, int flags);
int lsetxattr(const char *path, const char *name, const void *value, size_t size, int flags);
int fsetxattr(int fd, const char *name, const void *value, size_t size, int flags);
ssize_t listxattr(const char *path, char *list, size_t size);
ssize_t llistxattr(const char *path, char *list, size_t size);
ssize_t flistxattr(int fd, char *list, size_t size);
int removexattr(const char *path, const char *name);
int lremovexattr(const char *path, const char *name);
int fremovexattr(int fd, const char *name);
#endif
EOF
cat >"$PRIVATE_INCLUDE/linux/types.h" <<'EOF'
#ifndef AKAOS_UDEV_LINUX_TYPES_H
#define AKAOS_UDEV_LINUX_TYPES_H
#include <stddef.h>
#include <stdint.h>
typedef int8_t __s8;
typedef uint8_t __u8;
typedef int16_t __s16;
typedef uint16_t __u16;
typedef int32_t __s32;
typedef uint32_t __u32;
typedef int64_t __s64;
typedef uint64_t __u64;
typedef __u16 __le16;
typedef __u16 __be16;
typedef __u32 __le32;
typedef __u32 __be32;
typedef __u64 __le64;
typedef __u64 __be64;
typedef __u64 __attribute__((aligned(8))) __aligned_u64;
typedef __s64 __attribute__((aligned(8))) __aligned_s64;
typedef __be64 __attribute__((aligned(8))) __aligned_be64;
typedef __le64 __attribute__((aligned(8))) __aligned_le64;
typedef __u16 __sum16;
typedef __u32 __wsum;
typedef long __kernel_long_t;
typedef unsigned long __kernel_ulong_t;
typedef __kernel_ulong_t __kernel_size_t;
typedef __kernel_long_t __kernel_ssize_t;
typedef __kernel_long_t __kernel_ptrdiff_t;
typedef int __kernel_pid_t;
typedef unsigned int __poll_t;
#ifndef __bitwise
#define __bitwise
#endif
#endif
EOF
cat >"$PRIVATE_INCLUDE/linux/audit.h" <<'EOF'
#ifndef AKAOS_UDEV_LINUX_AUDIT_H
#define AKAOS_UDEV_LINUX_AUDIT_H
#define AUDIT_FIRST_USER_MSG 1100
#define AUDIT_LAST_USER_MSG  1199
#endif
EOF
cat >"$PRIVATE_INCLUDE/linux/kcmp.h" <<'EOF'
#ifndef AKAOS_UDEV_LINUX_KCMP_H
#define AKAOS_UDEV_LINUX_KCMP_H
enum kcmp_type { KCMP_FILE = 0 };
#endif
EOF
cat >"$PRIVATE_INCLUDE/linux/errno.h" <<'EOF'
#ifndef AKAOS_UDEV_LINUX_ERRNO_H
#define AKAOS_UDEV_LINUX_ERRNO_H
#include <errno.h>
#endif
EOF
cat >"$PRIVATE_INCLUDE/sys/auxv.h" <<'EOF'
#ifndef AKAOS_UDEV_SYS_AUXV_H
#define AKAOS_UDEV_SYS_AUXV_H
#define AT_SECURE 23
#define AT_RANDOM 25
#define AT_EXECFN 31
static inline unsigned long getauxval(unsigned long type) { (void)type; return 0UL; }
#endif
EOF
cat >"$PRIVATE_INCLUDE/stdio_ext.h" <<'EOF'
#ifndef AKAOS_UDEV_STDIO_EXT_H
#define AKAOS_UDEV_STDIO_EXT_H
#include <stdio.h>
static inline int __fwritable(FILE *stream) { (void)stream; return 1; }
static inline int __freadable(FILE *stream) { (void)stream; return 1; }
static inline void __fpurge(FILE *stream) { (void)stream; }
#define FSETLOCKING_QUERY    0
#define FSETLOCKING_INTERNAL 1
#define FSETLOCKING_BYCALLER 2
int __fsetlocking(FILE *stream, int type);
FILE *fmemopen(void *buf, size_t size, const char *mode);
#endif
EOF
cat >"$PRIVATE_INCLUDE/shadow.h" <<'EOF'
#ifndef AKAOS_UDEV_SHADOW_H
#define AKAOS_UDEV_SHADOW_H
#include <errno.h>
#include <stddef.h>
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
#include <stdio.h>
int getspnam_r(const char *name, struct spwd *spbuf, char *buf, size_t buflen, struct spwd **spbufp);
int putspent(const struct spwd *p, FILE *stream);
struct spwd *fgetspent(FILE *stream);
#endif
EOF
cat >"$PRIVATE_INCLUDE/sys/timex.h" <<'EOF'
#ifndef AKAOS_UDEV_SYS_TIMEX_H
#define AKAOS_UDEV_SYS_TIMEX_H
#include <sys/time.h>
struct timex {
    unsigned int modes;
    long offset;
    long freq;
    long maxerror;
    long esterror;
    int status;
    long constant;
    long precision;
    long tolerance;
    struct timeval time;
    long tick;
    long ppsfreq;
    long jitter;
    int shift;
    long stabil;
    long jitcnt;
    long calcnt;
    long errcnt;
    long stbcnt;
    int tai;
    int __pad[11];
};
#endif
EOF
cat >"$PRIVATE_INCLUDE/sys/inotify.h" <<'EOF'
#ifndef AKAOS_UDEV_SYS_INOTIFY_H
#define AKAOS_UDEV_SYS_INOTIFY_H
#include <stdint.h>
#include <fcntl.h>
#define IN_CLOEXEC  O_CLOEXEC
#define IN_NONBLOCK O_NONBLOCK
#define IN_ACCESS        0x00000001
#define IN_MODIFY        0x00000002
#define IN_ATTRIB        0x00000004
#define IN_CLOSE_WRITE   0x00000008
#define IN_CLOSE_NOWRITE 0x00000010
#define IN_CLOSE         (IN_CLOSE_WRITE | IN_CLOSE_NOWRITE)
#define IN_OPEN          0x00000020
#define IN_MOVED_FROM    0x00000040
#define IN_MOVED_TO      0x00000080
#define IN_MOVE          (IN_MOVED_FROM | IN_MOVED_TO)
#define IN_CREATE        0x00000100
#define IN_DELETE        0x00000200
#define IN_DELETE_SELF   0x00000400
#define IN_MOVE_SELF     0x00000800
#define IN_UNMOUNT       0x00002000
#define IN_Q_OVERFLOW    0x00004000
#define IN_IGNORED       0x00008000
#define IN_ONLYDIR       0x01000000
#define IN_DONT_FOLLOW   0x02000000
#define IN_EXCL_UNLINK   0x04000000
#define IN_MASK_CREATE   0x10000000
#define IN_MASK_ADD      0x20000000
#define IN_ISDIR         0x40000000
#define IN_ONESHOT       0x80000000
#define IN_ALL_EVENTS    0x00000fff
struct inotify_event {
    int wd;
    uint32_t mask;
    uint32_t cookie;
    uint32_t len;
    char name[];
};
int inotify_init(void);
int inotify_init1(int flags);
int inotify_add_watch(int fd, const char *pathname, uint32_t mask);
int inotify_rm_watch(int fd, int wd);
#endif
EOF
mkdir -p "$PRIVATE_INCLUDE/net"
cat >"$PRIVATE_INCLUDE/asm/bitsperlong.h" <<'EOF'
#pragma once
#define __BITS_PER_LONG 64
EOF
cat >"$PRIVATE_INCLUDE/linux/falloc.h" <<'EOF'
#pragma once
#define FALLOC_FL_KEEP_SIZE    0x01
#define FALLOC_FL_PUNCH_HOLE   0x02
#define FALLOC_FL_NO_HIDE_STALE 0x04
#define FALLOC_FL_COLLAPSE_RANGE 0x08
#define FALLOC_FL_ZERO_RANGE   0x10
#define FALLOC_FL_INSERT_RANGE 0x20
#define FALLOC_FL_UNSHARE_RANGE 0x40
EOF
cat >"$PRIVATE_INCLUDE/linux/kd.h" <<'EOF'
#pragma once
#define KDGKBTYPE   0x4B33
#define KB_84       0x01
#define KB_101      0x02
#define KB_OTHER    0x03
#define KDGETMODE   0x4B3B
#define KDSETMODE   0x4B3A
#define KD_TEXT     0x00
#define KD_GRAPHICS 0x01
#define KDGKBMODE   0x4B44
#define KDSKBMODE   0x4B45
#define K_RAW       0x00
#define K_XLATE     0x01
#define K_MEDIUMRAW 0x02
#define K_UNICODE   0x03
#define K_OFF       0x04
EOF
cat >"$PRIVATE_INCLUDE/linux/oom.h" <<'EOF'
#pragma once
#define OOM_SCORE_ADJ_MIN (-1000)
#define OOM_SCORE_ADJ_MAX 1000
#define OOM_DISABLE (-17)
#define OOM_ADJUST_MIN (-16)
#define OOM_ADJUST_MAX 15
EOF
cat >"$PRIVATE_INCLUDE/linux/random.h" <<'EOF'
#pragma once
#include <linux/types.h>
#include <sys/ioctl.h>
#define GRND_NONBLOCK 0x0001
#define GRND_RANDOM   0x0002
#define GRND_INSECURE 0x0004
#define RNDADDENTROPY _IOW('R', 0x03, int[2])
struct rand_pool_info {
    int entropy_count;
    int buf_size;
    __u32 buf[];
};
EOF
cat >"$PRIVATE_INCLUDE/linux/sock_diag.h" <<'EOF'
#pragma once
#include <linux/types.h>
#define SOCK_DIAG_BY_FAMILY 20
struct sock_diag_req {
    __u8 sdiag_family;
    __u8 sdiag_protocol;
};
EOF
cat >"$PRIVATE_INCLUDE/mqueue.h" <<'EOF'
#pragma once
#include <sys/types.h>
typedef int mqd_t;
struct mq_attr {
    long mq_flags;
    long mq_maxmsg;
    long mq_msgsize;
    long mq_curmsgs;
    long __pad[4];
};
int mq_getattr(mqd_t mqdes, struct mq_attr *attr);
ssize_t mq_receive(mqd_t mqdes, char *msg_ptr, size_t msg_len, unsigned int *msg_prio);
EOF
mkdir -p "$PRIVATE_INCLUDE/netinet"
cat >"$PRIVATE_INCLUDE/asm/sockios.h" <<'EOF'
#pragma once
#define SIOCGSTAMP_OLD 0x8906
#define SIOCGSTAMPNS_OLD 0x8907
EOF
cat >"$PRIVATE_INCLUDE/linux/tiocl.h" <<'EOF'
#pragma once
#define TIOCL_SETSEL     2
#define TIOCL_SELCHAR    0
#define TIOCL_SELWORD    1
#define TIOCL_SELLINE    2
#define TIOCL_SELPOINTER 3
#define TIOCL_SELCLEAR   4
#define TIOCL_SELMOUSEREPORT 16
#define TIOCL_SELBUTTONMASK 15
#define TIOCL_GETSHIFTSTATE 6
#define TIOCL_GETMOUSEREPORTING 7
#define TIOCL_SETVESABLANK 10
#define TIOCL_GETKMSGREDIRECT 17
EOF
cat >"$PRIVATE_INCLUDE/linux/unix_diag.h" <<'EOF'
#pragma once
#include <linux/types.h>
enum {
    UNIX_DIAG_NAME,
    UNIX_DIAG_VFS,
    UNIX_DIAG_PEER,
    UNIX_DIAG_ICONS,
    UNIX_DIAG_RQLEN,
    UNIX_DIAG_MEMINFO,
    UNIX_DIAG_SHUTDOWN,
    UNIX_DIAG_UID,
};
struct unix_diag_req {
    __u8 sdiag_family;
    __u8 sdiag_protocol;
    __u16 pad;
    __u32 udiag_states;
    __u32 udiag_ino;
    __u32 udiag_show;
    __u32 udiag_cookie[2];
};
struct unix_diag_msg {
    __u8 udiag_family;
    __u8 udiag_type;
    __u8 udiag_state;
    __u8 pad;
    __u32 udiag_ino;
    __u32 udiag_cookie[2];
};
struct unix_diag_rqlen {
    __u32 udiag_rqueue;
    __u32 udiag_wqueue;
};
EOF
cat >"$PRIVATE_INCLUDE/termios.h" <<'EOF'
#ifndef AKAOS_UDEV_TERMIOS_H
#define AKAOS_UDEV_TERMIOS_H
#define termios __akaos_raw_termios
#define tcgetattr __akaos_raw_tcgetattr
#define tcsetattr __akaos_raw_tcsetattr
#define cfmakeraw __akaos_raw_cfmakeraw
#include_next <termios.h>
#undef termios
#undef tcgetattr
#undef tcsetattr
#undef cfmakeraw
#undef NCCS
#define NCCS 32
struct termios {
    tcflag_t c_iflag;
    tcflag_t c_oflag;
    tcflag_t c_cflag;
    tcflag_t c_lflag;
    cc_t c_line;
    cc_t c_cc[NCCS];
    unsigned int c_ispeed;
    unsigned int c_ospeed;
};
#define IGNBRK  0000001
#define BRKINT  0000002
#define IGNPAR  0000004
#define PARMRK  0000010
#define INPCK   0000020
#define ISTRIP  0000040
#define INLCR   0000100
#define IGNCR   0000200
#define IXON    0002000
#define IXOFF   0010000
#define IUCLC   0001000
#define IMAXBEL 0020000
#define IUTF8   0040000
#define CSIZE   0000060
#define CS8     0000060
#define CSTOPB  0000100
#define CREAD   0000200
#define PARENB  0000400
#define PARODD  0001000
#define HUPCL   0002000
#define CLOCAL  0004000
#define ECHOK   0000040
#define ECHONL  0000100
#define NOFLSH  0000200
#define TOSTOP  0000400
#define ECHOCTL 0001000
#define ECHOKE  0004000
#define IEXTEN  0100000
#define VSTART  8
#define VSTOP   9
#define VSUSP_COMPAT VSUSP
#define VEOL    11
#define VREPRINT 12
#define VDISCARD 13
#define VWERASE 14
#define VLNEXT  15
#define VEOL2   16
int __akaos_udev_tcgetattr(int fd, struct termios *t);
int __akaos_udev_tcsetattr(int fd, int actions, const struct termios *t);
static inline int tcgetattr(int fd, struct termios *t) { return __akaos_udev_tcgetattr(fd, t); }
static inline int tcsetattr(int fd, int a, const struct termios *t) { return __akaos_udev_tcsetattr(fd, a, t); }
static inline void cfmakeraw(struct termios *t) {
    if (!t) return;
    t->c_iflag &= ~(IGNBRK | BRKINT | PARMRK | ISTRIP | INLCR | IGNCR | ICRNL | IXON);
    t->c_oflag &= ~OPOST;
    t->c_lflag &= ~(ECHO | ECHONL | ICANON | ISIG | IEXTEN);
    t->c_cflag &= ~(CSIZE | PARENB);
    t->c_cflag |= CS8;
    t->c_cc[VMIN] = 1;
    t->c_cc[VTIME] = 0;
}
#endif
EOF
cat >"$PRIVATE_INCLUDE/linux/vt.h" <<'EOF'
#pragma once
#define VT_GETSTATE    0x5603
#define VT_ACTIVATE    0x5606
#define VT_WAITACTIVE  0x5607
#define VT_DISALLOCATE 0x5608
#define VT_GETMODE     0x5601
#define VT_SETMODE     0x5602
#define VT_RELDISP     0x5605
#define VT_AUTO        0x00
#define VT_PROCESS     0x01
struct vt_mode {
    char mode;
    char waitv;
    short relsig;
    short acqsig;
    short frsig;
};
struct vt_stat {
    unsigned short v_active;
    unsigned short v_signal;
    unsigned short v_state;
};
EOF
cat >"$PRIVATE_INCLUDE/netinet/ip.h" <<'EOF'
#pragma once
#include <stdint.h>
#define IPTOS_LOWCOST  0x02
#define IPTOS_LOWDELAY 0x10
#define IPTOS_THROUGHPUT 0x08
#define IPTOS_RELIABILITY 0x04
#define IPTOS_ECN_NOT_ECT 0x00
EOF
cat >"$PRIVATE_INCLUDE/sys/personality.h" <<'EOF'
#pragma once
#define PER_LINUX   0x0000
#define PER_LINUX32 0x0008
static inline int personality(unsigned long persona) { (void)persona; return PER_LINUX; }
EOF
cat >"$PRIVATE_INCLUDE/sys/resource.h" <<'EOF'
#ifndef AKAOS_UDEV_SYS_RESOURCE_H
#define AKAOS_UDEV_SYS_RESOURCE_H
#include_next <sys/resource.h>
int prlimit(pid_t pid, int resource, const struct rlimit *new_limit, struct rlimit *old_limit);
#endif
EOF
cat >"$PRIVATE_INCLUDE/sys/wait.h" <<'EOF'
#ifndef AKAOS_UDEV_SYS_WAIT_H
#define AKAOS_UDEV_SYS_WAIT_H
#include_next <sys/wait.h>
struct __akaos_udev_siginfo;
int waitid(idtype_t idtype, id_t id, struct __akaos_udev_siginfo *infop, int options);
#endif
EOF
cat >"$PRIVATE_INCLUDE/pwd.h" <<'EOF'
#ifndef AKAOS_UDEV_PWD_H
#define AKAOS_UDEV_PWD_H
#include_next <pwd.h>
#include <stdio.h>
int putpwent(const struct passwd *p, FILE *stream);
struct passwd *fgetpwent(FILE *stream);
#endif
EOF
cat >"$PRIVATE_INCLUDE/grp.h" <<'EOF'
#ifndef AKAOS_UDEV_GRP_H
#define AKAOS_UDEV_GRP_H
#include_next <grp.h>
#include <stdio.h>
int putgrent(const struct group *g, FILE *stream);
struct group *fgetgrent(FILE *stream);
#endif
EOF
cat >"$PRIVATE_INCLUDE/net/ethernet.h" <<'EOF'
#pragma once
#include <stdint.h>
#define ETH_ALEN 6
struct ether_addr {
    uint8_t ether_addr_octet[ETH_ALEN];
} __attribute__((packed));
struct ether_header {
    uint8_t ether_dhost[ETH_ALEN];
    uint8_t ether_shost[ETH_ALEN];
    uint16_t ether_type;
} __attribute__((packed));
EOF
cat >"$PRIVATE_INCLUDE/sys/syslog.h" <<'EOF'
#pragma once
#include <syslog.h>
EOF
cat >"$PRIVATE_INCLUDE/sys/vfs.h" <<'EOF'
#pragma once
#include <sys/statfs.h>
EOF
cat >"$PRIVATE_INCLUDE/utmpx.h" <<'EOF'
#pragma once
#include <sys/time.h>
#include <sys/types.h>
#define USER_PROCESS 7
#define DEAD_PROCESS 8
struct utmpx {
    short ut_type;
    pid_t ut_pid;
    char ut_line[32];
    char ut_id[4];
    char ut_user[32];
    char ut_host[256];
    struct { short e_termination; short e_exit; } ut_exit;
    long ut_session;
    struct timeval ut_tv;
    int ut_addr_v6[4];
    char __unused[20];
};
EOF
cat >"$PRIVATE_INCLUDE/errno.h" <<'EOF'
#ifndef AKAOS_UDEV_ERRNO_H
#define AKAOS_UDEV_ERRNO_H
#include_next <errno.h>
#ifndef ECHRNG
#define ECHRNG       44
#define EL2NSYNC     45
#define EL3HLT       46
#define EL3RST       47
#define ELNRNG       48
#define EUNATCH      49
#define ENOCSI       50
#define EL2HLT       51
#define EBADE        52
#define EBADR        53
#define EXFULL       54
#define EBADRQC      56
#define EBADSLT      57
#define EBFONT       59
#define ENOSTR       60
#define ENONET       64
#define ENOPKG       65
#define ENOLINK      67
#define EADV         68
#define ESRMNT       69
#define EDOTDOT      73
#define ENOTUNIQ     76
#define EBADFD       77
#define EREMCHG      78
#define ELIBACC      79
#define ELIBBAD      80
#define ELIBSCN      81
#define ELIBMAX      82
#define ELIBEXEC     83
#define ERESTART     85
#define EUCLEAN      117
#define ENOTNAM      118
#define ENAVAIL      119
#define EISNAM       120
#define ENOKEY       126
#define EKEYEXPIRED  127
#define EKEYREVOKED  128
#define EKEYREJECTED 129
#define ERFKILL      132
#define EHWPOISON    133
#endif
#endif
EOF
cat >"$PRIVATE_INCLUDE/sys/types.h" <<'EOF'
#ifndef AKAOS_UDEV_SYS_TYPES_H
#define AKAOS_UDEV_SYS_TYPES_H
#include_next <sys/types.h>
#ifndef __akaos_sigset_t_defined
#define __akaos_sigset_t_defined
typedef uint32_t sigset_t;
#endif
#include <endian.h>
#include <time.h>
#include <pthread.h>
#include <sys/uio.h>
#include <unistd.h>
#endif
EOF
cat >"$PRIVATE_INCLUDE/signal.h" <<'EOF'
#ifndef AKAOS_UDEV_SIGNAL_H
#define AKAOS_UDEV_SIGNAL_H
struct timespec;
#define siginfo_t __akaos_raw_siginfo_t
#define sigaction __akaos_raw_sigaction
#define sigaction_t __akaos_raw_sigaction_t
#include_next <signal.h>
#undef siginfo_t
#undef sigaction
#undef sigaction_t
typedef union sigval {
    int sival_int;
    void *sival_ptr;
} sigval_t;
typedef struct __akaos_udev_siginfo {
    int si_signo;
    int si_errno;
    int si_code;
    int __pad0;
    pid_t si_pid;
    uid_t si_uid;
    int si_status;
    void *si_addr;
    union sigval si_value;
    long _si_pad[10];
} siginfo_t;
#define si_int si_value.sival_int
#define si_ptr si_value.sival_ptr
struct sigaction {
    union {
        void (*sa_handler)(int);
        void (*sa_sigaction)(int, siginfo_t *, void *);
    };
    uint32_t sa_mask;
    uint32_t sa_flags;
    void (*sa_restorer)(void);
};
#define SIGEV_SIGNAL 0
#define SIGEV_NONE   1
#define SIGEV_THREAD 2
#define SI_QUEUE (-1)
typedef struct sigevent {
    union sigval sigev_value;
    int sigev_signo;
    int sigev_notify;
    union {
        int _pad[12];
        pid_t _tid;
    } _sigev_un;
} sigevent_t;
#include <time.h>
int __akaos_udev_sigaction(int signum, const struct sigaction *act, struct sigaction *oldact);
static inline int sigaction(int signum, const struct sigaction *act, struct sigaction *oldact) {
    return __akaos_udev_sigaction(signum, act, oldact);
}
int sigqueue(pid_t pid, int sig, const union sigval value);
int sigtimedwait(const sigset_t *set, siginfo_t *info, const struct timespec *timeout);
#endif
EOF
cat >"$PRIVATE_INCLUDE/time.h" <<'EOF'
#ifndef AKAOS_UDEV_TIME_H
#define AKAOS_UDEV_TIME_H
#include_next <time.h>
#ifndef __AKAOS_UDEV_TIMER_T_DEFINED
#define __AKAOS_UDEV_TIMER_T_DEFINED
typedef void *timer_t;
struct sigevent;
int timer_create(clockid_t clockid, struct sigevent *sevp, timer_t *timerid);
int timer_settime(timer_t timerid, int flags, const struct itimerspec *new_value, struct itimerspec *old_value);
#endif
#endif
EOF
cat >"$PRIVATE_INCLUDE/glob.h" <<'EOF'
#ifndef AKAOS_UDEV_GLOB_H
#define AKAOS_UDEV_GLOB_H
#define glob_t __akaos_orig_glob_t
#define glob __akaos_orig_glob
#define globfree __akaos_orig_globfree
#include_next <glob.h>
#undef glob_t
#undef glob
#undef globfree
struct dirent;
struct stat;
typedef struct {
    size_t gl_pathc;
    char **gl_pathv;
    size_t gl_offs;
    int gl_flags;
    void (*gl_closedir)(void *);
    struct dirent *(*gl_readdir)(void *);
    void *(*gl_opendir)(const char *);
    int (*gl_lstat)(const char *, struct stat *);
    int (*gl_stat)(const char *, struct stat *);
} glob_t;
int glob(const char *pattern, int flags, int (*errfunc)(const char *epath, int eerrno), glob_t *pglob);
void globfree(glob_t *pglob);
#endif
EOF
cat >"$PRIVATE_INCLUDE/dirent.h" <<'EOF'
#ifndef AKAOS_UDEV_DIRENT_H
#define AKAOS_UDEV_DIRENT_H
#include_next <dirent.h>
ssize_t getdents64(int fd, void *dirp, size_t count);
#endif
EOF
cat >"$PRIVATE_INCLUDE/fcntl.h" <<'EOF'
#ifndef AKAOS_UDEV_FCNTL_H
#define AKAOS_UDEV_FCNTL_H
#include_next <fcntl.h>
#ifndef MAX_HANDLE_SZ
#define MAX_HANDLE_SZ 128
struct file_handle {
    unsigned int handle_bytes;
    int handle_type;
    unsigned char f_handle[];
};
int name_to_handle_at(int dirfd, const char *pathname, struct file_handle *handle, int *mount_id, int flags);
int open_by_handle_at(int mount_fd, struct file_handle *handle, int flags);
#endif
#endif
EOF
cat >"$PRIVATE_INCLUDE/sched.h" <<'EOF'
#ifndef AKAOS_UDEV_SCHED_H
#define AKAOS_UDEV_SCHED_H
#include_next <sched.h>
#ifndef CLONE_VM
#define CLONE_VM             0x00000100
#define CLONE_PIDFD          0x00001000
#define CLONE_PARENT_SETTID  0x00100000
#define CLONE_CHILD_CLEARTID 0x00200000
#define CLONE_SETTLS         0x00080000
#define CLONE_CHILD_SETTID   0x01000000
int setns(int fd, int nstype);
int unshare(int flags);
int clone(int (*fn)(void *), void *stack, int flags, void *arg, ...);
#endif
#endif
EOF
cat >"$PRIVATE_INCLUDE/unistd.h" <<'EOF'
#ifndef AKAOS_UDEV_UNISTD_H
#define AKAOS_UDEV_UNISTD_H
#include_next <unistd.h>
int syncfs(int fd);
pid_t gettid(void);
int pause(void);
char *get_current_dir_name(void);
#endif
EOF
cat >"$PRIVATE_INCLUDE/sys/stat.h" <<'EOF'
#ifndef AKAOS_UDEV_SYS_STAT_H
#define AKAOS_UDEV_SYS_STAT_H
#include_next <sys/stat.h>
#include <linux/types.h>
#ifndef STATX_TYPE
struct statx_timestamp {
    __s64 tv_sec;
    __u32 tv_nsec;
    __s32 __reserved;
};
struct statx {
    __u32 stx_mask;
    __u32 stx_blksize;
    __u64 stx_attributes;
    __u32 stx_nlink;
    __u32 stx_uid;
    __u32 stx_gid;
    __u16 stx_mode;
    __u16 __spare0[1];
    __u64 stx_ino;
    __u64 stx_size;
    __u64 stx_blocks;
    __u64 stx_attributes_mask;
    struct statx_timestamp stx_atime;
    struct statx_timestamp stx_btime;
    struct statx_timestamp stx_ctime;
    struct statx_timestamp stx_mtime;
    __u32 stx_rdev_major;
    __u32 stx_rdev_minor;
    __u32 stx_dev_major;
    __u32 stx_dev_minor;
    __u64 stx_mnt_id;
    __u32 stx_dio_mem_align;
    __u32 stx_dio_offset_align;
    __u64 stx_subvol;
    __u32 stx_atomic_write_unit_min;
    __u32 stx_atomic_write_unit_max;
    __u32 stx_atomic_write_segments_max;
    __u32 stx_dio_read_offset_align;
    __u32 stx_atomic_write_unit_max_opt;
    __u32 __spare2[1];
    __u64 __spare3[8];
};
#define STATX_TYPE          0x00000001U
#define STATX_MODE          0x00000002U
#define STATX_NLINK         0x00000004U
#define STATX_UID           0x00000008U
#define STATX_GID           0x00000010U
#define STATX_ATIME         0x00000020U
#define STATX_MTIME         0x00000040U
#define STATX_CTIME         0x00000080U
#define STATX_INO           0x00000100U
#define STATX_SIZE          0x00000200U
#define STATX_BLOCKS        0x00000400U
#define STATX_BASIC_STATS   0x000007ffU
#define STATX_BTIME         0x00000800U
#define STATX_MNT_ID        0x00001000U
#define STATX_ALL           0x00000fffU
#define AT_STATX_SYNC_AS_STAT 0x0000
#define AT_STATX_FORCE_SYNC   0x2000
#define AT_STATX_DONT_SYNC    0x4000
#define AT_EMPTY_PATH         0x1000
#define AT_NO_AUTOMOUNT       0x0800
#endif
int statx(int dirfd, const char *pathname, int flags, unsigned int mask, struct statx *statxbuf);
int fallocate(int fd, int mode, off_t offset, off_t len);
#endif
EOF
cat >"$PRIVATE_INCLUDE/sys/quota.h" <<'EOF'
#ifndef AKAOS_UDEV_SYS_QUOTA_H
#define AKAOS_UDEV_SYS_QUOTA_H
#include <stdint.h>
#endif
EOF
cat >"$PRIVATE_INCLUDE/sys/syscall.h" <<'EOF'
#ifndef AKAOS_UDEV_SYS_SYSCALL_H
#define AKAOS_UDEV_SYS_SYSCALL_H
#define __NR_clone 56
#define __NR_capget 125
#define SYS_capget 125
#define __NR_capset 126
#define SYS_capset 126
#define __NR_pivot_root 155
#define __NR_gettid 186
#define SYS_gettid 186
#define __NR_add_key 248
#define __NR_request_key 249
#define __NR_keyctl 250
#define __NR_ioprio_set 251
#define __NR_ioprio_get 252
#define __NR_set_mempolicy 238
#define __NR_get_mempolicy 239
#define __NR_rt_tgsigqueueinfo 297
#define __NR_kcmp 312
#define __NR_sched_setattr 314
#define __NR_renameat2 316
#define __NR_memfd_create 319
#define SYS_memfd_create 319
#define __NR_bpf 321
#define __NR_execveat 322
#define __NR_statx 332
#define __NR_pidfd_send_signal 424
#define __NR_open_tree 428
#define __NR_move_mount 429
#define __NR_fsopen 430
#define __NR_fsconfig 431
#define __NR_fsmount 432
#define __NR_pidfd_open 434
#define __NR_close_range 436
#define __NR_openat2 437
#define __NR_mount_setattr 442
#define __NR_quotactl_fd 443
#define __NR_setxattrat 463
#define __NR_removexattrat 466
#define __NR_open_tree_attr 467
long syscall(long number, ...);
#endif
EOF
cat >"$WORKROOT/udev-compat.c" <<'EOF'
#include <errno.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>
long syscall(long number, ...) { (void)number; errno = ENOSYS; return -1; }
ssize_t getxattr(const char *p, const char *n, void *v, size_t s) { (void)p;(void)n;(void)v;(void)s; errno = ENOTSUP; return -1; }
ssize_t lgetxattr(const char *p, const char *n, void *v, size_t s) { (void)p;(void)n;(void)v;(void)s; errno = ENOTSUP; return -1; }
ssize_t fgetxattr(int fd, const char *n, void *v, size_t s) { (void)fd;(void)n;(void)v;(void)s; errno = ENOTSUP; return -1; }
int setxattr(const char *p, const char *n, const void *v, size_t s, int f) { (void)p;(void)n;(void)v;(void)s;(void)f; errno = ENOTSUP; return -1; }
int lsetxattr(const char *p, const char *n, const void *v, size_t s, int f) { (void)p;(void)n;(void)v;(void)s;(void)f; errno = ENOTSUP; return -1; }
int fsetxattr(int fd, const char *n, const void *v, size_t s, int f) { (void)fd;(void)n;(void)v;(void)s;(void)f; errno = ENOTSUP; return -1; }
ssize_t listxattr(const char *p, char *l, size_t s) { (void)p;(void)l;(void)s; errno = ENOTSUP; return -1; }
ssize_t llistxattr(const char *p, char *l, size_t s) { (void)p;(void)l;(void)s; errno = ENOTSUP; return -1; }
ssize_t flistxattr(int fd, char *l, size_t s) { (void)fd;(void)l;(void)s; errno = ENOTSUP; return -1; }
int removexattr(const char *p, const char *n) { (void)p;(void)n; errno = ENOTSUP; return -1; }
int lremovexattr(const char *p, const char *n) { (void)p;(void)n; errno = ENOTSUP; return -1; }
int fremovexattr(int fd, const char *n) { (void)fd;(void)n; errno = ENOTSUP; return -1; }
int inotify_init(void) { errno = ENOSYS; return -1; }
int inotify_init1(int flags) { (void)flags; errno = ENOSYS; return -1; }
int inotify_add_watch(int fd, const char *pathname, uint32_t mask) { (void)fd;(void)pathname;(void)mask; errno = ENOSYS; return -1; }
int inotify_rm_watch(int fd, int wd) { (void)fd;(void)wd; errno = ENOSYS; return -1; }
int getspnam_r(const char *name, void *spbuf, char *buf, size_t buflen, void **spbufp) {
    (void)name; (void)spbuf; (void)buf; (void)buflen;
    if (spbufp) *spbufp = NULL;
    return ENOENT;
}
int statx(int dirfd, const char *pathname, int flags, unsigned int mask, void *statxbuf) {
    (void)dirfd; (void)pathname; (void)flags; (void)mask; (void)statxbuf;
    errno = ENOSYS;
    return -1;
}
ssize_t getdents64(int fd, void *dirp, size_t count) {
    (void)fd; (void)dirp; (void)count;
    errno = ENOSYS;
    return -1;
}
int name_to_handle_at(int dirfd, const char *pathname, void *handle, int *mount_id, int flags) {
    (void)dirfd; (void)pathname; (void)handle; (void)mount_id; (void)flags;
    errno = EOPNOTSUPP;
    return -1;
}
int open_by_handle_at(int mount_fd, void *handle, int flags) {
    (void)mount_fd; (void)handle; (void)flags;
    errno = EOPNOTSUPP;
    return -1;
}
int setns(int fd, int nstype) { (void)fd; (void)nstype; errno = ENOSYS; return -1; }
int unshare(int flags) { (void)flags; errno = ENOSYS; return -1; }
int syncfs(int fd) { (void)fd; return 0; }
int gettid(void) { return 1; }
int pause(void) { errno = EINTR; return -1; }
char *get_current_dir_name(void) {
    extern char *getcwd(char *, size_t);
    return getcwd((void *)0, 0);
}
int __fsetlocking(void *stream, int type) { (void)stream; (void)type; return 1; }
void *fmemopen(void *buf, size_t size, const char *mode) {
    (void)buf; (void)size; (void)mode; errno = ENOSYS; return (void *)0;
}
int accept4(int sockfd, void *addr, void *addrlen, int flags) {
    (void)sockfd; (void)addr; (void)addrlen; (void)flags; errno = ENOSYS; return -1;
}
int waitid(int idtype, int id, void *infop, int options) {
    (void)idtype; (void)id; (void)infop; (void)options; errno = ENOSYS; return -1;
}
int sigqueue(int pid, int sig, const union { int i; void *p; } val) {
    (void)pid; (void)sig; (void)val; errno = ENOSYS; return -1;
}
int sigtimedwait(const void *set, void *info, const void *timeout) {
    (void)set; (void)info; (void)timeout; errno = ENOSYS; return -1;
}
int timer_create(int clockid, void *sevp, void **timerid) {
    (void)clockid; (void)sevp; (void)timerid; errno = ENOSYS; return -1;
}
int timer_settime(void *timerid, int flags, const void *new_val, void *old_val) {
    (void)timerid; (void)flags; (void)new_val; (void)old_val; errno = ENOSYS; return -1;
}
int __akaos_udev_sigaction(int signum, const void *act, void *oldact) {
    extern int sigaction(int, const void *, void *);
    return sigaction(signum, act, oldact);
}
int fallocate(int fd, int mode, off_t offset, off_t len) {
    (void)fd; (void)mode; (void)offset; (void)len; errno = EOPNOTSUPP; return -1;
}
int mq_getattr(int mqdes, void *attr) {
    (void)mqdes; (void)attr; errno = ENOSYS; return -1;
}
int prlimit(pid_t pid, int resource, const void *new_limit, void *old_limit) {
    (void)pid; (void)resource; (void)new_limit; (void)old_limit; errno = ENOSYS; return -1;
}
int putpwent(const void *p, void *stream) { (void)p; (void)stream; errno = ENOSYS; return -1; }
int putspent(const void *p, void *stream) { (void)p; (void)stream; errno = ENOSYS; return -1; }
int putgrent(const void *g, void *stream) { (void)g; (void)stream; errno = ENOSYS; return -1; }
void *fgetpwent(void *stream) { (void)stream; errno = ENOSYS; return (void *)0; }
void *fgetspent(void *stream) { (void)stream; errno = ENOSYS; return (void *)0; }
void *fgetgrent(void *stream) { (void)stream; errno = ENOSYS; return (void *)0; }
ssize_t mq_receive(int mqdes, char *msg_ptr, size_t msg_len, unsigned int *msg_prio) {
    (void)mqdes; (void)msg_ptr; (void)msg_len; (void)msg_prio; errno = ENOSYS; return -1;
}
int clone(int (*fn)(void *), void *stack, int flags, void *arg, ...) {
    (void)fn; (void)stack; (void)flags; (void)arg; errno = ENOSYS; return -1;
}
struct udev_compat_termios {
    unsigned int c_iflag, c_oflag, c_cflag, c_lflag;
    unsigned char c_line;
    unsigned char c_cc[32];
    unsigned int c_ispeed, c_ospeed;
};
struct akaos_compat_termios {
    unsigned int c_iflag, c_oflag, c_cflag, c_lflag;
    unsigned char c_cc[8];
};
int __akaos_udev_tcgetattr(int fd, struct udev_compat_termios *t) {
    extern int tcgetattr(int, void *);
    struct akaos_compat_termios raw;
    int rc = tcgetattr(fd, &raw);
    if (rc == 0 && t) {
        t->c_iflag = raw.c_iflag; t->c_oflag = raw.c_oflag;
        t->c_cflag = raw.c_cflag; t->c_lflag = raw.c_lflag;
        t->c_line = 0;
        for (int i = 0; i < 32; ++i) t->c_cc[i] = i < 8 ? raw.c_cc[i] : 0;
        t->c_ispeed = 38400; t->c_ospeed = 38400;
    }
    return rc;
}
int __akaos_udev_tcsetattr(int fd, int actions, const struct udev_compat_termios *t) {
    extern int tcsetattr(int, int, const void *);
    if (!t) { errno = EINVAL; return -1; }
    struct akaos_compat_termios raw;
    raw.c_iflag = t->c_iflag; raw.c_oflag = t->c_oflag;
    raw.c_cflag = t->c_cflag; raw.c_lflag = t->c_lflag;
    for (int i = 0; i < 8; ++i) raw.c_cc[i] = t->c_cc[i];
    return tcsetattr(fd, actions, &raw);
}
EOF
clang --target=x86_64-unknown-none-elf -Os -g0 -fPIC -fstack-protector-strong -D_FORTIFY_SOURCE=2 \
    -ffreestanding -fno-builtin -nostdinc -idirafter "$LLVM_RESOURCE_DIR" \
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
    -c "$WORKROOT/udev-compat.c" -o "$WORKROOT/udev-compat.o"
export CFLAGS="-Os -g0 -ffunction-sections -fdata-sections -ffreestanding -fno-builtin -fno-strict-aliasing -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small -nostdinc -idirafter $PRIVATE_INCLUDE -idirafter $ROOT_DIR/sdk/include -idirafter $ROOT_DIR/userspace/libc/include -idirafter $LLVM_RESOURCE_DIR -D__AKAOS__ -D__linux__ -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -I$SYSROOT/usr/local/include -ffile-prefix-map=$ROOT_DIR=/akaos"
export LDFLAGS="-nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,max-page-size=0x1000 -Wl,-s -Wl,--strip-all $WORKROOT/udev-compat.o -L$SYSROOT/usr/local/lib -L$BUILD_DIR -Wl,--no-as-needed $BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6 -Wl,--as-needed"
MESON_ARGS=(
    --cross-file "$CROSS_FILE"
    --prefix=/usr/local --libdir=lib --buildtype=release --wrap-mode=nofallback
    --auto-features=disabled -Dlibc=musl -Dmode=release -Dvcs-tag=false
    -Dstatic-libsystemd=false -Dstatic-libudev=false
    -Dtests=false -Dslow-tests=false -Dfuzz-tests=false -Dinstall-tests=false
    -Dman=false -Dhtml=false -Dtranslations=false
)
SCRIPT_SHA256="$(sha256sum "${BASH_SOURCE[0]}" "$PATCH_FILE" | sha256sum | cut -d' ' -f1)"
UDEV_STAMP="$BUILD_TREE/.akaos-config-$SCRIPT_SHA256"
if [[ -f "$UDEV_STAMP" && -f "$BUILD_TREE/meson-private/coredata.dat" ]]; then
    meson setup --reconfigure "${MESON_ARGS[@]}" "$BUILD_TREE" "$SOURCE_DIR" >"$BUILD_TREE/configure.log" 2>&1 || fail_log "$BUILD_TREE/configure.log" 'Meson configuration'
else
    rm -rf "$BUILD_TREE"
    mkdir -p "$BUILD_TREE"
    meson setup "${MESON_ARGS[@]}" "$BUILD_TREE" "$SOURCE_DIR" >"$BUILD_TREE/configure.log" 2>&1 || fail_log "$BUILD_TREE/configure.log" 'Meson configuration'
    touch "$UDEV_STAMP"
fi
meson compile -C "$BUILD_TREE" --jobs "$JOBS" libudev >"$BUILD_TREE/build.log" 2>&1 || fail_log "$BUILD_TREE/build.log" 'libudev compilation'

LIBRARY="$BUILD_TREE/libudev.so.1.7.12"
[[ -f "$LIBRARY" ]] || fail "Meson did not produce $LIBRARY"
install -m 0755 "$LIBRARY" "$SYSROOT/usr/local/lib/libudev.so.1.7.12"
ln -sfn libudev.so.1.7.12 "$SYSROOT/usr/local/lib/libudev.so.1"
ln -sfn libudev.so.1 "$SYSROOT/usr/local/lib/libudev.so"
install -m 0644 "$SOURCE_DIR/src/libudev/libudev.h" "$SYSROOT/usr/local/include/libudev.h"
printf '%s\n' \
    'prefix=/usr/local' \
    'execdir=${prefix}/bin' \
    'libdir=${prefix}/lib' \
    'includedir=${prefix}/include' \
    '' \
    'Name: libudev' \
    'Description: Library to access udev device information' \
    "Version: $VERSION" \
    'Libs: -L${libdir} -ludev' \
    'Cflags: -I${includedir}' \
    >"$SYSROOT/usr/local/lib/pkgconfig/libudev.pc"

verify_library() {
    local library="$1" soname="$2" symbol="$3"
    local header programs dynamic sections dynsyms needed
    [[ -f "$library" ]] || fail "missing output library: $library"
    header="$(llvm-readelf -hW "$library")"
    programs="$(llvm-readelf -lW "$library")"
    dynamic="$(llvm-readelf -dW "$library")"
    sections="$(llvm-readelf -SW "$library")"
    dynsyms="$(llvm-readelf --dyn-syms -W "$library")"
    grep -Eq 'Type:[[:space:]]+DYN' <<<"$header" || fail "$library is not a shared object"
    grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header" || fail "$library has the wrong architecture"
    grep -Fq "Library soname: [$soname]" <<<"$dynamic" || fail "$library has the wrong SONAME"
    grep -q 'GNU_RELRO' <<<"$programs" || fail "$library lacks GNU_RELRO"
    grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic" || fail "$library lacks BIND_NOW"
    grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs" || fail "$library lacks a non-executable stack"
    if grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections"; then fail "$library is not stripped"; fi
    grep -q '__stack_chk_fail' <<<"$dynsyms" || fail "$library has no stack-protector reference"
    if grep -Eq '\((RPATH|RUNPATH|TEXTREL)\)|Requesting program interpreter' <<<"$dynamic$programs"; then
        fail "$library contains an rpath, text relocation, or interpreter"
    fi
    while IFS= read -r needed; do
        [[ -n "$needed" ]] || continue
        case "$needed" in
            *'[libc.so.6]'|*'[libm.so.6]') ;;
            *) fail "$library has an unexpected dependency: $needed" ;;
        esac
    done < <(grep 'Shared library:' <<<"$dynamic" || true)
    local syms
    syms="$(llvm-nm -D --defined-only "$library")"
    grep -Eq "[[:space:]]$symbol(@@|$)" <<<"$syms" || fail "$library does not export $symbol"
    printf '[PASS] %s: ELF64 x86_64, SONAME, full RELRO/NOW, NX stack, stripped, stack protector\n' "$soname"
}
verify_library "$SYSROOT/usr/local/lib/libudev.so.1.7.12" libudev.so.1 udev_new

SMOKE="$BUILD_TREE/smoke.c"
printf '%s\n' '#include <libudev.h>' \
    'void *akaos_udev_context(void) { struct udev *udev = udev_new(); udev_unref(udev); return 0; }' >"$SMOKE"
clang --target=x86_64-unknown-none-elf -std=c11 -Os -ffreestanding -fno-builtin \
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone \
    -nostdinc -idirafter "$LLVM_RESOURCE_DIR" -D__AKAOS__ -D_GNU_SOURCE \
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
    -I"$SYSROOT/usr/local/include" -fPIC -shared -nostdlib -fuse-ld=lld \
    -Wl,--no-undefined -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s \
    "$SMOKE" -L"$SYSROOT/usr/local/lib" -Wl,-l:libudev.so.1 \
    "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -o "$BUILD_TREE/smoke.so"

[[ -f "$SYSROOT/usr/local/include/libudev.h" ]] || fail 'missing installed libudev header'
[[ "$(pkg-config --modversion libudev)" == "$VERSION" ]] || fail 'libudev pkg-config version verification failed'
if [[ "$(pkg-config --libs --static libudev)" == *'-lpthread'* || "$(pkg-config --libs --static libudev)" == *'-lrt'* || "$(pkg-config --libs --static libudev)" == *'-ldl'* ]]; then
    fail 'libudev pkg-config metadata refers to unavailable host compatibility libraries'
fi
printf '[DONE] Upstream libudev %s x86_64: %s\n' "$VERSION" "$SYSROOT/usr/local/lib/libudev.so.1.7.12"
