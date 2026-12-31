/* Copyright 2025-2026 Minseo Park and contributors
 * SPDX-License-Identifier: Apache-2.0 */

/* module_order: works out in which order the sources of one target must be
 * seen so that every MODULE is compiled before the sources that USE it.
 *
 * usage: module_order <params file>
 *   the params file holds one `key value` per line:
 *     order <path>     the order file to write
 *     src <path>       a source of the target (any order)
 *     text <path>      the compiler's -E output of the last src, read in its place
 *     file <path>      a declared file that INCLUDE / #include may read (hdrs)
 *     include <dir>    a dir INCLUDE / #include searches, in this order
 *     option openmp                 `!$` lines are code (-fopenmp)
 *     option d-lines-as-code        fixed-form `d` lines are code
 *     option fixed-line-length <n>  fixed-form line width, 0 = none (default 72)
 *     option cpp                    every source is preprocessed, not only .F/.F90/...
 *     dump <path>      testing only: writes what was read from each source
 *
 * the order file has a `src <path>` line for every source that defines a module
 * or submodule, each after the sources whose modules it uses. the lines under a
 * source belong to it: `after <n>` for each of those sources, where n counts the
 * `src` lines from 0, and `module <name>` or `submodule <parent>:<name>` for each
 * one it defines. sources that define neither are left out: nothing needs them
 * compiled first.
 * module_pass.c reads this file.
 *
 * this is a statement scanner, not a parser. it joins continuation lines, skips
 * comments and strings, follows INCLUDE / #include files among the declared
 * files, and reads `module x`, `submodule (p) x` and `use x` at the start of a
 * statement. it does not run the preprocessor. a source that the compiler
 * preprocesses comes with a `text` line: the rules run the compiler with -E on
 * it first, so what is read is what the compiler sees. the line markers in that
 * text (`# 3 "file"`, `#line "file" 3`) tell which file a module came from.
 * a source read without one has every #if branch read.
 *
 * the output is the same bytes on every platform: files are read and written
 * in binary mode, lines end in \n, text is compared byte by byte with no
 * locale, and every order comes from the params file or from a stable sort. */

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
static str order_path, dump_path;
static int has_order = 0, has_dump = 0;

static list srcs, texts, files, include_dirs, included;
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

/* tabs, stray carriage returns, form feeds and non-breaking spaces are blanks. a
 * non-breaking space is C2 A0 in utf-8 and A0 in latin-1. the A0 inside of another
 * utf-8 character is not one: include files can have such names */
static void blank_out(str* line) {
    size_t k;
    for (k = 0; k < line->n; k++) {
        unsigned char c = (unsigned char)line->s[k];
        if (c == 9 || c == 12 || c == 13) {
            line->s[k] = ' ';
        } else if (c == 160) {
            unsigned char before = k > 0 ? (unsigned char)line->s[k - 1] : ' ';
            if (before == 194) line->s[k - 1] = ' ';
            if (before == 194 || before < 128) line->s[k] = ' ';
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
        } else if (equals(line.s, blank, "dump")) {
            set(&dump_path, value, vn);
            has_dump = 1;
        } else if (equals(line.s, blank, "src") || equals(line.s, blank, "file") ||
                   equals(line.s, blank, "include")) {
            path = normalized(value, vn);
            push(line.s[0] == 's' ? &srcs : line.s[0] == 'f' ? &files : &include_dirs, path.s, path.n);
            if (line.s[0] == 's') push(&texts, "", 0);
            free(path.s);
        } else if (equals(line.s, blank, "text")) {
            if (srcs.n == 0) die2("a `text` line needs a `src` line before it", "");
            set(&texts.v[srcs.n - 1], value, vn);
        } else if (equals(line.s, blank, "option")) {
            set_option(value, vn);
        } else {
            die2("unknown params line: ", line.s);
        }
    }
    if (!has_order) die2("params file needs an `order` line", "");
    /* sources can be included too */
    for (k = 0; k < srcs.n; k++) push(&files, srcs.v[k].s, srcs.v[k].n);
    files_sorted = sort_index(&files);
    free(data.s);
    free(line.s);
}

/* ---- scanning ---- */

static void scan_file(size_t owner, const str* path, int fixed_form, int preprocessed, int depth);

/* a second read of a file finds the same modules and uses again */
static void scan_once(size_t owner, const str* file, int fixed, int preprocessed, int depth) {
    size_t j;
    for (j = 0; j < included.n; j++) {
        if (included.v[j].n == file->n && memcmp(included.v[j].s, file->s, file->n) == 0) return;
    }
    push(&included, file->s, file->n);
    scan_file(owner, file, fixed, preprocessed, depth + 1);
}

/* reads an included file into the includer's source, if it is a declared file.
 * an undeclared or missing one is skipped: the compile reports it */
static int read_declared(size_t owner, const char* dir, size_t dir_n, const char* name, size_t nn, int fixed,
                         int preprocessed, int depth) {
    str candidate = joined(dir, dir_n, name, nn);
    int found = is_declared(&candidate);
    if (found) scan_once(owner, &candidate, fixed, preprocessed, depth);
    free(candidate.s);
    return found;
}

/* looks where the compilers do. flang: next to the includer, in the working
 * directory, in the include dirs. gfortran: next to the source, in the include
 * dirs. a name with a file in two of these places is read as flang does */
static void include_file(size_t owner, const str* includer, const char* name, size_t nn, int near_includer, int fixed,
                         int preprocessed, int depth) {
    str candidate;
    size_t k;
    if (depth >= MAX_INCLUDE_DEPTH) return;
    candidate = normalized(name, nn);
    if ((candidate.n > 0 && candidate.s[0] == '/') || find_char(candidate.s, candidate.n, ':', 0) == 1) {
        if (is_declared(&candidate)) scan_once(owner, &candidate, fixed, preprocessed, depth);
        free(candidate.s);
        return;
    }
    free(candidate.s);
    if (near_includer) {
        /* the template that a tool made the source from is no input */
        if (!is_declared(includer)) includer = &srcs.v[owner];
        if (read_declared(owner, includer->s, dirname_length(includer), name, nn, fixed, preprocessed, depth)) return;
    }
    if (read_declared(owner, "", 0, name, nn, fixed, preprocessed, depth)) return;
    for (k = 0; k < include_dirs.n; k++)
        if (read_declared(owner, include_dirs.v[k].s, include_dirs.v[k].n, name, nn, fixed, preprocessed, depth)) return;
    includer = &srcs.v[owner];
    read_declared(owner, includer->s, dirname_length(includer), name, nn, fixed, preprocessed, depth);
}

/* #include "file" (searched next to the includer first) or #include <file> */
static void directive(size_t owner, const str* path, const str* line, int fixed, int preprocessed, int depth) {
    const char *text, *rest;
    size_t hash = find_char(line->s, line->n, '#', 0);
    size_t tn = after(line->s, line->n, hash + 1, &text), rn, close;
    char word[7];
    if (tn < 7) return;
    memcpy(word, text, 7);
    lower(word, 7);
    if (memcmp(word, "include", 7) != 0) return;
    rn = after(text, tn, 7, &rest);
    if (rn < 3 || (rest[0] != '"' && rest[0] != '<')) return;
    close = find_char(rest, rn, rest[0] == '"' ? '"' : '>', 1);
    if (close == NPOS || close < 2) return;
    include_file(owner, path, rest + 1, close - 1, rest[0] == '"', fixed, preprocessed, depth);
}

/* a line marker of a compiler's -E output: `# 3 "file"`, `#line 3 "file"` or
 * `#line "file" 3`. sets the file that the lines after it came from */
static int line_marker(const str* line, str* file) {
    const char* text;
    size_t hash = find_char(line->s, line->n, '#', 0);
    size_t tn = after(line->s, line->n, hash + 1, &text), open, close, k;
    str name, path;
    if (tn == 0 || (!starts_with(text, tn, "line") && (text[0] < '0' || text[0] > '9'))) return 0;
    open = find_char(text, tn, '"', 0);
    if (open == NPOS) return 0;
    /* the last quote: flang writes one in a path as it is, gfortran as \" */
    for (close = tn - 1; text[close] != '"'; close--) {}
    /* not `<built-in>` or `<command-line>` */
    if (close <= open + 1 || text[open + 1] == '<') return 0;
    name = copy("", 0);
    for (k = open + 1; k < close; k++) {
        if (text[k] == '\\' && (text[k + 1] == '\\' || (text[k + 1] == '"' && k + 1 < close))) k++;
        append(&name, text + k, 1);
    }
    path = normalized(name.s, name.n);
    set(file, path.s, path.n);
    free(name.s);
    free(path.s);
    return 1;
}

/* a keyword of a procedure with something behind it. `module` + `function` alone
 * is a module of that name */
static int is_procedure_word(const char* name, size_t n) {
    static const char* const words[] = {"procedure", "subroutine", "function", "pure", "impure",
                                        "elemental", "recursive", "non_recursive", "simple"};
    size_t k;
    for (k = 0; k < sizeof words / sizeof *words; k++)
        if (starts_with(name, n, words[k]) && n > strlen(words[k])) return 1;
    return 0;
}

/* in a module or submodule of the source at hand. a plain `end` ends it too, also
 * one of a procedure inside: only the line of a module procedure asks for this */
static int in_module = 0;

/* `end`, `end module x`, `end submodule x` */
static int is_module_end(const char* s, size_t n) {
    char word[9];
    size_t k;
    if (n < 3 || !in_set(s[0], "eE") || !in_set(s[1], "nN") || !in_set(s[2], "dD")) return 0;
    n = after(s, n, 3, &s);
    if (n > sizeof word) n = sizeof word;
    for (k = 0; k < n; k++) word[k] = s[k];
    lower(word, n);
    return n == 0 || starts_with(word, n, "module") || starts_with(word, n, "submodule");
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

/* finds `::` or `=>`, and sets where it ends. fixed form allows a blank inside, and
 * flang writes one for a line that broke there */
static size_t find_pair(const char* s, size_t n, const char* pair, size_t* end) {
    size_t k, j;
    for (k = 0; k < n; k++) {
        if (s[k] != pair[0]) continue;
        for (j = k + 1; j < n && s[j] == ' '; j++) {}
        *end = j + 1;
        if (j < n && s[j] == pair[1]) return k;
    }
    return NPOS;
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
    if (in_module && is_module_end(text->s + first, last - first)) in_module = 0;
    /* module, submodule, use, include: nothing else needs a copy (a data
     * statement can run over thousands of lines) */
    if (!in_set(text->s[first], "msuiMSUI")) return;
    original = copy(text->s + first, last - first);
    low = copy(original.s, original.n);
    lower(low.s, low.n);

    if (starts_with(low.s, low.n, "module") && low.n > 6) {
        /* `module x` and nothing after it. `module procedure x`, `module function f()`
         * and friends have more words and are not module statements. a line break can
         * glue two words: fixed form ignores blanks, and flang reads free-form
         * `module&` + `&x` as `module x`. so `module procedurex` can be a module or a
         * module procedure. a module holds no other one, so inside one it is a procedure */
        rn = after(low.s, low.n, 6, &rest);
        n = name_length(rest, rn);
        if (n != 0 && n == rn && !(in_module && is_procedure_word(rest, rn))) {
            set(&name, rest, rn);
            add_provide(owner, &name, path);
            in_module = 1;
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
                in_module = 1;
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
                in_module = 1;
            }
        }
    } else if (starts_with(low.s, low.n, "use") && low.n > 3) {
        /* use x   use :: x   use, non_intrinsic :: x   (intrinsic ones are the compiler's) */
        int separated = in_set(low.s[3], " ,:"), ok = 1;
        size_t colons, colons_end, arrow_end;
        if (!separated && !in_set(low.s[3], "abcdefghijklmnopqrstuvwxyz_")) ok = 0;
        rn = after(low.s, low.n, 3, &rest);
        colons = find_pair(rest, rn, "::", &colons_end);
        if (ok && rn > 0 && rest[0] == ',') {
            if (colons == NPOS) {
                ok = 0;
            } else {
                if (find_text(rest, colons + 1, "intrinsic") != NPOS &&
                    find_text(rest, colons + 1, "non_intrinsic") == NPOS)
                    ok = 0;
                rn = after(rest, rn, colons_end, &rest);
            }
        } else if (ok && colons == 0) {
            rn = after(rest, rn, colons_end, &rest);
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
                if (!separated && !(starts_with(list_, ln, "only") || find_pair(tail, tn, "=>", &arrow_end) != NPOS)) ok = 0;
            }
            if (ok) add_need(owner, rest, n);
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
    str origin = {NULL, 0, 0}, begun = {NULL, 0, 0};
    size_t pos = 0;
    int fixed = fixed_form, pending = 0, in_directive = 0, first_record = 1;
    /* the compiler's -E output of a source: its #include files are in the text */
    int cooked = depth == 0 && texts.v[owner].n > 0;
    const char* file = cooked ? texts.v[owner].s : path->s;
    /* the file that the pending statement began in: a line marker can come before
     * the statement is known to be complete, and between two of its lines */
    const str* home = cooked ? &begun : path;
    char quote = ' ';
    if (!read_file(file, &data)) {
        if (depth == 0) die2("cannot open ", file);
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
            in_directive = ends_in_backslash(&line);
            if (!cooked) {
                directive(owner, path, &line, fixed, preprocessed, depth);
            } else if (line_marker(&line, &origin)) {
                path = &origin;
            }
            continue;
        }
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
                        if (pending) statements(owner, home, &pending_text, fixed, preprocessed, depth);
                        pending = 0;
                        fixed = switched;
                    }
                    continue;
                }
            }
            /* flang wraps its text at column 72, whatever the line width, with an & */
            if (cooked && line.n == 73 && line.s[72] == '&') cut(&line, 72);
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
                if (pending) statements(owner, home, &pending_text, fixed, preprocessed, depth);
                cut(&pending_text, 0);
                if (cooked) set(&begun, path->s, path->n);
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
                if (cooked) set(&begun, path->s, path->n);
                quote = ' ';
            }
            pending = append_code(&pending_text, &line, from, &quote, 1);
            if (!pending) statements(owner, home, &pending_text, fixed, preprocessed, depth);
        }
    }
    if (pending) statements(owner, home, &pending_text, fixed, preprocessed, depth);
    free(data.s);
    free(line.s);
    free(more.s);
    free(pending_text.s);
    free(origin.s);
    free(begun.s);
}

/* ---- ordering ---- */

/* source -> its place in an order without a cycle, NPOS if it is in none.
 * NULL until the first source of each name leads to a cycle */
static size_t* places = NULL;

/* the source that provides a name: the asking source itself if it does
 * (several sources can include one module file), else the first one that does
 * not have to wait for the asking one; NPOS if none */
static size_t provider(const str* name, size_t asking) {
    size_t pos = find_first(&provide_name, provides_sorted, name->s, name->n), k, found = NPOS;
    if (pos == NPOS) return NPOS;
    for (k = pos; k < provide_name.n; k++) {
        size_t p = provides_sorted[k], owner = provide_owner.v[p];
        if (compare(&provide_name.v[p], name->s, name->n) != 0) break;
        if (owner == asking) return asking;
        if (found == NPOS && places != NULL && places[owner] < places[asking]) found = owner;
    }
    return found != NPOS ? found : provide_owner.v[provides_sorted[pos]];
}

/* gives a place to each source that has a source with a place for every name it needs */
static void find_places(void) {
    size_t n = 0, before, s, k;
    places = (size_t*)grow(NULL, srcs.n * sizeof(size_t));
    for (s = 0; s < srcs.n; s++) places[s] = NPOS;
    do {
        before = n;
        for (s = 0; s < srcs.n; s++) {
            if (places[s] != NPOS) continue;
            for (k = first_need[s]; k < end_need[s]; k++) {
                size_t d = provider(&need_name.v[k], s);
                if (d != NPOS && d != s && places[d] == NPOS) break;
            }
            if (k == end_need[s]) places[s] = n++;
        }
    } while (n != before);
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
                if (state[dependency] == 1 && places == NULL) {
                    /* another source may have the same module. start over with that one */
                    find_places();
                    memset(state, 0, n);
                    sorted.n = 0;
                    top = 0;
                    root = NPOS; /* 0 after the ++ */
                    continue;
                }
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

static void write_order(void) {
    str text = copy("", 0);
    char number[32];
    size_t* place = (size_t*)grow(NULL, srcs.n * sizeof(size_t)); /* source -> its `src` line */
    size_t* named = (size_t*)grow(NULL, srcs.n * sizeof(size_t)); /* source -> the last one after it */
    size_t k, i;
    for (k = 0; k < srcs.n; k++) named[k] = NPOS;
    for (k = 0; k < sorted.n; k++) {
        size_t s = sorted.v[k];
        place[s] = k;
        append_z(&text, "src ");
        /* the compiler would read a path that starts with - as an option */
        if (srcs.v[s].s[0] == '-') append_z(&text, "./");
        append(&text, srcs.v[s].s, srcs.v[s].n);
        append_z(&text, "\n");
        for (i = first_need[s]; i < end_need[s]; i++) {
            size_t d = provider(&need_name.v[i], s);
            if (d == NPOS || d == s || named[d] == s) continue;
            named[d] = s;
            sprintf(number, "after %lu\n", (unsigned long)place[d]);
            append_z(&text, number);
        }
        for (i = first_provide[s]; i < end_provide[s]; i++) {
            /* `parent:name` is a submodule: no source can `use` it, but it has a file too */
            if (find_char(provide_name.v[i].s, provide_name.v[i].n, ':', 0) != NPOS) append_z(&text, "sub");
            append_z(&text, "module ");
            append(&text, provide_name.v[i].s, provide_name.v[i].n);
            append_z(&text, "\n");
        }
    }
    write_file(&order_path, &text);
    free(text.s);
    free(place);
    free(named);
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

int main(int argc, char** argv) {
    size_t n, i;
    if (argc < 2 || argv[1][0] == 0) die2("usage: module_order <params file>", "");
    read_params(argv[1]);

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
        in_module = 0;
        /* the compiler has joined the backslash lines of a text already */
        scan_file(i, &srcs.v[i], is_fixed_form(&srcs.v[i]),
                  texts.v[i].n == 0 && (cpp_everywhere || is_preprocessed(&srcs.v[i])), 0);
        end_provide[i] = provide_name.n;
        end_need[i] = need_name.n;
    }
    if (has_dump) dump();

    provides_sorted = sort_index(&provide_name);
    check_duplicates();
    order_sources();
    write_order();
    return 0;
}
