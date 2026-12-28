#include <akaos/account.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static int check_autostart_desktop(void) {
    int fd = open("/etc/akaos.conf", O_RDONLY);
    if (fd < 0) return 0;
    char buf[1024];
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return 0;
    buf[n] = '\0';

    /* Match a complete configuration line.  A substring search can accept a
     * malformed value (or a value embedded in a comment) and made the login
     * path disagree with akaos-config after a persistent reboot. */
    const char key[] = "AUTOSTART_DESKTOP=1";
    const size_t key_length = sizeof(key) - 1;
    char *line = buf;
    while (*line) {
        char *end = strchr(line, '\n');
        size_t length = end ? (size_t)(end - line) : strlen(line);
        if (length > 0 && line[length - 1] == '\r') --length;
        if (length == key_length && memcmp(line, key, key_length) == 0) return 1;
        if (!end) break;
        line = end + 1;
    }
    return 0;
}

static void read_desktop_env(char *out, size_t capacity) {
    if (!out || capacity == 0U) return;
    snprintf(out, capacity, "%s", "lxde");
    int fd = open("/etc/akaos.conf", O_RDONLY);
    if (fd < 0) return;
    char conf_buf[1024];
    ssize_t n = read(fd, conf_buf, sizeof(conf_buf) - 1);
    close(fd);
    if (n <= 0) return;
    conf_buf[n] = '\0';
    const char *line = conf_buf;
    while (*line) {
        const char *end = strchr(line, '\n');
        size_t len = end ? (size_t)(end - line) : strlen(line);
        if (len > 0U && line[len - 1U] == '\r') --len;
        if (len > 12U && strncmp(line, "DESKTOP_ENV=", 12U) == 0) {
            size_t copy = len - 12U;
            if (copy >= capacity) copy = capacity - 1U;
            memcpy(out, line + 12U, copy);
            out[copy] = '\0';
            return;
        }
        if (!end) break;
        line = end + 1;
    }
}

static int read_line(const char *prompt, char *buffer, size_t capacity) {

    if (prompt) write(STDOUT_FILENO, prompt, strlen(prompt));
    size_t used = 0;
    for (;;) {
        char c;
        if (read(STDIN_FILENO, &c, 1) <= 0) return 0;
        if (c == '\n' || c == '\r') break;
        if (used + 1 < capacity) buffer[used++] = c;
    }
    buffer[used] = 0;
    return 1;
}

int main(int argc, char **argv) {
    if (argc == 2 && (strcmp(argv[1], "--help") == 0 || strcmp(argv[1], "-h") == 0)) {
        puts("Usage: login\nAuthenticate and start an akaOS session.");
        return 0;
    }
    if (argc != 1) {
        puts("login: invalid option or extra operand");
        return 1;
    }
    int fail_count = 0;
    int dm_tried = 0;
    for (;;) {
        char name[AKAOS_ACCOUNT_NAME_MAX + 1];
        char password[AKAOS_PASSWORD_MAX + 1];
        struct akaos_account account;
        char env_buf[64];
        read_desktop_env(env_buf, sizeof(env_buf));
        int autostart = check_autostart_desktop();
        if (autostart && !dm_tried && strcmp(env_buf, "onyx") == 0 &&
            access("/usr/bin/onyx-dm", X_OK) == 0) {
            dm_tried = 1;
            char dm_path[] = "/usr/bin/onyx-dm";
            char *dm_args[] = {dm_path, NULL};
            int dm_pid = spawn(dm_path, dm_args);
            if (dm_pid >= 0) {
                int dm_status = 0;
                waitpid(dm_pid, &dm_status, 0);
                if (WIFEXITED(dm_status) && WEXITSTATUS(dm_status) == 0)
                    return 0;
            }
            puts("login: graphical login unavailable, falling back to tty1");
        } else if (autostart && strcmp(env_buf, "onyx") != 0) {
            if (akaos_account_by_name("root", &account)) {
                goto perform_authenticated_session;
            }
        }
        puts("akaOS tty1");
        if (!read_line("login: ", name, sizeof(name))) continue;
        int known = akaos_account_by_name(name, &account);
        if (!akaos_read_secret("Password: ", password, sizeof(password))) continue;
        if (!known || !akaos_account_verify(&account, password)) {
            memset(password, 0, sizeof(password));
            ++fail_count;
            if (fail_count > 1) {
                poll(NULL, 0, (fail_count > 5 ? 5 : fail_count) * 200);
            }
            puts("Login incorrect\n");
            continue;
        }
        fail_count = 0;
        memset(password, 0, sizeof(password));
perform_authenticated_session:
        (void)mkdir("/run", 0755);
        (void)mkdir("/run/user", 0755);
        char runtime_dir[64];
        char session_bus[96];
        snprintf(runtime_dir, sizeof(runtime_dir), "/run/user/%u",
                 (unsigned)account.uid);
        snprintf(session_bus, sizeof(session_bus), "unix:path=%s/bus",
                 runtime_dir);
        struct stat dir_stat;
        if (stat(runtime_dir, &dir_stat) != 0)
            (void)mkdir(runtime_dir, 0700);
        if (stat(runtime_dir, &dir_stat) == 0 && dir_stat.st_uid != account.uid)
            (void)chown(runtime_dir, account.uid, account.gid);
        if (account.uid != 0 && account.home[0] == '/') {
            if (stat(account.home, &dir_stat) != 0)
                (void)mkdir(account.home, 0755);
            if (stat(account.home, &dir_stat) == 0 && dir_stat.st_uid == 0)
                (void)chown(account.home, account.uid, account.gid);
        }
        if (setgid(account.gid) != 0 || setuid(account.uid) != 0) {
            puts("login: unable to establish credentials");
            return 1;
        }
        /* Standard desktop clients inherit these conventional D-Bus, X11, and
         * XDG locations from the authenticated login session. */
        (void)setenv("DBUS_SYSTEM_BUS_ADDRESS",
                     "unix:path=/run/dbus/system_bus_socket", 1);
        (void)setenv("DBUS_SESSION_BUS_ADDRESS", session_bus, 1);
        (void)setenv("XDG_RUNTIME_DIR", runtime_dir, 1);
        (void)setenv("WAYLAND_DISPLAY", "wayland-0", 1);
        (void)setenv("DISPLAY", ":0", 1);
        (void)setenv("XDG_DATA_DIRS", "/usr/local/share:/usr/share", 1);
        (void)setenv("XDG_CONFIG_DIRS", "/etc/xdg:/usr/local/etc/xdg", 1);
        (void)setenv("PATH", "/usr/local/bin:/usr/bin:/bin", 1);
        (void)setenv("HOME", account.home[0] ? account.home : "/root", 1);
        (void)setenv("USER", account.name[0] ? account.name : "root", 1);
        (void)setenv("LOGNAME", account.name[0] ? account.name : "root", 1);
        (void)setenv("SHELL", account.shell[0] ? account.shell : "/bin/akash", 1);
        if (chdir(account.home) != 0) chdir("/");
        if (autostart && strcmp(env_buf, "onyx") != 0 &&
            access("/bin/lumen", X_OK) == 0) {
            /* Start native Lumen hardware display compositor */
            char lm_path[] = "/bin/lumen";
            char *lm_args[] = {lm_path, NULL};
            (void)spawn(lm_path, lm_args);
            (void)usleep(200000);
        }
        char *shell_argv[] = {account.shell, NULL};

        int pid = spawn(account.shell, shell_argv);
        if (pid < 0) {
            puts("login: unable to start shell");
            return 1;
        }
        int status = 0;
        waitpid(pid, &status, 0);
        return status;
    }
}
