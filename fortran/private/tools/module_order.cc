// module_order: works out in which order the sources of one target must be
// seen so that every MODULE is compiled before the sources that USE it.
//
// usage: module_order <params file>
//   the params file holds one `key value` per line:
//     order <path>     the order file to write
//     empty <path>     the placeholder source to write
//     src <path>       a source of the target (any order)
//     file <path>      a declared file that INCLUDE / #include may read (hdrs)
//     include <dir>    a dir INCLUDE / #include searches, in this order
//     option openmp                 `!$` lines are code (-fopenmp)
//     option d-lines-as-code        fixed-form `d` lines are code
//     option fixed-line-length <n>  fixed-form line width, 0 = none (default 72)
//     option cpp                    every source is preprocessed, not only .F/.F90/...
//     dump <path>      testing only: writes what was read from each source
//
// the order file is a compiler response file listing every source that defines
// a module or submodule, each after the sources whose modules it uses. sources
// that define no module are left out: nothing needs them compiled first. when
// no source defines one it lists the placeholder, so it is never empty.
//
// this is a statement scanner, not a parser. it joins continuation lines, skips
// comments and strings, follows INCLUDE / #include files among the declared
// files, and reads `module x`, `submodule (p) x` and `use x` at the start of a
// statement. it does not run the preprocessor: every #if branch is read, so an
// inactive `use` can add an ordering edge (and with it a false cycle), and an
// inactive `module` can add a false duplicate.
//
// the output is the same bytes on every platform: files are read and written
// in binary mode, lines end in \n, text is compared byte by byte with no
// locale, and every order comes from the params file or from a stable sort.
// nothing here iterates a hashed container.

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

namespace {

typedef std::string str;
const size_t npos = std::string::npos;
const int max_include_depth = 16;

bool openmp = false, d_lines_as_code = false, cpp_everywhere = false;
size_t fixed_line_length = 72;
str order_path, empty_path, dump_path;
bool has_order = false, has_empty = false, has_dump = false;

std::vector<str> srcs, files, include_dirs;
std::vector<size_t> files_sorted;

// the files the current source has included so far: each is read once, since
// #if is not evaluated and a guarded self-include would never end
std::vector<str> included;

// what each source provides and needs. the entries of one source are
// contiguous; origin is the file a module statement was read from
struct Provide {
    str name, origin;
    size_t owner;
};
struct Need {
    str name;
    size_t owner;
};
std::vector<Provide> provides;
std::vector<Need> needs;
// per source: [first, end) into provides and needs
std::vector<size_t> first_provide, end_provide, first_need, end_need;
std::vector<size_t> provides_sorted;
std::vector<size_t> sorted;

[[noreturn]] void die(const str& message) {
    std::fprintf(stderr, "module_order: %s\n", message.c_str());
    std::exit(1);
}

// ---- text helpers: ascii only, no locale ----

bool in_set(char c, const char* set) {
    return c != '\0' && std::strchr(set, c) != NULL;
}

bool starts_with(const str& text, const char* prefix) {
    size_t n = std::strlen(prefix);
    return text.size() >= n && text.compare(0, n, prefix) == 0;
}

// first position at or after `from` whose character is not in set
size_t verify(const str& text, const char* set, size_t from = 0) {
    for (size_t k = from; k < text.size(); k++) {
        if (!in_set(text[k], set)) return k;
    }
    return npos;
}

// length without trailing blanks
size_t len_trim(const str& text) {
    size_t n = text.size();
    while (n > 0 && text[n - 1] == ' ') n--;
    return n;
}

// text from position k on, without the blanks around it
str after(const str& text, size_t k) {
    size_t end = len_trim(text);
    while (k < end && text[k] == ' ') k++;
    return k < end ? text.substr(k, end - k) : str();
}

void lower(str& text) {
    for (size_t k = 0; k < text.size(); k++) {
        if (text[k] >= 'A' && text[k] <= 'Z') text[k] = static_cast<char>(text[k] + 32);
    }
}

// length of the name text starts with (0 if none). `$` is a flang extension
size_t name_length(const str& text) {
    size_t n = verify(text, "abcdefghijklmnopqrstuvwxyz0123456789_$");
    return n == npos ? text.size() : n;
}

bool ends_in_backslash(const str& line) {
    size_t k = len_trim(line);
    return k > 0 && line[k - 1] == '\\';
}

void strip_bom(str& line) {
    if (starts_with(line, "\xEF\xBB\xBF")) line.erase(0, 3);
}

void drop_cr(str& line) {
    if (!line.empty() && line[line.size() - 1] == '\r') line.erase(line.size() - 1);
}

// tabs, stray carriage returns, form feeds and non-breaking spaces are blanks
void blank_out(str& line) {
    for (size_t k = 0; k < line.size(); k++) {
        unsigned char c = static_cast<unsigned char>(line[k]);
        if (c == 9 || c == 12 || c == 13) {
            line[k] = ' ';
        } else if (c == 160) {
            line[k] = ' ';
            if (k > 0 && static_cast<unsigned char>(line[k - 1]) == 194) line[k - 1] = ' ';
        }
    }
}

// a preprocessor line. in fixed form a `#` in column 6 continues a statement
bool is_directive(const str& line, bool fixed) {
    size_t p = verify(line, " \t");
    if (p == npos || line[p] != '#') return false;
    return !(fixed && p == 5);
}

// the way fortran compares character values: the shorter one is padded with
// blanks. bytes compare unsigned
int compare(const str& a, const str& b) {
    size_t n = a.size() < b.size() ? a.size() : b.size();
    int c = std::memcmp(a.data(), b.data(), n);
    if (c != 0) return c;
    for (size_t k = n; k < a.size(); k++) {
        if (a[k] != ' ') return static_cast<unsigned char>(a[k]) < ' ' ? -1 : 1;
    }
    for (size_t k = n; k < b.size(); k++) {
        if (b[k] != ' ') return static_cast<unsigned char>(b[k]) < ' ' ? 1 : -1;
    }
    return 0;
}

// ---- files ----

// the whole file, as bytes. false if it cannot be opened
bool read_file(const str& path, str& data) {
    static char chunk[1 << 16];
    std::FILE* f = std::fopen(path.c_str(), "rb");
    if (f == NULL) return false;
    data.clear();
    size_t got;
    while ((got = std::fread(chunk, 1, sizeof chunk, f)) > 0) data.append(chunk, got);
    std::fclose(f);
    return true;
}

// the records of a file: text up to each \n. a last line without one counts
struct Records {
    const str& data;
    size_t pos;
    explicit Records(const str& d) : data(d), pos(0) {}
    bool next(str& line) {
        if (pos >= data.size()) return false;
        size_t nl = data.find('\n', pos);
        if (nl == npos) nl = data.size();
        line.assign(data, pos, nl - pos);
        pos = nl + 1;
        return true;
    }
};

void write_file(const str& path, const str& text) {
    std::FILE* f = std::fopen(path.c_str(), "wb");
    if (f == NULL) die("cannot write " + path);
    bool ok = std::fwrite(text.data(), 1, text.size(), f) == text.size();
    ok = std::fclose(f) == 0 && ok;
    if (!ok) die("cannot write " + path);
}

// ---- paths ----

str join(const str& dir, const str& name) {
    return dir.empty() ? name : dir + "/" + name;
}

str dirname(const str& path) {
    size_t slash = path.rfind('/');
    return slash == npos ? str() : path.substr(0, slash);
}

// forward slashes, no `.` parts, `a/..` folded
str normalized(const str& path) {
    str p = path;
    for (size_t k = 0; k < p.size(); k++) {
        if (p[k] == '\\') p[k] = '/';
    }
    bool absolute = starts_with(p, "/");
    str out;
    size_t start = 0;
    while (start < p.size()) {
        size_t slash = p.find('/', start);
        if (slash == npos) slash = p.size();
        str part = p.substr(start, slash - start);
        start = slash + 1;
        if (part.empty() || part == ".") continue;
        if (part == ".." && !out.empty()) {
            size_t k = out.rfind('/');
            if (out.compare(k == npos ? 0 : k + 1, npos, "..") != 0) {
                out.erase(k == npos ? 0 : k);
                continue;
            }
        }
        out = join(out, part);
    }
    return absolute ? "/" + out : out;
}

str extension(const str& path) {
    size_t dot = path.rfind('.');
    size_t slash = path.rfind('/');
    if (dot == npos || (slash != npos && dot < slash)) return str();
    return path.substr(dot + 1);
}

bool is_fixed_form(const str& path) {
    str ext = extension(path);
    return ext == "f" || ext == "F";
}

bool is_preprocessed(const str& path) {
    str ext = extension(path);
    return ext == "F" || ext == "F90" || ext == "F95" || ext == "F03" || ext == "F08";
}

// ---- sorted lookup ----

// stable merge sort: the indices of names in name order, equal names in
// their first order. written out so no library sort decides a tie
std::vector<size_t> sort_index(const std::vector<const str*>& names) {
    size_t n = names.size();
    std::vector<size_t> idx(n), tmp(n);
    for (size_t k = 0; k < n; k++) idx[k] = k;
    for (size_t width = 1; width < n; width *= 2) {
        for (size_t lo = 0; lo < n; lo += 2 * width) {
            size_t mid = lo + width < n ? lo + width : n;
            size_t hi = lo + 2 * width < n ? lo + 2 * width : n;
            size_t a = lo, b = mid;
            for (size_t k = lo; k < hi; k++) {
                if (a < mid && (b >= hi || compare(*names[idx[b]], *names[idx[a]]) >= 0)) {
                    tmp[k] = idx[a++];
                } else {
                    tmp[k] = idx[b++];
                }
            }
        }
        idx.swap(tmp);
    }
    return idx;
}

// position in sorted_idx of the first entry named key, npos if none
size_t find_first(const std::vector<const str*>& names, const std::vector<size_t>& sorted_idx, const str& key) {
    size_t found = npos, lo = 0, hi = sorted_idx.size();
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        int c = compare(*names[sorted_idx[mid]], key);
        if (c < 0) {
            lo = mid + 1;
        } else {
            if (c == 0) found = mid;
            hi = mid;
        }
    }
    return found;
}

std::vector<const str*> file_names, provide_names;

bool is_declared(const str& path) {
    return find_first(file_names, files_sorted, path) != npos;
}

// ---- params ----

void set_option(const str& value) {
    if (value == "openmp") {
        openmp = true;
    } else if (value == "d-lines-as-code") {
        d_lines_as_code = true;
    } else if (value == "cpp") {
        cpp_everywhere = true;
    } else if (starts_with(value, "fixed-line-length ")) {
        size_t k = 18, digits = 0, number = 0;
        while (k < value.size() && value[k] == ' ') k++;
        for (; k < value.size() && value[k] >= '0' && value[k] <= '9' && digits < 9; k++, digits++) {
            number = number * 10 + static_cast<size_t>(value[k] - '0');
        }
        if (digits == 0) die("bad option: " + value);
        fixed_line_length = number;
    } else {
        die("unknown option: " + value);
    }
}

void read_params(const str& params) {
    str data, line;
    if (!read_file(params, data)) die("cannot open " + params);
    Records records(data);
    bool first = true;
    while (records.next(line)) {
        if (first) strip_bom(line);
        first = false;
        drop_cr(line);
        line.erase(len_trim(line));
        if (line.empty()) continue;
        size_t blank = line.find(' ');
        str key = line.substr(0, blank);
        str value = blank == npos ? str() : line.substr(blank + 1);
        if (key == "order") {
            order_path = value;
            has_order = true;
        } else if (key == "empty") {
            empty_path = value;
            has_empty = true;
        } else if (key == "dump") {
            dump_path = value;
            has_dump = true;
        } else if (key == "src") {
            srcs.push_back(normalized(value));
        } else if (key == "file") {
            files.push_back(normalized(value));
        } else if (key == "include") {
            include_dirs.push_back(normalized(value));
        } else if (key == "option") {
            set_option(value);
        } else {
            die("unknown params line: " + line);
        }
    }
    if (!has_order || !has_empty) die("params file needs an `order` and an `empty` line");
    // sources can be included too
    files.insert(files.end(), srcs.begin(), srcs.end());
    for (size_t k = 0; k < files.size(); k++) file_names.push_back(&files[k]);
    files_sorted = sort_index(file_names);
}

// ---- scanning ----

void scan_file(size_t owner, const str& path, bool fixed_form, bool preprocessed, int depth);

// a second read of a file finds the same modules and uses again
void scan_once(size_t owner, const str& file, bool fixed, bool preprocessed, int depth) {
    for (size_t j = 0; j < included.size(); j++) {
        if (included[j] == file) return;
    }
    included.push_back(file);
    scan_file(owner, file, fixed, preprocessed, depth + 1);
}

// reads an included file into the includer's source, if it is a declared file.
// an undeclared or missing one is skipped: the compile reports it
void include_file(size_t owner, const str& includer, const str& name, bool near_includer, bool fixed,
                  bool preprocessed, int depth) {
    if (depth >= max_include_depth) return;
    str candidate = normalized(name);
    if (starts_with(candidate, "/") || candidate.find(':') == 1) {
        if (is_declared(candidate)) scan_once(owner, candidate, fixed, preprocessed, depth);
        return;
    }
    if (near_includer) {
        candidate = normalized(join(dirname(includer), name));
        if (is_declared(candidate)) {
            scan_once(owner, candidate, fixed, preprocessed, depth);
            return;
        }
    }
    for (size_t k = 0; k < include_dirs.size(); k++) {
        candidate = normalized(join(include_dirs[k], name));
        if (is_declared(candidate)) {
            scan_once(owner, candidate, fixed, preprocessed, depth);
            return;
        }
    }
}

// #include "file" (searched next to the includer first) or #include <file>
void directive(size_t owner, const str& path, const str& line, bool fixed, bool preprocessed, int depth) {
    str text = after(line, line.find('#') + 1);
    str low = text;
    lower(low);
    if (!starts_with(low, "include")) return;
    str rest = after(text, 7);
    if (rest.size() < 3 || (rest[0] != '"' && rest[0] != '<')) return;
    size_t close = rest.find(rest[0] == '"' ? '"' : '>', 1);
    if (close == npos || close < 2) return;
    include_file(owner, path, rest.substr(1, close - 1), rest[0] == '"', fixed, preprocessed, depth);
}

bool is_procedure_word(const str& name) {
    return starts_with(name, "procedure") || starts_with(name, "subroutine") || starts_with(name, "function") ||
           starts_with(name, "pure") || starts_with(name, "impure") || starts_with(name, "elemental") ||
           starts_with(name, "recursive") || starts_with(name, "non_recursive") || starts_with(name, "simple");
}

void add_provide(size_t owner, const str& name, const str& origin) {
    Provide p;
    p.name = name;
    p.origin = origin;
    p.owner = owner;
    provides.push_back(p);
}

void add_need(size_t owner, const str& name) {
    Need n;
    n.name = name;
    n.owner = owner;
    needs.push_back(n);
}

// one statement: text[begin, end)
void statement(size_t owner, const str& path, const str& text, size_t begin, size_t end, bool fixed,
               bool preprocessed, int depth) {
    size_t first = begin, last = end;
    while (first < last && text[first] == ' ') first++;
    if (first == last) return;
    while (text[last - 1] == ' ') last--;
    // a statement label
    size_t n = 0;
    while (first + n < last && text[first + n] >= '0' && text[first + n] <= '9') n++;
    if (n > 0 && n <= 5 && first + n < last && text[first + n] == ' ') {
        first += n;
        while (text[first] == ' ') first++;
    }
    // module, submodule, use, include: nothing else needs a copy (a data
    // statement can run over thousands of lines)
    if (!in_set(text[first], "msuiMSUI")) return;
    str original = text.substr(first, last - first);
    str low = original;
    lower(low);

    if (starts_with(low, "module") && low.size() > 6) {
        // `module x` and nothing after it. `module procedure x`, `module function f()`
        // and friends have more words and are not module statements
        str rest = after(low, 6);
        n = name_length(rest);
        if (n == 0 || n < rest.size()) return;
        // the name can be glued to the keyword: fixed form ignores blanks, and flang
        // reads free-form `module&` + `&x` as `module x`. glued, it can also be the
        // next keyword (`moduleprocedure`)
        if (low[6] != ' ' && is_procedure_word(rest)) return;
        add_provide(owner, rest, path);
    } else if (starts_with(low, "submodule")) {
        // submodule (parent) x   or   submodule (parent:ancestor) x
        str rest = after(low, 9);
        if (!starts_with(rest, "(")) return;
        size_t close = rest.find(')');
        if (close == npos) return;
        str inside = after(rest.substr(1, close - 1), 0);
        rest = after(rest, close + 1);
        n = name_length(rest);
        if (n == 0) return;
        size_t colon = inside.find(':');
        if (colon == npos) {
            add_need(owner, inside);
            add_provide(owner, inside + ":" + rest.substr(0, n), path);
        } else {
            str parent = inside.substr(0, colon);
            parent.erase(len_trim(parent));
            add_need(owner, parent);
            add_need(owner, parent + ":" + after(inside, colon + 1));
            add_provide(owner, parent + ":" + rest.substr(0, n), path);
        }
    } else if (starts_with(low, "use")) {
        // use x   use :: x   use, non_intrinsic :: x   (intrinsic ones are the compiler's)
        if (low.size() == 3) return;
        bool separated = in_set(low[3], " ,:");
        if (!separated && !in_set(low[3], "abcdefghijklmnopqrstuvwxyz_")) return;
        str rest = after(low, 3);
        if (starts_with(rest, ",")) {
            size_t colons = rest.find("::");
            if (colons == npos) return;
            str attributes = rest.substr(0, colons + 1);
            if (attributes.find("intrinsic") != npos && attributes.find("non_intrinsic") == npos) return;
            rest = after(rest, colons + 2);
        } else if (starts_with(rest, "::")) {
            rest = after(rest, 2);
        } else if (starts_with(rest, ":")) {
            return;  // a construct named use
        }
        n = name_length(rest);
        if (n == 0) return;
        // only the name, or the name and its only/rename list. glued to the
        // keyword (`usex`) it could be a variable in a list, so the list must
        // look like one
        str tail = after(rest, n);
        if (!tail.empty()) {
            if (tail[0] != ',') return;
            if (!separated && !(starts_with(after(tail, 1), "only") || tail.find("=>") != npos)) return;
        }
        add_need(owner, rest.substr(0, n));
    } else if (starts_with(low, "include")) {
        // include 'file', read in place in this file's form
        str rest = after(original, 7);
        if (rest.size() < 3) return;
        char quote = rest[0];
        if (quote != '\'' && quote != '"') return;
        size_t close = rest.find(quote, 1);
        if (close == npos || close < 2) return;
        if (!after(rest, close + 1).empty()) return;
        include_file(owner, path, rest.substr(1, close - 1), true, fixed, preprocessed, depth);
    }
}

// one logical line: its statements, split at `;` outside quotes
void statements(size_t owner, const str& path, const str& text, bool fixed, bool preprocessed, int depth) {
    char quote = ' ';
    size_t start = 0;
    for (size_t k = 0; k < text.size(); k++) {
        char c = text[k];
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
    statement(owner, path, text, start, text.size(), fixed, preprocessed, depth);
}

// appends the code of text[from, ...), up to a comment outside quotes. in free
// form a trailing & continues the statement
void append_code(str& statement_text, const str& text, size_t from, char& quote, bool free, bool& continued) {
    size_t cut = text.size();
    for (size_t k = from; k < text.size(); k++) {
        char c = text[k];
        if (quote == ' ') {
            if (c == '!') {
                cut = k;
                break;
            } else if (c == '\'' || c == '"') {
                quote = c;
            }
        } else if (c == quote) {
            quote = ' ';
        }
    }
    size_t last = cut;
    while (last > from && text[last - 1] == ' ') last--;
    continued = false;
    if (free && last > from && text[last - 1] == '&') {
        continued = true;
        last--;
    }
    statement_text.append(text, from, last - from);
}

// dec tab format: a tab in columns 1-6 ends the label field; a digit 1-9
// after it is the continuation column
void expand_tab_field(str& line) {
    size_t t = 0;
    while (t < 6 && t < line.size() && line[t] != '\t') t++;
    if (t == 6 || t == line.size()) return;
    if (verify(line.substr(0, t), " 0123456789") != npos) return;
    str label = line.substr(0, t);
    str rest = line.substr(t + 1);
    size_t width = !rest.empty() && in_set(rest[0], "123456789") ? 5 : 6;
    line = label + str(width - label.size(), ' ') + rest;
}

// c$ / *$ / !$ in columns 1-2, then blanks or digits up to column 5
bool is_fixed_sentinel(const str& line) {
    if (line.size() < 2 || !in_set(line[0], "cC*!") || line[1] != '$') return false;
    for (size_t k = 2; k < 5 && k < line.size(); k++) {
        if (!in_set(line[k], " 0123456789")) return false;
    }
    return true;
}

// free form `!$ ` or `!$&` starts an openmp conditional line, not `!$omp`
void free_sentinel(str& line) {
    size_t p = verify(line, " ");
    if (p == npos || p + 1 >= line.size()) return;
    if (line[p] != '!' || line[p + 1] != '$') return;
    if (p + 2 < line.size() && line[p + 2] != ' ' && line[p + 2] != '&') return;
    line[p] = ' ';
    line[p + 1] = ' ';
}

// `dir$ fixed` / `dir$ free` (also dec$) after the comment character
void read_form_switch(const str& text, bool& fixed) {
    str low = text.substr(0, len_trim(text));
    lower(low);
    if (!starts_with(low, "dir$") && !starts_with(low, "dec$")) return;
    str rest = after(low, 4);
    if (rest == "fixed") fixed = true;
    if (rest == "free") fixed = false;
}

void scan_file(size_t owner, const str& path, bool fixed_form, bool preprocessed, int depth) {
    str data;
    if (!read_file(path, data)) {
        if (depth == 0) die("cannot open " + path);
        return;  // an include that cannot be read: the compiler will say so
    }
    Records records(data);
    str line, more, pending_text;
    bool fixed = fixed_form, pending = false, in_directive = false, continued = false;
    char quote = ' ';
    bool first_record = true;
    while (records.next(line)) {
        if (first_record) strip_bom(line);
        first_record = false;
        drop_cr(line);

        // a directive, and the lines it continues with a trailing backslash
        if (in_directive) {
            in_directive = ends_in_backslash(line);
            continue;
        }
        if (is_directive(line, fixed)) {
            in_directive = ends_in_backslash(line);
            directive(owner, path, line, fixed, preprocessed, depth);
            continue;
        }
        // cpp joins a line that ends in a backslash with the next one
        if (preprocessed) {
            while (ends_in_backslash(line)) {
                line.erase(len_trim(line) - 1);
                if (!records.next(more)) break;
                drop_cr(more);
                line += more;
            }
        }

        if (fixed) {
            expand_tab_field(line);
            blank_out(line);
            if (!line.empty()) {
                if (openmp && is_fixed_sentinel(line)) {
                    line[0] = ' ';
                    line[1] = ' ';
                } else if (d_lines_as_code && in_set(line[0], "dD")) {
                    line[0] = ' ';
                } else if (in_set(line[0], "cC*!%dD")) {
                    // a comment line, maybe `!dir$ free`
                    bool switched = fixed;
                    if (in_set(line[0], "cC*!")) read_form_switch(line.substr(1), switched);
                    if (switched != fixed) {
                        if (pending) statements(owner, path, pending_text, fixed, preprocessed, depth);
                        pending = false;
                        fixed = switched;
                    }
                    continue;
                }
            }
            if (fixed_line_length > 0 && line.size() > fixed_line_length) line.erase(fixed_line_length);
            size_t first = verify(line, " ");
            if (first == npos) continue;
            if (line[first] == '!' && first != 5) continue;
            if (line.size() < 6) line.append(6 - line.size(), ' ');
            // a continuation (columns 1-5 blank, column 6 not blank or 0) is joined
            // as is: blanks do not separate words in fixed form. otherwise columns
            // 1-5 are the label and a new statement starts. letters there are no
            // label: flang then reads the line from column 1, so do we
            size_t label_end = verify(line, " 0123456789");
            size_t start = label_end != npos && label_end < 5 ? 0 : 6;
            bool continuation = pending && first >= 5 && line[5] != ' ' && line[5] != '0';
            if (start == 0 || !continuation) {
                if (pending) statements(owner, path, pending_text, fixed, preprocessed, depth);
                pending_text.clear();
                quote = ' ';
                pending = true;
            }
            append_code(pending_text, line, start, quote, false, continued);
        } else {
            blank_out(line);
            if (openmp) free_sentinel(line);
            size_t first = verify(line, " ");
            if (first == npos) continue;
            if (line[first] == '!') {
                bool switched = fixed;
                read_form_switch(line.substr(first + 1), switched);
                if (!pending) fixed = switched;
                continue;
            }
            size_t from = 0;
            if (pending) {
                if (line[first] == '&') {
                    from = first + 1;
                } else if (quote == ' ') {
                    pending_text += ' ';
                }
            } else {
                pending_text.clear();
                quote = ' ';
            }
            append_code(pending_text, line, from, quote, true, continued);
            pending = continued;
            if (!pending) statements(owner, path, pending_text, fixed, preprocessed, depth);
        }
    }
    if (pending) statements(owner, path, pending_text, fixed, preprocessed, depth);
}

// ---- ordering ----

// the source that provides a name: the asking source itself if it does
// (several sources can include one module file), else the first one; npos if none
size_t provider(const str& name, size_t asking) {
    size_t pos = find_first(provide_names, provides_sorted, name);
    if (pos == npos) return npos;
    for (size_t k = pos; k < provides_sorted.size(); k++) {
        const Provide& p = provides[provides_sorted[k]];
        if (compare(p.name, name) != 0) break;
        if (p.owner == asking) return asking;
    }
    return provides[provides_sorted[pos]].owner;
}

str where(const Provide& p) {
    str text = srcs[p.owner];
    if (p.origin != text) text += " (in " + p.origin + ")";
    return text;
}

// one module defined in two places. the same included file read by two
// sources is one definition
void check_duplicates() {
    size_t k = 0;
    while (k < provides_sorted.size()) {
        const Provide& first = provides[provides_sorted[k]];
        size_t j = k + 1;
        for (; j < provides_sorted.size(); j++) {
            const Provide& other = provides[provides_sorted[j]];
            if (compare(other.name, first.name) != 0) break;
            if (other.owner != first.owner && other.origin != first.origin) {
                die("module '" + first.name + "' is defined by both " + where(first) + " and " + where(other));
            }
        }
        k = j;
    }
}

// depth-first, without recursion: a source is emitted after the sources
// whose modules it needs
void order_sources() {
    size_t n = srcs.size();
    std::vector<char> state(n, 0);  // 0 = not visited, 1 = on the stack, 2 = done
    std::vector<size_t> stack, next;
    for (size_t root = 0; root < n; root++) {
        if (end_provide[root] == first_provide[root] || state[root] != 0) continue;
        stack.assign(1, root);
        next.assign(1, first_need[root]);
        state[root] = 1;
        while (!stack.empty()) {
            size_t node = stack.back();
            if (next.back() < end_need[node]) {
                size_t k = next.back()++;
                size_t dependency = provider(needs[k].name, node);
                if (dependency == npos || dependency == node || state[dependency] == 2) continue;
                if (state[dependency] == 1) {
                    size_t from = 0;
                    while (stack[from] != dependency) from++;
                    str chain;
                    for (size_t s = from; s < stack.size(); s++) chain += srcs[stack[s]] + " -> ";
                    die("modules depend on each other in a cycle: " + chain + srcs[dependency]);
                }
                stack.push_back(dependency);
                next.push_back(first_need[dependency]);
                state[dependency] = 1;
            } else {
                state[node] = 2;
                sorted.push_back(node);
                stack.pop_back();
                next.pop_back();
            }
        }
    }
}

// ---- output ----

// a response-file argument: always quoted, so blanks and quotes in a path
// survive, and never read as an option
str quoted(const str& path) {
    str text = "\"";
    if (starts_with(path, "-")) text += "./";
    for (size_t k = 0; k < path.size(); k++) {
        if (path[k] == '"' || path[k] == '\\') text += '\\';
        text += path[k];
    }
    return text + "\"";
}

void write_outputs() {
    // valid code with nothing to warn about, so -pedantic -Werror is fine
    write_file(empty_path,
               "! written by rules_fortran: the module pass needs at least one source\n"
               "subroutine rules_fortran_module_pass_placeholder\n"
               "end subroutine rules_fortran_module_pass_placeholder\n");
    str order;
    if (sorted.empty()) order += quoted(empty_path) + "\n";
    for (size_t k = 0; k < sorted.size(); k++) order += quoted(srcs[sorted[k]]) + "\n";
    write_file(order_path, order);
}

// for tests: what was read from each source
void dump() {
    str text;
    for (size_t s = 0; s < srcs.size(); s++) {
        text += "S " + srcs[s] + "\n";
        for (size_t k = first_provide[s]; k < end_provide[s]; k++) text += "P " + provides[k].name + "\n";
        for (size_t k = first_need[s]; k < end_need[s]; k++) text += "N " + needs[k].name + "\n";
    }
    write_file(dump_path, text);
}

}  // namespace

int main(int argc, char** argv) {
    if (argc < 2 || argv[1][0] == '\0') die("usage: module_order <params file>");
    read_params(argv[1]);

    size_t n = srcs.size();
    first_provide.resize(n);
    end_provide.resize(n);
    first_need.resize(n);
    end_need.resize(n);
    for (size_t i = 0; i < n; i++) {
        first_provide[i] = provides.size();
        first_need[i] = needs.size();
        included.clear();
        scan_file(i, srcs[i], is_fixed_form(srcs[i]), cpp_everywhere || is_preprocessed(srcs[i]), 0);
        end_provide[i] = provides.size();
        end_need[i] = needs.size();
    }
    if (has_dump) dump();

    for (size_t k = 0; k < provides.size(); k++) provide_names.push_back(&provides[k].name);
    provides_sorted = sort_index(provide_names);
    check_duplicates();
    order_sources();
    write_outputs();
    return 0;
}
