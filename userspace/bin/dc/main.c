#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <stdint.h>

#define STACK_SIZE 256
static int64_t stack[STACK_SIZE];
static int top = -1;

void push(int64_t val) {
    if (top < STACK_SIZE - 1) stack[++top] = val;
    else fprintf(stderr, "dc: stack overflow\n");
}

int64_t pop() {
    if (top >= 0) return stack[top--];
    fprintf(stderr, "dc: stack underflow\n");
    return 0;
}

static void eval_token(const char *tok) {
    if (isdigit((unsigned char)tok[0]) || (tok[0] == '_' && isdigit((unsigned char)tok[1]))) {
        char num[128];
        strncpy(num, tok, sizeof(num) - 1);
        num[sizeof(num) - 1] = '\0';
        if (num[0] == '_') num[0] = '-';
        push(atoll(num));
    } else if (strcmp(tok, "+") == 0) {
        push(pop() + pop());
    } else if (strcmp(tok, "-") == 0) {
        int64_t b = pop();
        int64_t a = pop();
        push(a - b);
    } else if (strcmp(tok, "*") == 0) {
        push(pop() * pop());
    } else if (strcmp(tok, "/") == 0) {
        int64_t b = pop();
        int64_t a = pop();
        if (b != 0) push(a / b);
        else fprintf(stderr, "dc: division by zero\n");
    } else if (strcmp(tok, "p") == 0) {
        if (top >= 0) printf("%lld\n", (long long)stack[top]);
    }
}

int main(int argc, char **argv) {
    int had_expr = 0;
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            puts("Usage: dc [-e expression]");
            return 0;
        }
        if (strcmp(argv[i], "-e") == 0 && i + 1 < argc) {
            had_expr = 1;
            const char *p = argv[++i];
            while (*p) {
                while (*p && isspace((unsigned char)*p)) ++p;
                if (!*p) break;
                char tok[128];
                size_t len = 0;
                while (p[len] && !isspace((unsigned char)p[len]) && len + 1 < sizeof(tok)) {
                    tok[len] = p[len];
                    ++len;
                }
                tok[len] = '\0';
                eval_token(tok);
                p += len;
                while (*p && !isspace((unsigned char)*p)) ++p;
            }
        }
    }
    if (had_expr) return 0;
    char buf[1024];
    while (scanf("%1023s", buf) != EOF) {
        eval_token(buf);
    }
    return 0;
}
