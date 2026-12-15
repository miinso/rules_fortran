/* Copyright 2025-2026 Minseo Park and contributors
 * SPDX-License-Identifier: Apache-2.0 */

/* module_order: works out in which order the sources of one target must be
 * seen so that every MODULE is compiled before the sources that USE it.
 *
 * usage: module_order <params file>
 *   the params file holds one `key value` per line:
 *     order <path>     the order file to write
 *     empty <path>     the placeholder source to write
 *     src <path>       a source of the target (any order)
 *     file <path>      a declared file that INCLUDE / #include may read (hdrs)
 *     include <dir>    a dir INCLUDE / #include searches, in this order
 *     option openmp                 `!$` lines are code (-fopenmp)
 *     option d-lines-as-code        fixed-form `d` lines are code
 *     option fixed-line-length <n>  fixed-form line width, 0 = none (default 72)
 *     option cpp                    every source is preprocessed, not only .F/.F90/...
 *     define <name>[=<text>]        a -D of the compile command
 *     undefine <name>               a -U of the compile command
 *     ask <path>       writes a source that asks the compiler about macros, and
 *                      nothing else (no `order` and `empty` needed)
 *     answers <path>   the compiler's -E output for that source
 *     dump <path>      testing only: writes what was read from each source
 *
 * the order file is a compiler response file listing every source that defines
 * a module or submodule, each after the sources whose modules it uses. sources
 * that define no module are left out: nothing needs them compiled first. when
 * no source defines one it lists the placeholder, so it is never empty.
 *
 * this is a statement scanner, not a parser. it joins continuation lines, skips
 * comments and strings, follows INCLUDE / #include files among the declared
 * files, and reads `module x`, `submodule (p) x` and `use x` at the start of a
 * statement.
 *
 * in a source that the compiler preprocesses it reads #if, #ifdef, #ifndef,
 * #elif, #else, #define and #undef, and skips the lines of a branch that is
 * off. macros come from the `define` lines and from the #define lines it reads.
 * any other name a condition tests is one that only the compiler knows: with
 * `ask` those names go into a small source, the rules run the compiler on it
 * with -E, and `answers` brings the result back. a condition that is still not
 * decided (no answers, a file outside the declared ones was included, a shape
 * of #if this does not read) keeps every branch that could be on, so a `use`
 * there can still add an ordering edge that no build has.
 *
 * the output is the same bytes on every platform: files are read and written
 * in binary mode, lines end in \n, text is compared byte by byte with no
 * locale, and every order comes from the params file or from a stable sort. */

#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_INCLUDE_DEPTH 16
#define NPOS ((size_t)-1)

/* a byte string that owns its text. s[n] is always 0 */
typedef struct {
    char* s;
    size_t n, cap;
} str;

/* a list of strings */
typedef struct {
    str* v;
    size_t n, cap;
} list;

typedef struct {
    size_t* v;
    size_t n, cap;
} sizes;

static int openmp = 0, d_lines_as_code = 0, cpp_everywhere = 0;
static size_t fixed_line_length = 72;
static str order_path, empty_path, dump_path;
static int has_order = 0, has_empty = 0, has_dump = 0;

static list srcs, files, include_dirs, included;
static size_t* files_sorted;

/* what each source provides and needs. the entries of one source are
 * contiguous; origin is the file a module statement was read from */
static list provide_name, provide_origin, need_name;
static sizes provide_owner, need_owner;
static size_t *first_provide, *end_provide, *first_need, *end_need;
static size_t* provides_sorted;
static sizes sorted;

static void die2(const char* a, const char* b) {
    fprintf(stderr, "module_order: %s%s\n", a, b);
    exit(1);
}

static void* grow(void* p, size_t bytes) {
    p = realloc(p, bytes ? bytes : 1);
    if (p == NULL) die2("out of memory", "");
    return p;
}

/* ---- strings ---- */

static void reserve(str* a, size_t n) {
    if (n + 1 > a->cap) {
        /* the first allocation is exact: most strings are set once and kept */
        a->cap = a->cap * 2 > n + 1 ? a->cap * 2 : n + 1;
        a->s = (char*)grow(a->s, a->cap);
    }
}

static void set(str* a, const char* text, size_t n) {
    reserve(a, n);
    if (n > 0) memmove(a->s, text, n);
    a->n = n;
    a->s[n] = 0;
}

static void append(str* a, const char* text, size_t n) {
    reserve(a, a->n + n);
    if (n > 0) memcpy(a->s + a->n, text, n);
    a->n += n;
    a->s[a->n] = 0;
}

static void append_z(str* a, const char* text) { append(a, text, strlen(text)); }

static void cut(str* a, size_t n) {
    if (n < a->n) {
        a->n = n;
        a->s[n] = 0;
    }
}

static str copy(const char* text, size_t n) {
    str a = {NULL, 0, 0};
    set(&a, text, n);
    return a;
}

static void push(list* l, const char* text, size_t n) {
    if (l->n == l->cap) {
        l->cap = l->cap ? l->cap * 2 : 16;
        l->v = (str*)grow(l->v, l->cap * sizeof(str));
    }
    l->v[l->n++] = copy(text, n);
}

static void push_size(sizes* l, size_t value) {
    if (l->n == l->cap) {
        l->cap = l->cap ? l->cap * 2 : 16;
        l->v = (size_t*)grow(l->v, l->cap * sizeof(size_t));
    }
    l->v[l->n++] = value;
}

/* ---- text helpers: ascii only, no locale ---- */

static int in_set(char c, const char* set_) { return c != 0 && strchr(set_, c) != NULL; }

static int starts_with(const char* text, size_t n, const char* prefix) {
    size_t p = strlen(prefix);
    return n >= p && memcmp(text, prefix, p) == 0;
}

static int equals(const char* text, size_t n, const char* other) {
    return n == strlen(other) && memcmp(text, other, n) == 0;
}

/* first position at or after from whose character is not in set */
static size_t verify(const char* text, size_t n, const char* set_, size_t from) {
    size_t k;
    for (k = from; k < n; k++) {
        if (!in_set(text[k], set_)) return k;
    }
    return NPOS;
}

static size_t len_trim(const char* text, size_t n) {
    while (n > 0 && text[n - 1] == ' ') n--;
    return n;
}

/* text[k, n) without the blanks around it: sets *begin and returns its length */
static size_t after(const char* text, size_t n, size_t k, const char** begin) {
    size_t end = len_trim(text, n);
    while (k < end && text[k] == ' ') k++;
    *begin = text + k;
    return k < end ? end - k : 0;
}

static void lower(char* text, size_t n) {
    size_t k;
    for (k = 0; k < n; k++) {
        if (text[k] >= 'A' && text[k] <= 'Z') text[k] = (char)(text[k] + 32);
    }
}

/* length of the name text starts with (0 if none). `$` is a flang extension */
static size_t name_length(const char* text, size_t n) {
    size_t k = verify(text, n, "abcdefghijklmnopqrstuvwxyz0123456789_$", 0);
    return k == NPOS ? n : k;
}

static int ends_in_backslash(const str* line) {
    size_t k = len_trim(line->s, line->n);
    return k > 0 && line->s[k - 1] == '\\';
}

static size_t find_char(const char* text, size_t n, char c, size_t from) {
    size_t k;
    for (k = from; k < n; k++) {
        if (text[k] == c) return k;
    }
    return NPOS;
}

static size_t find_text(const char* text, size_t n, const char* what) {
    size_t w = strlen(what), k;
    for (k = 0; k + w <= n; k++) {
        if (memcmp(text + k, what, w) == 0) return k;
    }
    return NPOS;
}

static void strip_bom(str* line) {
    if (starts_with(line->s, line->n, "\xEF\xBB\xBF")) set(line, line->s + 3, line->n - 3);
}

static void drop_cr(str* line) {
    if (line->n > 0 && line->s[line->n - 1] == '\r') cut(line, line->n - 1);
}

/* tabs, stray carriage returns, form feeds and non-breaking spaces are blanks */
static void blank_out(str* line) {
    size_t k;
    for (k = 0; k < line->n; k++) {
        unsigned char c = (unsigned char)line->s[k];
        if (c == 9 || c == 12 || c == 13) {
            line->s[k] = ' ';
        } else if (c == 160) {
            line->s[k] = ' ';
            if (k > 0 && (unsigned char)line->s[k - 1] == 194) line->s[k - 1] = ' ';
        }
    }
}

/* a preprocessor line. in fixed form a `#` in column 6 continues a statement */
static int is_directive(const str* line, int fixed) {
    size_t p = verify(line->s, line->n, " \t", 0);
    if (p == NPOS || line->s[p] != '#') return 0;
    return !(fixed && p == 5);
}

/* the way fortran compares character values: the shorter one is padded with
 * blanks. bytes compare unsigned */
static int compare(const str* a, const char* b, size_t bn) {
    size_t n = a->n < bn ? a->n : bn, k;
    int c = n > 0 ? memcmp(a->s, b, n) : 0;
    if (c != 0) return c;
    for (k = n; k < a->n; k++) {
        if (a->s[k] != ' ') return (unsigned char)a->s[k] < ' ' ? -1 : 1;
    }
    for (k = n; k < bn; k++) {
        if (b[k] != ' ') return (unsigned char)b[k] < ' ' ? 1 : -1;
    }
    return 0;
}

/* ---- files ---- */

/* the whole file, as bytes. 0 if it cannot be opened */
static int read_file(const char* path, str* data) {
    static char chunk[1 << 16];
    size_t got;
    FILE* f = fopen(path, "rb");
    if (f == NULL) return 0;
    set(data, "", 0);
    while ((got = fread(chunk, 1, sizeof chunk, f)) > 0) append(data, chunk, got);
    fclose(f);
    return 1;
}

/* the next record of data from *pos: text up to a \n. a last line without one counts */
static int next_record(const str* data, size_t* pos, str* line) {
    size_t nl;
    if (*pos >= data->n) return 0;
    nl = find_char(data->s, data->n, '\n', *pos);
    if (nl == NPOS) nl = data->n;
    set(line, data->s + *pos, nl - *pos);
    *pos = nl + 1;
    return 1;
}

static void write_file(const str* path, const str* text) {
    FILE* f = fopen(path->s, "wb");
    int ok;
    if (f == NULL) die2("cannot write ", path->s);
    ok = fwrite(text->s, 1, text->n, f) == text->n;
    ok = fclose(f) == 0 && ok;
    if (!ok) die2("cannot write ", path->s);
}

/* ---- paths ---- */

/* forward slashes, no `.` parts, `a/..` folded */
static str normalized(const char* path, size_t n) {
    str p = copy(path, n), out = copy("", 0);
    size_t start = 0, k;
    int absolute;
    for (k = 0; k < p.n; k++) {
        if (p.s[k] == '\\') p.s[k] = '/';
    }
    absolute = p.n > 0 && p.s[0] == '/';
    while (start < p.n) {
        size_t slash = find_char(p.s, p.n, '/', start);
        const char* part = p.s + start;
        size_t len;
        if (slash == NPOS) slash = p.n;
        len = slash - start;
        start = slash + 1;
        if (len == 0 || (len == 1 && part[0] == '.')) continue;
        if (len == 2 && part[0] == '.' && part[1] == '.' && out.n > 0) {
            size_t last = out.n;
            while (last > 0 && out.s[last - 1] != '/') last--;
            if (!equals(out.s + last, out.n - last, "..")) {
                cut(&out, last > 0 ? last - 1 : 0);
                continue;
            }
        }
        if (out.n > 0) append(&out, "/", 1);
        append(&out, part, len);
    }
    if (absolute) {
        str rooted = copy("/", 1);
        append(&rooted, out.s, out.n);
        free(out.s);
        out = rooted;
    }
    free(p.s);
    return out;
}

/* dir of includer joined with name, or dir joined with name */
static str joined(const char* dir, size_t dn, const char* name, size_t nn) {
    str raw = copy(dir, dn), out;
    if (dn > 0) append(&raw, "/", 1);
    append(&raw, name, nn);
    out = normalized(raw.s, raw.n);
    free(raw.s);
    return out;
}

static size_t dirname_length(const str* path) {
    size_t k = path->n;
    while (k > 0 && path->s[k - 1] != '/') k--;
    return k > 0 ? k - 1 : 0;
}

static const char* extension(const str* path) {
    size_t k = path->n;
    while (k > 0 && path->s[k - 1] != '.' && path->s[k - 1] != '/') k--;
    return k > 0 && path->s[k - 1] == '.' ? path->s + k : "";
}

static int is_fixed_form(const str* path) {
    const char* e = extension(path);
    return strcmp(e, "f") == 0 || strcmp(e, "F") == 0;
}

static int is_preprocessed(const str* path) {
    const char* e = extension(path);
    return strcmp(e, "F") == 0 || strcmp(e, "F90") == 0 || strcmp(e, "F95") == 0 || strcmp(e, "F03") == 0 ||
           strcmp(e, "F08") == 0;
}

/* ---- sorted lookup ---- */

/* stable merge sort: the indices of names in name order, equal names in
 * their first order. written out so no library sort decides a tie */
static size_t* sort_index(const list* names) {
    size_t n = names->n, width, lo, k;
    size_t* idx = (size_t*)grow(NULL, n * sizeof(size_t));
    size_t* tmp = (size_t*)grow(NULL, n * sizeof(size_t));
    for (k = 0; k < n; k++) idx[k] = k;
    for (width = 1; width < n; width *= 2) {
        size_t* swap;
        for (lo = 0; lo < n; lo += 2 * width) {
            size_t mid = lo + width < n ? lo + width : n;
            size_t hi = lo + 2 * width < n ? lo + 2 * width : n;
            size_t a = lo, b = mid;
            for (k = lo; k < hi; k++) {
                if (a < mid && (b >= hi || compare(&names->v[idx[b]], names->v[idx[a]].s, names->v[idx[a]].n) >= 0)) {
                    tmp[k] = idx[a++];
                } else {
                    tmp[k] = idx[b++];
                }
            }
        }
        swap = idx;
        idx = tmp;
        tmp = swap;
    }
    free(tmp);
    return idx;
}

/* position in sorted_idx of the first entry named key, NPOS if none */
static size_t find_first(const list* names, const size_t* sorted_idx, const char* key, size_t kn) {
    size_t found = NPOS, lo = 0, hi = names->n;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        int c = compare(&names->v[sorted_idx[mid]], key, kn);
        if (c < 0) {
            lo = mid + 1;
        } else {
            if (c == 0) found = mid;
            hi = mid;
        }
    }
    return found;
}

static int is_declared(const str* path) { return find_first(&files, files_sorted, path->s, path->n) != NPOS; }

/* ---- macros ---- */

/* what is known about a macro name */
#define UNDEFINED 0
#define DEFINED 1
#define UNKNOWN 2

typedef struct {
    str name, text, params; /* params: the parameter names, each followed by a comma */
    int kind, has_params;
} macro;

typedef struct {
    macro* v;
    size_t n, cap;
} macro_table;

/* target: from the params file. answers: what the compiler said about the
 * names it was asked. source: the state while one source is read, which
 * starts as target and follows #define and #undef */
static macro_table target_macros, answer_macros, source_macros;
/* names that a condition tested and nothing here decides */
static list asked;
/* an #include could not be read, so a name that source_macros lacks is unknown */
static int tainted = 0;
static size_t include_reads = 0;
/* 1, or UNKNOWN while the file being read was included from a branch that may be off */
static int outer_state = 1;
static str ask_path, answers_path;
static int has_ask = 0, has_answers = 0;

static int is_name_start(char c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'; }

static int is_name_char(char c) { return is_name_start(c) || (c >= '0' && c <= '9'); }

static macro* find_macro(const macro_table* t, const char* name, size_t n) {
    size_t k;
    for (k = 0; k < t->n; k++) {
        if (t->v[k].name.n == n && memcmp(t->v[k].name.s, name, n) == 0) return &t->v[k];
    }
    return NULL;
}

static void set_macro(macro_table* t, const char* name, size_t n, int kind, const char* text, size_t tn,
                      const char* params, size_t pn, int has_params) {
    macro* m = find_macro(t, name, n);
    if (m == NULL) {
        if (t->n == t->cap) {
            t->cap = t->cap ? t->cap * 2 : 16;
            t->v = (macro*)grow(t->v, t->cap * sizeof(macro));
        }
        m = &t->v[t->n++];
        memset(m, 0, sizeof(macro));
        set(&m->name, name, n);
    }
    m->kind = kind;
    m->has_params = has_params;
    set(&m->text, text, tn);
    set(&m->params, params, pn);
}

/* a source starts with the macros of the target */
static void start_source_macros(void) {
    size_t k;
    for (k = 0; k < source_macros.n; k++) {
        free(source_macros.v[k].name.s);
        free(source_macros.v[k].text.s);
        free(source_macros.v[k].params.s);
    }
    source_macros.n = 0;
    for (k = 0; k < target_macros.n; k++) {
        const macro* m = &target_macros.v[k];
        set_macro(&source_macros, m->name.s, m->name.n, m->kind, m->text.s, m->text.n, "", 0, 0);
    }
    tainted = 0;
    include_reads = 0;
    outer_state = 1;
}

static void ask(const char* name, size_t n) {
    size_t k;
    for (k = 0; k < asked.n; k++) {
        if (asked.v[k].n == n && memcmp(asked.v[k].s, name, n) == 0) return;
    }
    push(&asked, name, n);
}

/* DEFINED, UNDEFINED or UNKNOWN. a name that nothing decides is noted, so
 * that the compiler can be asked about it */
static int lookup(const char* name, size_t n, const macro** found) {
    const macro* m = find_macro(&source_macros, name, n);
    *found = m;
    if (m != NULL) {
        /* a #define or #undef on a branch that may be off: with the answers in
         * hand that branch can turn out to be off, and then the compiler decides */
        if (m->kind == UNKNOWN && find_macro(&answer_macros, name, n) == NULL) ask(name, n);
        return m->kind;
    }
    m = find_macro(&answer_macros, name, n);
    if (m == NULL) {
        /* asked also after an #include that was not read: with the answers in
         * hand that #include can turn out to sit in a branch that is off */
        ask(name, n);
        return UNKNOWN;
    }
    /* the file that was not read could have defined or undefined the name */
    if (tainted) return UNKNOWN;
    *found = m;
    return m->kind;
}

/* `define name`, `define name=text`: a -D of the target */
static void define_from_params(const char* value, size_t n) {
    size_t eq = find_char(value, n, '=', 0);
    if (eq == NPOS) {
        set_macro(&target_macros, value, n, DEFINED, "1", 1, "", 0, 0);
    } else {
        set_macro(&target_macros, value, eq, DEFINED, value + eq + 1, n - eq - 1, "", 0, 0);
    }
}

/* ---- #if expressions ---- */

/* an integer, or not known */
typedef struct {
    int known;
    long long v;
} value;

typedef struct {
    const char* s;
    size_t n, pos;
    int depth, bad;
} expr;

#define MAX_EXPANSION_DEPTH 16

static value evaluate(const char* text, size_t n, int depth);
static value ternary(expr* e);

static value unknown_value(void) {
    value r = {0, 0};
    return r;
}

static value known_value(long long v) {
    value r = {1, 0};
    r.v = v;
    return r;
}

/* blanks and c comments */
static void skip_blank(expr* e) {
    for (;;) {
        while (e->pos < e->n && (e->s[e->pos] == ' ' || e->s[e->pos] == '\t')) e->pos++;
        if (e->pos + 1 < e->n && e->s[e->pos] == '/' && e->s[e->pos + 1] == '*') {
            size_t k = e->pos + 2;
            while (k + 1 < e->n && !(e->s[k] == '*' && e->s[k + 1] == '/')) k++;
            e->pos = k + 1 < e->n ? k + 2 : e->n;
        } else if (e->pos + 1 < e->n && e->s[e->pos] == '/' && e->s[e->pos + 1] == '/') {
            e->pos = e->n;
        } else {
            return;
        }
    }
}

static int take(expr* e, char c) {
    skip_blank(e);
    if (e->pos >= e->n || e->s[e->pos] != c) return 0;
    e->pos++;
    return 1;
}

/* the text of a macro with arguments, with each parameter replaced */
static str substituted(const macro* m, const list* args) {
    str out = copy("", 0);
    const char* body = m->text.s;
    size_t k = 0;
    while (k < m->text.n) {
        if (is_name_start(body[k]) && (k == 0 || !is_name_char(body[k - 1]))) {
            size_t start = k, p = 0, index = 0, found = NPOS;
            while (k < m->text.n && is_name_char(body[k])) k++;
            while (p < m->params.n) {
                size_t q = find_char(m->params.s, m->params.n, ',', p);
                if (q - p == k - start && memcmp(m->params.s + p, body + start, k - start) == 0) {
                    found = index;
                    break;
                }
                p = q + 1;
                index++;
            }
            if (found != NPOS && found < args->n) {
                append(&out, "(", 1);
                append(&out, args->v[found].s, args->v[found].n);
                append(&out, ")", 1);
            } else {
                append(&out, body + start, k - start);
            }
        } else {
            append(&out, body + k, 1);
            k++;
        }
    }
    return out;
}

static value number(expr* e) {
    unsigned long long v = 0;
    unsigned base = 10;
    if (e->s[e->pos] == '0' && e->pos + 1 < e->n && (e->s[e->pos + 1] == 'x' || e->s[e->pos + 1] == 'X')) {
        base = 16;
        e->pos += 2;
    } else if (e->s[e->pos] == '0') {
        base = 8;
    }
    for (; e->pos < e->n; e->pos++) {
        char c = e->s[e->pos];
        unsigned digit;
        if (c >= '0' && c <= '9') {
            digit = (unsigned)(c - '0');
        } else if (base == 16 && c >= 'a' && c <= 'f') {
            digit = (unsigned)(c - 'a') + 10;
        } else if (base == 16 && c >= 'A' && c <= 'F') {
            digit = (unsigned)(c - 'A') + 10;
        } else {
            break;
        }
        if (digit >= base) e->bad = 1;
        v = v * base + digit;
    }
    while (e->pos < e->n && in_set(e->s[e->pos], "uUlL")) e->pos++;
    /* 1.5 or 1e3: not an integer */
    if (e->pos < e->n && (is_name_char(e->s[e->pos]) || e->s[e->pos] == '.')) e->bad = 1;
    return known_value((long long)v);
}

/* defined(x), a macro, or a macro with arguments */
static value name_value(expr* e) {
    size_t start = e->pos, n;
    const macro* m;
    int kind;
    while (e->pos < e->n && is_name_char(e->s[e->pos])) e->pos++;
    n = e->pos - start;
    if (n == 7 && memcmp(e->s + start, "defined", 7) == 0) {
        int paren = take(e, '(');
        size_t at;
        skip_blank(e);
        at = e->pos;
        while (e->pos < e->n && is_name_char(e->s[e->pos])) e->pos++;
        n = e->pos - at;
        if (n == 0 || (paren && !take(e, ')'))) {
            e->bad = 1;
            return unknown_value();
        }
        kind = lookup(e->s + at, n, &m);
        return kind == UNKNOWN ? unknown_value() : known_value(kind == DEFINED);
    }
    kind = lookup(e->s + start, n, &m);
    skip_blank(e);
    if (e->pos < e->n && e->s[e->pos] == '(') {
        /* the arguments, each up to a comma on the first level */
        list args = {NULL, 0, 0};
        size_t level = 0, from = e->pos + 1, k;
        value result = unknown_value();
        int closed = 0;
        for (; e->pos < e->n && !closed; e->pos++) {
            char c = e->s[e->pos];
            if (c == '(') {
                level++;
            } else if (c == ')') {
                level--;
                if (level == 0) {
                    push(&args, e->s + from, e->pos - from);
                    closed = 1;
                }
            } else if (c == ',' && level == 1) {
                push(&args, e->s + from, e->pos - from);
                from = e->pos + 1;
            }
        }
        if (!closed) e->bad = 1;
        if (closed && kind == DEFINED && m->has_params && e->depth < MAX_EXPANSION_DEPTH) {
            str body = substituted(m, &args);
            result = evaluate(body.s, body.n, e->depth + 1);
            free(body.s);
        }
        for (k = 0; k < args.n; k++) free(args.v[k].s);
        free(args.v);
        return result;
    }
    if (kind == UNKNOWN) return unknown_value();
    if (kind == UNDEFINED) return known_value(0); /* as cpp reads a name that is no macro */
    if (m->has_params || m->text.n == 0 || e->depth >= MAX_EXPANSION_DEPTH) return unknown_value();
    return evaluate(m->text.s, m->text.n, e->depth + 1);
}

static value unary(expr* e) {
    value v;
    char c;
    skip_blank(e);
    if (e->pos >= e->n) {
        e->bad = 1;
        return unknown_value();
    }
    c = e->s[e->pos];
    if (c == '(') {
        e->pos++;
        v = ternary(e);
        if (!take(e, ')')) e->bad = 1;
        return v;
    }
    if (c == '!' || c == '-' || c == '+' || c == '~') {
        e->pos++;
        v = unary(e);
        if (v.known && c == '!') v.v = !v.v;
        if (v.known && c == '-') v.v = (long long)(0 - (unsigned long long)v.v);
        if (v.known && c == '~') v.v = ~v.v;
        return v;
    }
    if (c >= '0' && c <= '9') return number(e);
    if (is_name_start(c)) return name_value(e);
    e->bad = 1;
    return unknown_value();
}

/* the operator of this level at the cursor, 0 if there is none */
static int binary_operator(expr* e, int level) {
    char a, b;
    int op = 0, width = 1;
    skip_blank(e);
    a = e->pos < e->n ? e->s[e->pos] : 0;
    b = e->pos + 1 < e->n ? e->s[e->pos + 1] : 0;
    if (level == 0 && a == '|' && b == '|') {
        op = 'O';
        width = 2;
    } else if (level == 1 && a == '&' && b == '&') {
        op = 'A';
        width = 2;
    } else if (level == 2 && a == '|' && b != '|') {
        op = '|';
    } else if (level == 3 && a == '^') {
        op = '^';
    } else if (level == 4 && a == '&' && b != '&') {
        op = '&';
    } else if (level == 5 && (a == '=' || a == '!') && b == '=') {
        op = a == '=' ? 'E' : 'N';
        width = 2;
    } else if (level == 6 && (a == '<' || a == '>') && b == '=') {
        op = a == '<' ? 'l' : 'g';
        width = 2;
    } else if (level == 6 && (a == '<' || a == '>') && b != a) {
        op = a;
    } else if (level == 7 && (a == '<' || a == '>') && b == a) {
        op = a == '<' ? 'L' : 'R';
        width = 2;
    } else if (level == 8 && (a == '+' || a == '-')) {
        op = a;
    } else if (level == 9 && (a == '*' || a == '/' || a == '%')) {
        op = a;
    }
    if (op != 0) e->pos += (size_t)width;
    return op;
}

static value apply(int op, value x, value y) {
    unsigned long long ux = (unsigned long long)x.v, uy = (unsigned long long)y.v;
    if (op == 'A') {
        if ((x.known && x.v == 0) || (y.known && y.v == 0)) return known_value(0);
        return x.known && y.known ? known_value(1) : unknown_value();
    }
    if (op == 'O') {
        if ((x.known && x.v != 0) || (y.known && y.v != 0)) return known_value(1);
        return x.known && y.known ? known_value(0) : unknown_value();
    }
    if (!x.known || !y.known) return unknown_value();
    switch (op) {
    case '|':
        return known_value(x.v | y.v);
    case '^':
        return known_value(x.v ^ y.v);
    case '&':
        return known_value(x.v & y.v);
    case 'E':
        return known_value(x.v == y.v);
    case 'N':
        return known_value(x.v != y.v);
    case '<':
        return known_value(x.v < y.v);
    case 'l':
        return known_value(x.v <= y.v);
    case '>':
        return known_value(x.v > y.v);
    case 'g':
        return known_value(x.v >= y.v);
    case 'L':
        return y.v < 0 || y.v > 62 ? unknown_value() : known_value((long long)(ux << y.v));
    case 'R':
        return y.v < 0 || y.v > 62 || x.v < 0 ? unknown_value() : known_value(x.v >> y.v);
    case '+':
        return known_value((long long)(ux + uy));
    case '-':
        return known_value((long long)(ux - uy));
    case '*':
        return known_value((long long)(ux * uy));
    case '/':
    case '%':
        if (y.v == 0 || (y.v == -1 && x.v == LLONG_MIN)) return unknown_value();
        return known_value(op == '/' ? x.v / y.v : x.v % y.v);
    }
    return unknown_value();
}

static value binary(expr* e, int level) {
    value left;
    int op;
    if (level == 10) return unary(e);
    left = binary(e, level + 1);
    while (!e->bad && (op = binary_operator(e, level)) != 0) left = apply(op, left, binary(e, level + 1));
    return left;
}

static value ternary(expr* e) {
    value c = binary(e, 0), a, b;
    if (!take(e, '?')) return c;
    a = ternary(e);
    if (!take(e, ':')) {
        e->bad = 1;
        return unknown_value();
    }
    b = ternary(e);
    if (!c.known) return a.known && b.known && a.v == b.v ? a : unknown_value();
    return c.v ? a : b;
}

/* the value of a #if expression. a shape this does not read is not known */
static value evaluate(const char* text, size_t n, int depth) {
    expr e;
    value v;
    e.s = text;
    e.n = n;
    e.pos = 0;
    e.depth = depth;
    e.bad = 0;
    v = ternary(&e);
    skip_blank(&e);
    return e.bad || e.pos < e.n ? unknown_value() : v;
}

/* ---- conditions ---- */

#define MAX_CONDITION_DEPTH 64

typedef struct {
    int state; /* of the branch being read: 1 on, 0 off, UNKNOWN may be either */
    int taken; /* this branch or one before it is known to be the one */
    int maybe; /* a branch before this one may be the one */
} frame;

/* the open #if groups of one file */
typedef struct {
    frame v[MAX_CONDITION_DEPTH];
    size_t n, deeper;
} conditions;

/* 1: the line counts. 0: it does not. UNKNOWN: it may, so it is read, as
 * every line was before the scanner read conditions */
static int reading(const conditions* c) {
    int result = outer_state;
    size_t k;
    for (k = 0; k < c->n; k++) {
        if (c->v[k].state == 0) return 0;
        if (c->v[k].state == UNKNOWN) result = UNKNOWN;
    }
    return c->deeper > 0 ? UNKNOWN : result;
}

/* #if, #ifdef, #ifndef, #elif, #else, #endif */
/* the value of the condition on a #if, #ifdef, #ifndef, #elif or #else line */
static value condition_value(const char* word, size_t wn, const char* rest, size_t rn, int continued) {
    const macro* m;
    size_t n = 0;
    int kind;
    if (equals(word, wn, "else")) return known_value(1);
    if (continued) return unknown_value(); /* over several lines: not read */
    if (equals(word, wn, "if") || equals(word, wn, "elif")) return evaluate(rest, rn, 0);
    while (n < rn && is_name_char(rest[n])) n++;
    kind = n > 0 ? lookup(rest, n, &m) : UNKNOWN;
    return kind == UNKNOWN ? unknown_value() : known_value((kind == DEFINED) == equals(word, wn, "ifdef"));
}

static void condition_line(conditions* c, const char* word, size_t wn, const char* rest, size_t rn, int continued) {
    value v;
    frame* f;
    int outer;
    if (equals(word, wn, "endif")) {
        if (c->deeper > 0) {
            c->deeper--;
        } else if (c->n > 0) {
            c->n--;
        }
        return;
    }
    if (word[0] == 'i') {
        if (c->n == MAX_CONDITION_DEPTH) {
            c->deeper++;
            return;
        }
        outer = reading(c);
        f = &c->v[c->n++];
        f->maybe = 0;
        if (outer == 0) {
            /* nothing in here counts, so its condition is not read either */
            f->state = 0;
            f->taken = 1;
            return;
        }
        v = condition_value(word, wn, rest, rn, continued);
        if (!v.known) {
            f->state = UNKNOWN;
            f->taken = 0;
            f->maybe = 1;
        } else {
            f->state = v.v != 0;
            f->taken = v.v != 0;
        }
        return;
    }
    if (c->deeper > 0 || c->n == 0) return;
    f = &c->v[c->n - 1];
    c->n--;
    outer = reading(c);
    c->n++;
    if (outer == 0 || f->taken) {
        f->state = 0;
        f->taken = 1;
        return;
    }
    v = condition_value(word, wn, rest, rn, continued);
    if (!v.known) {
        f->state = UNKNOWN;
        f->maybe = 1;
    } else if (v.v != 0) {
        /* the one, unless a branch before it was */
        f->state = f->maybe ? UNKNOWN : 1;
        f->taken = 1;
    } else {
        f->state = 0;
    }
}

/* #define name text, #define name(a, b) text */
static void define_line(const char* rest, size_t rn, int state, int continued) {
    const char* text;
    size_t n = 0, tn;
    while (n < rn && is_name_char(rest[n])) n++;
    if (n == 0 || !is_name_start(rest[0])) return;
    if (state != 1 || continued) {
        /* on a branch that may be off, or over several lines: not known from here on */
        set_macro(&source_macros, rest, n, UNKNOWN, "", 0, "", 0, 0);
    } else if (n < rn && rest[n] == '(') {
        str params = copy("", 0);
        size_t close = find_char(rest, rn, ')', n), k = n + 1;
        if (close == NPOS) {
            set_macro(&source_macros, rest, n, UNKNOWN, "", 0, "", 0, 0);
        } else {
            while (k < close) {
                size_t start;
                while (k < close && rest[k] == ' ') k++;
                start = k;
                while (k < close && is_name_char(rest[k])) k++;
                if (k > start) {
                    append(&params, rest + start, k - start);
                    append(&params, ",", 1);
                }
                while (k < close && rest[k] != ',') k++;
                k++;
            }
            tn = after(rest, rn, close + 1, &text);
            set_macro(&source_macros, rest, n, DEFINED, text, tn, params.s, params.n, 1);
        }
        free(params.s);
    } else {
        tn = after(rest, rn, n, &text);
        set_macro(&source_macros, rest, n, DEFINED, text, tn, "", 0, 0);
    }
}

/* the name that a use or module name stands for, if it is a macro whose text
 * is one name. lowered, as fortran names are here */
static int macro_stands_for(const char* text, size_t n, str* out) {
    int step, changed = 0;
    set(out, text, n);
    for (step = 0; step < MAX_EXPANSION_DEPTH; step++) {
        const macro* m = find_macro(&source_macros, out->s, out->n);
        size_t k = 0;
        if (m == NULL || m->kind != DEFINED || m->has_params || m->text.n == 0 || !is_name_start(m->text.s[0])) break;
        while (k < m->text.n && is_name_char(m->text.s[k])) k++;
        if (k != m->text.n || (k == out->n && memcmp(m->text.s, out->s, k) == 0)) break;
        set(out, m->text.s, m->text.n);
        changed = 1;
    }
    if (changed) lower(out->s, out->n);
    return changed;
}

/* ---- params ---- */

static void set_option(const char* value, size_t n) {
    if (equals(value, n, "openmp")) {
        openmp = 1;
    } else if (equals(value, n, "d-lines-as-code")) {
        d_lines_as_code = 1;
    } else if (equals(value, n, "cpp")) {
        cpp_everywhere = 1;
    } else if (starts_with(value, n, "fixed-line-length ")) {
        size_t k = 18, digits = 0, number = 0;
        while (k < n && value[k] == ' ') k++;
        for (; k < n && value[k] >= '0' && value[k] <= '9' && digits < 9; k++, digits++) {
            number = number * 10 + (size_t)(value[k] - '0');
        }
        if (digits == 0) die2("bad option: ", value);
        fixed_line_length = number;
    } else {
        die2("unknown option: ", value);
    }
}

static void read_params(const char* params) {
    str data = {NULL, 0, 0}, line = {NULL, 0, 0};
    size_t pos = 0, k;
    int first = 1;
    if (!read_file(params, &data)) die2("cannot open ", params);
    while (next_record(&data, &pos, &line)) {
        size_t blank, vn;
        const char* value;
        str path;
        if (first) strip_bom(&line);
        first = 0;
        drop_cr(&line);
        cut(&line, len_trim(line.s, line.n));
        if (line.n == 0) continue;
        blank = find_char(line.s, line.n, ' ', 0);
        value = blank == NPOS ? "" : line.s + blank + 1;
        vn = blank == NPOS ? 0 : line.n - blank - 1;
        if (blank == NPOS) blank = line.n;
        if (equals(line.s, blank, "order")) {
            set(&order_path, value, vn);
            has_order = 1;
        } else if (equals(line.s, blank, "empty")) {
            set(&empty_path, value, vn);
            has_empty = 1;
        } else if (equals(line.s, blank, "dump")) {
            set(&dump_path, value, vn);
            has_dump = 1;
        } else if (equals(line.s, blank, "src") || equals(line.s, blank, "file") ||
                   equals(line.s, blank, "include")) {
            path = normalized(value, vn);
            push(line.s[0] == 's' ? &srcs : line.s[0] == 'f' ? &files : &include_dirs, path.s, path.n);
            free(path.s);
        } else if (equals(line.s, blank, "option")) {
            set_option(value, vn);
        } else if (equals(line.s, blank, "define")) {
            define_from_params(value, vn);
        } else if (equals(line.s, blank, "undefine")) {
            set_macro(&target_macros, value, vn, UNDEFINED, "", 0, "", 0, 0);
        } else if (equals(line.s, blank, "ask")) {
            set(&ask_path, value, vn);
            has_ask = 1;
        } else if (equals(line.s, blank, "answers")) {
            set(&answers_path, value, vn);
            has_answers = 1;
        } else {
            die2("unknown params line: ", line.s);
        }
    }
    if (!has_ask && (!has_order || !has_empty)) die2("params file needs an `order` and an `empty` line", "");
    /* sources can be included too */
    for (k = 0; k < srcs.n; k++) push(&files, srcs.v[k].s, srcs.v[k].n);
    files_sorted = sort_index(&files);
    free(data.s);
    free(line.s);
}

/* ---- scanning ---- */

static void scan_file(size_t owner, const str* path, int fixed_form, int preprocessed, int depth);

#define MAX_INCLUDE_READS 4096

/* a second read of a file finds the same modules and uses again. not so under
 * the preprocessor: the macros can differ by then, so the file is read again,
 * up to a limit that stops a ring of includes */
static void scan_once(size_t owner, const str* file, int fixed, int preprocessed, int depth) {
    size_t j;
    if (preprocessed) {
        if (include_reads++ >= MAX_INCLUDE_READS) {
            tainted = 1;
            return;
        }
    } else {
        for (j = 0; j < included.n; j++) {
            if (included.v[j].n == file->n && memcmp(included.v[j].s, file->s, file->n) == 0) return;
        }
        push(&included, file->s, file->n);
    }
    scan_file(owner, file, fixed, preprocessed, depth + 1);
}

/* reads an included file into the includer's source, if it is a declared file.
 * an undeclared or missing one is skipped: the compile reports it. returns
 * whether the file is a declared one */
static int include_file(size_t owner, const str* includer, const char* name, size_t nn, int near_includer, int fixed,
                         int preprocessed, int depth) {
    str candidate;
    size_t k;
    if (depth >= MAX_INCLUDE_DEPTH) return 0;
    candidate = normalized(name, nn);
    if ((candidate.n > 0 && candidate.s[0] == '/') || find_char(candidate.s, candidate.n, ':', 0) == 1) {
        int declared = is_declared(&candidate);
        if (declared) scan_once(owner, &candidate, fixed, preprocessed, depth);
        free(candidate.s);
        return declared;
    }
    free(candidate.s);
    if (near_includer) {
        candidate = joined(includer->s, dirname_length(includer), name, nn);
        if (is_declared(&candidate)) {
            scan_once(owner, &candidate, fixed, preprocessed, depth);
            free(candidate.s);
            return 1;
        }
        free(candidate.s);
    }
    for (k = 0; k < include_dirs.n; k++) {
        candidate = joined(include_dirs.v[k].s, include_dirs.v[k].n, name, nn);
        if (is_declared(&candidate)) {
            scan_once(owner, &candidate, fixed, preprocessed, depth);
            free(candidate.s);
            return 1;
        }
        free(candidate.s);
    }
    return 0;
}

/* a preprocessor line. #include "file" (searched next to the includer first)
 * or #include <file> in any source; conditions and macros in a source that the
 * compiler preprocesses */
static void directive(size_t owner, const str* path, const str* raw, int fixed, int preprocessed, int depth,
                      conditions* c) {
    str line = copy(raw->s, raw->n);
    const char *text, *rest;
    size_t hash, tn, wn = 0, rn, close;
    int continued = ends_in_backslash(raw), state, found = 0, saved;
    char word[8];
    blank_out(&line);
    hash = find_char(line.s, line.n, '#', 0);
    tn = after(line.s, line.n, hash + 1, &text);
    while (wn < tn && wn < 8 && ((text[wn] >= 'a' && text[wn] <= 'z') || (text[wn] >= 'A' && text[wn] <= 'Z'))) wn++;
    if (wn == 0 || wn == 8) {
        free(line.s);
        return;
    }
    memcpy(word, text, wn);
    lower(word, wn);
    rn = after(text, tn, wn, &rest);
    state = preprocessed ? reading(c) : 1;
    if (preprocessed && (equals(word, wn, "if") || equals(word, wn, "ifdef") || equals(word, wn, "ifndef") ||
                         equals(word, wn, "elif") || equals(word, wn, "else") || equals(word, wn, "endif"))) {
        condition_line(c, word, wn, rest, rn, continued);
    } else if (state == 0) {
        /* on a branch that is off */
    } else if (preprocessed && equals(word, wn, "define")) {
        define_line(rest, rn, state, continued);
    } else if (preprocessed && equals(word, wn, "undef")) {
        size_t n = 0;
        while (n < rn && is_name_char(rest[n])) n++;
        if (n > 0) set_macro(&source_macros, rest, n, state == 1 ? UNDEFINED : UNKNOWN, "", 0, "", 0, 0);
    } else if (equals(word, wn, "include")) {
        /* `#include NAME`: the file is the text of the macro */
        str named = {NULL, 0, 0};
        int step;
        for (step = 0; preprocessed && step < MAX_EXPANSION_DEPTH && rn > 0 && is_name_start(rest[0]); step++) {
            const macro* m;
            size_t n = 0;
            while (n < rn && is_name_char(rest[n])) n++;
            if (len_trim(rest, rn) != n) break;
            m = find_macro(&source_macros, rest, n);
            if (m == NULL || m->kind != DEFINED || m->has_params) break;
            /* a copy: the read of the file can move the table */
            set(&named, m->text.s, m->text.n);
            rn = after(named.s, named.n, 0, &rest);
        }
        if (rn >= 3 && (rest[0] == '"' || rest[0] == '<')) {
            close = find_char(rest, rn, rest[0] == '"' ? '"' : '>', 1);
            if (close != NPOS && close >= 2) {
                saved = outer_state;
                outer_state = state;
                found = include_file(owner, path, rest + 1, close - 1, rest[0] == '"', fixed, preprocessed, depth);
                outer_state = saved;
            }
        }
        /* a file this did not read can define anything */
        if (preprocessed && !found) tainted = 1;
        free(named.s);
    }
    free(line.s);
}

static int is_procedure_word(const char* name, size_t n) {
    return starts_with(name, n, "procedure") || starts_with(name, n, "subroutine") ||
           starts_with(name, n, "function") || starts_with(name, n, "pure") || starts_with(name, n, "impure") ||
           starts_with(name, n, "elemental") || starts_with(name, n, "recursive") ||
           starts_with(name, n, "non_recursive") || starts_with(name, n, "simple");
}

static void add_provide(size_t owner, const str* name, const str* origin) {
    push(&provide_name, name->s, name->n);
    push(&provide_origin, origin->s, origin->n);
    push_size(&provide_owner, owner);
}

static void add_need(size_t owner, const char* name, size_t n) {
    push(&need_name, name, n);
    push_size(&need_owner, owner);
}

/* one statement: text[begin, end) */
static void statement(size_t owner, const str* path, const str* text, size_t begin, size_t end, int fixed,
                      int preprocessed, int depth) {
    size_t first = begin, last = end, n = 0, rn;
    const char* rest;
    str original, low, name = {NULL, 0, 0};
    while (first < last && text->s[first] == ' ') first++;
    if (first == last) return;
    while (text->s[last - 1] == ' ') last--;
    /* a statement label */
    while (first + n < last && text->s[first + n] >= '0' && text->s[first + n] <= '9') n++;
    if (n > 0 && n <= 5 && first + n < last && text->s[first + n] == ' ') {
        first += n;
        while (text->s[first] == ' ') first++;
    }
    /* module, submodule, use, include: nothing else needs a copy (a data
     * statement can run over thousands of lines) */
    if (!in_set(text->s[first], "msuiMSUI")) return;
    original = copy(text->s + first, last - first);
    low = copy(original.s, original.n);
    lower(low.s, low.n);

    if (starts_with(low.s, low.n, "module") && low.n > 6) {
        /* `module x` and nothing after it. `module procedure x`, `module function f()`
         * and friends have more words and are not module statements. the name can be
         * glued to the keyword: fixed form ignores blanks, and flang reads free-form
         * `module&` + `&x` as `module x`. glued, it can also be the next keyword */
        rn = after(low.s, low.n, 6, &rest);
        n = name_length(rest, rn);
        if (n != 0 && n == rn && !(low.s[6] != ' ' && is_procedure_word(rest, rn))) {
            if (!preprocessed || !macro_stands_for(original.s + (rest - low.s), rn, &name)) set(&name, rest, rn);
            add_provide(owner, &name, path);
        }
    } else if (starts_with(low.s, low.n, "submodule")) {
        /* submodule (parent) x   or   submodule (parent:ancestor) x */
        size_t close, in, colon;
        const char *inside, *sub;
        rn = after(low.s, low.n, 9, &rest);
        close = find_char(rest, rn, ')', 0);
        if (rn > 0 && rest[0] == '(' && close != NPOS) {
            in = after(rest, close, 1, &inside);
            rn = after(rest, rn, close + 1, &sub);
            n = name_length(sub, rn);
            colon = find_char(inside, in, ':', 0);
            if (n != 0 && colon == NPOS) {
                add_need(owner, inside, in);
                set(&name, inside, in);
                append(&name, ":", 1);
                append(&name, sub, n);
                add_provide(owner, &name, path);
            } else if (n != 0) {
                const char* ancestor;
                size_t parent = len_trim(inside, colon), an = after(inside, in, colon + 1, &ancestor);
                add_need(owner, inside, parent);
                set(&name, inside, parent);
                append(&name, ":", 1);
                append(&name, ancestor, an);
                add_need(owner, name.s, name.n);
                set(&name, inside, parent);
                append(&name, ":", 1);
                append(&name, sub, n);
                add_provide(owner, &name, path);
            }
        }
    } else if (starts_with(low.s, low.n, "use") && low.n > 3) {
        /* use x   use :: x   use, non_intrinsic :: x   (intrinsic ones are the compiler's) */
        int separated = in_set(low.s[3], " ,:"), ok = 1;
        if (!separated && !in_set(low.s[3], "abcdefghijklmnopqrstuvwxyz_")) ok = 0;
        rn = after(low.s, low.n, 3, &rest);
        if (ok && rn > 0 && rest[0] == ',') {
            size_t colons = find_text(rest, rn, "::");
            if (colons == NPOS) {
                ok = 0;
            } else {
                if (find_text(rest, colons + 1, "intrinsic") != NPOS &&
                    find_text(rest, colons + 1, "non_intrinsic") == NPOS)
                    ok = 0;
                rn = after(rest, rn, colons + 2, &rest);
            }
        } else if (ok && starts_with(rest, rn, "::")) {
            rn = after(rest, rn, 2, &rest);
        } else if (ok && rn > 0 && rest[0] == ':') {
            ok = 0; /* a construct named use */
        }
        n = ok ? name_length(rest, rn) : 0;
        if (n != 0) {
            /* only the name, or the name and its only/rename list. glued to the
             * keyword (`usex`) it could be a variable in a list, so the list must
             * look like one */
            const char *tail, *list_;
            size_t tn = after(rest, rn, n, &tail);
            if (tn > 0) {
                size_t ln = after(tail, tn, 1, &list_);
                if (tail[0] != ',') ok = 0;
                if (!separated && !(starts_with(list_, ln, "only") || find_text(tail, tn, "=>") != NPOS)) ok = 0;
            }
            if (ok && preprocessed && macro_stands_for(original.s + (rest - low.s), n, &name)) {
                add_need(owner, name.s, name.n);
            } else if (ok) {
                add_need(owner, rest, n);
            }
        }
    } else if (starts_with(low.s, low.n, "include")) {
        /* include 'file', read in place in this file's form */
        const char* tail;
        rn = after(original.s, original.n, 7, &rest);
        if (rn >= 3 && (rest[0] == '\'' || rest[0] == '"')) {
            size_t close = find_char(rest, rn, rest[0], 1);
            if (close != NPOS && close >= 2 && after(rest, rn, close + 1, &tail) == 0) {
                str file = copy(rest + 1, close - 1);
                include_file(owner, path, file.s, file.n, 1, fixed, preprocessed, depth);
                free(file.s);
            }
        }
    }
    free(original.s);
    free(low.s);
    free(name.s);
}

/* one logical line: its statements, split at `;` outside quotes */
static void statements(size_t owner, const str* path, const str* text, int fixed, int preprocessed, int depth) {
    char quote = ' ';
    size_t start = 0, k;
    for (k = 0; k < text->n; k++) {
        char c = text->s[k];
        if (quote == ' ') {
            if (c == ';') {
                statement(owner, path, text, start, k, fixed, preprocessed, depth);
                start = k + 1;
            } else if (c == '\'' || c == '"') {
                quote = c;
            }
        } else if (c == quote) {
            quote = ' ';
        }
    }
    statement(owner, path, text, start, text->n, fixed, preprocessed, depth);
}

/* appends the code of text[from, ...), up to a comment outside quotes. in free
 * form a trailing & continues the statement */
static int append_code(str* statement_text, const str* text, size_t from, char* quote, int free_form) {
    size_t stop = text->n, last, k;
    int continued = 0;
    for (k = from; k < text->n; k++) {
        char c = text->s[k];
        if (*quote == ' ') {
            if (c == '!') {
                stop = k;
                break;
            } else if (c == '\'' || c == '"') {
                *quote = c;
            }
        } else if (c == *quote) {
            *quote = ' ';
        }
    }
    last = stop;
    while (last > from && text->s[last - 1] == ' ') last--;
    if (free_form && last > from && text->s[last - 1] == '&') {
        continued = 1;
        last--;
    }
    append(statement_text, text->s + from, last - from);
    return continued;
}

/* dec tab format: a tab in columns 1-6 ends the label field; a digit 1-9
 * after it is the continuation column */
static void expand_tab_field(str* line) {
    size_t t = 0, width, k;
    str out;
    while (t < 6 && t < line->n && line->s[t] != '\t') t++;
    if (t == 6 || t == line->n) return;
    if (verify(line->s, t, " 0123456789", 0) != NPOS) return;
    width = t + 1 < line->n && in_set(line->s[t + 1], "123456789") ? 5 : 6;
    out = copy(line->s, t);
    for (k = t; k < width; k++) append(&out, " ", 1);
    append(&out, line->s + t + 1, line->n - t - 1);
    set(line, out.s, out.n);
    free(out.s);
}

/* c$ / *$ / !$ in columns 1-2, then blanks or digits up to column 5 */
static int is_fixed_sentinel(const str* line) {
    size_t k;
    if (line->n < 2 || !in_set(line->s[0], "cC*!") || line->s[1] != '$') return 0;
    for (k = 2; k < 5 && k < line->n; k++) {
        if (!in_set(line->s[k], " 0123456789")) return 0;
    }
    return 1;
}

/* free form `!$ ` or `!$&` starts an openmp conditional line, not `!$omp` */
static void free_sentinel(str* line) {
    size_t p = verify(line->s, line->n, " ", 0);
    if (p == NPOS || p + 1 >= line->n) return;
    if (line->s[p] != '!' || line->s[p + 1] != '$') return;
    if (p + 2 < line->n && line->s[p + 2] != ' ' && line->s[p + 2] != '&') return;
    line->s[p] = ' ';
    line->s[p + 1] = ' ';
}

/* `dir$ fixed` / `dir$ free` (also dec$) after the comment character */
static int read_form_switch(const char* text, size_t n, int fixed) {
    char word[4];
    const char* rest;
    size_t rn, k;
    n = len_trim(text, n);
    if (n < 4) return fixed;
    memcpy(word, text, 4);
    lower(word, 4);
    if (memcmp(word, "dir$", 4) != 0 && memcmp(word, "dec$", 4) != 0) return fixed;
    rn = after(text, n, 4, &rest);
    if (rn == 5 || rn == 4) {
        char low[5];
        for (k = 0; k < rn; k++) low[k] = rest[k];
        lower(low, rn);
        if (rn == 5 && memcmp(low, "fixed", 5) == 0) return 1;
        if (rn == 4 && memcmp(low, "free", 4) == 0) return 0;
    }
    return fixed;
}

static void scan_file(size_t owner, const str* path, int fixed_form, int preprocessed, int depth) {
    str data = {NULL, 0, 0}, line = {NULL, 0, 0}, more = {NULL, 0, 0}, pending_text = {NULL, 0, 0};
    size_t pos = 0;
    int fixed = fixed_form, pending = 0, in_directive = 0, first_record = 1;
    char quote = ' ';
    conditions cond;
    cond.n = 0;
    cond.deeper = 0;
    if (!read_file(path->s, &data)) {
        if (depth == 0) die2("cannot open ", path->s);
        return; /* an include that cannot be read: the compiler will say so */
    }
    set(&pending_text, "", 0);
    while (next_record(&data, &pos, &line)) {
        size_t first;
        if (first_record) strip_bom(&line);
        first_record = 0;
        drop_cr(&line);

        /* a directive, and the lines it continues with a trailing backslash */
        if (in_directive) {
            in_directive = ends_in_backslash(&line);
            continue;
        }
        if (is_directive(&line, fixed)) {
            /* cpp joins a line that ends in a backslash with the next one */
            while (preprocessed && ends_in_backslash(&line)) {
                cut(&line, len_trim(line.s, line.n) - 1);
                if (!next_record(&data, &pos, &more)) break;
                drop_cr(&more);
                append(&line, more.s, more.n);
            }
            in_directive = ends_in_backslash(&line);
            directive(owner, path, &line, fixed, preprocessed, depth, &cond);
            continue;
        }
        /* a line on a branch that the macros turn off */
        if (preprocessed && reading(&cond) == 0) continue;
        /* cpp joins a line that ends in a backslash with the next one */
        if (preprocessed) {
            while (ends_in_backslash(&line)) {
                cut(&line, len_trim(line.s, line.n) - 1);
                if (!next_record(&data, &pos, &more)) break;
                drop_cr(&more);
                append(&line, more.s, more.n);
            }
        }

        if (fixed) {
            size_t label_end, start;
            int continuation;
            expand_tab_field(&line);
            blank_out(&line);
            if (line.n > 0) {
                if (openmp && is_fixed_sentinel(&line)) {
                    line.s[0] = ' ';
                    line.s[1] = ' ';
                } else if (d_lines_as_code && in_set(line.s[0], "dD")) {
                    line.s[0] = ' ';
                } else if (in_set(line.s[0], "cC*!%dD")) {
                    /* a comment line, maybe `!dir$ free` */
                    int switched = fixed;
                    if (in_set(line.s[0], "cC*!")) switched = read_form_switch(line.s + 1, line.n - 1, fixed);
                    if (switched != fixed) {
                        if (pending) statements(owner, path, &pending_text, fixed, preprocessed, depth);
                        pending = 0;
                        fixed = switched;
                    }
                    continue;
                }
            }
            if (fixed_line_length > 0 && line.n > fixed_line_length) cut(&line, fixed_line_length);
            first = verify(line.s, line.n, " ", 0);
            if (first == NPOS) continue;
            if (line.s[first] == '!' && first != 5) continue;
            while (line.n < 6) append(&line, " ", 1);
            /* a continuation (columns 1-5 blank, column 6 not blank or 0) is joined
             * as is: blanks do not separate words in fixed form. otherwise columns
             * 1-5 are the label and a new statement starts. letters there are no
             * label: flang then reads the line from column 1, so do we */
            label_end = verify(line.s, line.n, " 0123456789", 0);
            start = label_end != NPOS && label_end < 5 ? 0 : 6;
            continuation = pending && first >= 5 && line.s[5] != ' ' && line.s[5] != '0';
            if (start == 0 || !continuation) {
                if (pending) statements(owner, path, &pending_text, fixed, preprocessed, depth);
                cut(&pending_text, 0);
                quote = ' ';
                pending = 1;
            }
            append_code(&pending_text, &line, start, &quote, 0);
        } else {
            size_t from = 0;
            blank_out(&line);
            if (openmp) free_sentinel(&line);
            first = verify(line.s, line.n, " ", 0);
            if (first == NPOS) continue;
            if (line.s[first] == '!') {
                int switched = read_form_switch(line.s + first + 1, line.n - first - 1, fixed);
                if (!pending) fixed = switched;
                continue;
            }
            if (pending) {
                if (line.s[first] == '&') {
                    from = first + 1;
                } else if (quote == ' ') {
                    append(&pending_text, " ", 1);
                }
            } else {
                cut(&pending_text, 0);
                quote = ' ';
            }
            pending = append_code(&pending_text, &line, from, &quote, 1);
            if (!pending) statements(owner, path, &pending_text, fixed, preprocessed, depth);
        }
    }
    if (pending) statements(owner, path, &pending_text, fixed, preprocessed, depth);
    free(data.s);
    free(line.s);
    free(more.s);
    free(pending_text.s);
}

/* ---- ordering ---- */

/* the source that provides a name: the asking source itself if it does
 * (several sources can include one module file), else the first one; NPOS if none */
static size_t provider(const str* name, size_t asking) {
    size_t pos = find_first(&provide_name, provides_sorted, name->s, name->n), k;
    if (pos == NPOS) return NPOS;
    for (k = pos; k < provide_name.n; k++) {
        size_t p = provides_sorted[k];
        if (compare(&provide_name.v[p], name->s, name->n) != 0) break;
        if (provide_owner.v[p] == asking) return asking;
    }
    return provide_owner.v[provides_sorted[pos]];
}

static void where(str* text, size_t p) {
    const str* src = &srcs.v[provide_owner.v[p]];
    const str* origin = &provide_origin.v[p];
    append(text, src->s, src->n);
    if (origin->n != src->n || memcmp(origin->s, src->s, src->n) != 0) {
        append_z(text, " (in ");
        append(text, origin->s, origin->n);
        append_z(text, ")");
    }
}

/* one module defined in two places. the same included file read by two
 * sources is one definition */
static void check_duplicates(void) {
    size_t k = 0;
    while (k < provide_name.n) {
        size_t first = provides_sorted[k], j;
        for (j = k + 1; j < provide_name.n; j++) {
            size_t other = provides_sorted[j];
            const str *a = &provide_origin.v[first], *b = &provide_origin.v[other];
            if (compare(&provide_name.v[other], provide_name.v[first].s, provide_name.v[first].n) != 0) break;
            if (provide_owner.v[other] != provide_owner.v[first] &&
                (a->n != b->n || memcmp(a->s, b->s, a->n) != 0)) {
                str message = copy("module '", 8);
                append(&message, provide_name.v[first].s, provide_name.v[first].n);
                append_z(&message, "' is defined by both ");
                where(&message, first);
                append_z(&message, " and ");
                where(&message, other);
                die2(message.s, "");
            }
        }
        k = j;
    }
}

/* depth-first, without recursion: a source is emitted after the sources
 * whose modules it needs */
static void order_sources(void) {
    size_t n = srcs.n, root, top;
    char* state = (char*)grow(NULL, n); /* 0 = not visited, 1 = on the stack, 2 = done */
    size_t* stack = (size_t*)grow(NULL, n * sizeof(size_t));
    size_t* next = (size_t*)grow(NULL, n * sizeof(size_t));
    memset(state, 0, n);
    for (root = 0; root < n; root++) {
        if (end_provide[root] == first_provide[root] || state[root] != 0) continue;
        top = 1;
        stack[0] = root;
        next[0] = first_need[root];
        state[root] = 1;
        while (top > 0) {
            size_t node = stack[top - 1];
            if (next[top - 1] < end_need[node]) {
                size_t k = next[top - 1]++;
                size_t dependency = provider(&need_name.v[k], node);
                if (dependency == NPOS || dependency == node || state[dependency] == 2) continue;
                if (state[dependency] == 1) {
                    size_t from = 0, s;
                    str chain = copy("modules depend on each other in a cycle: ", 41);
                    while (stack[from] != dependency) from++;
                    for (s = from; s < top; s++) {
                        append(&chain, srcs.v[stack[s]].s, srcs.v[stack[s]].n);
                        append_z(&chain, " -> ");
                    }
                    die2(chain.s, srcs.v[dependency].s);
                }
                stack[top] = dependency;
                next[top] = first_need[dependency];
                top++;
                state[dependency] = 1;
            } else {
                state[node] = 2;
                push_size(&sorted, node);
                top--;
            }
        }
    }
    free(state);
    free(stack);
    free(next);
}

/* ---- output ---- */

/* a response-file argument: always quoted, so blanks and quotes in a path
 * survive, and never read as an option */
static void quoted(str* text, const str* path) {
    size_t k;
    append(text, "\"", 1);
    if (path->n > 0 && path->s[0] == '-') append(text, "./", 2);
    for (k = 0; k < path->n; k++) {
        if (path->s[k] == '"' || path->s[k] == '\\') append(text, "\\", 1);
        append(text, path->s + k, 1);
    }
    append(text, "\"\n", 2);
}

static void write_outputs(void) {
    /* valid code with nothing to warn about, so -pedantic -Werror is fine */
    str text = copy("", 0);
    size_t k;
    append_z(&text, "! written by rules_fortran: the module pass needs at least one source\n"
                    "subroutine rules_fortran_module_pass_placeholder\n"
                    "end subroutine rules_fortran_module_pass_placeholder\n");
    write_file(&empty_path, &text);
    cut(&text, 0);
    if (sorted.n == 0) quoted(&text, &empty_path);
    for (k = 0; k < sorted.n; k++) quoted(&text, &srcs.v[sorted.v[k]]);
    write_file(&order_path, &text);
    free(text.s);
}

/* for tests: what was read from each source */
static void dump(void) {
    str text = copy("", 0);
    size_t s, k;
    for (s = 0; s < srcs.n; s++) {
        append(&text, "S ", 2);
        append(&text, srcs.v[s].s, srcs.v[s].n);
        append(&text, "\n", 1);
        for (k = first_provide[s]; k < end_provide[s]; k++) {
            append(&text, "P ", 2);
            append(&text, provide_name.v[k].s, provide_name.v[k].n);
            append(&text, "\n", 1);
        }
        for (k = first_need[s]; k < end_need[s]; k++) {
            append(&text, "N ", 2);
            append(&text, need_name.v[k].s, need_name.v[k].n);
            append(&text, "\n", 1);
        }
    }
    write_file(&dump_path, &text);
    free(text.s);
}

/* ---- asking the compiler ---- */

/* a source that makes the preprocessor say, for each name nothing here
 * decides, whether it is a macro and what its text is */
static void write_probe(void) {
    str text = copy("", 0);
    size_t* by_name = sort_index(&asked);
    size_t k;
    append_z(&text, "! written by rules_fortran: asks the compiler about the macros that the sources test\n"
                    "subroutine rules_fortran_probe\n");
    for (k = 0; k < asked.n; k++) {
        const str* name = &asked.v[by_name[k]];
        append_z(&text, "#ifdef ");
        append(&text, name->s, name->n);
        append_z(&text, "\ncall rules_fortran_macro(\"");
        append(&text, name->s, name->n);
        append_z(&text, "\", ");
        append(&text, name->s, name->n);
        append_z(&text, ")\n#else\ncall rules_fortran_no_macro(\"");
        append(&text, name->s, name->n);
        append_z(&text, "\")\n#endif\n");
    }
    append_z(&text, "end subroutine rules_fortran_probe\n");
    write_file(&ask_path, &text);
    free(text.s);
    free(by_name);
}

/* the preprocessor's output for that source */
static void read_answers(void) {
    str data = {NULL, 0, 0}, line = {NULL, 0, 0}, more = {NULL, 0, 0}, low;
    size_t pos = 0;
    if (!read_file(answers_path.s, &data)) die2("cannot open ", answers_path.s);
    while (next_record(&data, &pos, &line)) {
        size_t at, open, close, comma, last, n;
        const char* text;
        int defined = 1;
        drop_cr(&line);
        /* a compiler can break a long line: a trailing & and a leading & */
        while (len_trim(line.s, line.n) > 0 && line.s[len_trim(line.s, line.n) - 1] == '&') {
            size_t p;
            cut(&line, len_trim(line.s, line.n) - 1);
            if (!next_record(&data, &pos, &more)) break;
            drop_cr(&more);
            p = verify(more.s, more.n, " ", 0);
            if (p != NPOS && more.s[p] == '&') p++;
            if (p != NPOS) append(&line, more.s + p, more.n - p);
        }
        low = copy(line.s, line.n);
        lower(low.s, low.n);
        at = find_text(low.s, low.n, "rules_fortran_no_macro");
        if (at != NPOS) {
            defined = 0;
        } else {
            at = find_text(low.s, low.n, "rules_fortran_macro");
        }
        free(low.s);
        if (at == NPOS) continue;
        open = find_char(line.s, line.n, '"', at);
        close = open == NPOS ? NPOS : find_char(line.s, line.n, '"', open + 1);
        if (close == NPOS || close == open + 1) continue;
        if (!defined) {
            set_macro(&answer_macros, line.s + open + 1, close - open - 1, UNDEFINED, "", 0, "", 0, 0);
            continue;
        }
        comma = find_char(line.s, line.n, ',', close);
        last = line.n;
        while (last > 0 && line.s[last - 1] != ')') last--;
        if (comma == NPOS || last == 0 || last - 1 <= comma) continue;
        n = after(line.s, last - 1, comma + 1, &text);
        /* its own name back: a macro with arguments, or one the compiler keeps to itself */
        if (n == close - open - 1 && memcmp(text, line.s + open + 1, n) == 0) {
            set_macro(&answer_macros, line.s + open + 1, close - open - 1, UNKNOWN, "", 0, "", 0, 0);
        } else {
            set_macro(&answer_macros, line.s + open + 1, close - open - 1, DEFINED, text, n, "", 0, 0);
        }
    }
    free(data.s);
    free(line.s);
    free(more.s);
}

int main(int argc, char** argv) {
    size_t n, i;
    if (argc < 2 || argv[1][0] == 0) die2("usage: module_order <params file>", "");
    read_params(argv[1]);
    if (has_answers) read_answers();

    n = srcs.n;
    first_provide = (size_t*)grow(NULL, n * sizeof(size_t));
    end_provide = (size_t*)grow(NULL, n * sizeof(size_t));
    first_need = (size_t*)grow(NULL, n * sizeof(size_t));
    end_need = (size_t*)grow(NULL, n * sizeof(size_t));
    for (i = 0; i < n; i++) {
        size_t k;
        first_provide[i] = provide_name.n;
        first_need[i] = need_name.n;
        for (k = 0; k < included.n; k++) free(included.v[k].s);
        included.n = 0;
        start_source_macros();
        scan_file(i, &srcs.v[i], is_fixed_form(&srcs.v[i]), cpp_everywhere || is_preprocessed(&srcs.v[i]), 0);
        end_provide[i] = provide_name.n;
        end_need[i] = need_name.n;
    }
    if (has_ask) {
        write_probe();
        return 0;
    }
    if (has_dump) dump();

    provides_sorted = sort_index(&provide_name);
    check_duplicates();
    order_sources();
    write_outputs();
    return 0;
}
