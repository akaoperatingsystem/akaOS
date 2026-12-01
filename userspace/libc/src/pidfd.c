#include <akaos/syscall.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#define AKAOS_PIDFD_BASE     1104
#define AKAOS_PIDFD_CAPACITY 32U

extern long akaos_raw_waitpid(int pid, int *status, int options);

struct akaos_pidfd_object {
    int used;
    int descriptor;
    pid_t pid;
    int read_fd;
    int write_fd;
    uint32_t lock;
    uint32_t worker_active;
    uint32_t closed;
    uint32_t exited;
    uint32_t reaped_child;
    uint32_t consumed;
    int wait_status;
    uint32_t descriptor_flags;
};

static struct akaos_pidfd_object pidfd_objects[AKAOS_PIDFD_CAPACITY];

static void pidfd_lock(struct akaos_pidfd_object *object) {
    uint32_t expected;
    do {
        expected = 0U;
    } while (!__atomic_compare_exchange_n(&object->lock, &expected, 1U, 0,
                                          __ATOMIC_ACQUIRE,
                                          __ATOMIC_RELAXED));
}

static void pidfd_unlock(struct akaos_pidfd_object *object) {
    __atomic_store_n(&object->lock, 0U, __ATOMIC_RELEASE);
}

static struct akaos_pidfd_object *find_pidfd(int descriptor) {
    if (descriptor < AKAOS_PIDFD_BASE ||
        descriptor >= AKAOS_PIDFD_BASE + (int)AKAOS_PIDFD_CAPACITY)
        return NULL;
    struct akaos_pidfd_object *object =
        &pidfd_objects[descriptor - AKAOS_PIDFD_BASE];
    return object->used && !object->closed && object->descriptor == descriptor
               ? object : NULL;
}

static void signal_pipe(struct akaos_pidfd_object *object) {
    if (object->write_fd >= 0) {
        uint8_t byte = 1;
        (void)write(object->write_fd, &byte, sizeof(byte));
    }
}

static void *pidfd_monitor_worker(void *context) {
    struct akaos_pidfd_object *object = (struct akaos_pidfd_object *)context;
    for (;;) {
        pidfd_lock(object);
        int closed = object->closed;
        int exited = object->exited;
        pid_t pid = object->pid;
        pidfd_unlock(object);

        if (closed) {
            pidfd_lock(object);
            object->worker_active = 0;
            object->used = 0;
            object->descriptor = -1;
            pidfd_unlock(object);
            return NULL;
        }
        if (exited) {
            (void)usleep(20000);
            continue;
        }

        int status = 0;
        long w = akaos_raw_waitpid((int)pid, &status, WNOHANG);
        if (w == (long)pid) {
            pidfd_lock(object);
            if (!object->closed) {
                object->wait_status = status;
                object->reaped_child = 1;
                object->exited = 1;
                signal_pipe(object);
            }
            pidfd_unlock(object);
            continue;
        }
        if (w < 0 && w == -(long)AKAOS_ECHILD) {
            if (kill((int)pid, 0) != 0 && errno == ESRCH) {
                pidfd_lock(object);
                if (!object->closed) {
                    object->wait_status = 0;
                    object->reaped_child = 0;
                    object->exited = 1;
                    signal_pipe(object);
                }
                pidfd_unlock(object);
                continue;
            }
        }
        (void)usleep(20000);
    }
}

int __akaos_pidfd_descriptor_valid(int descriptor) {
    return find_pidfd(descriptor) != NULL;
}

int __akaos_pidfd_poll_fd(int descriptor, short events) {
    (void)events;
    struct akaos_pidfd_object *object = find_pidfd(descriptor);
    return object ? object->read_fd : descriptor;
}

int __akaos_pidfd_fcntl(int descriptor, int command, uint64_t argument,
                          int *result) {
    struct akaos_pidfd_object *object = find_pidfd(descriptor);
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

int __akaos_pidfd_close(int descriptor) {
    struct akaos_pidfd_object *object = find_pidfd(descriptor);
    if (!object) return 0;
    pidfd_lock(object);
    object->closed = 1;
    if (object->read_fd >= 0) {
        close(object->read_fd);
        object->read_fd = -1;
    }
    if (object->write_fd >= 0) {
        close(object->write_fd);
        object->write_fd = -1;
    }
    if (!object->worker_active) {
        object->used = 0;
        object->descriptor = -1;
    }
    pidfd_unlock(object);
    return 1;
}

int __akaos_pidfd_open(pid_t pid, unsigned int flags) {
    if (pid <= 0 || (flags & ~0x800U) != 0U) {
        errno = EINVAL;
        return -1;
    }
    if (kill((int)pid, 0) != 0 && errno == ESRCH) {
        errno = ESRCH;
        return -1;
    }
    for (size_t index = 0; index < AKAOS_PIDFD_CAPACITY; ++index) {
        struct akaos_pidfd_object *object = &pidfd_objects[index];
        pidfd_lock(object);
        if (object->used || object->worker_active) {
            pidfd_unlock(object);
            continue;
        }
        int descriptors[2];
        if (pipe2(descriptors, O_NONBLOCK | O_CLOEXEC) < 0) {
            pidfd_unlock(object);
            return -1;
        }
        object->used = 1;
        object->descriptor = AKAOS_PIDFD_BASE + (int)index;
        object->pid = pid;
        object->read_fd = descriptors[0];
        object->write_fd = descriptors[1];
        object->closed = 0;
        object->exited = 0;
        object->reaped_child = 0;
        object->consumed = 0;
        object->wait_status = 0;
        object->descriptor_flags = FD_CLOEXEC;
        object->worker_active = 1;

        pthread_attr_t attr;
        pthread_attr_init(&attr);
        pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
        pthread_t thread;
        int rc = pthread_create(&thread, &attr, pidfd_monitor_worker, object);
        pthread_attr_destroy(&attr);
        if (rc != 0) {
            close(object->read_fd);
            close(object->write_fd);
            object->read_fd = -1;
            object->write_fd = -1;
            object->worker_active = 0;
            object->used = 0;
            object->descriptor = -1;
            pidfd_unlock(object);
            errno = EAGAIN;
            return -1;
        }
        int fd = object->descriptor;
        pidfd_unlock(object);
        return fd;
    }
    errno = EMFILE;
    return -1;
}

int __akaos_pidfd_send_signal(int pidfd, int sig) {
    struct akaos_pidfd_object *object = find_pidfd(pidfd);
    if (!object) {
        errno = EBADF;
        return -1;
    }
    return kill((int)object->pid, sig);
}

int __akaos_pidfd_consume_status(pid_t pid, int *status_out) {
    for (size_t index = 0; index < AKAOS_PIDFD_CAPACITY; ++index) {
        struct akaos_pidfd_object *object = &pidfd_objects[index];
        pidfd_lock(object);
        if (object->used && object->pid == pid && object->exited &&
            object->reaped_child && !object->consumed) {
            if (status_out) *status_out = object->wait_status;
            object->consumed = 1;
            pidfd_unlock(object);
            return 1;
        }
        pidfd_unlock(object);
    }
    return 0;
}

int __akaos_pidfd_waitid(int pidfd, siginfo_t *infop, int options) {
    struct akaos_pidfd_object *object = find_pidfd(pidfd);
    if (!object) {
        errno = EBADF;
        return -1;
    }
    for (;;) {
        pidfd_lock(object);
        if (object->closed) {
            pidfd_unlock(object);
            errno = EBADF;
            return -1;
        }
        pid_t pid = object->pid;
        if (!object->exited) {
            int status = 0;
            long w = akaos_raw_waitpid((int)pid, &status, WNOHANG);
            if (w == (long)pid) {
                object->wait_status = status;
                object->reaped_child = 1;
                object->exited = 1;
                signal_pipe(object);
            }
        }
        if (object->exited) {
            int status = object->wait_status;
            int reaped_child = object->reaped_child;
            int consumed = object->consumed;
            if (!(options & WNOWAIT)) object->consumed = 1;
            pidfd_unlock(object);

            if (consumed && !(options & WNOWAIT)) {
                errno = ECHILD;
                return -1;
            }
            if (infop) {
                memset(infop, 0, sizeof(*infop));
                infop->si_signo = SIGCHLD;
                infop->si_pid = pid;
                if (reaped_child) {
                    if (WIFSIGNALED(status)) {
                        infop->si_code = CLD_KILLED;
                        infop->si_status = WTERMSIG(status);
                    } else {
                        infop->si_code = CLD_EXITED;
                        infop->si_status = WEXITSTATUS(status);
                    }
                } else {
                    infop->si_code = CLD_EXITED;
                    infop->si_status = 0;
                }
            }
            return 0;
        }
        pidfd_unlock(object);

        if (options & WNOHANG) {
            if (infop) memset(infop, 0, sizeof(*infop));
            return 0;
        }
        struct pollfd pfd;
        pfd.fd = object->read_fd;
        pfd.events = POLLIN;
        pfd.revents = 0;
        if (poll(&pfd, 1, 20) < 0 && errno != EINTR) return -1;
    }
}
