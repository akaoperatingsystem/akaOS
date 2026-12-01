#include <sys/inotify.h>

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define AKAOS_INOTIFY_BASE     1088
#define AKAOS_INOTIFY_CAPACITY 16U
#define AKAOS_INOTIFY_WATCHES  64U

struct akaos_inotify_watch {
    int used;
    int wd;
    uint32_t mask;
};

struct akaos_inotify_object {
    int used;
    int descriptor;
    int read_fd;
    int write_fd;
    int flags;
    uint32_t descriptor_flags;
    int next_wd;
    struct akaos_inotify_watch watches[AKAOS_INOTIFY_WATCHES];
};

static struct akaos_inotify_object inotify_objects[AKAOS_INOTIFY_CAPACITY];

static struct akaos_inotify_object *find_inotify(int descriptor) {
    if (descriptor < AKAOS_INOTIFY_BASE ||
        descriptor >= AKAOS_INOTIFY_BASE + (int)AKAOS_INOTIFY_CAPACITY)
        return NULL;
    struct akaos_inotify_object *object =
        &inotify_objects[descriptor - AKAOS_INOTIFY_BASE];
    return object->used && object->descriptor == descriptor ? object : NULL;
}

int __akaos_inotify_descriptor_valid(int descriptor) {
    return find_inotify(descriptor) != NULL;
}

int __akaos_inotify_poll_fd(int descriptor, short events) {
    (void)events;
    struct akaos_inotify_object *object = find_inotify(descriptor);
    return object ? object->read_fd : descriptor;
}

int __akaos_inotify_read(int descriptor, void *buffer, size_t length,
                           ssize_t *result) {
    struct akaos_inotify_object *object = find_inotify(descriptor);
    if (!object) return 0;
    if (!buffer && length > 0U) {
        errno = EFAULT;
        *result = -1;
        return 1;
    }
    *result = read(object->read_fd, buffer, length);
    return 1;
}

int __akaos_inotify_fcntl(int descriptor, int command, uint64_t argument,
                            int *result) {
    struct akaos_inotify_object *object = find_inotify(descriptor);
    if (!object) return 0;
    if (command == F_GETFD) {
        *result = (int)object->descriptor_flags;
        return 1;
    }
    if (command == F_SETFD) {
        object->descriptor_flags = (uint32_t)(argument & FD_CLOEXEC);
        *result = 0;
        return 1;
    }
    *result = fcntl(object->read_fd, command, (int)argument);
    return 1;
}

int __akaos_inotify_close(int descriptor) {
    struct akaos_inotify_object *object = find_inotify(descriptor);
    if (!object) return 0;
    if (object->read_fd >= 0) close(object->read_fd);
    if (object->write_fd >= 0) close(object->write_fd);
    object->read_fd = -1;
    object->write_fd = -1;
    object->used = 0;
    object->descriptor = -1;
    return 1;
}

int inotify_init1(int flags) {
    if (flags & ~(IN_CLOEXEC | IN_NONBLOCK)) {
        errno = EINVAL;
        return -1;
    }
    for (size_t index = 0; index < AKAOS_INOTIFY_CAPACITY; ++index) {
        struct akaos_inotify_object *object = &inotify_objects[index];
        if (object->used) continue;
        int descriptors[2];
        int pipe_flags = 0;
        if (flags & IN_CLOEXEC) pipe_flags |= O_CLOEXEC;
        if (flags & IN_NONBLOCK) pipe_flags |= O_NONBLOCK;
        if (pipe2(descriptors, pipe_flags) < 0) return -1;
        memset(object, 0, sizeof(*object));
        object->used = 1;
        object->descriptor = AKAOS_INOTIFY_BASE + (int)index;
        object->read_fd = descriptors[0];
        object->write_fd = descriptors[1];
        object->flags = flags;
        object->descriptor_flags = (flags & IN_CLOEXEC) ? FD_CLOEXEC : 0U;
        object->next_wd = 1;
        return object->descriptor;
    }
    errno = EMFILE;
    return -1;
}

int inotify_init(void) {
    return inotify_init1(0);
}

int inotify_add_watch(int fd, const char *pathname, uint32_t mask) {
    struct akaos_inotify_object *object = find_inotify(fd);
    if (!object) {
        errno = EBADF;
        return -1;
    }
    if (!pathname || !*pathname) {
        errno = EINVAL;
        return -1;
    }
    struct stat st;
    if (stat(pathname, &st) != 0) return -1;
    if ((mask & IN_ONLYDIR) && !S_ISDIR(st.st_mode)) {
        errno = ENOTDIR;
        return -1;
    }
    for (size_t index = 0; index < AKAOS_INOTIFY_WATCHES; ++index) {
        if (!object->watches[index].used) {
            object->watches[index].used = 1;
            object->watches[index].wd = object->next_wd++;
            object->watches[index].mask = mask;
            return object->watches[index].wd;
        }
    }
    errno = ENOSPC;
    return -1;
}

int inotify_rm_watch(int fd, int wd) {
    struct akaos_inotify_object *object = find_inotify(fd);
    if (!object) {
        errno = EBADF;
        return -1;
    }
    for (size_t index = 0; index < AKAOS_INOTIFY_WATCHES; ++index) {
        if (object->watches[index].used && object->watches[index].wd == wd) {
            object->watches[index].used = 0;
            return 0;
        }
    }
    errno = EINVAL;
    return -1;
}
