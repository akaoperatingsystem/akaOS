#include <akaos/fs.h>
#include <akaos/architecture.h>
#include <akaos/account.h>
#include <akaos/version.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <signal.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <sys/reboot.h>
#include <unistd.h>
#include <ctype.h>

static int write_str(int fd, const char *str);
static long long parse_num_val(const char *str);

#define MAX_STAGES 8
#define MAX_ARGS 64
#define GLOB_PATH_MAX 128
#define MAX_SHELL_VARS 64

struct shell_job {
    int id;
    int pid;
    int state; /* 0 = unused, 1 = running, 2 = stopped */
    int pgid;
    int process_count;
    int processes[MAX_STAGES];
    char cmd[48];
    uint32_t seq;
};

#define MAX_SHELL_JOBS 32
static struct shell_job shell_jobs[MAX_SHELL_JOBS];
#define MAX_DIR_STACK 32
static char *dir_stack[MAX_DIR_STACK];
static int dir_stack_ptr = 0;

static void update_dir_stack(const char *path) {
    if (dir_stack_ptr < MAX_DIR_STACK) {
        dir_stack[dir_stack_ptr++] = strdup(path);
    }
}

static int next_job_id = 1;
static uint32_t job_seq_counter = 1;

static int last_exit_status = 0;
static struct akaos_account shell_account;
static struct shell_job *find_job_by_id(int id);
static struct shell_job *find_current_job(void);
static struct shell_job *find_previous_job(void);
static struct shell_job *find_job_by_spec(const char *spec);
static void get_current_and_previous_jobs(int *cur_id, int *prev_id);
static int execute_buffer(const char *buf);

static int wait_status_exit_code(int status) {
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
    return 1;
}

/* Loop control state */
static int loop_break_count = 0;
static int loop_continue_count = 0;

/* Shell invocation mode flags */
static int opt_restricted_shell = 0;
/* All user-selected external executables pass through this boundary. */
static int shell_execvp(const char *file, char *const argv[]) {
    if (opt_restricted_shell && strchr(file, '/')) {
        errno = EACCES;
        return -1;
    }
    return execvp(file, argv);
}

static int opt_login_shell = 0;
static int opt_interactive_shell = -1; /* -1 = auto-detect */
static int opt_posix_mode = 0;
static int opt_verbose = 0;
static int opt_noprofile = 0;
static int opt_norc = 0;
static const char *opt_rcfile = NULL;

/* Script positional parameters */
static char script_arg0[128] = "akash";
static char script_args[10][128];
static int script_argc = 0;

/* Shell functions and call stack */
#define MAX_SHELL_FUNCS 64
#define MAX_CALL_FRAMES 64

struct shell_func {
    char name[64];
    char *body;
    char source_file[128];
    int def_line;
};
static struct shell_func shell_funcs[MAX_SHELL_FUNCS];
static int num_shell_funcs = 0;

struct call_frame {
    char sub_name[64];
    char source_file[128];
    int line_num;
};
static struct call_frame call_stack[MAX_CALL_FRAMES];
static int call_depth = 0;
static char current_exec_file[128] = "bash";
static int current_exec_line = 1;

static struct shell_func *find_shell_func(const char *name) {
    if (!name || !*name) return NULL;
    for (int i = 0; i < num_shell_funcs; ++i) {
        if (strcmp(shell_funcs[i].name, name) == 0) return &shell_funcs[i];
    }
    return NULL;
}

static int set_shell_func(const char *name, const char *body, const char *file, int line) {
    if (!name || !*name || !body) return 0;
    for (int i = 0; i < num_shell_funcs; ++i) {
        if (strcmp(shell_funcs[i].name, name) == 0) {
            free(shell_funcs[i].body);
            shell_funcs[i].body = strdup(body);
            strncpy(shell_funcs[i].source_file, file ? file : "bash", sizeof(shell_funcs[i].source_file) - 1);
            shell_funcs[i].def_line = line;
            return 1;
        }
    }
    if (num_shell_funcs < MAX_SHELL_FUNCS) {
        strncpy(shell_funcs[num_shell_funcs].name, name, sizeof(shell_funcs[num_shell_funcs].name) - 1);
        shell_funcs[num_shell_funcs].body = strdup(body);
        strncpy(shell_funcs[num_shell_funcs].source_file, file ? file : "bash", sizeof(shell_funcs[num_shell_funcs].source_file) - 1);
        shell_funcs[num_shell_funcs].def_line = line;
        num_shell_funcs++;
        return 1;
    }
    return 0;
}

/* The interactive shell catches terminal interrupts so Ctrl+C clears the
 * current read and returns a fresh prompt.  Child jobs reset this disposition
 * on exec, allowing foreground programs to receive the default SIGINT. */
static void shell_sigint_handler(int signal_number) {
    (void)signal_number;
}

static int execute_buffer(const char *buf);

/* Shell custom variables table */
#define VAR_ATTR_EXPORT    (1 << 0)
#define VAR_ATTR_READONLY  (1 << 1)
#define VAR_ATTR_INTEGER   (1 << 2)
#define VAR_ATTR_LOWER     (1 << 3)
#define VAR_ATTR_UPPER     (1 << 4)
#define VAR_ATTR_ARRAY     (1 << 5)
#define VAR_ATTR_ASSOC     (1 << 6)
#define VAR_ATTR_NAMEREF   (1 << 7)
#define VAR_ATTR_TRACE     (1 << 8)

struct shell_var {
    char name[32];
    char val[128];
    uint32_t flags;
};
static struct shell_var shell_vars[MAX_SHELL_VARS];
static int num_shell_vars = 0;

/* Shell aliases table */
#define MAX_SHELL_ALIASES 64
struct shell_alias {
    char name[32];
    char val[256];
};
static struct shell_alias shell_aliases[MAX_SHELL_ALIASES];
static int num_shell_aliases = 0;

static const char *get_shell_alias(const char *name) {
    if (!name || !*name) return NULL;
    for (int i = 0; i < num_shell_aliases; ++i) {
        if (strcmp(shell_aliases[i].name, name) == 0) {
            return shell_aliases[i].val;
        }
    }
    return NULL;
}

__attribute__((unused)) static int set_shell_alias(const char *name, const char *val) {
    if (!name || !*name || !val) return 0;
    if (strcmp(name, "alias") == 0 || strcmp(name, "unalias") == 0 || strchr(name, '=')) {
        return 0;
    }
    for (int i = 0; i < num_shell_aliases; ++i) {
        if (strcmp(shell_aliases[i].name, name) == 0) {
            strncpy(shell_aliases[i].val, val, sizeof(shell_aliases[i].val) - 1);
            shell_aliases[i].val[sizeof(shell_aliases[i].val) - 1] = '\0';
            return 1;
        }
    }
    if (num_shell_aliases < MAX_SHELL_ALIASES) {
        strncpy(shell_aliases[num_shell_aliases].name, name, sizeof(shell_aliases[num_shell_aliases].name) - 1);
        shell_aliases[num_shell_aliases].name[sizeof(shell_aliases[num_shell_aliases].name) - 1] = '\0';
        strncpy(shell_aliases[num_shell_aliases].val, val, sizeof(shell_aliases[num_shell_aliases].val) - 1);
        shell_aliases[num_shell_aliases].val[sizeof(shell_aliases[num_shell_aliases].val) - 1] = '\0';
        num_shell_aliases++;
        return 1;
    }
    return 0;
}

__attribute__((unused)) static int unalias_single(const char *name) {
    if (!name || !*name) return 0;
    for (int i = 0; i < num_shell_aliases; ++i) {
        if (strcmp(shell_aliases[i].name, name) == 0) {
            for (int j = i; j < num_shell_aliases - 1; ++j) {
                shell_aliases[j] = shell_aliases[j + 1];
            }
            num_shell_aliases--;
            return 1;
        }
    }
    return 0;
}

__attribute__((unused)) static void unalias_all(void) {
    num_shell_aliases = 0;
}

__attribute__((unused)) static void expand_aliases(const char *src, char *dst, size_t max_len) {
    char current[2048];
    strncpy(current, src, sizeof(current) - 1);
    current[sizeof(current) - 1] = '\0';

    int depth = 0;
    int check_next_word = 1;
    char last_expanded_name[32] = "";
    size_t scan_pos = 0;

    while (check_next_word && depth < 16) {
        check_next_word = 0;
        depth++;

        char *p = current + scan_pos;
        while (*p == ' ' || *p == '\t') p++;
        if (!*p) break;

        char first_word[64];
        size_t wlen = 0;
        char *wstart = p;
        while (*p && *p != ' ' && *p != '\t' && *p != '|' && *p != ';' && *p != '&' && *p != '<' && *p != '>') {
            if (wlen < sizeof(first_word) - 1) first_word[wlen++] = *p;
            p++;
        }
        first_word[wlen] = '\0';

        if (last_expanded_name[0] && strcmp(first_word, last_expanded_name) == 0) {
            break;
        }

        const char *alias_val = get_shell_alias(first_word);
        if (!alias_val) break;

        strncpy(last_expanded_name, first_word, sizeof(last_expanded_name) - 1);
        last_expanded_name[sizeof(last_expanded_name) - 1] = '\0';
        size_t aval_len = strlen(alias_val);
        int trailing_space = (aval_len > 0 && (alias_val[aval_len - 1] == ' ' || alias_val[aval_len - 1] == '\t'));

        char new_line[2048];
        size_t n = 0;
        size_t prefix_len = (size_t)(wstart - current);
        if (prefix_len > 0) {
            memcpy(new_line, current, prefix_len);
            n += prefix_len;
        }
        if (n + aval_len < sizeof(new_line) - 1) {
            memcpy(new_line + n, alias_val, aval_len);
            n += aval_len;
        }
        size_t rem_len = strlen(p);
        if (n + rem_len < sizeof(new_line) - 1) {
            memcpy(new_line + n, p, rem_len);
            n += rem_len;
        }
        new_line[n] = '\0';
        strncpy(current, new_line, sizeof(current) - 1);
        current[sizeof(current) - 1] = '\0';

        if (trailing_space) {
            scan_pos = prefix_len + aval_len;
            last_expanded_name[0] = '\0';
            check_next_word = 1;
        }
    }

    strncpy(dst, current, max_len - 1);
    dst[max_len - 1] = '\0';
}

static const char *get_shell_var(const char *name) {
    for (int i = 0; i < num_shell_vars; ++i) {
        if (strcmp(shell_vars[i].name, name) == 0) {
            return shell_vars[i].val;
        }
    }
    return NULL;
}

static struct shell_var *find_shell_var_entry(const char *name) {
    for (int i = 0; i < num_shell_vars; ++i) {
        if (strcmp(shell_vars[i].name, name) == 0) {
            return &shell_vars[i];
        }
    }
    return NULL;
}

static int set_shell_var_attributes(const char *name, const char *val, uint32_t set_flags, uint32_t clear_flags) {
    /* Check both the requested name and any recursively resolved nameref. */
    if (opt_restricted_shell &&
        (strcmp(name, "SHELL") == 0 || strcmp(name, "PATH") == 0 ||
         strcmp(name, "ENV") == 0 || strcmp(name, "BASH_ENV") == 0)) {
        write_str(STDERR_FILENO, "akash: ");
        write_str(STDERR_FILENO, name);
        write_str(STDERR_FILENO, ": readonly variable in restricted mode\n");
        return -1;
    }
    /* Handle nameref */
    struct shell_var *entry = find_shell_var_entry(name);
    if (entry && (entry->flags & VAR_ATTR_NAMEREF) && !(set_flags & VAR_ATTR_NAMEREF) && !(clear_flags & VAR_ATTR_NAMEREF)) {
        if (entry->val[0] != '\0') {
            return set_shell_var_attributes(entry->val, val, set_flags, clear_flags);
        }
    }

    if (entry) {
        if (entry->flags & VAR_ATTR_READONLY) {
            if ((clear_flags & VAR_ATTR_READONLY) || val != NULL) {
                write_str(STDERR_FILENO, "akash: ");
                write_str(STDERR_FILENO, name);
                write_str(STDERR_FILENO, ": readonly variable\n");
                return -1;
            }
        }
        entry->flags |= set_flags;
        entry->flags &= ~clear_flags;

        if (val) {
            char processed[128];
            strncpy(processed, val, sizeof(processed) - 1);
            processed[sizeof(processed) - 1] = '\0';

            if (entry->flags & VAR_ATTR_INTEGER) {
                long long num = parse_num_val(processed);
                snprintf(processed, sizeof(processed), "%lld", num);
            } else if (entry->flags & VAR_ATTR_LOWER) {
                for (char *p = processed; *p; ++p) *p = (char)tolower((unsigned char)*p);
            } else if (entry->flags & VAR_ATTR_UPPER) {
                for (char *p = processed; *p; ++p) *p = (char)toupper((unsigned char)*p);
            }

            strncpy(entry->val, processed, sizeof(entry->val) - 1);
            entry->val[sizeof(entry->val) - 1] = '\0';

            if (entry->flags & VAR_ATTR_EXPORT) {
                setenv(name, entry->val, 1);
            }
        }
        return 0;
    }

    if (num_shell_vars < MAX_SHELL_VARS) {
        entry = &shell_vars[num_shell_vars++];
        strncpy(entry->name, name, sizeof(entry->name) - 1);
        entry->name[sizeof(entry->name) - 1] = '\0';
        entry->flags = set_flags & ~clear_flags;
        entry->val[0] = '\0';

        if (val) {
            char processed[128];
            strncpy(processed, val, sizeof(processed) - 1);
            processed[sizeof(processed) - 1] = '\0';

            if (entry->flags & VAR_ATTR_INTEGER) {
                long long num = parse_num_val(processed);
                snprintf(processed, sizeof(processed), "%lld", num);
            } else if (entry->flags & VAR_ATTR_LOWER) {
                for (char *p = processed; *p; ++p) *p = (char)tolower((unsigned char)*p);
            } else if (entry->flags & VAR_ATTR_UPPER) {
                for (char *p = processed; *p; ++p) *p = (char)toupper((unsigned char)*p);
            }

            strncpy(entry->val, processed, sizeof(entry->val) - 1);
            entry->val[sizeof(entry->val) - 1] = '\0';

            if (entry->flags & VAR_ATTR_EXPORT) {
                setenv(name, entry->val, 1);
            }
        }
        return 0;
    }
    return -1;
}

static void set_shell_var(const char *name, const char *val) {
    (void)set_shell_var_attributes(name, val, 0, 0);
}

static int add_shell_job(int pid, int state, const char *cmd) {
    for (int i = 0; i < MAX_SHELL_JOBS; ++i) {
        if (shell_jobs[i].state == 0) {
            shell_jobs[i].id = next_job_id++;
            shell_jobs[i].pid = pid;
            shell_jobs[i].state = state;
            shell_jobs[i].pgid = pid;
            shell_jobs[i].process_count = 1;
            shell_jobs[i].processes[0] = pid;
            shell_jobs[i].seq = ++job_seq_counter;
            size_t c = 0;
            while (cmd && cmd[c] && c < sizeof(shell_jobs[i].cmd) - 1) {
                shell_jobs[i].cmd[c] = cmd[c];
                ++c;
            }
            shell_jobs[i].cmd[c] = '\0';
            return shell_jobs[i].id;
        }
    }
    return 1;
}

static int add_pipeline_job(const int *pids, int count, int pgid, int state,
                            const char *cmd) {
    int id = add_shell_job(pgid, state, cmd);
    struct shell_job *job = find_job_by_id(id);
    if (!job) return id;
    job->pgid = pgid;
    job->process_count = 0;
    for (int index = 0; index < count && job->process_count < MAX_STAGES;
         ++index) {
        if (pids[index] > 0) {
            job->processes[job->process_count++] = pids[index];
        }
    }
    return id;
}

static struct shell_job *find_job_by_id(int id) {
    for (int i = 0; i < MAX_SHELL_JOBS; ++i) {
        if (shell_jobs[i].state != 0 && shell_jobs[i].id == id) {
            return &shell_jobs[i];
        }
    }
    return NULL;
}

static void get_current_and_previous_jobs(int *cur_id, int *prev_id) {
    if (cur_id) *cur_id = -1;
    if (prev_id) *prev_id = -1;

    int cur = -1, prev = -1;
    uint32_t max_seq = 0, prev_max_seq = 0;

    int has_stopped = 0;
    for (int i = 0; i < MAX_SHELL_JOBS; ++i) {
        if (shell_jobs[i].state == 2) {
            has_stopped = 1;
            if (shell_jobs[i].seq > max_seq) {
                prev_max_seq = max_seq;
                prev = cur;
                max_seq = shell_jobs[i].seq;
                cur = shell_jobs[i].id;
            } else if (shell_jobs[i].seq > prev_max_seq) {
                prev_max_seq = shell_jobs[i].seq;
                prev = shell_jobs[i].id;
            }
        }
    }

    if (has_stopped) {
        if (prev < 0) {
            uint32_t run_max = 0;
            for (int i = 0; i < MAX_SHELL_JOBS; ++i) {
                if (shell_jobs[i].state == 1 && shell_jobs[i].seq > run_max) {
                    run_max = shell_jobs[i].seq;
                    prev = shell_jobs[i].id;
                }
            }
        }
        if (cur_id) *cur_id = cur;
        if (prev_id) *prev_id = prev;
        return;
    }

    for (int i = 0; i < MAX_SHELL_JOBS; ++i) {
        if (shell_jobs[i].state == 1) {
            if (shell_jobs[i].seq > max_seq) {
                prev_max_seq = max_seq;
                prev = cur;
                max_seq = shell_jobs[i].seq;
                cur = shell_jobs[i].id;
            } else if (shell_jobs[i].seq > prev_max_seq) {
                prev_max_seq = shell_jobs[i].seq;
                prev = shell_jobs[i].id;
            }
        }
    }

    if (cur_id) *cur_id = cur;
    if (prev_id) *prev_id = prev;
}

static struct shell_job *find_current_job(void) {
    int cur_id = -1;
    get_current_and_previous_jobs(&cur_id, NULL);
    if (cur_id >= 0) {
        return find_job_by_id(cur_id);
    }
    return NULL;
}

static struct shell_job *find_previous_job(void) {
    int prev_id = -1;
    get_current_and_previous_jobs(NULL, &prev_id);
    if (prev_id >= 0) {
        return find_job_by_id(prev_id);
    }
    return NULL;
}

__attribute__((unused)) static struct shell_job *find_job_by_spec(const char *spec) {
    if (!spec || !*spec || strcmp(spec, "%") == 0 || strcmp(spec, "%%") == 0 || strcmp(spec, "%+") == 0) {
        return find_current_job();
    }
    if (strcmp(spec, "%-") == 0) {
        return find_previous_job();
    }

    const char *p = spec;
    if (*p == '%') ++p;

    int is_digits = 1;
    for (size_t i = 0; p[i]; ++i) {
        if (p[i] < '0' || p[i] > '9') {
            is_digits = 0;
            break;
        }
    }
    if (is_digits && *p) {
        int id = atoi(p);
        return find_job_by_id(id);
    }

    if (*p == '?') {
        const char *sub = p + 1;
        for (int i = 0; i < MAX_SHELL_JOBS; ++i) {
            if (shell_jobs[i].state != 0 && strstr(shell_jobs[i].cmd, sub)) {
                return &shell_jobs[i];
            }
        }
        return NULL;
    }

    size_t plen = strlen(p);
    for (int i = 0; i < MAX_SHELL_JOBS; ++i) {
        if (shell_jobs[i].state != 0 && strncmp(shell_jobs[i].cmd, p, plen) == 0) {
            return &shell_jobs[i];
        }
    }

    return NULL;
}

static int write_str(int fd, const char *str) {
    if (!str) return 0;
    size_t len = strlen(str);
    size_t written = 0;
    while (written < len) {
        ssize_t res = write(fd, str + written, len - written);
        if (res <= 0) return 0;
        written += (size_t)res;
    }
    return 1;
}

static void print_num(int fd, int val) {
    if (val < 0) {
        write_str(fd, "-");
        val = -val;
    }
    char buf[16];
    size_t idx = 0;
    if (val == 0) {
        buf[idx++] = '0';
    } else {
        char temp[16];
        size_t t = 0;
        while (val > 0) {
            temp[t++] = (char)('0' + (val % 10));
            val /= 10;
        }
        while (t > 0) {
            buf[idx++] = temp[--t];
        }
    }
    buf[idx] = '\0';
    write_str(fd, buf);
}

static void check_completed_jobs(void) {
    for (int i = 0; i < MAX_SHELL_JOBS; ++i) {
        if (shell_jobs[i].state == 1) {
            int all_done = 1;
            int any_stopped = 0;
            for (int p = 0; p < shell_jobs[i].process_count; ++p) {
                int st = 0;
                int ret = waitpid(shell_jobs[i].processes[p], &st, WNOHANG);
                if (ret == 0) {
                    all_done = 0;
                } else if (ret > 0) {
                    if (WIFSTOPPED(st)) {
                        any_stopped = 1;
                        all_done = 0;
                    }
                }
            }
            if (all_done) {
                write_str(STDOUT_FILENO, "[");
                print_num(STDOUT_FILENO, shell_jobs[i].id);
                write_str(STDOUT_FILENO, "]+  Done                    ");
                write_str(STDOUT_FILENO, shell_jobs[i].cmd);
                write_str(STDOUT_FILENO, "\n");
                shell_jobs[i].state = 0;
            } else if (any_stopped) {
                shell_jobs[i].state = 2;
                shell_jobs[i].seq = ++job_seq_counter;
                write_str(STDOUT_FILENO, "[");
                print_num(STDOUT_FILENO, shell_jobs[i].id);
                write_str(STDOUT_FILENO, "]+  Stopped                 ");
                write_str(STDOUT_FILENO, shell_jobs[i].cmd);
                write_str(STDOUT_FILENO, "\n");
            }
        }
    }
}

static void draw_prompt(void) {
    char cwd[128];
    char prompt[320];
    size_t used = 0;
    if (!getcwd(cwd, sizeof(cwd))) {
        strncpy(cwd, "/", sizeof(cwd));
    }
    const char *parts[] = {shell_account.name, "@akaOS:", cwd,
                           geteuid() == 0 ? "# " : "$ "};
    for (size_t part = 0; part < sizeof(parts) / sizeof(parts[0]); ++part) {
        const char *text = parts[part];
        while (*text && used + 1 < sizeof(prompt)) prompt[used++] = *text++;
    }
    prompt[used] = '\0';
    (void)write(STDOUT_FILENO, prompt, used);
}

static int is_ident_char(char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || (c == '_');
}

static void expand_word(const char *src, char *dst, size_t max_len, int keep_quotes) {
    size_t d = 0;
    size_t s = 0;
    int in_single_quote = 0;
    int in_double_quote = 0;

    while (src[s] && d < max_len - 1) {
        if (src[s] == '\'' && !in_double_quote) {
            in_single_quote = !in_single_quote;
            if (keep_quotes) dst[d++] = src[s];
            ++s;
            continue;
        }
        if (src[s] == '"' && !in_single_quote) {
            in_double_quote = !in_double_quote;
            if (keep_quotes) dst[d++] = src[s];
            ++s;
            continue;
        }
        if (src[s] == '$' && !in_single_quote) {
            ++s;
            if (src[s] == '?') {
                ++s;
                char num_buf[16];
                int val = last_exit_status;
                if (val < 0) val = -val;
                size_t n_idx = 0;
                if (val == 0) {
                    num_buf[n_idx++] = '0';
                } else {
                    char temp[16];
                    size_t t = 0;
                    while (val > 0) {
                        temp[t++] = (char)('0' + (val % 10));
                        val /= 10;
                    }
                    while (t > 0) num_buf[n_idx++] = temp[--t];
                }
                num_buf[n_idx] = '\0';
                for (size_t i = 0; i < n_idx && d < max_len - 1; ++i) {
                    dst[d++] = num_buf[i];
                }
                continue;
            }

            if (src[s] == '#') {
                ++s;
                char num_buf[16];
                int val = script_argc;
                snprintf(num_buf, sizeof(num_buf), "%d", val);
                for (size_t i = 0; num_buf[i] && d < max_len - 1; ++i) {
                    dst[d++] = num_buf[i];
                }
                continue;
            }

            if (src[s] == '*' || src[s] == '@') {
                ++s;
                for (int i = 0; i < script_argc; ++i) {
                    if (i > 0 && d < max_len - 1) dst[d++] = ' ';
                    const char *arg = script_args[i];
                    while (*arg && d < max_len - 1) dst[d++] = *arg++;
                }
                continue;
            }

            if (src[s] == '0') {
                ++s;
                const char *val = script_arg0;
                while (*val && d < max_len - 1) dst[d++] = *val++;
                continue;
            }

            if (src[s] >= '1' && src[s] <= '9') {
                int idx = (src[s] - '1');
                ++s;
                if (idx < script_argc) {
                    const char *val = script_args[idx];
                    while (*val && d < max_len - 1) dst[d++] = *val++;
                }
                continue;
            }

            char var_name[32];
            size_t v_len = 0;
            while (is_ident_char(src[s]) && v_len < sizeof(var_name) - 1) {
                var_name[v_len++] = src[s++];
            }
            var_name[v_len] = '\0';

            if (v_len == 0) {
                dst[d++] = '$';
            } else if (strcmp(var_name, "USER") == 0) {
                const char *val = shell_account.name;
                while (*val && d < max_len - 1) dst[d++] = *val++;
            } else if (strcmp(var_name, "HOME") == 0) {
                const char *val = shell_account.home;
                while (*val && d < max_len - 1) dst[d++] = *val++;
            } else if (strcmp(var_name, "PWD") == 0) {
                char cwd[128];
                if (!getcwd(cwd, sizeof(cwd))) strncpy(cwd, "/", sizeof(cwd));
                const char *val = cwd;
                while (*val && d < max_len - 1) dst[d++] = *val++;
            } else if (strcmp(var_name, "ARCH") == 0) {
                const char *val = AKAOS_ARCH_NAME;
                while (*val && d < max_len - 1) dst[d++] = *val++;
            } else {
                const char *val = get_shell_var(var_name);
                if (val) {
                    while (*val && d < max_len - 1) dst[d++] = *val++;
                }
            }
        } else {
            dst[d++] = src[s++];
        }
    }
    dst[d] = '\0';
}

static void expand_variables(const char *src, char *dst, size_t max_len) {
    expand_word(src, dst, max_len, 1);
}

struct command_stage {
    char *argv[MAX_ARGS];
    unsigned char quoted[MAX_ARGS];
    char (*glob_storage)[GLOB_PATH_MAX];
    int argc;
    char *input_file;
    char *output_file;
    int append_output;
    int background;
    char word_storage[2048];
};

/* Keep wildcard path storage out of the userspace stack. */
static char shell_glob_storage[MAX_STAGES][MAX_ARGS][GLOB_PATH_MAX];

/* Identify syntax in source words before inserting any parameter bytes. */
static void parse_stage(char *str, struct command_stage *stage) {
    stage->argc = 0;
    stage->input_file = NULL;
    stage->output_file = NULL;
    stage->append_output = 0;
    stage->background = 0;
    size_t used = 0;
    char *p = str;
    while (*p && stage->argc < MAX_ARGS - 1 && used < sizeof(stage->word_storage) - 1) {
        while (*p == ' ' || *p == '\t') ++p;
        if (!*p) break;
        if (*p == '&') {
            stage->background = 1;
            ++p;
            continue;
        }
        int redirect = 0;
        if (*p == '<' || *p == '>') {
            redirect = *p++;
            if (redirect == '>') {
                stage->append_output = (*p == '>');
                if (*p == '>') ++p;
            }
            while (*p == ' ' || *p == '\t') ++p;
        }
        char *start = p;
        int quote = 0, quoted = 0;
        while (*p) {
            if ((*p == '\'' || *p == '"') && (!quote || quote == *p)) {
                quote = quote ? 0 : *p;
                quoted = 1;
            } else if (!quote && (*p == ' ' || *p == '\t' || *p == '<' || *p == '>' || *p == '&')) {
                break;
            }
            ++p;
        }
        char saved = *p;
        *p = '\0';
        char *word = stage->word_storage + used;
        expand_word(start, word, sizeof(stage->word_storage) - used, 0);
        *p = saved;
        used += strlen(word) + 1;
        if (redirect == '<') stage->input_file = word;
        else if (redirect == '>') stage->output_file = word;
        else if (quoted) {
            stage->argv[stage->argc] = word;
            stage->quoted[stage->argc++] = 1;
        } else {
            /* Unquoted expansion can split fields, but cannot create syntax. */
            while (*word && stage->argc < MAX_ARGS - 1) {
                while (*word == ' ' || *word == '\t' || *word == '\n') ++word;
                if (!*word) break;
                stage->argv[stage->argc] = word;
                stage->quoted[stage->argc++] = 0;
                while (*word && *word != ' ' && *word != '\t' && *word != '\n') ++word;
                if (*word) *word++ = '\0';
            }
        }
    }
    stage->argv[stage->argc] = NULL;
}

static int has_wildcard(const char *text) {
    while (text && *text) {
        if (*text == '*' || *text == '?') return 1;
        ++text;
    }
    return 0;
}

static int wildcard_matches(const char *pattern, const char *name) {
    if (!pattern || !name) return 0;
    if (*pattern == '\0') return *name == '\0';
    if (*pattern == '*') {
        while (pattern[1] == '*') ++pattern;
        if (wildcard_matches(pattern + 1, name)) return 1;
        return *name != '\0' && wildcard_matches(pattern, name + 1);
    }
    if (*pattern == '?') {
        return *name != '\0' && wildcard_matches(pattern + 1, name + 1);
    }
    return *pattern == *name && wildcard_matches(pattern + 1, name + 1);
}

static int store_glob_path(struct command_stage *stage, int slot,
                           const char *prefix, size_t prefix_length,
                           const char *name) {
    size_t name_length = strlen(name);
    if (slot >= MAX_ARGS - 1 ||
        prefix_length + name_length >= GLOB_PATH_MAX) return 0;
    memcpy(stage->glob_storage[slot], prefix, prefix_length);
    memcpy(stage->glob_storage[slot] + prefix_length, name, name_length);
    stage->glob_storage[slot][prefix_length + name_length] = '\0';
    stage->argv[slot] = stage->glob_storage[slot];
    return 1;
}

static int expand_glob_argument(struct command_stage *stage, const char *arg,
                                int output_start) {
    size_t length = strlen(arg);
    size_t slash = length;
    while (slash > 0 && arg[slash - 1] != '/') --slash;

    char directory[GLOB_PATH_MAX];
    const char *pattern = arg + slash;
    size_t prefix_length = slash;
    if (slash == 0) {
        directory[0] = '.';
        directory[1] = '\0';
    } else if (slash == 1) {
        directory[0] = '/';
        directory[1] = '\0';
    } else {
        if (slash >= sizeof(directory)) return 0;
        memcpy(directory, arg, slash - 1);
        directory[slash - 1] = '\0';
    }
    if (has_wildcard(directory) || *pattern == '\0') return 0;

    int descriptor = open(directory, O_RDONLY);
    if (descriptor < 0) return 0;
    int output = output_start;
    struct akaos_dirent entries[16];
    for (;;) {
        ssize_t count = getdents(descriptor, entries, 16);
        if (count <= 0) break;
        for (ssize_t index = 0; index < count; ++index) {
            const char *name = entries[index].name;
            if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0) continue;
            if (name[0] == '.' && pattern[0] != '.') continue;
            if (!wildcard_matches(pattern, name)) continue;
            if (!store_glob_path(stage, output, arg, prefix_length, name)) {
                close(descriptor);
                return output - output_start;
            }
            ++output;
        }
    }
    close(descriptor);
    return output - output_start;
}

static void expand_stage_globs(struct command_stage *stage) {
    char *original[MAX_ARGS];
    unsigned char quoted[MAX_ARGS];
    int original_count = stage->argc;
    for (int index = 0; index < original_count; ++index) {
        original[index] = stage->argv[index];
        quoted[index] = stage->quoted[index];
    }

    int output = 0;
    for (int index = 0; index < original_count && output < MAX_ARGS - 1;
         ++index) {
        int matches = 0;
        if (!quoted[index] && has_wildcard(original[index])) {
            matches = expand_glob_argument(stage, original[index], output);
        }
        if (matches > 0) {
            output += matches;
        } else {
            stage->argv[output++] = original[index];
        }
    }
    stage->argc = output;
    stage->argv[output] = NULL;
}

static long long parse_num_val(const char *str) {
    if (!str) return 0;
    int sign = 1;
    if (*str == '-') { sign = -1; str++; }
    else if (*str == '+') { str++; }
    long long val = 0;
    while (*str >= '0' && *str <= '9') {
        val = val * 10 + (*str - '0');
        str++;
    }
    return sign * val;
}

static int eval_unary_test(const char *op, const char *arg) {
    if (!op || !arg) return 1;
    struct akaos_stat st;
    if (strcmp(op, "-f") == 0) {
        return (stat(arg, &st) == 0 && S_ISREG(st.mode)) ? 0 : 1;
    } else if (strcmp(op, "-d") == 0) {
        return (stat(arg, &st) == 0 && S_ISDIR(st.mode)) ? 0 : 1;
    } else if (strcmp(op, "-e") == 0) {
        return (stat(arg, &st) == 0) ? 0 : 1;
    } else if (strcmp(op, "-s") == 0) {
        return (stat(arg, &st) == 0 && st.size > 0) ? 0 : 1;
    } else if (strcmp(op, "-z") == 0) {
        return (arg[0] == '\0') ? 0 : 1;
    } else if (strcmp(op, "-n") == 0) {
        return (arg[0] != '\0') ? 0 : 1;
    }
    return 1;
}

static int eval_binary_test(const char *left, const char *op, const char *right) {
    if (!left || !op || !right) return 1;
    if (strcmp(op, "=") == 0 || strcmp(op, "==") == 0) {
        return strcmp(left, right) == 0 ? 0 : 1;
    } else if (strcmp(op, "!=") == 0) {
        return strcmp(left, right) != 0 ? 0 : 1;
    } else if (strcmp(op, "-eq") == 0) {
        return (parse_num_val(left) == parse_num_val(right)) ? 0 : 1;
    } else if (strcmp(op, "-ne") == 0) {
        return (parse_num_val(left) != parse_num_val(right)) ? 0 : 1;
    } else if (strcmp(op, "-lt") == 0) {
        return (parse_num_val(left) < parse_num_val(right)) ? 0 : 1;
    } else if (strcmp(op, "-gt") == 0) {
        return (parse_num_val(left) > parse_num_val(right)) ? 0 : 1;
    } else if (strcmp(op, "-le") == 0) {
        return (parse_num_val(left) <= parse_num_val(right)) ? 0 : 1;
    } else if (strcmp(op, "-ge") == 0) {
        return (parse_num_val(left) >= parse_num_val(right)) ? 0 : 1;
    }
    return 1;
}

static int is_file_executable(const char *path) {
    struct akaos_stat st;
    if (stat(path, &st) == 0) {
        if (S_ISREG(st.mode) && (st.mode & 0111)) {
            return 1;
        }
    }
    return 0;
}

static int find_cmd_in_path(const char *cmd, const char *search_path, char *out_path, size_t out_sz) {
    if (!cmd || !*cmd) return 0;
    if (strchr(cmd, '/')) {
        if (is_file_executable(cmd)) {
            strncpy(out_path, cmd, out_sz - 1);
            out_path[out_sz - 1] = '\0';
            return 1;
        }
        return 0;
    }
    if (!search_path || !*search_path) search_path = "/bin:/usr/bin";

    char sp[512];
    strncpy(sp, search_path, sizeof(sp) - 1);
    sp[sizeof(sp) - 1] = '\0';

    char *tok = strtok(sp, ":");
    while (tok) {
        char buf[256];
        snprintf(buf, sizeof(buf), "%s/%s", tok, cmd);
        if (is_file_executable(buf)) {
            strncpy(out_path, buf, out_sz - 1);
            out_path[out_sz - 1] = '\0';
            return 1;
        }
        tok = strtok(NULL, ":");
    }
    return 0;
}

static int is_name_shell_builtin(const char *name) {
    static const char * const blts[] = {
        "cd", "exit", "help", "about", "version", "id", "hostname",
        "shutdown", "jobs", "fg", "bg", "kill", "alias", "unalias",
        "test", "[", "echo", "export", "bind", "break", "builtin",
        "caller", "case", "command", "continue", "declare", "typeset", "true", "false", "source", ".",
        "dirs", "getopts", "hash", "history", NULL
    };
    for (int i = 0; blts[i]; ++i) {
        if (strcmp(name, blts[i]) == 0) return 1;
    }
    return 0;
}



/* =========================================================================
 * Shell Command History Subsystem & History Expansion Engine
 * ========================================================================= */
#define MAX_AKASH_HISTORY 1000
struct akash_history_entry {
    char cmd[1024];
    time_t timestamp;
    int modified;
};
static struct akash_history_entry akash_history[MAX_AKASH_HISTORY];
static int akash_history_count = 0;
static int akash_session_start_idx = 0;

static const char *akash_get_histfile(void) {
    const char *hf = get_shell_var("HISTFILE");
    if (!hf || !*hf) hf = getenv("HISTFILE");
    if (hf && *hf) return hf;
    const char *home = get_shell_var("HOME");
    if (!home || !*home) home = getenv("HOME");
    static char path[256];
    if (home && *home) {
        snprintf(path, sizeof(path), "%s/.bash_history", home);
    } else {
        snprintf(path, sizeof(path), "/.bash_history");
    }
    return path;
}

static int akash_get_histsize(void) {
    const char *sz = get_shell_var("HISTSIZE");
    if (!sz || !*sz) sz = getenv("HISTSIZE");
    if (sz && *sz) {
        int n = atoi(sz);
        if (n > 0) return (n > MAX_AKASH_HISTORY) ? MAX_AKASH_HISTORY : n;
    }
    return 500;
}

static int akash_get_histfilesize(void) {
    const char *sz = get_shell_var("HISTFILESIZE");
    if (!sz || !*sz) sz = getenv("HISTFILESIZE");
    if (sz && *sz) {
        int n = atoi(sz);
        if (n > 0) return n;
    }
    return 500;
}

static void akash_add_history(const char *raw_cmd, int modified) {
    if (!raw_cmd || !*raw_cmd) return;
    const char *histcontrol = get_shell_var("HISTCONTROL");
    if (!histcontrol || !*histcontrol) histcontrol = getenv("HISTCONTROL");

    int ignore_space = 0, ignore_dups = 0, erase_dups = 0;
    if (histcontrol) {
        if (strstr(histcontrol, "ignorespace")) ignore_space = 1;
        if (strstr(histcontrol, "ignoredups")) ignore_dups = 1;
        if (strstr(histcontrol, "ignoreboth")) { ignore_space = 1; ignore_dups = 1; }
        if (strstr(histcontrol, "erasedups")) erase_dups = 1;
    }

    if (ignore_space && (raw_cmd[0] == ' ' || raw_cmd[0] == '\t')) return;

    if (ignore_dups && akash_history_count > 0) {
        if (strcmp(akash_history[akash_history_count - 1].cmd, raw_cmd) == 0) return;
    }

    if (erase_dups) {
        for (int i = 0; i < akash_history_count; ++i) {
            if (strcmp(akash_history[i].cmd, raw_cmd) == 0) {
                for (int j = i; j < akash_history_count - 1; ++j) {
                    akash_history[j] = akash_history[j + 1];
                }
                akash_history_count--;
                if (akash_session_start_idx > i) akash_session_start_idx--;
                i--;
            }
        }
    }

    int limit = akash_get_histsize();
    if (akash_history_count >= limit || akash_history_count >= MAX_AKASH_HISTORY) {
        for (int i = 0; i < akash_history_count - 1; ++i) {
            akash_history[i] = akash_history[i + 1];
        }
        akash_history_count--;
        if (akash_session_start_idx > 0) akash_session_start_idx--;
    }

    struct akash_history_entry *e = &akash_history[akash_history_count++];
    strncpy(e->cmd, raw_cmd, sizeof(e->cmd) - 1);
    e->cmd[sizeof(e->cmd) - 1] = '\0';
    e->timestamp = time(NULL);
    e->modified = modified;
}

static int akash_read_history_file(const char *filename) {
    int fd = open(filename, O_RDONLY);
    if (fd < 0) return -1;
    char buf[1024];
    char line[1024];
    int line_len = 0;
    time_t cur_time = 0;
    ssize_t n;
    while ((n = read(fd, buf, sizeof(buf))) > 0) {
        for (ssize_t i = 0; i < n; ++i) {
            char c = buf[i];
            if (c == '\n' || c == '\r') {
                line[line_len] = '\0';
                if (line_len > 0) {
                    if (line[0] == '#' && isdigit((unsigned char)line[1])) {
                        cur_time = (time_t)atol(line + 1);
                    } else {
                        akash_add_history(line, 0);
                        if (akash_history_count > 0 && cur_time > 0) {
                            akash_history[akash_history_count - 1].timestamp = cur_time;
                        }
                        cur_time = 0;
                    }
                }
                line_len = 0;
            } else if (line_len + 1 < (int)sizeof(line)) {
                line[line_len++] = c;
            }
        }
    }
    if (line_len > 0) {
        line[line_len] = '\0';
        if (line[0] != '#') {
            akash_add_history(line, 0);
        }
    }
    close(fd);
    return 0;
}

static int akash_write_history_file(const char *filename, int append_only, int start_idx) {
    int flags = O_WRONLY | O_CREAT | (append_only ? O_APPEND : O_TRUNC);
    int fd = open(filename, flags, 0600);
    if (fd < 0) return -1;

    int max_entries = akash_get_histfilesize();
    int begin = start_idx;
    if (!append_only && (akash_history_count - begin) > max_entries) {
        begin = akash_history_count - max_entries;
    }

    char out_buf[128];
    for (int i = begin; i < akash_history_count; ++i) {
        if (akash_history[i].timestamp > 0) {
            int slen = snprintf(out_buf, sizeof(out_buf), "#%ld\n", (long)akash_history[i].timestamp);
            write(fd, out_buf, slen);
        }
        write(fd, akash_history[i].cmd, strlen(akash_history[i].cmd));
        write(fd, "\n", 1);
    }
    close(fd);
    return 0;
}

static int akash_expand_history(const char *in, char *out, size_t out_max) {
    if (!in || !*in) {
        if (out_max > 0) out[0] = '\0';
        return 0;
    }
    size_t o = 0;
    size_t len = strlen(in);
    size_t i = 0;

    if (in[0] == '^') {
        const char *p2 = strchr(in + 1, '^');
        if (p2) {
            char old_str[128];
            char new_str[128];
            size_t old_len = (size_t)(p2 - (in + 1));
            if (old_len >= sizeof(old_str)) old_len = sizeof(old_str) - 1;
            strncpy(old_str, in + 1, old_len);
            old_str[old_len] = '\0';

            const char *p3 = strchr(p2 + 1, '^');
            size_t new_len = p3 ? (size_t)(p3 - (p2 + 1)) : strlen(p2 + 1);
            if (new_len >= sizeof(new_str)) new_len = sizeof(new_str) - 1;
            strncpy(new_str, p2 + 1, new_len);
            new_str[new_len] = '\0';

            if (akash_history_count == 0) {
                write_str(STDERR_FILENO, "akash: !!: event not found\n");
                return -1;
            }
            const char *last_cmd = akash_history[akash_history_count - 1].cmd;
            char *found = strstr(last_cmd, old_str);
            if (!found) {
                write_str(STDERR_FILENO, "akash: substitution failed\n");
                return -1;
            }
            size_t prefix_len = (size_t)(found - last_cmd);
            snprintf(out, out_max, "%.*s%s%s%s",
                     (int)prefix_len, last_cmd,
                     new_str,
                     found + strlen(old_str),
                     p3 ? p3 + 1 : "");
            return 0;
        }
    }

    while (i < len) {
        if (in[i] == '\\' && i + 1 < len && in[i + 1] == '!') {
            if (o + 1 < out_max) out[o++] = '!';
            i += 2;
            continue;
        }
        if (in[i] == '!' && i + 1 < len &&
            in[i + 1] != ' ' && in[i + 1] != '\t' && in[i + 1] != '\n' &&
            in[i + 1] != '=' && in[i + 1] != '(') {
            i++;
            const char *event_line = NULL;

            if (in[i] == '!') {
                if (akash_history_count == 0) {
                    write_str(STDERR_FILENO, "akash: !!: event not found\n");
                    return -1;
                }
                event_line = akash_history[akash_history_count - 1].cmd;
                i++;
            } else if (in[i] == '-') {
                i++;
                int n = 0;
                while (i < len && isdigit((unsigned char)in[i])) {
                    n = n * 10 + (in[i++] - '0');
                }
                if (n <= 0 || n > akash_history_count) {
                    write_str(STDERR_FILENO, "akash: event not found\n");
                    return -1;
                }
                event_line = akash_history[akash_history_count - n].cmd;
            } else if (isdigit((unsigned char)in[i])) {
                int n = 0;
                while (i < len && isdigit((unsigned char)in[i])) {
                    n = n * 10 + (in[i++] - '0');
                }
                if (n <= 0 || n > akash_history_count) {
                    write_str(STDERR_FILENO, "akash: event not found\n");
                    return -1;
                }
                event_line = akash_history[n - 1].cmd;
            } else if (in[i] == '?') {
                i++;
                char pat[128];
                int pat_len = 0;
                while (i < len && in[i] != '?' && in[i] != '\n' && in[i] != ':' && in[i] != ' ') {
                    if (pat_len < (int)sizeof(pat) - 1) pat[pat_len++] = in[i];
                    i++;
                }
                pat[pat_len] = '\0';
                if (i < len && in[i] == '?') i++;
                for (int h = akash_history_count - 1; h >= 0; --h) {
                    if (strstr(akash_history[h].cmd, pat)) {
                        event_line = akash_history[h].cmd;
                        break;
                    }
                }
                if (!event_line) {
                    write_str(STDERR_FILENO, "akash: event not found\n");
                    return -1;
                }
            } else if (in[i] == '#') {
                i++;
                out[o] = '\0';
                event_line = out;
            } else {
                char pat[128];
                int pat_len = 0;
                while (i < len && !isspace((unsigned char)in[i]) && in[i] != ':' &&
                       in[i] != '^' && in[i] != '$' && in[i] != '*') {
                    if (pat_len < (int)sizeof(pat) - 1) pat[pat_len++] = in[i];
                    i++;
                }
                pat[pat_len] = '\0';
                for (int h = akash_history_count - 1; h >= 0; --h) {
                    if (strncmp(akash_history[h].cmd, pat, strlen(pat)) == 0) {
                        event_line = akash_history[h].cmd;
                        break;
                    }
                }
                if (!event_line) {
                    write_str(STDERR_FILENO, "akash: event not found\n");
                    return -1;
                }
            }

            char words[64][128];
            int nwords = 0;
            const char *src = event_line;
            while (*src && nwords < 64) {
                while (*src && isspace((unsigned char)*src)) src++;
                if (!*src) break;
                char *dst = words[nwords];
                int wlen = 0;
                int q = 0;
                while (*src) {
                    if ((*src == '\'' || *src == '"') && (!q || q == *src)) {
                        q = q ? 0 : *src;
                        src++;
                        continue;
                    }
                    if (!q && isspace((unsigned char)*src)) break;
                    if (wlen < 127) dst[wlen++] = *src;
                    src++;
                }
                dst[wlen] = '\0';
                nwords++;
            }

            int start_w = 0;
            int end_w = nwords - 1;
            int have_word_spec = 0;

            if (i < len && in[i] == ':') {
                i++;
            }

            if (i < len && (in[i] == '^' || in[i] == '$' || in[i] == '*' ||
                            in[i] == '-' || isdigit((unsigned char)in[i]))) {
                have_word_spec = 1;
                if (in[i] == '^') {
                    start_w = end_w = (nwords > 1 ? 1 : 0);
                    i++;
                } else if (in[i] == '$') {
                    start_w = end_w = (nwords > 0 ? nwords - 1 : 0);
                    i++;
                } else if (in[i] == '*') {
                    start_w = 1;
                    end_w = nwords - 1;
                    i++;
                } else if (isdigit((unsigned char)in[i])) {
                    int wnum = 0;
                    while (i < len && isdigit((unsigned char)in[i])) {
                        wnum = wnum * 10 + (in[i++] - '0');
                    }
                    start_w = end_w = wnum;
                    if (i < len && in[i] == '-') {
                        i++;
                        if (i < len && isdigit((unsigned char)in[i])) {
                            int wend = 0;
                            while (i < len && isdigit((unsigned char)in[i])) {
                                wend = wend * 10 + (in[i++] - '0');
                            }
                            end_w = wend;
                        } else {
                            end_w = nwords - 2;
                        }
                    } else if (i < len && in[i] == '*') {
                        i++;
                        end_w = nwords - 1;
                    }
                }
            }

            char expanded_event[1024];
            size_t elen = 0;
            expanded_event[0] = '\0';

            if (start_w >= 0 && start_w < nwords) {
                if (end_w >= nwords) end_w = nwords - 1;
                for (int w = start_w; w <= end_w; ++w) {
                    if (elen > 0 && elen + 1 < sizeof(expanded_event)) {
                        expanded_event[elen++] = ' ';
                    }
                    size_t wl = strlen(words[w]);
                    if (elen + wl < sizeof(expanded_event)) {
                        memcpy(expanded_event + elen, words[w], wl);
                        elen += wl;
                    }
                }
                expanded_event[elen] = '\0';
            } else if (!have_word_spec) {
                strncpy(expanded_event, event_line, sizeof(expanded_event) - 1);
                expanded_event[sizeof(expanded_event) - 1] = '\0';
            }

            while (i < len && in[i] == ':') {
                i++;
                char mod = in[i++];
                if (mod == 'h') {
                    char *slash = strrchr(expanded_event, '/');
                    if (slash) *slash = '\0';
                } else if (mod == 't') {
                    char *slash = strrchr(expanded_event, '/');
                    if (slash) {
                        memmove(expanded_event, slash + 1, strlen(slash + 1) + 1);
                    }
                } else if (mod == 'r') {
                    char *dot = strrchr(expanded_event, '.');
                    if (dot) *dot = '\0';
                } else if (mod == 'e') {
                    char *dot = strrchr(expanded_event, '.');
                    if (dot) {
                        memmove(expanded_event, dot, strlen(dot) + 1);
                    } else {
                        expanded_event[0] = '\0';
                    }
                } else if (mod == 's') {
                    char delim = (i < len) ? in[i++] : '/';
                    char old_sub[128];
                    char new_sub[128];
                    int slen = 0;
                    while (i < len && in[i] != delim) {
                        if (slen < (int)sizeof(old_sub) - 1) old_sub[slen++] = in[i];
                        i++;
                    }
                    old_sub[slen] = '\0';
                    if (i < len && in[i] == delim) i++;
                    slen = 0;
                    while (i < len && in[i] != delim) {
                        if (slen < (int)sizeof(new_sub) - 1) new_sub[slen++] = in[i];
                        i++;
                    }
                    new_sub[slen] = '\0';
                    if (i < len && in[i] == delim) i++;

                    char *target = strstr(expanded_event, old_sub);
                    if (target) {
                        char tmp[1024];
                        size_t pfx = (size_t)(target - expanded_event);
                        snprintf(tmp, sizeof(tmp), "%.*s%s%s",
                                 (int)pfx, expanded_event,
                                 new_sub,
                                 target + strlen(old_sub));
                        strncpy(expanded_event, tmp, sizeof(expanded_event) - 1);
                        expanded_event[sizeof(expanded_event) - 1] = '\0';
                    }
                }
            }

            size_t evl = strlen(expanded_event);
            if (o + evl < out_max) {
                memcpy(out + o, expanded_event, evl);
                o += evl;
            }
            continue;
        }

        if (o + 1 < out_max) {
            out[o++] = in[i++];
        } else {
            i++;
        }
    }
    out[o] = '\0';
    return 0;
}

static int builtin_history(int argc, char **argv) {
    const char *histfile = akash_get_histfile();

    if (argc == 1) {
        for (int i = 0; i < akash_history_count; ++i) {
            char num_str[32];
            snprintf(num_str, sizeof(num_str), "%5d%c ", i + 1, akash_history[i].modified ? '*' : ' ');
            write_str(STDOUT_FILENO, num_str);
            write_str(STDOUT_FILENO, akash_history[i].cmd);
            write_str(STDOUT_FILENO, "\n");
        }
        last_exit_status = 0;
        return 1;
    }

    if (argc == 2 && isdigit((unsigned char)argv[1][0])) {
        int n = atoi(argv[1]);
        int start = (n > 0 && n < akash_history_count) ? akash_history_count - n : 0;
        for (int i = start; i < akash_history_count; ++i) {
            char num_str[32];
            snprintf(num_str, sizeof(num_str), "%5d%c ", i + 1, akash_history[i].modified ? '*' : ' ');
            write_str(STDOUT_FILENO, num_str);
            write_str(STDOUT_FILENO, akash_history[i].cmd);
            write_str(STDOUT_FILENO, "\n");
        }
        last_exit_status = 0;
        return 1;
    }

    for (int i = 1; i < argc; ++i) {
        char *arg = argv[i];
        if (strcmp(arg, "-c") == 0) {
            akash_history_count = 0;
            akash_session_start_idx = 0;
            continue;
        }
        if (strcmp(arg, "-d") == 0) {
            if (i + 1 >= argc) {
                write_str(STDERR_FILENO, "history: -d: option requires an argument\n");
                last_exit_status = 2;
                return 1;
            }
            int offset = atoi(argv[++i]);
            if (offset < 1 || offset > akash_history_count) {
                write_str(STDERR_FILENO, "history: history position out of range\n");
                last_exit_status = 1;
                return 1;
            }
            int idx = offset - 1;
            for (int k = idx; k < akash_history_count - 1; ++k) {
                akash_history[k] = akash_history[k + 1];
            }
            akash_history_count--;
            continue;
        }
        if (strcmp(arg, "-a") == 0) {
            const char *file = (i + 1 < argc && argv[i + 1][0] != '-') ? argv[++i] : histfile;
            akash_write_history_file(file, 1, akash_session_start_idx);
            akash_session_start_idx = akash_history_count;
            continue;
        }
        if (strcmp(arg, "-n") == 0) {
            const char *file = (i + 1 < argc && argv[i + 1][0] != '-') ? argv[++i] : histfile;
            akash_read_history_file(file);
            akash_session_start_idx = akash_history_count;
            continue;
        }
        if (strcmp(arg, "-r") == 0) {
            const char *file = (i + 1 < argc && argv[i + 1][0] != '-') ? argv[++i] : histfile;
            akash_read_history_file(file);
            akash_session_start_idx = akash_history_count;
            continue;
        }
        if (strcmp(arg, "-w") == 0) {
            const char *file = (i + 1 < argc && argv[i + 1][0] != '-') ? argv[++i] : histfile;
            akash_write_history_file(file, 0, 0);
            continue;
        }
        if (strcmp(arg, "-p") == 0) {
            int had_err = 0;
            for (int k = i + 1; k < argc; ++k) {
                char exp_buf[1024];
                if (akash_expand_history(argv[k], exp_buf, sizeof(exp_buf)) == 0) {
                    write_str(STDOUT_FILENO, exp_buf);
                    write_str(STDOUT_FILENO, "\n");
                } else {
                    had_err = 1;
                }
            }
            last_exit_status = had_err ? 1 : 0;
            return 1;
        }
        if (strcmp(arg, "-s") == 0) {
            char combined[1024];
            size_t c_len = 0;
            combined[0] = '\0';
            for (int k = i + 1; k < argc; ++k) {
                if (c_len > 0 && c_len + 1 < sizeof(combined)) {
                    combined[c_len++] = ' ';
                }
                size_t l = strlen(argv[k]);
                if (c_len + l < sizeof(combined)) {
                    memcpy(combined + c_len, argv[k], l);
                    c_len += l;
                }
            }
            combined[c_len] = '\0';
            if (c_len > 0) {
                akash_add_history(combined, 0);
            }
            last_exit_status = 0;
            return 1;
        }
        write_str(STDERR_FILENO, "history: invalid option\n");
        last_exit_status = 2;
        return 1;
    }
    last_exit_status = 0;
    return 1;
}

static int execute_builtin(int argc, char *argv[]) {
    if (strcmp(argv[0], "history") == 0) {
        return builtin_history(argc, argv);
    }

    if (argc == 0) return 0;

    /* Variable assignment: VAR=VAL */
    if (argc == 1 && strchr(argv[0], '=')) {
        char *eq = strchr(argv[0], '=');
        *eq = '\0';
        last_exit_status = set_shell_var_attributes(argv[0], eq + 1, 0, 0) != 0;
        return 1;
    }

    if (strcmp(argv[0], "export") == 0) {
        if (argc > 1) {
            char *eq = strchr(argv[1], '=');
            if (eq) {
                *eq = '\0';
                last_exit_status = set_shell_var_attributes(argv[1], eq + 1, VAR_ATTR_EXPORT, 0) != 0;
            } else {
                last_exit_status = set_shell_var_attributes(argv[1], NULL, VAR_ATTR_EXPORT, 0) != 0;
            }
        } else {
            last_exit_status = 0;
        }
        return 1;
    }

    if (strcmp(argv[0], "declare") == 0 || strcmp(argv[0], "typeset") == 0) {
        uint32_t set_flags = 0;
        uint32_t clear_flags = 0;
        int opt_print = 0;
        int opt_funcs_only = 0;
        int opt_funcs_names = 0;
        int idx = 1;

        while (idx < argc && (argv[idx][0] == '-' || argv[idx][0] == '+') && argv[idx][1] != '\0') {
            int is_plus = (argv[idx][0] == '+');
            for (size_t c = 1; argv[idx][c]; ++c) {
                char opt = argv[idx][c];
                uint32_t flag = 0;
                switch (opt) {
                    case 'a': flag = VAR_ATTR_ARRAY; break;
                    case 'A': flag = VAR_ATTR_ASSOC; break;
                    case 'i': flag = VAR_ATTR_INTEGER; break;
                    case 'l': flag = VAR_ATTR_LOWER; break;
                    case 'u': flag = VAR_ATTR_UPPER; break;
                    case 'r': flag = VAR_ATTR_READONLY; break;
                    case 'x': flag = VAR_ATTR_EXPORT; break;
                    case 'n': flag = VAR_ATTR_NAMEREF; break;
                    case 't': flag = VAR_ATTR_TRACE; break;
                    case 'p': opt_print = 1; break;
                    case 'f': opt_funcs_only = 1; break;
                    case 'F': opt_funcs_only = 1; opt_funcs_names = 1; break;
                    case 'g': case 'I': break;
                    default:
                        write_str(STDERR_FILENO, "akash: declare: -");
                        char oc[2] = {opt, '\0'};
                        write_str(STDERR_FILENO, oc);
                        write_str(STDERR_FILENO, ": invalid option\n");
                        last_exit_status = 2;
                        return 1;
                }
                if (flag) {
                    if (is_plus) {
                        if (flag == VAR_ATTR_READONLY || flag == VAR_ATTR_ARRAY || flag == VAR_ATTR_ASSOC) {
                            write_str(STDERR_FILENO, "akash: declare: cannot remove attribute\n");
                            last_exit_status = 1;
                            return 1;
                        }
                        clear_flags |= flag;
                    } else {
                        set_flags |= flag;
                    }
                }
            }
            idx++;
        }

        if (opt_funcs_only) {
            if (idx >= argc) {
                for (int i = 0; i < num_shell_funcs; ++i) {
                    if (opt_funcs_names) {
                        write_str(STDOUT_FILENO, "declare -f ");
                        write_str(STDOUT_FILENO, shell_funcs[i].name);
                        write_str(STDOUT_FILENO, "\n");
                    } else {
                        write_str(STDOUT_FILENO, shell_funcs[i].name);
                        write_str(STDOUT_FILENO, " () {\n");
                        write_str(STDOUT_FILENO, shell_funcs[i].body ? shell_funcs[i].body : "");
                        write_str(STDOUT_FILENO, "\n}\n");
                    }
                }
                last_exit_status = 0;
                return 1;
            } else {
                int had_err = 0;
                for (int i = idx; i < argc; ++i) {
                    struct shell_func *fn = find_shell_func(argv[i]);
                    if (fn) {
                        if (opt_funcs_names) {
                            write_str(STDOUT_FILENO, "declare -f ");
                            write_str(STDOUT_FILENO, fn->name);
                            write_str(STDOUT_FILENO, "\n");
                        } else {
                            write_str(STDOUT_FILENO, fn->name);
                            write_str(STDOUT_FILENO, " () {\n");
                            write_str(STDOUT_FILENO, fn->body ? fn->body : "");
                            write_str(STDOUT_FILENO, "\n}\n");
                        }
                    } else {
                        had_err = 1;
                    }
                }
                last_exit_status = had_err ? 1 : 0;
                return 1;
            }
        }

        if (idx >= argc) {
            for (int i = 0; i < num_shell_vars; ++i) {
                if (set_flags && !(shell_vars[i].flags & set_flags)) continue;
                write_str(STDOUT_FILENO, "declare ");
                if (shell_vars[i].flags & VAR_ATTR_READONLY) write_str(STDOUT_FILENO, "-r ");
                if (shell_vars[i].flags & VAR_ATTR_INTEGER) write_str(STDOUT_FILENO, "-i ");
                if (shell_vars[i].flags & VAR_ATTR_EXPORT) write_str(STDOUT_FILENO, "-x ");
                if (shell_vars[i].flags & VAR_ATTR_LOWER) write_str(STDOUT_FILENO, "-l ");
                if (shell_vars[i].flags & VAR_ATTR_UPPER) write_str(STDOUT_FILENO, "-u ");
                write_str(STDOUT_FILENO, shell_vars[i].name);
                write_str(STDOUT_FILENO, "=\"");
                write_str(STDOUT_FILENO, shell_vars[i].val);
                write_str(STDOUT_FILENO, "\"\n");
            }
            last_exit_status = 0;
            return 1;
        }

        int had_err = 0;
        for (int i = idx; i < argc; ++i) {
            char namebuf[64];
            char *eq = strchr(argv[i], '=');
            const char *val = NULL;
            if (eq) {
                size_t nlen = (size_t)(eq - argv[i]);
                if (nlen >= sizeof(namebuf)) nlen = sizeof(namebuf) - 1;
                strncpy(namebuf, argv[i], nlen);
                namebuf[nlen] = '\0';
                val = eq + 1;
            } else {
                strncpy(namebuf, argv[i], sizeof(namebuf) - 1);
                namebuf[sizeof(namebuf) - 1] = '\0';
            }

            if (opt_print) {
                struct shell_var *v = find_shell_var_entry(namebuf);
                if (v) {
                    write_str(STDOUT_FILENO, "declare ");
                    if (v->flags & VAR_ATTR_READONLY) write_str(STDOUT_FILENO, "-r ");
                    if (v->flags & VAR_ATTR_INTEGER) write_str(STDOUT_FILENO, "-i ");
                    if (v->flags & VAR_ATTR_EXPORT) write_str(STDOUT_FILENO, "-x ");
                    if (v->flags & VAR_ATTR_LOWER) write_str(STDOUT_FILENO, "-l ");
                    if (v->flags & VAR_ATTR_UPPER) write_str(STDOUT_FILENO, "-u ");
                    write_str(STDOUT_FILENO, v->name);
                    write_str(STDOUT_FILENO, "=\"");
                    write_str(STDOUT_FILENO, v->val);
                    write_str(STDOUT_FILENO, "\"\n");
                } else {
                    had_err = 1;
                }
            } else {
                if (set_shell_var_attributes(namebuf, val, set_flags, clear_flags) != 0) {
                    had_err = 1;
                }
            }
        }
        last_exit_status = had_err ? 1 : 0;
        return 1;
    }

    if (strcmp(argv[0], "true") == 0) {
        last_exit_status = 0;
        return 1;
    }

    if (strcmp(argv[0], "false") == 0) {
        last_exit_status = 1;
        return 1;
    }

    if (strcmp(argv[0], "echo") == 0) {
        int no_nl = 0;
        int idx = 1;
        if (idx < argc && strcmp(argv[idx], "-n") == 0) {
            no_nl = 1;
            idx++;
        }
        for (int i = idx; i < argc; ++i) {
            if (i > idx) write_str(STDOUT_FILENO, " ");
            write_str(STDOUT_FILENO, argv[i]);
        }
        if (!no_nl) write_str(STDOUT_FILENO, "\n");
        last_exit_status = 0;
        return 1;
    }

    /* Built-in test and [ */
    if (strcmp(argv[0], "[") == 0 || strcmp(argv[0], "test") == 0) {
        int is_bracket = (strcmp(argv[0], "[") == 0);
        int effective_argc = argc;
        if (is_bracket) {
            if (argc < 2 || strcmp(argv[argc - 1], "]") != 0) {
                write_str(STDERR_FILENO, "[: missing ']'\n");
                last_exit_status = 2;
                return 1;
            }
            effective_argc--;
        }
        int start = 1;
        int negate = 0;
        if (start < effective_argc && strcmp(argv[start], "!") == 0) {
            negate = 1;
            start++;
        }
        int rem = effective_argc - start;
        int res = 1;
        if (rem == 0) {
            res = 1;
        } else if (rem == 1) {
            res = (argv[start][0] != '\0') ? 0 : 1;
        } else if (rem == 2) {
            res = eval_unary_test(argv[start], argv[start + 1]);
        } else if (rem >= 3) {
            res = eval_binary_test(argv[start], argv[start + 1], argv[start + 2]);
        }
        if (negate) {
            res = (res == 0) ? 1 : 0;
        }
        last_exit_status = res;
        return 1;
    }

    
    if (strcmp(argv[0], "command") == 0) {
        int opt_p = 0;
        int opt_v = 0;
        int opt_V = 0;

        int idx = 1;
        while (idx < argc && argv[idx][0] == '-' && argv[idx][1] != '\0') {
            if (strcmp(argv[idx], "--") == 0) {
                idx++;
                break;
            }
            int valid_opts = 1;
            for (int k = 1; argv[idx][k]; ++k) {
                if (argv[idx][k] == 'p') opt_p = 1;
                else if (argv[idx][k] == 'v') opt_v = 1;
                else if (argv[idx][k] == 'V') opt_V = 1;
                else {
                    valid_opts = 0;
                    break;
                }
            }
            if (!valid_opts) break;
            idx++;
        }

        if (idx >= argc) {
            last_exit_status = 0;
            return 1;
        }

        if (opt_restricted_shell && opt_p) {
            write_str(STDERR_FILENO, "akash: command: -p: restricted\n");
            last_exit_status = 1;
            return 1;
        }

        const char *search_path = opt_p ? "/bin:/usr/bin" : getenv("PATH");
        if (!search_path) search_path = "/bin:/usr/bin";

        if (opt_v || opt_V) {
            int not_found = 0;
            for (int i = idx; i < argc; ++i) {
                const char *cmd_name = argv[i];
                if (is_name_shell_builtin(cmd_name)) {
                    if (opt_V) {
                        write_str(STDOUT_FILENO, cmd_name);
                        write_str(STDOUT_FILENO, " is a shell builtin\n");
                    } else {
                        write_str(STDOUT_FILENO, cmd_name);
                        write_str(STDOUT_FILENO, "\n");
                    }
                } else if (find_shell_func(cmd_name)) {
                    if (opt_V) {
                        write_str(STDOUT_FILENO, cmd_name);
                        write_str(STDOUT_FILENO, " is a function\n");
                    } else {
                        write_str(STDOUT_FILENO, cmd_name);
                        write_str(STDOUT_FILENO, "\n");
                    }
                } else {
                    char found_path[256];
                    if (find_cmd_in_path(cmd_name, search_path, found_path, sizeof(found_path))) {
                        if (opt_V) {
                            write_str(STDOUT_FILENO, cmd_name);
                            write_str(STDOUT_FILENO, " is ");
                            write_str(STDOUT_FILENO, found_path);
                            write_str(STDOUT_FILENO, "\n");
                        } else {
                            write_str(STDOUT_FILENO, found_path);
                            write_str(STDOUT_FILENO, "\n");
                        }
                    } else {
                        if (opt_V) {
                            write_str(STDERR_FILENO, "akash: command: ");
                            write_str(STDERR_FILENO, cmd_name);
                            write_str(STDERR_FILENO, ": not found\n");
                        }
                        not_found = 1;
                    }
                }
            }
            last_exit_status = not_found ? 1 : 0;
            return 1;
        }

        /* Running command: check if target is another builtin */
        if (is_name_shell_builtin(argv[idx])) {
            return execute_builtin(argc - idx, &argv[idx]);
        }

        /* Otherwise execute external program directly without invoking shell functions */
        int pid = fork();
        if (pid == 0) {
            (void)setpgid(0, 0);
            if (opt_p) {
                setenv("PATH", "/bin:/usr/bin", 1);
            }
            shell_execvp(argv[idx], &argv[idx]);
            int exec_error = errno;
            write_str(STDERR_FILENO, argv[idx]);
            if (exec_error == ENOENT) {
                write_str(STDERR_FILENO, ": command not found\n");
                _exit(127);
            }
            write_str(STDERR_FILENO, ": ");
            write_str(STDERR_FILENO, strerror(exec_error));
            write_str(STDERR_FILENO, "\n");
            _exit(126);
        }
        if (pid < 0) {
            write_str(STDERR_FILENO, argv[idx]);
            write_str(STDERR_FILENO, ": command not found\n");
            last_exit_status = 127;
            return 1;
        }

        int status = 0;
        waitpid(pid, &status, 0);
        last_exit_status = wait_status_exit_code(status);
        return 1;
    }
if (strcmp(argv[0], "exit") == 0) {
        int code = last_exit_status;
        if (argc > 1) {
            code = (int)parse_num_val(argv[1]);
        }
        sync();
        _exit(code);
    }

    if (strcmp(argv[0], "shutdown") == 0) {
        if (argc == 2 && (strcmp(argv[1], "--help") == 0 || strcmp(argv[1], "-h") == 0)) {
            write_str(STDOUT_FILENO, "Usage: shutdown\nPower off the system and shut down hardware.\n");
            last_exit_status = 0;
            return 1;
        }
        if (argc != 1) {
            write_str(STDERR_FILENO, "shutdown: invalid option or extra operand\n");
            last_exit_status = 1;
            return 1;
        }
        if (reboot(RB_POWER_OFF) != 0) {
            write_str(STDERR_FILENO, "shutdown: Permission denied\n");
        }
        last_exit_status = 1;
        return 1;
    }

        if (strcmp(argv[0], "history") == 0) {
        return builtin_history(argc, argv);
    }

if (strcmp(argv[0], "help") == 0) {
        if (argc > 1) {
            const char *topic = argv[1];
            if (is_name_shell_builtin(topic)) {
                write_str(STDOUT_FILENO, topic);
                write_str(STDOUT_FILENO, ": shell builtin command\n");
                write_str(STDOUT_FILENO, "    Refer to manual pages via man for detailed documentation.\n");
                last_exit_status = 0;
                return 1;
            } else {
                write_str(STDERR_FILENO, "akash: help: no help topics match \"");
                write_str(STDERR_FILENO, topic);
                write_str(STDERR_FILENO, "\". Try help.\n");
                last_exit_status = 1;
                return 1;
            }
        }

        /* Generic clean, simple, and up-to-date help listing */
        write_str(STDOUT_FILENO, "akash - native userspace shell, version " AKAOS_VERSION " (" AKAOS_ARCH_NAME ")\n");
        write_str(STDOUT_FILENO, "These shell commands are defined internally. Type help name to see builtin info.\n\n");
        write_str(STDOUT_FILENO, "Built-in commands:\n");
        write_str(STDOUT_FILENO, "  cd, exit, help, about, version, id, hostname, shutdown, jobs, fg, bg, kill,\n");
        write_str(STDOUT_FILENO, "  alias, unalias, test, [, echo, export, bind, break, builtin, caller, case,\n");
        write_str(STDOUT_FILENO, "  command, continue, declare, typeset, true, false, source, ., dirs, getopts,\n");
        write_str(STDOUT_FILENO, "  hash, history\n\n");
        write_str(STDOUT_FILENO, "Core utilities:\n");
        write_str(STDOUT_FILENO, "  ls, cat, grep, head, tail, wc, ps, tty, stty, uname, whoami, touch, mkdir, rm,\n");
        write_str(STDOUT_FILENO, "  chmod, chown, ted, sync, reboot, poweroff, hello, clear, less, more, find, sort,\n");
        write_str(STDOUT_FILENO, "  uniq, xargs, apropos, aspell, at, awk, basename, dirname, base64, bc, bzip2,\n");
        write_str(STDOUT_FILENO, "  cal, cfdisk, fdisk, file, fmt, fold, format, free, fsck, ftp, fuser, getfacl,\n");
        write_str(STDOUT_FILENO, "  groupadd, groupdel, groupmod, groups, gzip, gunzip\n\n");
        write_str(STDOUT_FILENO, "Scripting engine:\n");
        write_str(STDOUT_FILENO, "  function name() { ... }, if/then/elif/else/fi, for/do/done, while/do/done,\n");
        write_str(STDOUT_FILENO, "  case/in/esac, break [n], continue [n], ;, &&, ||, variables, $0-$9, $#, $*, $@\n");
        last_exit_status = 0;
        return 1;
    }

    if (strcmp(argv[0], "about") == 0) {
        if (argc != 1) {
            write_str(STDERR_FILENO, "about: no arguments supported\n");
            last_exit_status = 1;
            return 1;
        }
        write_str(STDOUT_FILENO, "akaOS " AKAOS_VERSION "\n");
        write_str(STDOUT_FILENO, "An independent operating system\n");
        write_str(STDOUT_FILENO, "Powered by the original XSCore kernel " XSCORE_VERSION "\n");
        write_str(STDOUT_FILENO, "Not Linux and not based on Linux\n");
        write_str(STDOUT_FILENO, "Architecture: ");
        write_str(STDOUT_FILENO, AKAOS_ARCH_NAME);
        write_str(STDOUT_FILENO, "\n");
        last_exit_status = 0;
        return 1;
    }

    if (strcmp(argv[0], "version") == 0) {
        if (argc != 1) {
            write_str(STDERR_FILENO, "version: no arguments supported\n");
            last_exit_status = 1;
            return 1;
        }
        write_str(STDOUT_FILENO, "akaOS " AKAOS_VERSION "\n");
        write_str(STDOUT_FILENO, "Kernel:       XSCore " XSCORE_VERSION "\n");
        write_str(STDOUT_FILENO, "Shell:        akash (Ring 3 userspace)\n");
        write_str(STDOUT_FILENO, "Architecture: ");
        write_str(STDOUT_FILENO, AKAOS_ARCH_NAME);
        write_str(STDOUT_FILENO, " (");
        print_num(STDOUT_FILENO, AKAOS_ARCH_BITS);
        write_str(STDOUT_FILENO, "-bit)\n");
        last_exit_status = 0;
        return 1;
    }

    if (strcmp(argv[0], "id") == 0) {
        if (argc != 1) {
            write_str(STDERR_FILENO, "id: invalid option or extra operand\n");
            last_exit_status = 1;
            return 1;
        }
        write_str(STDOUT_FILENO, "uid=");
        print_num(STDOUT_FILENO, (int)getuid());
        write_str(STDOUT_FILENO, "(");
        write_str(STDOUT_FILENO, shell_account.name);
        write_str(STDOUT_FILENO, ") gid=");
        print_num(STDOUT_FILENO, (int)getgid());
        write_str(STDOUT_FILENO, " euid=");
        print_num(STDOUT_FILENO, (int)geteuid());
        write_str(STDOUT_FILENO, "\n");
        last_exit_status = 0;
        return 1;
    }

    if (strcmp(argv[0], "hostname") == 0) {
        if (argc != 1) {
            write_str(STDERR_FILENO, "hostname: invalid option or extra operand\n");
            last_exit_status = 1;
            return 1;
        }
        write_str(STDOUT_FILENO, "akaOS\n");
        last_exit_status = 0;
        return 1;
    }

    if (strcmp(argv[0], "dirs") == 0) {
        int opt_c = 0, opt_p = 0, opt_v = 0, opt_l = 0;
        int idx = 1;
        while (idx < argc) {
            if (argv[idx][0] == '-') {
                for (size_t c = 1; argv[idx][c]; ++c) {
                    switch (argv[idx][c]) {
                        case 'c': opt_c = 1; break;
                        case 'p': opt_p = 1; break;
                        case 'v': opt_v = 1; break;
                        case 'l': opt_l = 1; break;
                    }
                }
            } else if (argv[idx][0] == '+' || argv[idx][0] == '-') {
                int n = atoi(argv[idx] + 1);
                if (n >= 0 && n < dir_stack_ptr) {
                    if (argv[idx][0] == '+') write_str(STDOUT_FILENO, dir_stack[n]);
                    else write_str(STDOUT_FILENO, dir_stack[dir_stack_ptr - 1 - n]);
                    write_str(STDOUT_FILENO, "\n");
                    return 1;
                }
            }
            idx++;
        }
        if (opt_c) { dir_stack_ptr = 0; return 1; }
        for (int i = 0; i < dir_stack_ptr; ++i) {
            if (opt_v) { char buf[16]; snprintf(buf, sizeof(buf), "%d ", i); write_str(STDOUT_FILENO, buf); }
            
            char *path = dir_stack[i];
            char tilde_path[256];
            if (!opt_l) {
                const char *home = shell_account.home;
                if (home && *home && strncmp(path, home, strlen(home)) == 0) {
                    snprintf(tilde_path, sizeof(tilde_path), "~%s", path + strlen(home));
                    path = tilde_path;
                }
            }
            
            write_str(STDOUT_FILENO, path);
            if (opt_v || opt_p) write_str(STDOUT_FILENO, "\n");
            else write_str(STDOUT_FILENO, " ");
        }
        if (!opt_v && !opt_p) write_str(STDOUT_FILENO, "\n");
        last_exit_status = 0; return 1;
    }
    if (strcmp(argv[0], "cd") == 0) {
        if (opt_restricted_shell) {
            write_str(STDERR_FILENO, "cd: restricted\n");
            last_exit_status = 1;
            return 1;
        }
        if (argc > 1 && (strcmp(argv[1], "--help") == 0 || strcmp(argv[1], "-h") == 0)) {
            write_str(STDOUT_FILENO, "cd: cd [-L|-P] [dir]\n"
                                     "    Change the shell working directory.\n\n"
                                     "    Change the current directory to DIR. The default DIR is the value of the\n"
                                     "    HOME shell variable.\n\n"
                                     "    The variable CDPATH defines the search path for the directory containing\n"
                                     "    DIR. Alternative directory names in CDPATH are separated by a colon (:).\n"
                                     "    A null directory name in CDPATH is the same as the current directory.\n\n"
                                     "    Options:\n"
                                     "      -L    force symbolic links to be followed: resolve symbolic\n"
                                     "            links in DIR after processing instances of `..' (default)\n"
                                     "      -P    use the physical directory structure without following\n"
                                     "            symbolic links\n\n"
                                     "    The default is to follow symbolic links, as if `-L' were specified.\n"
                                     "    `..' is processed by removing the immediately previous pathname component,\n"
                                     "    back to a slash or the beginning of DIR.\n\n"
                                     "    Exit Status:\n"
                                     "    Returns 0 if the directory is changed; non-zero otherwise.\n");
            last_exit_status = 0;
            return 1;
        }

        int opt_phys = 0;
        int arg_idx = 1;
        while (arg_idx < argc && argv[arg_idx][0] == '-' && argv[arg_idx][1] != '\0' && strcmp(argv[arg_idx], "--") != 0) {
            if (strcmp(argv[arg_idx], "-P") == 0) {
                opt_phys = 1;
                arg_idx++;
            } else if (strcmp(argv[arg_idx], "-L") == 0) {
                opt_phys = 0;
                arg_idx++;
            } else if (strcmp(argv[arg_idx], "-") == 0) {
                break;
            } else {
                write_str(STDERR_FILENO, "cd: invalid option: ");
                write_str(STDERR_FILENO, argv[arg_idx]);
                write_str(STDERR_FILENO, "\n");
                last_exit_status = 2;
                return 1;
            }
        }
        if (arg_idx < argc && strcmp(argv[arg_idx], "--") == 0) {
            arg_idx++;
        }

        if (argc - arg_idx > 1) {
            write_str(STDERR_FILENO, "cd: too many arguments\n");
            last_exit_status = 1;
            return 1;
        }

        char cur_dir[256];
        if (!getcwd(cur_dir, sizeof(cur_dir))) {
            strncpy(cur_dir, "/", sizeof(cur_dir));
        }

        char target_dir[256] = "";
        int print_new_dir = 0;

        if (arg_idx >= argc) {
            /* cd with no arguments -> $HOME */
            const char *home_val = get_shell_var("HOME");
            if (!home_val || !*home_val) home_val = shell_account.home;
            if (!home_val || !*home_val) home_val = "/";
            strncpy(target_dir, home_val, sizeof(target_dir) - 1);
        } else if (strcmp(argv[arg_idx], "-") == 0) {
            /* cd - -> $OLDPWD */
            const char *oldpwd = get_shell_var("OLDPWD");
            if (!oldpwd || !*oldpwd) {
                write_str(STDERR_FILENO, "cd: OLDPWD not set\n");
                last_exit_status = 1;
                return 1;
            }
            strncpy(target_dir, oldpwd, sizeof(target_dir) - 1);
            print_new_dir = 1;
        } else {
            const char *req_dir = argv[arg_idx];
            int found_cdpath = 0;

            /* Check CDPATH if path is not absolute or relative starting with . or / */
            if (req_dir[0] != '/' && req_dir[0] != '.') {
                const char *cdpath = get_shell_var("CDPATH");
                if (cdpath && *cdpath) {
                    char cp_copy[512];
                    strncpy(cp_copy, cdpath, sizeof(cp_copy) - 1);
                    cp_copy[sizeof(cp_copy) - 1] = '\0';
                    char *tok = strtok(cp_copy, ":");
                    while (tok) {
                        char candidate[256];
                        if (strcmp(tok, ".") == 0 || *tok == '\0') {
                            snprintf(candidate, sizeof(candidate), "%s", req_dir);
                        } else if (tok[0] == '~' && (tok[1] == '/' || tok[1] == '\0')) {
                            const char *h = shell_account.home[0] ? shell_account.home : "/";
                            snprintf(candidate, sizeof(candidate), "%s%s", h, tok + 1);
                            if (candidate[strlen(candidate) - 1] != '/') strcat(candidate, "/");
                            strcat(candidate, req_dir);
                        } else {
                            snprintf(candidate, sizeof(candidate), "%s/%s", tok, req_dir);
                        }
                        struct akaos_stat st;
                        if (stat(candidate, &st) == 0 && st.type == AKAOS_DT_DIRECTORY) {
                            strncpy(target_dir, candidate, sizeof(target_dir) - 1);
                            found_cdpath = 1;
                            print_new_dir = 1;
                            break;
                        }
                        tok = strtok(NULL, ":");
                    }
                }
            }

            if (!found_cdpath) {
                strncpy(target_dir, req_dir, sizeof(target_dir) - 1);
            }
        }

        if (chdir(target_dir) != 0) {
            write_str(STDERR_FILENO, "cd: ");
            write_str(STDERR_FILENO, target_dir);
            if (errno == ENOENT) {
                write_str(STDERR_FILENO, ": No such file or directory\n");
            } else if (errno == ENOTDIR) {
                write_str(STDERR_FILENO, ": Not a directory\n");
            } else {
                write_str(STDERR_FILENO, ": Cannot change directory\n");
            }
            last_exit_status = 1;
            return 1;
        }

        /* Update PWD and OLDPWD */
        char new_dir[256];
        if (getcwd(new_dir, sizeof(new_dir))) {
            set_shell_var("OLDPWD", cur_dir);
            set_shell_var("PWD", new_dir);
            update_dir_stack(new_dir);
            if (print_new_dir) {
                write_str(STDOUT_FILENO, new_dir);
                write_str(STDOUT_FILENO, "\n");
            }
        }
        (void)opt_phys;

        last_exit_status = 0;
        return 1;
    }

    if (strcmp(argv[0], "jobs") == 0) {
        int show_pids = 0;
        int pids_only = 0;
        if (argc > 1) {
            if (strcmp(argv[1], "-l") == 0) show_pids = 1;
            else if (strcmp(argv[1], "-p") == 0) pids_only = 1;
            else {
                write_str(STDERR_FILENO, "jobs: invalid option: ");
                write_str(STDERR_FILENO, argv[1]);
                write_str(STDERR_FILENO, "\n");
                last_exit_status = 1;
                return 1;
            }
        }
        int cur_job = -1, prev_job = -1;
        get_current_and_previous_jobs(&cur_job, &prev_job);

        for (int i = 0; i < MAX_SHELL_JOBS; ++i) {
            if (shell_jobs[i].state == 1) {
                if (pids_only) {
                    print_num(STDOUT_FILENO, shell_jobs[i].pid);
                    write_str(STDOUT_FILENO, "\n");
                } else {
                    write_str(STDOUT_FILENO, "[");
                    print_num(STDOUT_FILENO, shell_jobs[i].id);
                    write_str(STDOUT_FILENO, "]");
                    if (shell_jobs[i].id == cur_job) write_str(STDOUT_FILENO, "+ ");
                    else if (shell_jobs[i].id == prev_job) write_str(STDOUT_FILENO, "- ");
                    else write_str(STDOUT_FILENO, "  ");
                    if (show_pids) {
                        print_num(STDOUT_FILENO, shell_jobs[i].pid);
                        write_str(STDOUT_FILENO, " ");
                    }
                    write_str(STDOUT_FILENO, "Running    ");
                    write_str(STDOUT_FILENO, shell_jobs[i].cmd);
                    write_str(STDOUT_FILENO, " &\n");
                }
            } else if (shell_jobs[i].state == 2) {
                if (pids_only) {
                    print_num(STDOUT_FILENO, shell_jobs[i].pid);
                    write_str(STDOUT_FILENO, "\n");
                } else {
                    write_str(STDOUT_FILENO, "[");
                    print_num(STDOUT_FILENO, shell_jobs[i].id);
                    write_str(STDOUT_FILENO, "]");
                    if (shell_jobs[i].id == cur_job) write_str(STDOUT_FILENO, "+ ");
                    else if (shell_jobs[i].id == prev_job) write_str(STDOUT_FILENO, "- ");
                    else write_str(STDOUT_FILENO, "  ");
                    if (show_pids) {
                        print_num(STDOUT_FILENO, shell_jobs[i].pid);
                        write_str(STDOUT_FILENO, " ");
                    }
                    write_str(STDOUT_FILENO, "Stopped    ");
                    write_str(STDOUT_FILENO, shell_jobs[i].cmd);
                    write_str(STDOUT_FILENO, "\n");
                }
            }
        }
        last_exit_status = 0;
        return 1;
    }

    if (strcmp(argv[0], "fg") == 0) {
        struct shell_job *job = NULL;
        if (argc > 1) {
            job = find_job_by_spec(argv[1]);
        } else {
            job = find_current_job();
        }
        if (!job) {
            write_str(STDERR_FILENO, "fg: no such job\n");
            last_exit_status = 1;
            return 1;
        }
        write_str(STDOUT_FILENO, job->cmd);
        write_str(STDOUT_FILENO, "\n");
        if (tcsetpgrp(STDIN_FILENO, job->pgid) != 0) {
            write_str(STDERR_FILENO, "fg: cannot give terminal to job\n");
            last_exit_status = 1;
            return 1;
        }
        if (job->state == 2) {
            for (int index = 0; index < job->process_count; ++index) {
                (void)kill(job->processes[index], SIGCONT);
            }
            job->state = 1;
            job->seq = ++job_seq_counter;
        }
        int status = 0;
        int stopped = 0;
        for (int index = 0; index < job->process_count; ++index) {
            int process_status = 0;
            if (waitpid(job->processes[index], &process_status, 0) > 0) {
                status = process_status;
                if (WIFSTOPPED(process_status)) stopped = 1;
            }
        }
        if (isatty(STDIN_FILENO)) {
        if (isatty(STDIN_FILENO)) {
        (void)tcsetpgrp(STDIN_FILENO, getpgrp());
    }
    }
        if (stopped) {
            job->state = 2;
            job->seq = ++job_seq_counter;
            write_str(STDOUT_FILENO, "\n[");
            print_num(STDOUT_FILENO, job->id);
            write_str(STDOUT_FILENO, "]+ Stopped    ");
            write_str(STDOUT_FILENO, job->cmd);
            write_str(STDOUT_FILENO, "\n");
            last_exit_status = 148;
        } else {
            job->state = 0;
            last_exit_status = wait_status_exit_code(status);
        }
        return 1;
    }

    if (strcmp(argv[0], "bg") == 0) {
        if (argc > 1 && strcmp(argv[1], "--help") == 0) {
            write_str(STDOUT_FILENO, "bg: bg [job_id...]\n");
            write_str(STDOUT_FILENO, "    Send a job to background\n\n");
            write_str(STDOUT_FILENO, "    Syntax\n");
            write_str(STDOUT_FILENO, "          bg [job_id...]\n\n");
            write_str(STDOUT_FILENO, "    Send the specified jobs to the background. A background job is executed\n");
            write_str(STDOUT_FILENO, "    simultaneously with fish, and does not have access to the keyboard. If no\n");
            write_str(STDOUT_FILENO, "    job is specified, the last job to be used is put in the background.\n\n");
            write_str(STDOUT_FILENO, "    bg takes a \"job ID\" available from jobs, not a PID.\n");
            write_str(STDOUT_FILENO, "    If jobspec is not present, the shell's notion of the current job is used.\n");
            write_str(STDOUT_FILENO, "    To kill a specific background job use, kill %jobspec.\n\n");
            write_str(STDOUT_FILENO, "    bg is a BASH shell builtin and a ZSH shell builtin.\n");
            last_exit_status = 0;
            return 1;
        }

        int start_arg = 1;
        int job_count = argc - 1;
        int had_error = 0;

        if (job_count == 0) {
            struct shell_job *job = find_current_job();
            if (!job) {
                write_str(STDERR_FILENO, "bg: no current job\n");
                last_exit_status = 1;
                return 1;
            }
            for (int index = 0; index < job->process_count; ++index) {
                (void)kill(job->processes[index], SIGCONT);
            }
            job->state = 1;
            job->seq = ++job_seq_counter;
            write_str(STDOUT_FILENO, "[");
            print_num(STDOUT_FILENO, job->id);
            write_str(STDOUT_FILENO, "] ");
            write_str(STDOUT_FILENO, job->cmd);
            write_str(STDOUT_FILENO, " &\n");
            last_exit_status = 0;
            return 1;
        }

        for (int a = start_arg; a < argc; ++a) {
            struct shell_job *job = find_job_by_spec(argv[a]);
            if (!job) {
                write_str(STDERR_FILENO, "bg: ");
                write_str(STDERR_FILENO, argv[a]);
                write_str(STDERR_FILENO, ": no such job\n");
                had_error = 1;
                continue;
            }
            for (int index = 0; index < job->process_count; ++index) {
                (void)kill(job->processes[index], SIGCONT);
            }
            job->state = 1;
            job->seq = ++job_seq_counter;
            write_str(STDOUT_FILENO, "[");
            print_num(STDOUT_FILENO, job->id);
            write_str(STDOUT_FILENO, "] ");
            write_str(STDOUT_FILENO, job->cmd);
            write_str(STDOUT_FILENO, " &\n");
        }
        last_exit_status = had_error ? 1 : 0;
        return 1;
    }

    if (strcmp(argv[0], "kill") == 0) {
        if (argc < 2) {
            write_str(STDERR_FILENO, "kill: usage: kill [-s sigspec | -n signum | -sigspec] pid | %jobspec ...\n");
            last_exit_status = 1;
            return 1;
        }
        if (strcmp(argv[1], "--help") == 0 || strcmp(argv[1], "-h") == 0) {
            write_str(STDOUT_FILENO, "Usage: kill [-s signal | -signal] PID | %job_id...\n");
            write_str(STDOUT_FILENO, "Send signals to processes or shell jobs.\n");
            last_exit_status = 0;
            return 1;
        }
        int target_sig = SIGTERM;
        int arg_idx = 1;
        if (argv[1][0] == '-') {
            if (strcmp(argv[1], "-s") == 0 || strcmp(argv[1], "-n") == 0) {
                if (argc < 4) {
                    write_str(STDERR_FILENO, "kill: option requires an argument\n");
                    last_exit_status = 1;
                    return 1;
                }
                const char *sname = argv[2];
                if (strncmp(sname, "SIG", 3) == 0) sname += 3;
                if (strcmp(sname, "HUP") == 0 || strcmp(sname, "1") == 0) target_sig = SIGHUP;
                else if (strcmp(sname, "INT") == 0 || strcmp(sname, "2") == 0) target_sig = SIGINT;
                else if (strcmp(sname, "QUIT") == 0 || strcmp(sname, "3") == 0) target_sig = SIGQUIT;
                else if (strcmp(sname, "KILL") == 0 || strcmp(sname, "9") == 0) target_sig = SIGKILL;
                else if (strcmp(sname, "TERM") == 0 || strcmp(sname, "15") == 0) target_sig = SIGTERM;
                else if (strcmp(sname, "CONT") == 0 || strcmp(sname, "18") == 0) target_sig = SIGCONT;
                else if (strcmp(sname, "STOP") == 0 || strcmp(sname, "19") == 0) target_sig = SIGSTOP;
                else if (strcmp(sname, "TSTP") == 0 || strcmp(sname, "20") == 0) target_sig = SIGTSTP;
                else target_sig = atoi(sname);
                arg_idx = 3;
            } else {
                const char *sname = argv[1] + 1;
                if (strncmp(sname, "SIG", 3) == 0) sname += 3;
                if (strcmp(sname, "HUP") == 0 || strcmp(sname, "1") == 0) target_sig = SIGHUP;
                else if (strcmp(sname, "INT") == 0 || strcmp(sname, "2") == 0) target_sig = SIGINT;
                else if (strcmp(sname, "QUIT") == 0 || strcmp(sname, "3") == 0) target_sig = SIGQUIT;
                else if (strcmp(sname, "KILL") == 0 || strcmp(sname, "9") == 0) target_sig = SIGKILL;
                else if (strcmp(sname, "TERM") == 0 || strcmp(sname, "15") == 0) target_sig = SIGTERM;
                else if (strcmp(sname, "CONT") == 0 || strcmp(sname, "18") == 0) target_sig = SIGCONT;
                else if (strcmp(sname, "STOP") == 0 || strcmp(sname, "19") == 0) target_sig = SIGSTOP;
                else if (strcmp(sname, "TSTP") == 0 || strcmp(sname, "20") == 0) target_sig = SIGTSTP;
                else target_sig = atoi(sname);
                arg_idx = 2;
            }
        }
        if (arg_idx >= argc) {
            write_str(STDERR_FILENO, "kill: no process or job specified\n");
            last_exit_status = 1;
            return 1;
        }
        int had_err = 0;
        for (int i = arg_idx; i < argc; ++i) {
            const char *target = argv[i];
            if (target[0] == '%') {
                struct shell_job *j = find_job_by_spec(target);
                if (!j) {
                    write_str(STDERR_FILENO, "kill: ");
                    write_str(STDERR_FILENO, target);
                    write_str(STDERR_FILENO, ": no such job\n");
                    had_err = 1;
                    continue;
                }
                for (int p = 0; p < j->process_count; ++p) {
                    if (kill(j->processes[p], target_sig) != 0) {
                        had_err = 1;
                    }
                }
            } else {
                int pid_val = atoi(target);
                if (pid_val <= 0) {
                    write_str(STDERR_FILENO, "kill: invalid process ID\n");
                    had_err = 1;
                    continue;
                }
                if (kill(pid_val, target_sig) != 0) {
                    had_err = 1;
                }
            }
        }
        last_exit_status = had_err ? 1 : 0;
        return 1;
    }

    if (strcmp(argv[0], "wait") == 0) {
        if (argc > 1) {
            for (int i = 1; i < argc; ++i) {
                pid_t target_pid = (pid_t)atoi(argv[i]);
                int st = 0;
                if (target_pid > 0) {
                    waitpid(target_pid, &st, 0);
                }
            }
        } else {
            for (int i = 0; i < MAX_SHELL_JOBS; ++i) {
                if (shell_jobs[i].state != 0 && shell_jobs[i].pid > 0) {
                    int st = 0;
                    waitpid(shell_jobs[i].pid, &st, 0);
                    shell_jobs[i].state = 0;
                    shell_jobs[i].pid = 0;
                }
            }
        }
        last_exit_status = 0;
        return 1;
    }

    if (strcmp(argv[0], "alias") == 0) {
        if (argc == 1 || (argc == 2 && strcmp(argv[1], "-p") == 0)) {
            for (int i = 0; i < num_shell_aliases; ++i) {
                write_str(STDOUT_FILENO, "alias ");
                write_str(STDOUT_FILENO, shell_aliases[i].name);
                write_str(STDOUT_FILENO, "='");
                write_str(STDOUT_FILENO, shell_aliases[i].val);
                write_str(STDOUT_FILENO, "'\n");
            }
            last_exit_status = 0;
            return 1;
        }

        int had_err = 0;
        int start_i = 1;
        if (strcmp(argv[1], "-p") == 0) start_i = 2;

        for (int i = start_i; i < argc; ++i) {
            char *arg = argv[i];
            char *eq = strchr(arg, '=');
            if (!eq) {
                const char *val = get_shell_alias(arg);
                if (val) {
                    write_str(STDOUT_FILENO, "alias ");
                    write_str(STDOUT_FILENO, arg);
                    write_str(STDOUT_FILENO, "='");
                    write_str(STDOUT_FILENO, val);
                    write_str(STDOUT_FILENO, "'\n");
                } else {
                    write_str(STDERR_FILENO, "alias: ");
                    write_str(STDERR_FILENO, arg);
                    write_str(STDERR_FILENO, ": not found\n");
                    had_err = 1;
                }
            } else {
                *eq = '\0';
                char *name = arg;
                char *val = eq + 1;
                size_t vlen = strlen(val);
                if ((val[0] == '\'' && vlen >= 2 && val[vlen - 1] == '\'') ||
                    (val[0] == '"' && vlen >= 2 && val[vlen - 1] == '"')) {
                    val[vlen - 1] = '\0';
                    val++;
                }
                if (!set_shell_alias(name, val)) {
                    write_str(STDERR_FILENO, "alias: invalid alias name '");
                    write_str(STDERR_FILENO, name);
                    write_str(STDERR_FILENO, "'\n");
                    had_err = 1;
                }
            }
        }
        last_exit_status = had_err ? 1 : 0;
        return 1;
    }

    if (strcmp(argv[0], "unalias") == 0) {
        if (argc < 2) {
            write_str(STDERR_FILENO, "unalias: usage: unalias [-a] name [name ...]\n");
            last_exit_status = 1;
            return 1;
        }
        if (strcmp(argv[1], "-a") == 0) {
            unalias_all();
            last_exit_status = 0;
            return 1;
        }
        int had_err = 0;
        for (int i = 1; i < argc; ++i) {
            if (!unalias_single(argv[i])) {
                write_str(STDERR_FILENO, "unalias: ");
                write_str(STDERR_FILENO, argv[i]);
                write_str(STDERR_FILENO, ": not found\n");
                had_err = 1;
            }
        }
        last_exit_status = had_err ? 1 : 0;
        return 1;
    }

    if (strcmp(argv[0], "bind") == 0) {
        int pid = fork();
        if (pid == 0) {
            execv("/bin/bind", argv);
            _exit(127);
        }
        int status = 0;
        waitpid(pid, &status, 0);
        last_exit_status = wait_status_exit_code(status);
        return 1;
    }

    
    if (strcmp(argv[0], "continue") == 0) {
        int count = 1;
        if (argc > 1) {
            count = atoi(argv[1]);
            if (count < 1) {
                write_str(STDERR_FILENO, "akash: continue: ");
                write_str(STDERR_FILENO, argv[1]);
                write_str(STDERR_FILENO, ": loop count must be greater than or equal to 1\n");
                last_exit_status = 1;
                return 1;
            }
        }
        loop_continue_count = count;
        last_exit_status = 0;
        return 1;
    }
if (strcmp(argv[0], "break") == 0) {
        int count = 1;
        if (argc > 1) {
            count = atoi(argv[1]);
            if (count < 1) {
                write_str(STDERR_FILENO, "akash: break: ");
                write_str(STDERR_FILENO, argv[1]);
                write_str(STDERR_FILENO, ": loop count must be greater than or equal to 1\n");
                last_exit_status = 1;
                return 1;
            }
        }
        loop_break_count = count;
        last_exit_status = 0;
        return 1;
    }

    if (strcmp(argv[0], "builtin") == 0) {
        if (argc < 2) {
            last_exit_status = 0;
            return 1;
        }
        if (strcmp(argv[1], "builtin") == 0) {
            /* builtin builtin [args] */
            return execute_builtin(argc - 1, argv + 1);
        }
        int b_res = execute_builtin(argc - 1, argv + 1);
        if (b_res >= 0) {
            return 1;
        }
        write_str(STDERR_FILENO, "akash: builtin: ");
        write_str(STDERR_FILENO, argv[1]);
        write_str(STDERR_FILENO, ": not a shell builtin\n");
        last_exit_status = 1;
        return 1;
    }

    if (strcmp(argv[0], "source") == 0 || strcmp(argv[0], ".") == 0) {
        if (argc < 2) {
            write_str(STDERR_FILENO, argv[0]);
            write_str(STDERR_FILENO, ": filename argument required\n");
            last_exit_status = 2;
            return 1;
        }
        const char *filename = argv[1];
        int fd = open(filename, O_RDONLY);
        if (fd < 0) {
            write_str(STDERR_FILENO, argv[0]);
            write_str(STDERR_FILENO, ": ");
            write_str(STDERR_FILENO, filename);
            write_str(STDERR_FILENO, ": file not found\n");
            last_exit_status = 1;
            return 1;
        }
        struct akaos_stat st;
        size_t sz = 8192;
        if (stat(filename, &st) == 0 && st.size > 0) {
            sz = (size_t)st.size + 1;
        }
        char *sbuf = (char *)malloc(sz);
        if (!sbuf) {
            close(fd);
            last_exit_status = 1;
            return 1;
        }
        ssize_t sn = read(fd, sbuf, sz - 1);
        close(fd);
        if (sn >= 0) sbuf[sn] = '\0'; else sbuf[0] = '\0';

        char saved_file[128];
        int saved_line = current_exec_line;
        strncpy(saved_file, current_exec_file, sizeof(saved_file) - 1);
        strncpy(current_exec_file, filename, sizeof(current_exec_file) - 1);

        if (call_depth < MAX_CALL_FRAMES) {
            strncpy(call_stack[call_depth].sub_name, "NULL", sizeof(call_stack[call_depth].sub_name) - 1);
            strncpy(call_stack[call_depth].source_file, saved_file, sizeof(call_stack[call_depth].source_file) - 1);
            call_stack[call_depth].line_num = saved_line;
            call_depth++;
        }

        execute_buffer(sbuf);
        free(sbuf);

        if (call_depth > 0) call_depth--;
        strncpy(current_exec_file, saved_file, sizeof(current_exec_file) - 1);
        current_exec_line = saved_line;
        return 1;
    }

    if (strcmp(argv[0], "getopts") == 0) {
        static int optchar_pos = 0;
        if (argc < 3 || argv[2][0] == '\0') {
            last_exit_status = 2;
            return 1;
        }
        const char *optstring = argv[1];
        const char *varname = argv[2];
        int silent = (optstring[0] == ':');
        if (silent) ++optstring;

        const char *optind_str = get_shell_var("OPTIND");
        int optind_val = (optind_str && optind_str[0]) ? atoi(optind_str) : 1;
        if (optind_val <= 1) {
            if (optind_val < 1) optind_val = 1;
            if (!optind_str || !optind_str[0] || optind_val == 1) {
                if (optchar_pos == 0) optchar_pos = 0;
            }
        }
        if (optind_str && atoi(optind_str) == 1 && optchar_pos > 1) {
            /* OPTIND=1 resets mid-word scanning if no options consumed yet */
        }

        const char *arg_ptrs[64];
        int n_args = 0;
        if (argc > 3) {
            for (int k = 3; k < argc && n_args < 64; ++k) arg_ptrs[n_args++] = argv[k];
        } else {
            for (int k = 0; k < script_argc && n_args < 64; ++k) arg_ptrs[n_args++] = script_args[k];
        }

        int arg_idx = optind_val - 1;
        if (arg_idx < 0) arg_idx = 0;
        if (arg_idx >= n_args || !arg_ptrs[arg_idx] ||
            strcmp(arg_ptrs[arg_idx], "--") == 0 ||
            arg_ptrs[arg_idx][0] != '-' || arg_ptrs[arg_idx][1] == '\0') {
            if (arg_idx < n_args && arg_ptrs[arg_idx] && strcmp(arg_ptrs[arg_idx], "--") == 0) {
                char next_buf[16];
                snprintf(next_buf, sizeof(next_buf), "%d", optind_val + 1);
                set_shell_var("OPTIND", next_buf);
            }
            optchar_pos = 0;
            set_shell_var(varname, "?");
            set_shell_var("OPTARG", "");
            last_exit_status = 1;
            return 1;
        }

        int pos = optchar_pos > 0 ? optchar_pos : 1;
        const char *cur = arg_ptrs[arg_idx];
        char c = cur[pos];
        if (c == '\0') {
            optchar_pos = 0;
            char next_buf[16];
            snprintf(next_buf, sizeof(next_buf), "%d", optind_val + 1);
            set_shell_var("OPTIND", next_buf);
            set_shell_var(varname, "?");
            set_shell_var("OPTARG", "");
            last_exit_status = 1;
            return 1;
        }

        const char *spec = NULL;
        for (const char *p = optstring; *p; ++p) {
            if (*p != ':' && *p == c) { spec = p; break; }
        }
        char ch_str[2] = {c, '\0'};
        if (!spec) {
            if (cur[pos + 1] != '\0') {
                optchar_pos = pos + 1;
            } else {
                optchar_pos = 0;
                char next_buf[16];
                snprintf(next_buf, sizeof(next_buf), "%d", optind_val + 1);
                set_shell_var("OPTIND", next_buf);
            }
            set_shell_var(varname, "?");
            set_shell_var("OPTARG", silent ? ch_str : "");
            last_exit_status = 0;
            return 1;
        }

        if (spec[1] == ':') {
            optchar_pos = 0;
            if (cur[pos + 1] != '\0') {
                set_shell_var(varname, ch_str);
                set_shell_var("OPTARG", &cur[pos + 1]);
                char next_buf[16];
                snprintf(next_buf, sizeof(next_buf), "%d", optind_val + 1);
                set_shell_var("OPTIND", next_buf);
            } else if (arg_idx + 1 < n_args) {
                set_shell_var(varname, ch_str);
                set_shell_var("OPTARG", arg_ptrs[arg_idx + 1]);
                char next_buf[16];
                snprintf(next_buf, sizeof(next_buf), "%d", optind_val + 2);
                set_shell_var("OPTIND", next_buf);
            } else {
                char next_buf[16];
                snprintf(next_buf, sizeof(next_buf), "%d", optind_val + 1);
                set_shell_var("OPTIND", next_buf);
                if (silent) {
                    set_shell_var(varname, ":");
                    set_shell_var("OPTARG", ch_str);
                } else {
                    set_shell_var(varname, "?");
                    set_shell_var("OPTARG", "");
                }
            }
        } else {
            set_shell_var(varname, ch_str);
            set_shell_var("OPTARG", "");
            if (cur[pos + 1] != '\0') {
                optchar_pos = pos + 1;
            } else {
                optchar_pos = 0;
                char next_buf[16];
                snprintf(next_buf, sizeof(next_buf), "%d", optind_val + 1);
                set_shell_var("OPTIND", next_buf);
            }
        }
        last_exit_status = 0;
        return 1;
    }

    if (strcmp(argv[0], "caller") == 0) {
        if (call_depth <= 0) {
            last_exit_status = 1;
            return 1;
        }
        int frame = -1;
        if (argc > 1) {
            frame = atoi(argv[1]);
            if (frame < 0 || frame >= call_depth) {
                last_exit_status = 1;
                return 1;
            }
        }
        if (frame < 0) {
            /* Without expr: line number and source filename of current subroutine call */
            struct call_frame *top = &call_stack[call_depth - 1];
            print_num(STDOUT_FILENO, top->line_num > 0 ? top->line_num : 1);
            write_str(STDOUT_FILENO, " ");
            write_str(STDOUT_FILENO, top->source_file[0] ? top->source_file : "NULL");
            write_str(STDOUT_FILENO, "\n");
        } else {
            /* With expr: line number, subroutine name, and source file */
            int idx = (call_depth - 1) - frame;
            struct call_frame *f = &call_stack[idx];
            print_num(STDOUT_FILENO, f->line_num > 0 ? f->line_num : 1);
            write_str(STDOUT_FILENO, " ");
            write_str(STDOUT_FILENO, f->sub_name[0] ? f->sub_name : "NULL");
            write_str(STDOUT_FILENO, " ");
            write_str(STDOUT_FILENO, f->source_file[0] ? f->source_file : "NULL");
            write_str(STDOUT_FILENO, "\n");
        }
        last_exit_status = 0;
        return 1;
    }

    return -1; /* Not a builtin */
}

static int execute_single_stage(struct command_stage *stage) {
    if (stage->argc == 0) return 0;

    int background = stage->background;

    int bypass_func = 0;
    if (stage->argc > 1 && strcmp(stage->argv[0], "command") == 0) {
        for (int i = 0; i < stage->argc - 1; i++) {
            stage->argv[i] = stage->argv[i+1];
        }
        stage->argv[--stage->argc] = NULL;
        bypass_func = 1;
    }

    int saved_in = dup(STDIN_FILENO);
    int saved_out = dup(STDOUT_FILENO);

    if (stage->input_file) {
        int in_fd = open(stage->input_file, O_RDONLY);
        if (in_fd < 0) {
            write_str(STDERR_FILENO, "akash: cannot open '");
            write_str(STDERR_FILENO, stage->input_file);
            write_str(STDERR_FILENO, "' for reading\n");
            last_exit_status = 1;
            close(saved_in);
            close(saved_out);
            return 1;
        }
        dup2(in_fd, STDIN_FILENO);
        close(in_fd);
    }

    if (stage->output_file) {
        int flags = O_WRONLY | O_CREAT | (stage->append_output ? O_APPEND : O_TRUNC);
        int out_fd = open(stage->output_file, flags, 0666);
        if (out_fd < 0) {
            write_str(STDERR_FILENO, "akash: cannot open '");
            write_str(STDERR_FILENO, stage->output_file);
            write_str(STDERR_FILENO, "' for writing\n");
            last_exit_status = 1;
            dup2(saved_in, STDIN_FILENO);
            close(saved_in);
            close(saved_out);
            return 1;
        }
        dup2(out_fd, STDOUT_FILENO);
        close(out_fd);
    }

    int b_res = execute_builtin(stage->argc, stage->argv);
    if (b_res >= 0) {
        dup2(saved_in, STDIN_FILENO);
        close(saved_in);
        dup2(saved_out, STDOUT_FILENO);
        close(saved_out);
        return 1;
    }

    
    struct shell_func *func = bypass_func ? NULL : find_shell_func(stage->argv[0]);

    if (func) {
        if (call_depth < MAX_CALL_FRAMES) {
            strncpy(call_stack[call_depth].sub_name, stage->argv[0], sizeof(call_stack[call_depth].sub_name) - 1);
            strncpy(call_stack[call_depth].source_file, current_exec_file, sizeof(call_stack[call_depth].source_file) - 1);
            call_stack[call_depth].line_num = current_exec_line;
            call_depth++;
        }
        int saved_sub_line = current_exec_line;

        /* Save and set positional parameters */
        char saved_args[10][128];
        int saved_argc = script_argc;
        for (int k = 0; k < 10 && k < script_argc; ++k) {
            strncpy(saved_args[k], script_args[k], sizeof(saved_args[k]) - 1);
        }
        script_argc = (stage->argc > 1) ? stage->argc - 1 : 0;
        if (script_argc > 10) script_argc = 10;
        for (int k = 0; k < script_argc; ++k) {
            strncpy(script_args[k], stage->argv[k + 1], sizeof(script_args[k]) - 1);
        }

        execute_buffer(func->body);

        /* Restore positional parameters */
        script_argc = saved_argc;
        for (int k = 0; k < 10 && k < saved_argc; ++k) {
            strncpy(script_args[k], saved_args[k], sizeof(script_args[k]) - 1);
        }
        if (call_depth > 0) call_depth--;
        current_exec_line = saved_sub_line;

        dup2(saved_in, STDIN_FILENO);
        close(saved_in);
        dup2(saved_out, STDOUT_FILENO);
        close(saved_out);
        return 1;
    }

    int pid = fork();
    if (pid == 0) {
        if (opt_interactive_shell > 0 && isatty(STDIN_FILENO)) { (void)setpgid(0, 0); if (!background) (void)tcsetpgrp(STDIN_FILENO, getpid()); }



        shell_execvp(stage->argv[0], stage->argv);
        int exec_error = errno;
        write_str(STDERR_FILENO, stage->argv[0]);
        if (exec_error == ENOENT) {
            write_str(STDERR_FILENO, ": command not found\n");
            _exit(127);
        }
        write_str(STDERR_FILENO, ": ");
        write_str(STDERR_FILENO, strerror(exec_error));
        write_str(STDERR_FILENO, "\n");
        _exit(126);
    }
    if (pid < 0) {
        if (errno == ENOENT) {
            write_str(STDERR_FILENO, stage->argv[0]);
            write_str(STDERR_FILENO, ": command not found\n");
            last_exit_status = 127;
        } else {
            write_str(STDERR_FILENO, stage->argv[0]);
            write_str(STDERR_FILENO, ": execution failed\n");
            last_exit_status = 1;
        }
    } else if (background) {
        if (opt_interactive_shell > 0 && isatty(STDIN_FILENO)) (void)setpgid(pid, pid);
        int j = add_shell_job(pid, 1, stage->argv[0]);
        write_str(STDOUT_FILENO, "[");
        print_num(STDOUT_FILENO, j);
        write_str(STDOUT_FILENO, "] ");
        print_num(STDOUT_FILENO, pid);
        write_str(STDOUT_FILENO, "\n");
        last_exit_status = 0;
    } else {
        if (opt_interactive_shell > 0 && isatty(STDIN_FILENO)) { (void)setpgid(pid, pid); (void)tcsetpgrp(STDIN_FILENO, pid); }

        int status = 0;
        waitpid(pid, &status, 0);
        if (opt_interactive_shell > 0 && isatty(STDIN_FILENO)) (void)tcsetpgrp(STDIN_FILENO, getpgrp());
        if (WIFSTOPPED(status)) {
            int j = add_shell_job(pid, 2, stage->argv[0]);
            write_str(STDOUT_FILENO, "\n[");
            print_num(STDOUT_FILENO, j);
            write_str(STDOUT_FILENO, "]+ Stopped    ");
            write_str(STDOUT_FILENO, stage->argv[0]);
            write_str(STDOUT_FILENO, "\n");
            last_exit_status = 148;
        } else {
            last_exit_status = wait_status_exit_code(status);
        }
    }

    dup2(saved_in, STDIN_FILENO);
    close(saved_in);
    dup2(saved_out, STDOUT_FILENO);
    close(saved_out);
    return 1;
}

static int execute_pipeline(struct command_stage stages[], int num_stages) {
    if (num_stages == 1) {
        return execute_single_stage(&stages[0]);
    }

    int background = stages[num_stages - 1].background;

    int pipes[MAX_STAGES - 1][2];
    for (int i = 0; i < num_stages - 1; ++i) {
        if (pipe(pipes[i]) != 0) {
            write_str(STDERR_FILENO, "akash: pipe creation failed\n");
            for (int j = 0; j < i; ++j) {
                close(pipes[j][0]);
                close(pipes[j][1]);
            }
            last_exit_status = 1;
            return 1;
        }
    }

    int saved_in = dup(STDIN_FILENO);
    int saved_out = dup(STDOUT_FILENO);
    int pids[MAX_STAGES];
    int pipeline_pgid = 0;

    for (int i = 0; i < num_stages; ++i) {
        if (stages[i].argc == 0) {
            write_str(STDERR_FILENO, "akash: syntax error in pipeline\n");
            last_exit_status = 2;
            pids[i] = -1;
            continue;
        }

        if (i == 0) {
            if (stages[0].input_file) {
                int in_fd = open(stages[0].input_file, O_RDONLY);
                if (in_fd >= 0) {
                    dup2(in_fd, STDIN_FILENO);
                    close(in_fd);
                } else {
                    write_str(STDERR_FILENO, "akash: cannot open input file\n");
                }
            }
        } else {
            dup2(pipes[i - 1][0], STDIN_FILENO);
        }

        if (i == num_stages - 1) {
            if (stages[num_stages - 1].output_file) {
                int flags = O_WRONLY | O_CREAT | (stages[num_stages - 1].append_output ? O_APPEND : O_TRUNC);
                int out_fd = open(stages[num_stages - 1].output_file, flags, 0666);
                if (out_fd >= 0) {
                    dup2(out_fd, STDOUT_FILENO);
                    close(out_fd);
                } else {
                    write_str(STDERR_FILENO, "akash: cannot open output file\n");
                }
            } else {
                dup2(saved_out, STDOUT_FILENO);
            }
        } else {
            dup2(pipes[i][1], STDOUT_FILENO);
        }

        pids[i] = fork();
        if (pids[i] == 0) {
            for (int k = 0; k < num_stages - 1; ++k) {
                close(pipes[k][0]);
                close(pipes[k][1]);
            }
            close(saved_in);
            close(saved_out);
            if (opt_interactive_shell > 0) (void)setpgid(0, pipeline_pgid);
            shell_execvp(stages[i].argv[0], stages[i].argv);
            int exec_error = errno;
            write_str(STDERR_FILENO, stages[i].argv[0]);
            if (exec_error == ENOENT) {
                write_str(STDERR_FILENO, ": command not found\n");
                _exit(127);
            }
            write_str(STDERR_FILENO, ": ");
            write_str(STDERR_FILENO, strerror(exec_error));
            write_str(STDERR_FILENO, "\n");
            _exit(126);
        }
        if (pids[i] < 0) {
            write_str(STDERR_FILENO, stages[i].argv[0]);
            write_str(STDERR_FILENO, ": command not found\n");
        }
        if (pids[i] > 0) {
            if (pipeline_pgid == 0) pipeline_pgid = pids[i];
            if (opt_interactive_shell > 0) (void)setpgid(pids[i], pipeline_pgid);
        }

        dup2(saved_in, STDIN_FILENO);
        dup2(saved_out, STDOUT_FILENO);

        if (i > 0) {
            close(pipes[i - 1][0]);
        }
        if (i < num_stages - 1) {
            close(pipes[i][1]);
        }
    }

    close(saved_in);
    close(saved_out);

    if (background && pipeline_pgid > 0) {
        int job = add_pipeline_job(pids, num_stages, pipeline_pgid, 1,
                                   stages[0].argv[0]);
        write_str(STDOUT_FILENO, "[");
        print_num(STDOUT_FILENO, job);
        write_str(STDOUT_FILENO, "] ");
        print_num(STDOUT_FILENO, pipeline_pgid);
        write_str(STDOUT_FILENO, "\n");
        last_exit_status = 0;
        return 1;
    }

    if (opt_interactive_shell > 0 && pipeline_pgid > 0 && isatty(STDIN_FILENO)) {
        (void)tcsetpgrp(STDIN_FILENO, pipeline_pgid);
    }

    int pipeline_stopped = 0;
    for (int i = 0; i < num_stages; ++i) {
        if (pids[i] > 0) {
            int st = 0;
            write_str(STDERR_FILENO, "[DEBUG-AKASH] waiting for pid\n");
            waitpid(pids[i], &st, 0);
            write_str(STDERR_FILENO, "[DEBUG-AKASH] waitpid finished\n");
            if (WIFSTOPPED(st)) pipeline_stopped = 1;
            if (i == num_stages - 1) {
                last_exit_status = wait_status_exit_code(st);
            }
        } else if (i == num_stages - 1) {
            last_exit_status = 127;
        }
    }

    if (opt_interactive_shell > 0 && isatty(STDIN_FILENO)) (void)tcsetpgrp(STDIN_FILENO, getpgrp());

    if (pipeline_stopped) {
        int job = add_pipeline_job(pids, num_stages, pipeline_pgid, 2,
                                   stages[0].argv[0]);
        write_str(STDOUT_FILENO, "\n[");
        print_num(STDOUT_FILENO, job);
        write_str(STDOUT_FILENO, "]+ Stopped    ");
        write_str(STDOUT_FILENO, stages[0].argv[0]);
        write_str(STDOUT_FILENO, "\n");
        last_exit_status = 148;
    }

    return 1;
}

static int execute_pipeline_string(char *line) {
    static struct command_stage stages[MAX_STAGES];
    int num_stages = 0;

    char *cursor = line;
    while (*cursor && num_stages < MAX_STAGES) {
        char *stage_start = cursor;
        int quote = 0;
        while (*cursor) {
            if ((*cursor == '\'' || *cursor == '"') && (!quote || quote == *cursor))
                quote = quote ? 0 : *cursor;
            else if (!quote && *cursor == '|') break;
            ++cursor;
        }
        if (*cursor == '|') {
            *cursor = '\0';
            ++cursor;
        }
        stages[num_stages].glob_storage = shell_glob_storage[num_stages];
        parse_stage(stage_start, &stages[num_stages]);
        if (stages[num_stages].argc > 0) {
            expand_stage_globs(&stages[num_stages]);
            ++num_stages;
        }
    }

    if (num_stages == 0) return 0;
    return execute_pipeline(stages, num_stages);
}

static char *trim_str(char *str) {
    while (*str == ' ' || *str == '\t' || *str == '\r' || *str == '\n') str++;
    if (*str == '\0') return str;
    char *end = str + strlen(str) - 1;
    while (end > str && (*end == ' ' || *end == '\t' || *end == '\r' || *end == '\n')) {
        *end = '\0';
        end--;
    }
    return str;
}

static int execute_command_line(const char *cmd_line) {
    if (!cmd_line || !*cmd_line) return 0;

    char dealiased[2048];
    expand_aliases(cmd_line, dealiased, sizeof(dealiased));

    int should_run = 1;
    char sub_cmd[512];
    int sub_len = 0;
    int in_quote = 0;

    const char *p = dealiased;
    while (*p) {
        if ((*p == '\'' || *p == '"') && (!in_quote || in_quote == *p)) {
            in_quote = in_quote ? 0 : *p;
            if (sub_len < (int)sizeof(sub_cmd) - 1) sub_cmd[sub_len++] = *p;
            p++;
            continue;
        }

        if (!in_quote) {
            int is_and = (p[0] == '&' && p[1] == '&');
            int is_or  = (p[0] == '|' && p[1] == '|');
            int is_semi = (p[0] == ';');
            int is_bg   = (p[0] == '&' && p[1] != '&');

            if (is_and || is_or || is_semi || is_bg) {
                if (is_bg && sub_len < (int)sizeof(sub_cmd) - 3) {
                    sub_cmd[sub_len++] = ' ';
                    sub_cmd[sub_len++] = '&';
                }
                sub_cmd[sub_len] = '\0';
                char *trimmed = trim_str(sub_cmd);
                if (*trimmed && should_run) {
                    execute_pipeline_string(trimmed);
                }

                if (is_and) {
                    should_run = (last_exit_status == 0);
                    p += 2;
                } else if (is_or) {
                    should_run = (last_exit_status != 0);
                    p += 2;
                } else if (is_semi) {
                    should_run = 1;
                    p += 1;
                } else if (is_bg) {
                    should_run = 1;
                    p += 1;
                }
                sub_len = 0;
                continue;
            }
        }

        if (sub_len < (int)sizeof(sub_cmd) - 1) {
            sub_cmd[sub_len++] = *p;
        }
        p++;
    }

    if (sub_len > 0) {
        sub_cmd[sub_len] = '\0';
        char *trimmed = trim_str(sub_cmd);
        if (*trimmed && should_run) {
            execute_pipeline_string(trimmed);
        }
    }
    return 1;
}

/* Statement tokenizer for control flow */
struct statement_list {
    char **items;
    int count;
    int capacity;
};

static char *shell_strdup(const char *str) {
    if (!str) return NULL;
    size_t len = strlen(str);
    char *copy = (char *)malloc(len + 1);
    if (!copy) return NULL;
    memcpy(copy, str, len + 1);
    return copy;
}

static void add_statement(struct statement_list *list, const char *str) {
    if (!str || !*str) return;
    if (list->count >= list->capacity) {
        int new_cap = list->capacity == 0 ? 32 : list->capacity * 2;
        char **new_items = (char **)malloc((size_t)new_cap * sizeof(char *));
        if (list->items) {
            memcpy(new_items, list->items, (size_t)list->count * sizeof(char *));
            free(list->items);
        }
        list->items = new_items;
        list->capacity = new_cap;
    }
    list->items[list->count++] = shell_strdup(str);
}

static void free_statements(struct statement_list *list) {
    if (!list) return;
    for (int i = 0; i < list->count; ++i) {
        if (list->items[i]) free(list->items[i]);
    }
    if (list->items) free(list->items);
    list->items = NULL;
    list->count = 0;
    list->capacity = 0;
}

static void push_parsed_token(struct statement_list *list, char *trimmed) {
    if (!trimmed || !*trimmed) return;

    /* Check for 'case WORD in REST' */
    if (strncmp(trimmed, "case ", 5) == 0) {
        const char *p = trimmed + 5;
        while (*p == ' ' || *p == '\t') p++;
        const char *in_pos = strstr(p, " in");
        while (in_pos) {
            char after = in_pos[3];
            if (after == '\0' || after == ' ' || after == '\t' || after == '(' || after == '\n') {
                size_t hlen = (size_t)(in_pos + 3 - trimmed);
                char head[256];
                if (hlen < sizeof(head)) {
                    memcpy(head, trimmed, hlen);
                    head[hlen] = '\0';
                    char *rest = trim_str((char *)(in_pos + 3));
                    add_statement(list, trim_str(head));
                    if (*rest) push_parsed_token(list, rest);
                    return;
                }
            }
            in_pos = strstr(in_pos + 3, " in");
        }
    }

    /* Check for function definition start: name() { or function name { */
    char *open_brace = strchr(trimmed, '{');
    if (open_brace && (strstr(trimmed, "()") || strncmp(trimmed, "function ", 9) == 0)) {
        size_t hlen = (size_t)(open_brace + 1 - trimmed);
        char head[256];
        if (hlen < sizeof(head)) {
            memcpy(head, trimmed, hlen);
            head[hlen] = '\0';
            char *rest = trim_str(open_brace + 1);
            add_statement(list, trim_str(head));
            if (*rest) push_parsed_token(list, rest);
            return;
        }
    }

    size_t tlen = strlen(trimmed);
    if (tlen > 1 && trimmed[tlen - 1] == '}' && trimmed[0] != '{') {
        trimmed[tlen - 1] = '\0';
        char *head = trim_str(trimmed);
        if (*head) push_parsed_token(list, head);
        add_statement(list, "}");
        return;
    }

    if (strncmp(trimmed, "then ", 5) == 0) {
        add_statement(list, "then");
        char *rest = trim_str(trimmed + 5);
        if (*rest) push_parsed_token(list, rest);
    } else if (strncmp(trimmed, "do ", 3) == 0) {
        add_statement(list, "do");
        char *rest = trim_str(trimmed + 3);
        if (*rest) push_parsed_token(list, rest);
    } else {
        if (tlen > 5 && strcmp(trimmed + tlen - 5, " then") == 0) {
            trimmed[tlen - 5] = '\0';
            char *head = trim_str(trimmed);
            if (*head) push_parsed_token(list, head);
            add_statement(list, "then");
        } else if (tlen > 3 && strcmp(trimmed + tlen - 3, " do") == 0) {
            trimmed[tlen - 3] = '\0';
            char *head = trim_str(trimmed);
            if (*head) push_parsed_token(list, head);
            add_statement(list, "do");
        } else {
            add_statement(list, trimmed);
        }
    }
}

static void tokenize_statements(const char *text, struct statement_list *list) {
    char current[512];
    int cur_len = 0;
    int in_quote = 0;
    int in_comment = 0;

    const char *p = text;
    while (*p) {
        char c = *p++;

        if (in_comment) {
            if (c == '\n') {
                in_comment = 0;
            }
            continue;
        }

        if ((c == '\'' || c == '"') && (!in_quote || in_quote == c)) {
            in_quote = in_quote ? 0 : c;
            if (cur_len < (int)sizeof(current) - 1) current[cur_len++] = c;
            continue;
        }

        if (!in_quote && c == '#') {
            in_comment = 1;
            continue;
        }

        if (!in_quote && c == ';' && *p == ';') {
            p++; /* consume second ';' */
            current[cur_len] = '\0';
            char *trimmed = trim_str(current);
            if (*trimmed) push_parsed_token(list, trimmed);
            push_parsed_token(list, ";;");
            cur_len = 0;
            continue;
        }

        if (!in_quote && (c == '\n' || c == ';')) {
            current[cur_len] = '\0';
            char *trimmed = trim_str(current);
            push_parsed_token(list, trimmed);
            cur_len = 0;
            continue;
        }

        if (cur_len < (int)sizeof(current) - 1) {
            current[cur_len++] = c;
        }
    }

    if (cur_len > 0) {
        current[cur_len] = '\0';
        char *trimmed = trim_str(current);
        push_parsed_token(list, trimmed);
    }
}

static int execute_statements(struct statement_list *list, int start, int end) {
    int i = start;
    while (i < end) {
        if (loop_break_count > 0) {
            return 0;
        }
        if (loop_continue_count > 0) {
            loop_continue_count--;
            return 0;
        }
        char *stmt = list->items[i];
        if (!stmt || stmt[0] == '\0') {
            i++;
            continue;
        }

        /* 0. Function definitions: name() { ... } or function name [()] { ... } */
        char *open_b = strchr(stmt, '{');
        if (open_b && (strstr(stmt, "()") || strncmp(stmt, "function ", 9) == 0)) {
            char func_name[64];
            func_name[0] = '\0';
            const char *sp = stmt;
            while (*sp == ' ' || *sp == '\t') sp++;
            if (strncmp(sp, "function ", 9) == 0) {
                sp += 9;
                while (*sp == ' ' || *sp == '\t') sp++;
            }
            size_t nlen = 0;
            while (sp[nlen] && sp[nlen] != ' ' && sp[nlen] != '\t' && sp[nlen] != '(' && sp[nlen] != '{') {
                if (nlen >= sizeof(func_name) - 1) {
                    write_str(STDERR_FILENO, "akash: syntax error: function name too long\n");
                    last_exit_status = 2;
                    return 1;
                }
                func_name[nlen] = sp[nlen];
                nlen++;
            }
            func_name[nlen] = '\0';

            int close_b_idx = -1;
            int depth = 0;
            for (int k = i + 1; k < end; ++k) {
                if (strchr(list->items[k], '{')) depth++;
                if (strcmp(list->items[k], "}") == 0) {
                    if (depth == 0) {
                        close_b_idx = k;
                        break;
                    }
                    depth--;
                }
            }
            if (close_b_idx > i) {
                char body_buf[2048] = "";
                for (int k = i + 1; k < close_b_idx; ++k) {
                    if (strlen(body_buf) + strlen(list->items[k]) + 2 < sizeof(body_buf)) {
                        strcat(body_buf, list->items[k]);
                        strcat(body_buf, "; ");
                    }
                }
                set_shell_func(func_name, body_buf, current_exec_file, current_exec_line);
                i = close_b_idx + 1;
                continue;
            }
        }

        /* 1. Conditionals: if CONDITION */
        if (strncmp(stmt, "if ", 3) == 0 || strcmp(stmt, "if") == 0) {
            char cond[256];
            cond[0] = '\0';
            if (strncmp(stmt, "if ", 3) == 0) {
                strncpy(cond, stmt + 3, sizeof(cond) - 1);
                cond[sizeof(cond) - 1] = '\0';
            }

            int fi_idx = -1;
            int depth = 0;
            for (int k = i + 1; k < end; ++k) {
                if (strncmp(list->items[k], "if ", 3) == 0 || strcmp(list->items[k], "if") == 0) {
                    depth++;
                } else if (strcmp(list->items[k], "fi") == 0) {
                    if (depth == 0) {
                        fi_idx = k;
                        break;
                    }
                    depth--;
                }
            }
            if (fi_idx < 0) {
                write_str(STDERR_FILENO, "akash: syntax error: missing fi\n");
                last_exit_status = 2;
                return 1;
            }

            int then_start = -1, then_end = -1;
            int else_start = -1, else_end = -1;
            depth = 0;
            for (int k = i + 1; k < fi_idx; ++k) {
                if (strncmp(list->items[k], "if ", 3) == 0 || strcmp(list->items[k], "if") == 0) {
                    depth++;
                } else if (strcmp(list->items[k], "fi") == 0) {
                    depth--;
                } else if (depth == 0) {
                    if (strcmp(list->items[k], "then") == 0 && then_start < 0) {
                        then_start = k + 1;
                    } else if (strncmp(list->items[k], "elif ", 5) == 0 || strcmp(list->items[k], "else") == 0) {
                        if (then_end < 0 && then_start >= 0) {
                            then_end = k;
                        }
                    }
                }
            }
            if (then_start >= 0 && then_end < 0) then_end = fi_idx;

            execute_command_line(cond);
            int matched = (last_exit_status == 0);

            if (matched) {
                if (then_start >= 0 && then_end > then_start) {
                    execute_statements(list, then_start, then_end);
                }
            } else {
                int handled = 0;
                depth = 0;
                for (int k = i + 1; k < fi_idx; ++k) {
                    if (strncmp(list->items[k], "if ", 3) == 0 || strcmp(list->items[k], "if") == 0) {
                        depth++;
                    } else if (strcmp(list->items[k], "fi") == 0) {
                        depth--;
                    } else if (depth == 0) {
                        if (strncmp(list->items[k], "elif ", 5) == 0) {
                            if (!handled) {
                                char elif_cond[256];
                                strncpy(elif_cond, list->items[k] + 5, sizeof(elif_cond) - 1);
                                elif_cond[sizeof(elif_cond) - 1] = '\0';

                                int e_then_start = -1, e_then_end = -1;
                                int sub_depth = 0;
                                for (int m = k + 1; m < fi_idx; ++m) {
                                    if (strncmp(list->items[m], "if ", 3) == 0 || strcmp(list->items[m], "if") == 0) sub_depth++;
                                    else if (strcmp(list->items[m], "fi") == 0) sub_depth--;
                                    else if (sub_depth == 0) {
                                        if (strcmp(list->items[m], "then") == 0 && e_then_start < 0) {
                                            e_then_start = m + 1;
                                        } else if ((strncmp(list->items[m], "elif ", 5) == 0 || strcmp(list->items[m], "else") == 0) && e_then_start >= 0) {
                                            e_then_end = m;
                                            break;
                                        }
                                    }
                                }
                                if (e_then_start >= 0 && e_then_end < 0) e_then_end = fi_idx;

                                execute_command_line(elif_cond);
                                if (last_exit_status == 0) {
                                    handled = 1;
                                    if (e_then_start >= 0 && e_then_end > e_then_start) {
                                        execute_statements(list, e_then_start, e_then_end);
                                    }
                                }
                            }
                        } else if (strcmp(list->items[k], "else") == 0) {
                            else_start = k + 1;
                            else_end = fi_idx;
                            if (!handled) {
                                handled = 1;
                                if (else_start < else_end) {
                                    execute_statements(list, else_start, else_end);
                                }
                            }
                            break;
                        }
                    }
                }
            }

            i = fi_idx + 1;
            continue;
        }

        /* 2. Loops: for VAR in WORDS */
        if (strncmp(stmt, "for ", 4) == 0) {
            char header[256];
            strncpy(header, stmt + 4, sizeof(header) - 1);
            header[sizeof(header) - 1] = '\0';

            int done_idx = -1;
            int depth = 0;
            for (int k = i + 1; k < end; ++k) {
                if (strncmp(list->items[k], "for ", 4) == 0 || strncmp(list->items[k], "while ", 6) == 0) {
                    depth++;
                } else if (strcmp(list->items[k], "done") == 0) {
                    if (depth == 0) {
                        done_idx = k;
                        break;
                    }
                    depth--;
                }
            }
            if (done_idx < 0) {
                write_str(STDERR_FILENO, "akash: syntax error: missing done\n");
                last_exit_status = 2;
                return 1;
            }

            int do_idx = -1;
            depth = 0;
            for (int k = i + 1; k < done_idx; ++k) {
                if (strncmp(list->items[k], "for ", 4) == 0 || strncmp(list->items[k], "while ", 6) == 0) depth++;
                else if (strcmp(list->items[k], "done") == 0) depth--;
                else if (depth == 0 && strcmp(list->items[k], "do") == 0) {
                    do_idx = k;
                    break;
                }
            }
            if (do_idx < 0) {
                write_str(STDERR_FILENO, "akash: syntax error: missing do\n");
                last_exit_status = 2;
                return 1;
            }

            char var_name[32];
            var_name[0] = '\0';
            char *hp = trim_str(header);
            char *space = strchr(hp, ' ');
            if (space) {
                *space = '\0';
                strncpy(var_name, hp, sizeof(var_name) - 1);
                var_name[sizeof(var_name) - 1] = '\0';
                hp = trim_str(space + 1);
                if (strncmp(hp, "in ", 3) == 0) {
                    hp = trim_str(hp + 3);
                }
            }

            char expanded_words[512];
            expand_variables(hp, expanded_words, sizeof(expanded_words));

            char *wp = expanded_words;
            while (*wp) {
                while (*wp == ' ' || *wp == '\t') wp++;
                if (!*wp) break;
                char *word_start = wp;
                while (*wp && *wp != ' ' && *wp != '\t') wp++;
                char saved = *wp;
                *wp = '\0';

                set_shell_var(var_name, word_start);
                execute_statements(list, do_idx + 1, done_idx);

                if (loop_break_count > 0) {
                    loop_break_count--;
                    break;
                }
                if (loop_continue_count > 0) {
                    loop_continue_count--;
                    if (loop_continue_count > 0) {
                        break;
                    }
                    if (saved) *wp++ = saved;
                    continue;
                }

                if (saved) *wp++ = saved;
            }

            i = done_idx + 1;
            continue;
        }

        /* 3. Loops: while CONDITION */
        if (strncmp(stmt, "while ", 6) == 0) {
            char cond[256];
            strncpy(cond, stmt + 6, sizeof(cond) - 1);
            cond[sizeof(cond) - 1] = '\0';

            int done_idx = -1;
            int depth = 0;
            for (int k = i + 1; k < end; ++k) {
                if (strncmp(list->items[k], "for ", 4) == 0 || strncmp(list->items[k], "while ", 6) == 0) {
                    depth++;
                } else if (strcmp(list->items[k], "done") == 0) {
                    if (depth == 0) {
                        done_idx = k;
                        break;
                    }
                    depth--;
                }
            }
            if (done_idx < 0) {
                write_str(STDERR_FILENO, "akash: syntax error: missing done\n");
                last_exit_status = 2;
                return 1;
            }

            int do_idx = -1;
            depth = 0;
            for (int k = i + 1; k < done_idx; ++k) {
                if (strncmp(list->items[k], "for ", 4) == 0 || strncmp(list->items[k], "while ", 6) == 0) depth++;
                else if (strcmp(list->items[k], "done") == 0) depth--;
                else if (depth == 0 && strcmp(list->items[k], "do") == 0) {
                    do_idx = k;
                    break;
                }
            }
            if (do_idx < 0) {
                write_str(STDERR_FILENO, "akash: syntax error: missing do\n");
                last_exit_status = 2;
                return 1;
            }

            int body_ran = 0;
            int body_status = 0;
            while (1) {
                execute_command_line(cond);
                if (last_exit_status != 0) break;
                body_ran = 1;
                execute_statements(list, do_idx + 1, done_idx);
                body_status = last_exit_status;
                if (loop_break_count > 0) {
                    loop_break_count--;
                    break;
                }
                if (loop_continue_count > 0) {
                    loop_continue_count--;
                    if (loop_continue_count > 0) {
                        break;
                    }
                    continue;
                }
            }
            last_exit_status = body_ran ? body_status : 0;

            i = done_idx + 1;
            continue;
        }

        /* 3b. Conditionals: case WORD in ... esac */
        if (strncmp(stmt, "case ", 5) == 0) {
            char header[256];
            strncpy(header, stmt + 5, sizeof(header) - 1);
            header[sizeof(header) - 1] = '\0';

            char *in_pos = strstr(header, " in");
            if (in_pos) *in_pos = '\0';
            char expanded_word[256];
            expand_variables(trim_str(header), expanded_word, sizeof(expanded_word));
            char target_word[256];
            strncpy(target_word, trim_str(expanded_word), sizeof(target_word) - 1);
            target_word[sizeof(target_word) - 1] = '\0';

            int esac_idx = -1;
            int depth = 0;
            for (int k = i + 1; k < end; ++k) {
                if (strncmp(list->items[k], "case ", 5) == 0) depth++;
                else if (strcmp(list->items[k], "esac") == 0) {
                    if (depth == 0) {
                        esac_idx = k;
                        break;
                    }
                    depth--;
                }
            }
            if (esac_idx < 0) {
                write_str(STDERR_FILENO, "akash: syntax error: missing esac\n");
                last_exit_status = 2;
                return 1;
            }

            int matched = 0;
            int k = i + 1;
            while (k < esac_idx) {
                if (strcmp(list->items[k], ";;") == 0) {
                    k++;
                    continue;
                }

                /* Find clause end: either ';;' or 'esac' */
                int clause_end = esac_idx;
                int cdepth = 0;
                for (int m = k; m < esac_idx; ++m) {
                    if (strncmp(list->items[m], "case ", 5) == 0) cdepth++;
                    else if (strcmp(list->items[m], "esac") == 0) cdepth--;
                    else if (cdepth == 0 && strcmp(list->items[m], ";;") == 0) {
                        clause_end = m;
                        break;
                    }
                }

                if (!matched) {
                    char *first_stmt = list->items[k];
                    char *close_paren = strchr(first_stmt, ')');
                    if (close_paren) {
                        size_t plen = (size_t)(close_paren - first_stmt);
                        char pat_buf[256];
                        if (plen >= sizeof(pat_buf)) plen = sizeof(pat_buf) - 1;
                        memcpy(pat_buf, first_stmt, plen);
                        pat_buf[plen] = '\0';

                        char *pats = trim_str(pat_buf);
                        if (pats[0] == '(') pats = trim_str(pats + 1);

                        /* Check pipe-delimited patterns: pat1 | pat2 | ... */
                        int pat_match = 0;
                        char pat_copy[256];
                        strncpy(pat_copy, pats, sizeof(pat_copy) - 1);
                        pat_copy[sizeof(pat_copy) - 1] = '\0';

                        char *token = strtok(pat_copy, "|");
                        while (token) {
                            char *one_pat = trim_str(token);
                            char exp_pat[128];
                            expand_variables(one_pat, exp_pat, sizeof(exp_pat));
                            char *trimmed_pat = trim_str(exp_pat);
                            if (wildcard_matches(trimmed_pat, target_word)) {
                                pat_match = 1;
                                break;
                            }
                            token = strtok(NULL, "|");
                        }

                        if (pat_match) {
                            matched = 1;
                            char *inline_cmd = trim_str(close_paren + 1);
                            if (*inline_cmd) {
                                execute_command_line(inline_cmd);
                            }
                            if (k + 1 < clause_end) {
                                execute_statements(list, k + 1, clause_end);
                            }
                        }
                    }
                }

                k = (clause_end < esac_idx && strcmp(list->items[clause_end], ";;") == 0) ? clause_end + 1 : clause_end;
            }

            i = esac_idx + 1;
            continue;
        }

        /* 4. Normal command line */
        execute_command_line(stmt);
        if (loop_break_count > 0) {
            return 0;
        }
        i++;
    }
    return 0;
}

static int execute_buffer(const char *buf) {
    struct statement_list list;
    list.items = NULL;
    list.count = 0;
    list.capacity = 0;
    tokenize_statements(buf, &list);
    if (list.count > 0) {
        int saved_line = current_exec_line;
        execute_statements(&list, 0, list.count);
        current_exec_line = saved_line;
    }
    free_statements(&list);
    return last_exit_status;
}

static void print_bash_version(void) {
    write_str(STDOUT_FILENO, "GNU bash, version 5.3.0(1)-release (akaOS native implementation)\n"
                             "Copyright (C) 2026 Free Software Foundation, Inc.\n"
                             "License GPLv3+: GNU GPL version 3 or later <http://gnu.org/licenses/gpl.html>\n\n"
                             "This is free software; you are free to change and redistribute it.\n"
                             "There is NO WARRANTY, to the extent permitted by law.\n");
}

static void print_bash_help(void) {
    write_str(STDOUT_FILENO, "GNU bash, version 5.3.0(1)-release (akaOS native implementation)\n"
                             "Usage:\tbash [GNU long option] [option] ...\n"
                             "\tbash [GNU long option] [option] script-file ...\n"
                             "GNU long options:\n"
                             "\t--debugger\n"
                             "\t--dump-po-strings\n"
                             "\t--dump-strings\n"
                             "\t--help\n"
                             "\t--init-file file\n"
                             "\t--login\n"
                             "\t--noediting\n"
                             "\t--noprofile\n"
                             "\t--norc\n"
                             "\t--posix\n"
                             "\t--rcfile file\n"
                             "\t--restricted\n"
                             "\t--verbose\n"
                             "\t--version\n"
                             "Shell options:\n"
                             "\t-c string\tread commands from string\n"
                             "\t-i\t\tinteractive shell\n"
                             "\t-l\t\tlogin shell\n"
                             "\t-r\t\trestricted shell\n"
                             "\t-s\t\tread commands from standard input\n"
                             "\t-D\t\tdump double-quoted strings\n"
                             "\t-v\t\tverbose mode\n");
}

int main(int argc, char **argv) {
    (void)signal(SIGINT, shell_sigint_handler);

    const char *progname = (argc > 0) ? argv[0] : "bash";
    const char *slash = strrchr(progname, '/');
    if (slash) progname = slash + 1;

    if (progname[0] == '-' || strcmp(progname, "-bash") == 0 || strcmp(progname, "-sh") == 0 || strcmp(progname, "-akash") == 0) {
        opt_login_shell = 1;
    }
    if (strcmp(progname, "rbash") == 0) {
        opt_restricted_shell = 1;
    }

    if (!akaos_account_by_uid(geteuid(), &shell_account)) {
        strncpy(shell_account.name, "unknown", sizeof(shell_account.name));
        strncpy(shell_account.home, "/", sizeof(shell_account.home));
        strncpy(shell_account.shell, "/bin/bash", sizeof(shell_account.shell));
        shell_account.uid = geteuid();
        shell_account.gid = getegid();
    }

    const char *command_string = NULL;
    int opt_stdin_explicit = 0;
    int script_file_index = -1;

    int i = 1;
    while (i < argc) {
        char *arg = argv[i];
        if (strcmp(arg, "--help") == 0) {
            print_bash_help();
            return 0;
        }
        if (strcmp(arg, "--version") == 0) {
            print_bash_version();
            return 0;
        }
        if (strcmp(arg, "--login") == 0) {
            opt_login_shell = 1;
            i++;
            continue;
        }
        if (strcmp(arg, "--restricted") == 0) {
            opt_restricted_shell = 1;
            i++;
            continue;
        }
        if (strcmp(arg, "--posix") == 0) {
            opt_posix_mode = 1;
            i++;
            continue;
        }
        if (strcmp(arg, "--verbose") == 0) {
            opt_verbose = 1;
            i++;
            continue;
        }
        if (strcmp(arg, "--noprofile") == 0) {
            opt_noprofile = 1;
            i++;
            continue;
        }
        if (strcmp(arg, "--norc") == 0) {
            opt_norc = 1;
            i++;
            continue;
        }
        if (strcmp(arg, "--noediting") == 0 || strcmp(arg, "--debugger") == 0 ||
            strcmp(arg, "--dump-po-strings") == 0 || strcmp(arg, "--dump-strings") == 0 ||
            strcmp(arg, "--rpm-requires") == 0) {
            i++;
            continue;
        }
        if (strcmp(arg, "--rcfile") == 0 || strcmp(arg, "--init-file") == 0) {
            if (i + 1 < argc) {
                opt_rcfile = argv[++i];
            }
            i++;
            continue;
        }
        if (strncmp(arg, "--rcfile=", 9) == 0) {
            opt_rcfile = arg + 9;
            i++;
            continue;
        }
        if (strncmp(arg, "--init-file=", 12) == 0) {
            opt_rcfile = arg + 12;
            i++;
            continue;
        }
        if (strcmp(arg, "--") == 0) {
            i++;
            if (i < argc) script_file_index = i;
            break;
        }
        if (arg[0] == '-' && arg[1] != '\0') {
            /* Single character option flags: -c, -i, -l, -r, -s, -D, -v, +O, -O */
            int handled = 0;
            (void)handled;
            if (strcmp(arg, "-c") == 0) {
                if (i + 1 < argc) {
                    command_string = argv[++i];
                    script_file_index = i + 1;
                }
                handled = 1;
                break;
            }
            for (size_t c = 1; arg[c]; ++c) {
                if (arg[c] == 'i') opt_interactive_shell = 1;
                else if (arg[c] == 'l') opt_login_shell = 1;
                else if (arg[c] == 'r') opt_restricted_shell = 1;
                else if (arg[c] == 's') opt_stdin_explicit = 1;
                else if (arg[c] == 'v') opt_verbose = 1;
            }
            handled = 1;
            i++;
            continue;
        }
        /* Non-option argument: script file */
        script_file_index = i;
        break;
    }

    /* Check for -c "commands" */
    if (command_string) {
        if (opt_interactive_shell < 0) opt_interactive_shell = 0;
        if (script_file_index > 0 && script_file_index < argc) {
            strncpy(script_arg0, argv[script_file_index], sizeof(script_arg0) - 1);
            script_arg0[sizeof(script_arg0) - 1] = '\0';
            script_argc = argc - (script_file_index + 1);
            if (script_argc > (int)(sizeof(script_args) / sizeof(script_args[0]))) {
                script_argc = (int)(sizeof(script_args) / sizeof(script_args[0]));
            }
            for (int k = 0; k < script_argc && k < 10; ++k) {
                strncpy(script_args[k], argv[script_file_index + 1 + k], sizeof(script_args[k]) - 1);
                script_args[k][sizeof(script_args[k]) - 1] = '\0';
            }
        } else {
            strncpy(script_arg0, progname, sizeof(script_arg0) - 1);
            script_arg0[sizeof(script_arg0) - 1] = '\0';
            script_argc = 0;
        }
        return execute_buffer((char *)command_string);
    }

    /* Check for script file execution: bash script.sh [arg1 arg2 ...] */
    if (script_file_index > 0 && script_file_index < argc && !opt_stdin_explicit) {
        if (opt_interactive_shell < 0) opt_interactive_shell = 0;
        const char *script_file = argv[script_file_index];
        int fd = open(script_file, O_RDONLY);
        if (fd < 0) {
            write_str(STDERR_FILENO, "akash: cannot open ");
            write_str(STDERR_FILENO, script_file);
            write_str(STDERR_FILENO, ": No such file or directory\n");
            return 127;
        }
        struct akaos_stat st;
        size_t sz = 8192;
        if (stat(script_file, &st) == 0 && st.size > 0) {
            sz = (size_t)st.size + 1;
        }
        char *buf = (char *)malloc(sz);
        if (!buf) {
            close(fd);
            return 1;
        }
        ssize_t n = read(fd, buf, sz - 1);
        close(fd);
        if (n >= 0) buf[n] = '\0'; else buf[0] = '\0';

        strncpy(script_arg0, script_file, sizeof(script_arg0) - 1);
        script_arg0[sizeof(script_arg0) - 1] = '\0';
        script_argc = argc - (script_file_index + 1);
        if (script_argc > (int)(sizeof(script_args) / sizeof(script_args[0]))) {
            script_argc = (int)(sizeof(script_args) / sizeof(script_args[0]));
        }
        for (int k = 0; k < script_argc && k < 10; ++k) {
            strncpy(script_args[k], argv[script_file_index + 1 + k], sizeof(script_args[k]) - 1);
            script_args[k][sizeof(script_args[k]) - 1] = '\0';
        }

        execute_buffer(buf);
        free(buf);
        return last_exit_status;
    }

    /* Become interactive job-control group for login session */
    if (opt_interactive_shell < 0) opt_interactive_shell = isatty(STDIN_FILENO);
    if (opt_interactive_shell > 0 && isatty(STDIN_FILENO)) {
        (void)setpgid(0, 0);
        (void)tcsetpgrp(STDIN_FILENO, getpgrp());
    }

    /* Profile and rc execution */
    if (opt_login_shell && !opt_noprofile) {
        int pfd = open("/etc/profile", O_RDONLY);
        if (pfd >= 0) {
            char pbuf[2048];
            ssize_t pn = read(pfd, pbuf, sizeof(pbuf) - 1);
            close(pfd);
            if (pn > 0) {
                pbuf[pn] = '\0';
                execute_buffer(pbuf);
            }
        }
        if (shell_account.home[0]) {
            char pfile[256];
            snprintf(pfile, sizeof(pfile), "%s/.bash_profile", shell_account.home);
            int upfd = open(pfile, O_RDONLY);
            if (upfd < 0) {
                snprintf(pfile, sizeof(pfile), "%s/.profile", shell_account.home);
                upfd = open(pfile, O_RDONLY);
            }
            if (upfd >= 0) {
                char upbuf[2048];
                ssize_t upn = read(upfd, upbuf, sizeof(upbuf) - 1);
                close(upfd);
                if (upn > 0) {
                    upbuf[upn] = '\0';
                    execute_buffer(upbuf);
                }
            }
        }
    }

    if (!opt_norc) {
        const char *rc = opt_rcfile;
        char default_rc[256];
        if (!rc && shell_account.home[0]) {
            snprintf(default_rc, sizeof(default_rc), "%s/.bashrc", shell_account.home);
            rc = default_rc;
        }
        if (rc) {
            int rfd = open(rc, O_RDONLY);
            if (rfd >= 0) {
                char rbuf[2048];
                ssize_t rn = read(rfd, rbuf, sizeof(rbuf) - 1);
                close(rfd);
                if (rn > 0) {
                    rbuf[rn] = '\0';
                    execute_buffer(rbuf);
                }
            }
        }
    }

    /* Execute ~/.bash_aliases if present */
    if (shell_account.home[0]) {
        char alias_file[256];
        snprintf(alias_file, sizeof(alias_file), "%s/.bash_aliases", shell_account.home);
        int afd = open(alias_file, O_RDONLY);
        if (afd >= 0) {
            char abuf[2048];
            ssize_t an = read(afd, abuf, sizeof(abuf) - 1);
            close(afd);
            if (an > 0) {
                abuf[an] = '\0';
                execute_buffer(abuf);
            }
        }
    }

    strncpy(script_arg0, (argc > 0) ? argv[0] : "akash", sizeof(script_arg0) - 1);
    script_arg0[sizeof(script_arg0) - 1] = '\0';
    script_argc = 0;

    /* Desktop/session probes and normal shell scripts can contain several
     * semicolon-separated commands.  Keep interactive input comfortably
     * above the old 255-byte truncation boundary so the shell never silently
     * drops the final command or argument. */
    char raw_buf[1024];
    size_t raw_used = 0;
    int prompt_needed = 1;

    for (;;) {
        if (prompt_needed) {
            check_completed_jobs();
            draw_prompt();
            prompt_needed = 0;
        }

        if (opt_interactive_shell > 0 && isatty(STDIN_FILENO)) {
            struct pollfd pfd = {STDIN_FILENO, POLLIN, 0};
            if (poll(&pfd, 1, -1) < 0) {
                if (errno == EINTR) {
                    check_completed_jobs();
                    continue;
                }
            }
        }
        char input[64];
        ssize_t n = read(STDIN_FILENO, input, sizeof(input));
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            raw_used = 0;
            prompt_needed = 1;
            continue;
        }
        if (n == 0) {
            /* An empty canonical read is the terminal's EOF indication
             * (Ctrl+D at an empty prompt).  Leave the shell cleanly instead
             * of spinning forever with a dead keyboard prompt. */
            sync();
            return 0;
        }

        for (ssize_t index = 0; index < n; ++index) {
            char c = input[index];
            if (c == '\n' || c == '\r') {
                raw_buf[raw_used] = '\0';
                if (raw_used > 0) {
                    execute_buffer(raw_buf);
                }
                raw_used = 0;
                prompt_needed = 1;
                continue;
            }
            if ((c == '\b' || c == 0x7f) && raw_used > 0) {
                --raw_used;
            } else if (c != '\b' && c != 0x7f &&
                       raw_used + 1 < sizeof(raw_buf)) {
                raw_buf[raw_used++] = c;
            }
        }
    }
    return 0;
}
