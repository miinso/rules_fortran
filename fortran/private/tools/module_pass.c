/* Copyright 2025-2026 Minseo Park and contributors
 * SPDX-License-Identifier: Apache-2.0 */

/* module_pass: writes the module files of one target, one compiler run per
 * source, several at once.
 *
 * usage: module_pass <order file> <module dir> <jobs> <dirs file> -- <compiler> [<arg>...]
 *   the order file comes from module_order.c. each run is
 *   `<compiler> <arg>... <source>`, and the args send its module files to
 *   <module dir>. the dirs file names the other dirs in which the compiler finds
 *   modules, one per line: they can be too many for a command line on windows.
 *
 * a source starts once every source it comes after is done. a source that
 * fails gets another try when others finished since it started and nothing else
 * can run: the scanner may have missed a `use` of one of them. what the
 * compiler printed comes out at the end, in the order of the order file, so
 * the same build prints the same text.
 *
 * two sources can write one module file: both include a file with that module.
 * gfortran writes <name>.mod0 and renames it, so they never run at the same time,
 * nor does one of them with a source that comes after another one and may read the
 * file. they run in the order of the order file. when one fails, the later ones
 * run after all the rest: the failed one may need a module of theirs. the same
 * goes for a submodule.
 *
 * another dir can hold a module of the same name as one of this target: a target
 * may replace a module of a dep. a missed `use` would then read either one,
 * depending on timing. so the sources of such modules run first, with all that
 * they wait for, and one at a time. */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>
#define MAX_JOBS MAXIMUM_WAIT_OBJECTS
#else
#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>
#define MAX_JOBS 256
extern char** environ;
#endif

enum { WAITING, RUNNING, DONE, FAILED };

/* when a source may start that has to run behind others */
enum {
    BEHIND_DONE,  /* they are done */
    BEHIND_ENDED, /* they ended, some of them failed */
    ALONE         /* some of them cannot start, and nothing else runs */
};

typedef struct {
    char* path;
    char* log;     /* file that takes what the compiler prints */
    size_t* after; /* sources to wait for */
    size_t n_after;
    size_t* behind; /* earlier ones that never run at the same time, in order */
    size_t n_behind;
    size_t done_at_start; /* how many sources were done when it started */
    int state;
    int early; /* runs before the ones that are not */
} source;

typedef struct {
    const char* name; /* <parent>:<name> for a submodule */
    size_t owner; /* the source that defines it */
} module;

static source* sources = NULL;
static size_t n_sources = 0, n_done = 0;
static module* modules = NULL;
static size_t n_modules = 0;

static void die(const char* message, const char* detail) {
    fprintf(stderr, "module_pass: %s%s\n", message, detail);
    exit(1);
}

static void* grow(void* p, size_t bytes) {
    p = realloc(p, bytes ? bytes : 1);
    if (p == NULL) die("out of memory", "");
    return p;
}

static char* join(const char* a, const char* b, const char* c) {
    char* out = (char*)grow(NULL, strlen(a) + strlen(b) + strlen(c) + 1);
    strcpy(out, a);
    strcat(out, b);
    strcat(out, c);
    return out;
}

/* ---- the order file ---- */

static char* read_all(const char* path) {
    FILE* f = fopen(path, "rb");
    char* text = NULL;
    size_t n = 0, got;
    if (f == NULL) die("cannot open ", path);
    do {
        text = (char*)grow(text, n + 65537);
        got = fread(text + n, 1, 65536, f);
        n += got;
    } while (got > 0);
    if (ferror(f)) die("cannot read ", path);
    fclose(f);
    text[n] = 0;
    return text;
}

static void add(size_t** list, size_t* n, size_t value) {
    *list = (size_t*)grow(*list, (*n + 1) * sizeof(size_t));
    (*list)[(*n)++] = value;
}

static void read_order(const char* path, const char* module_dir) {
    char *line = read_all(path), *end;
    char name[32];
    for (; *line; line = end + 1) {
        source* s;
        end = strchr(line, '\n');
        if (end == NULL) die("the last line is cut off in ", path);
        *end = 0;
        if (strncmp(line, "src ", 4) == 0) {
            sources = (source*)grow(sources, (n_sources + 1) * sizeof(source));
            s = &sources[n_sources];
            memset(s, 0, sizeof *s);
            s->path = line + 4;
            /* in the module dir: the one place this action may write to */
            sprintf(name, "/%lu.log", (unsigned long)n_sources);
            s->log = join(module_dir, name, "");
            n_sources++;
        } else if (strncmp(line, "after ", 6) == 0) {
            size_t dep = (size_t)strtoul(line + 6, NULL, 10);
            if (dep + 1 >= n_sources) die("a source comes after a later one in ", path);
            add(&sources[n_sources - 1].after, &sources[n_sources - 1].n_after, dep);
        } else if (strncmp(line, "module ", 7) == 0 || strncmp(line, "submodule ", 10) == 0) {
            if (n_sources == 0) die("a module without a source in ", path);
            modules = (module*)grow(modules, (n_modules + 1) * sizeof(module));
            modules[n_modules].name = strchr(line, ' ') + 1;
            modules[n_modules].owner = n_sources - 1;
            n_modules++;
        } else {
            die("unknown line in the order file: ", line);
        }
    }
}

/* puts the sources that write one module file, and those that may read it, behind
 * each other */
static void order_writers(void) {
    enum { NEITHER, READS, WRITES };
    char **shared = NULL, *waits = (char*)grow(NULL, n_sources);
    size_t n_shared = 0, i, k, e, n_writers;
    /* what each source does with each file that two of them write */
    for (i = 0; i < n_modules; i++) {
        char* does;
        for (k = 0; k < i && strcmp(modules[k].name, modules[i].name) != 0; k++) {
        }
        if (k < i) continue; /* it had its turn */
        does = (char*)grow(NULL, n_sources);
        memset(does, NEITHER, n_sources);
        n_writers = 0;
        for (k = i; k < n_modules; k++)
            if (does[modules[k].owner] == NEITHER && strcmp(modules[k].name, modules[i].name) == 0) {
                does[modules[k].owner] = WRITES;
                n_writers++;
            }
        if (n_writers < 2) {
            free(does);
            continue;
        }
        for (k = 0; k < n_sources; k++)
            for (e = 0; e < sources[k].n_after && does[k] == NEITHER; e++)
                if (does[sources[k].after[e]] == WRITES) does[k] = READS;
        shared = (char**)grow(shared, (n_shared + 1) * sizeof(char*));
        shared[n_shared++] = does;
    }
    for (k = 0; k < n_sources; k++) {
        memset(waits, 0, n_sources);
        for (i = 0; i < n_shared; i++)
            for (e = 0; e < k && shared[i][k] != NEITHER; e++)
                if (shared[i][e] == WRITES || (shared[i][e] == READS && shared[i][k] == WRITES)) waits[e] = 1;
        for (e = 0; e < k; e++)
            if (waits[e]) add(&sources[k].behind, &sources[k].n_behind, e);
    }
    for (i = 0; i < n_shared; i++) free(shared[i]);
    free(shared);
    free(waits);
}

/* marks the sources of the modules that another dir has too */
static void mark_early(const char* dirs_file) {
    char *dir = read_all(dirs_file), *end;
    size_t k;
    for (; *dir; dir = end + 1) {
        end = strchr(dir, '\n');
        if (end == NULL) die("the last line is cut off in ", dirs_file);
        *end = 0;
        for (k = 0; k < n_modules; k++) {
            char *name, *path;
            FILE* f;
            if (strchr(modules[k].name, ':') != NULL) continue; /* a submodule: a program has one of a name */
            name = join("/", modules[k].name, ".mod");
            path = join(dir, name, "");
            f = fopen(path, "rb");
            free(name);
            free(path);
            if (f == NULL) continue;
            fclose(f);
            sources[modules[k].owner].early = 1;
        }
    }
}

/* and what those wait for: always further up in the order file */
static void mark_needs_of_early(void) {
    size_t k, i;
    for (k = n_sources; k-- > 0;) {
        if (!sources[k].early) continue;
        for (i = 0; i < sources[k].n_after; i++) sources[sources[k].after[i]].early = 1;
        for (i = 0; i < sources[k].n_behind; i++) sources[sources[k].behind[i]].early = 1;
    }
}

/* ---- processes ---- */

#ifdef _WIN32

typedef HANDLE process;

static size_t cores(void) {
    SYSTEM_INFO info;
    GetSystemInfo(&info);
    return info.dwNumberOfProcessors;
}

/* one argument, quoted the way the c runtime of the compiler splits it */
static char* quoted(const char* arg) {
    char *out = (char*)grow(NULL, 2 * strlen(arg) + 3), *o = out;
    size_t slashes = 0;
    *o++ = '"';
    for (; *arg; arg++) {
        if (*arg == '"') {
            /* the backslashes before a quote count double */
            for (; slashes > 0; slashes--) *o++ = '\\';
            *o++ = '\\';
        } else {
            slashes = *arg == '\\' ? slashes + 1 : 0;
        }
        *o++ = *arg;
    }
    for (; slashes > 0; slashes--) *o++ = '\\';
    *o++ = '"';
    *o = 0;
    return out;
}

/* another program (a virus scanner, a child of the compiler) may still hold a log
 * that was just written, and windows then does not open or remove it. each of these
 * steps waits five seconds for that to end */
enum { HELD_TRIES = 100, HELD_PAUSE = 50 };

static process start(char** argv, const char* log) {
    SECURITY_ATTRIBUTES inherit;
    STARTUPINFOA info;
    PROCESS_INFORMATION made;
    char *line = join("", "", ""), *c;
    HANDLE out;
    size_t k;
    for (k = 0; argv[k] != NULL; k++) {
        char *arg = quoted(argv[k]), *longer;
        /* a relative program is found by its backslashes only */
        for (c = arg; k == 0 && *c; c++)
            if (*c == '/') *c = '\\';
        longer = join(line, k ? " " : "", arg);
        free(arg);
        free(line);
        line = longer;
    }
    inherit.nLength = sizeof inherit;
    inherit.lpSecurityDescriptor = NULL;
    inherit.bInheritHandle = TRUE;
    /* a second try takes the log of the first one, which can still be in use */
    for (k = 0;; k++) {
        out = CreateFileA(log, GENERIC_WRITE, FILE_SHARE_READ, &inherit, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
        if (out != INVALID_HANDLE_VALUE) break;
        if (GetLastError() != ERROR_SHARING_VIOLATION || k == HELD_TRIES) die("cannot write ", log);
        Sleep(HELD_PAUSE);
    }
    memset(&info, 0, sizeof info);
    info.cb = sizeof info;
    info.dwFlags = STARTF_USESTDHANDLES;
    info.hStdOutput = out;
    info.hStdError = out;
    if (!CreateProcessA(NULL, line, NULL, NULL, TRUE, 0, NULL, NULL, &info, &made)) die("cannot run ", argv[0]);
    CloseHandle(out);
    CloseHandle(made.hThread);
    free(line);
    return made.hProcess;
}

/* waits until one of them ends. returns its index, sets whether it succeeded */
static size_t wait_any(process* running, size_t n, int* ok) {
    DWORD which = WaitForMultipleObjects((DWORD)n, running, FALSE, INFINITE) - WAIT_OBJECT_0, code = 1;
    if (which >= n) die("cannot wait for the compiler", "");
    GetExitCodeProcess(running[which], &code);
    CloseHandle(running[which]);
    *ok = code == 0;
    return which;
}

static FILE* opened(const char* path) {
    FILE* f;
    int tries;
    for (tries = 0; (f = fopen(path, "rb")) == NULL && tries < HELD_TRIES; tries++) Sleep(HELD_PAUSE);
    return f;
}

static int removed(const char* path) {
    int tries;
    for (tries = 0; remove(path) != 0; tries++) {
        if (tries == HELD_TRIES) return 0;
        Sleep(HELD_PAUSE);
    }
    return 1;
}

#else

typedef pid_t process;

static size_t cores(void) {
    long n = sysconf(_SC_NPROCESSORS_ONLN);
    return n > 0 ? (size_t)n : 1;
}

static process start(char** argv, const char* log) {
    posix_spawn_file_actions_t actions;
    pid_t pid;
    int error;
    if (posix_spawn_file_actions_init(&actions) != 0 ||
        posix_spawn_file_actions_addopen(&actions, 1, log, O_WRONLY | O_CREAT | O_TRUNC, 0644) != 0 ||
        posix_spawn_file_actions_adddup2(&actions, 1, 2) != 0)
        die("out of memory", "");
    error = posix_spawnp(&pid, argv[0], &actions, NULL, argv, environ);
    if (error != 0) {
        fprintf(stderr, "module_pass: cannot run %s: %s\n", argv[0], strerror(error));
        exit(1);
    }
    posix_spawn_file_actions_destroy(&actions);
    return pid;
}

/* waits until one of them ends. returns its index, sets whether it succeeded */
static size_t wait_any(process* running, size_t n, int* ok) {
    for (;;) {
        int status;
        size_t k;
        pid_t pid = waitpid(-1, &status, 0);
        if (pid < 0 && errno == EINTR) continue;
        if (pid < 0) die("cannot wait for the compiler: ", strerror(errno));
        *ok = WIFEXITED(status) && WEXITSTATUS(status) == 0;
        for (k = 0; k < n; k++)
            if (running[k] == pid) return k;
    }
}

static FILE* opened(const char* path) { return fopen(path, "rb"); }

static int removed(const char* path) { return remove(path) == 0; }

#endif

/* ---- the pass ---- */

static int can_start(const source* s, int rule) {
    size_t k;
    if (s->state != WAITING) return 0;
    for (k = 0; k < s->n_after; k++)
        if (sources[s->after[k]].state != DONE) return 0;
    /* from the last one on: with hundreds of them, that is the one to wait for */
    for (k = rule == ALONE ? 0 : s->n_behind; k-- > 0;) {
        int state = sources[s->behind[k]].state;
        if (state != DONE && !(state == FAILED && rule == BEHIND_ENDED)) return 0;
    }
    return 1;
}

/* gives the failed ones another try when others finished since they started */
static int try_again(void) {
    size_t k;
    int any = 0;
    for (k = 0; k < n_sources; k++)
        if (sources[k].state == FAILED && sources[k].done_at_start < n_done) {
            sources[k].state = WAITING;
            any = 1;
        }
    return any;
}

/* prints what the compiler wrote for each source that ran, then removes the files:
 * one that stays must not hide the text of a later one */
static void print_logs(void) {
    size_t k, n;
    char part[4096];
    for (k = 0; k < n_sources; k++) {
        FILE* f;
        if (sources[k].state == WAITING) continue; /* it never ran */
        f = opened(sources[k].log);
        if (f == NULL) die("cannot read ", sources[k].log);
        while ((n = fread(part, 1, sizeof part, f)) > 0) fwrite(part, 1, n, stderr);
        fclose(f);
    }
    for (k = 0; k < n_sources; k++)
        if (sources[k].state != WAITING && !removed(sources[k].log)) die("cannot remove ", sources[k].log);
}

int main(int argc, char** argv) {
    process running[MAX_JOBS];
    size_t owner[MAX_JOBS]; /* running process -> its source */
    size_t n_running = 0, jobs, k;
    int dash = 5, early = 1, rule = BEHIND_DONE;

    if (dash + 1 >= argc || strcmp(argv[dash], "--") != 0)
        die("usage: module_pass <order file> <module dir> <jobs> <dirs file> -- <compiler> [<arg>...]", "");
    read_order(argv[1], argv[2]);

    jobs = (size_t)strtoul(argv[3], NULL, 10);
    if (jobs > cores()) jobs = cores();
    if (jobs > MAX_JOBS) jobs = MAX_JOBS;
    if (jobs < 1) jobs = 1;
    order_writers();
    mark_early(argv[4]);
    mark_needs_of_early();

    /* argv after the dash is the command. each source takes the place of the
     * NULL that ends it, one slot further back: argv[dash] is free */
    memmove(argv + dash, argv + dash + 1, (size_t)(argc - dash - 1) * sizeof(char*));

    for (;;) {
        for (k = 0; k < n_sources && n_running < (early || rule == ALONE ? 1 : jobs); k++) {
            source* s = &sources[k];
            if (!can_start(s, rule) || (early && !s->early)) continue;
            argv[argc - 1] = s->path;
            s->state = RUNNING;
            s->done_at_start = n_done;
            owner[n_running] = k;
            running[n_running++] = start(argv + dash, s->log);
        }
        if (n_running > 0) {
            int ok;
            size_t which = wait_any(running, n_running, &ok);
            sources[owner[which]].state = ok ? DONE : FAILED;
            if (ok) n_done++;
            n_running--;
            running[which] = running[n_running];
            owner[which] = owner[n_running];
            if (rule == ALONE) rule = BEHIND_ENDED;
            continue;
        }
        /* nothing runs, and nothing can start by this rule. another try comes before
         * the later writers of a failed one, and again after all of them */
        if (rule == BEHIND_DONE && !early && try_again()) continue;
        if (rule != ALONE) {
            rule++;
            continue;
        }
        rule = BEHIND_DONE;
        if (!early && !try_again()) break;
        early = 0;
    }
    print_logs();
    return n_done == n_sources ? 0 : 1;
}
