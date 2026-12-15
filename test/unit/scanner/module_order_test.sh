#!/usr/bin/env bash
# runs the module scanner directly on small cases: errors, limits, the order file
set -uo pipefail

# --- begin runfiles.bash initialization v3 ---
# Copy-pasted from the Bazel Bash runfiles library v3.
set -uo pipefail; set +e; f=bazel_tools/tools/bash/runfiles/runfiles.bash
# shellcheck disable=SC1090
source "${RUNFILES_DIR:-/dev/null}/$f" 2>/dev/null || \
    source "$(grep -sm1 "^$f " "${RUNFILES_MANIFEST_FILE:-/dev/null}" | cut -f2- -d' ')" 2>/dev/null || \
    source "$0.runfiles/$f" 2>/dev/null || \
    source "$(grep -sm1 "^$f " "$0.runfiles_manifest" | cut -f2- -d' ')" 2>/dev/null || \
    source "$(grep -sm1 "^$f " "$0.exe.runfiles_manifest" | cut -f2- -d' ')" 2>/dev/null || \
    { echo>&2 "ERROR: cannot find $f"; exit 1; }; f=; set -e
# --- end runfiles.bash initialization v3 ---
set +e

scanner="$(rlocation "$1")"
[ -x "$scanner" ] || { echo "scanner not found: $1" >&2; exit 1; }
cd "$TEST_TMPDIR" || exit 1

failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
text() { cat "$1"; }  # as written: the scanner ends lines the same way on every platform

# writes a params file for the sources (and `file`/`include`/`option` lines) given
params() {
  local dir=$1; shift
  { echo "order $dir/order"; echo "empty $dir/empty.f90"
    for a in "$@"; do echo "$a"; done; } > "$dir/params"
}

# Scenario: a long chain of modules
# Given 3000 sources, each using the next one's module
# When the scanner runs (with a small stack where the shell can set one)
# Then the last module of the chain comes first in the order file
mkdir -p chain
n=3000
srcs=()
for ((i = 0; i < n; i++)); do
  f=$(printf 'chain/m%05d.f90' "$i")
  if ((i + 1 < n)); then
    printf 'module m%05d\n  use m%05d\nend module\n' "$i" $((i + 1)) > "$f"
  else
    printf 'module m%05d\nend module\n' "$i" > "$f"
  fi
  srcs+=("src $f")
done
params chain "${srcs[@]}"
( ulimit -s 256 2>/dev/null; "$scanner" chain/params ) || fail "chain: scanner failed"
[ "$(text chain/order | sed -n 1p)" = "\"chain/m02999.f90\"" ] || fail "chain: first is $(text chain/order | sed -n 1p)"
[ "$(wc -l < chain/order | tr -d ' ')" = "$n" ] || fail "chain: expected $n lines"

# Scenario: one statement over 20000 lines
# Given a fixed-form DATA statement continued over 20000 lines, then a USE
# When the scanner runs (with a small stack where the shell can set one)
# Then it reads the USE after it
mkdir -p data
{ printf '      MODULE BIGDATA\n      USE DATAKINDS\n      REAL X(20001)\n      DATA X /1.0\n'
  for ((i = 0; i < 20000; i++)); do printf '     &, 1.0\n'; done
  printf '     &/\n      END MODULE\n'; } > data/big.f
printf '      MODULE DATAKINDS\n      END MODULE\n' > data/kinds.f
params data "src data/big.f" "src data/kinds.f"
( ulimit -s 256 2>/dev/null; "$scanner" data/params ) || fail "data: scanner failed"
[ "$(text data/order)" = "$(printf '%s\n' '"data/kinds.f"' '"data/big.f"')" ] || fail "data: order was $(text data/order)"

# Scenario: a real cycle
# Given two sources whose modules use each other
# When the scanner runs
# Then it fails and names both files in the cycle
mkdir -p cycle
printf 'module ya\n  use yb\nend module\n' > cycle/a.f90
printf 'module yb\n  use ya\nend module\n' > cycle/b.f90
params cycle "src cycle/a.f90" "src cycle/b.f90"
out=$("$scanner" cycle/params 2>&1) && fail "cycle: scanner succeeded"
case "$out" in
  *"cycle: cycle/a.f90 -> cycle/b.f90 -> cycle/a.f90"*) ;;
  *) fail "cycle: message was: $out" ;;
esac

# Scenario: one module defined twice
# Given two sources that define module dup, one of them through an include
# When the scanner runs
# Then it fails and names both places
mkdir -p dup
printf 'module dup\nend module\n' > dup/a.f90
printf 'module dup\nend module\n' > dup/dup.inc
printf "include 'dup.inc'\n" > dup/b.f90
params dup "file dup/dup.inc" "src dup/a.f90" "src dup/b.f90"
out=$("$scanner" dup/params 2>&1) && fail "dup: scanner succeeded"
case "$out" in
  *"module 'dup' is defined by both dup/a.f90 and dup/b.f90 (in dup/dup.inc)"*) ;;
  *) fail "dup: message was: $out" ;;
esac

# Scenario: an include file outside the declared inputs
# Given a source including a file that exists but is not in the params
# When the scanner runs
# Then the scanner leaves the file unread, so the scan stays limited to declared inputs
mkdir -p undeclared
printf 'module hidden\nend module\n' > undeclared/hidden.inc
printf "include 'hidden.inc'\nmodule shown\nend module\n" > undeclared/a.f90
printf 'module other\nend module\n' > undeclared/b.f90
params undeclared "src undeclared/a.f90" "src undeclared/b.f90" "dump undeclared/dump"
"$scanner" undeclared/params || fail "undeclared: scanner failed"
grep -q "^P hidden" undeclared/dump && fail "undeclared: read an undeclared file"
grep -q "^P shown" undeclared/dump || fail "undeclared: missed module shown"

# Scenario: no source defines a module
# Given two sources with subroutines only
# When the scanner runs
# Then the order file lists only the placeholder, which is valid code
mkdir -p nomod
printf 'subroutine x\nend subroutine\n' > nomod/x.f90
printf 'subroutine y\nend subroutine\n' > nomod/y.f90
params nomod "src nomod/x.f90" "src nomod/y.f90"
"$scanner" nomod/params || fail "nomod: scanner failed"
[ "$(text nomod/order)" = "\"nomod/empty.f90\"" ] || fail "nomod: order was $(text nomod/order)"
grep -q "^subroutine rules_fortran_module_pass_placeholder" nomod/empty.f90 || fail "nomod: placeholder has no code"

# Scenario: paths that a response file misreads when unquoted
# Given sources whose paths hold a blank or a double quote (not on windows), or start with -
# When the scanner runs
# Then the scanner writes each quoted and escaped, and puts ./ in front of the - one
mkdir -p -- "odd dir" -dash
printf 'module o1\nend module\n' > "odd dir/a.f90"
printf 'module o2\nend module\n' > -dash/b.f90
odd=("src odd dir/a.f90" "src -dash/b.f90")
expected=$(printf '%s\n' '"odd dir/a.f90"' '"./-dash/b.f90"')
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) ;;
  *)
    mkdir -p 'q"dir'
    printf 'module o3\nend module\n' > 'q"dir/c.f90'
    odd+=('src q"dir/c.f90')
    expected=$(printf '%s\n' "$expected" '"q\"dir/c.f90"')
    ;;
esac
params . "${odd[@]}"
"$scanner" params || fail "odd: scanner failed"
[ "$(text order)" = "$expected" ] || fail "odd: order was $(text order)"

# Scenario: the same bytes on every platform
# Given three sources, one with windows line ends
# When the scanner runs with a dump
# Then the order file, the dump and the placeholder hold no carriage return
# And together they have the checksum that every platform gets
mkdir -p bytes
printf 'module b1\r\n  use b2\r\nend module\r\n' > bytes/a.f90
printf 'module b2\nend module\n' > bytes/b.f90
printf 'module b3\n  use b1\nend module\n' > bytes/c.f90
params bytes "src bytes/c.f90" "src bytes/a.f90" "src bytes/b.f90" "dump bytes/dump"
"$scanner" bytes/params || fail "bytes: scanner failed"
for f in bytes/order bytes/dump bytes/empty.f90; do
  [ "$(tr -cd '\015' < "$f" | wc -c | tr -d ' ')" = 0 ] || fail "bytes: $f holds a carriage return"
done
[ "$(cat bytes/order)" = "$(printf '%s\n' '"bytes/b.f90"' '"bytes/a.f90"' '"bytes/c.f90"')" ] || fail "bytes: order was $(cat bytes/order)"
sum=$(cat bytes/order bytes/dump bytes/empty.f90 | cksum | tr -s ' \t' ' ')
[ "$sum" = "2428348865 281" ] || fail "bytes: checksum was $sum"

# the lines of a dump under one source: `needs dir/dump dir/a.F90` prints its N names
needs() { awk -v s="S $2" '$0 == s {on = 1; next} /^S / {on = 0} on && /^N / {print $2}' "$1" | tr '\n' ' '; }
provides() { awk -v s="S $2" '$0 == s {on = 1; next} /^S / {on = 0} on && /^P / {print $2}' "$1" | tr '\n' ' '; }

# Scenario: one module with a variant per branch
# Given two sources that define module impl, one under #ifdef USE_A, one under #ifndef USE_A
# And the params define USE_A
# When the scanner runs
# Then it reports no duplicate, and only the first source provides impl
mkdir -p variants
printf '#ifdef USE_A\nmodule impl\nend module\n#endif\n' > variants/a.F90
printf '#ifndef USE_A\nmodule impl\nend module\n#endif\n' > variants/b.F90
printf 'module user\n  use impl\nend module\n' > variants/user.F90
params variants "define USE_A" "src variants/user.F90" "src variants/a.F90" "src variants/b.F90" "dump variants/dump"
"$scanner" variants/params || fail "variants: scanner failed"
[ "$(provides variants/dump variants/a.F90)" = "impl " ] || fail "variants: a.F90 provides $(provides variants/dump variants/a.F90)"
[ "$(provides variants/dump variants/b.F90)" = "" ] || fail "variants: b.F90 provides $(provides variants/dump variants/b.F90)"
[ "$(text variants/order | sed -n 1p)" = '"variants/a.F90"' ] || fail "variants: first is $(text variants/order | sed -n 1p)"

# Scenario: a source that the compiler does not preprocess
# Given the same two variants in .f90 sources
# When the scanner runs
# Then it reads both, as the compiler would, and reports the duplicate
mkdir -p lowercase
printf '#ifdef USE_A\nmodule impl\nend module\n#endif\n' > lowercase/a.f90
printf '#ifndef USE_A\nmodule impl\nend module\n#endif\n' > lowercase/b.f90
params lowercase "define USE_A" "src lowercase/a.f90" "src lowercase/b.f90"
out=$("$scanner" lowercase/params 2>&1) && fail "lowercase: scanner succeeded"
case "$out" in
  *"module 'impl' is defined by both"*) ;;
  *) fail "lowercase: message was: $out" ;;
esac

# Scenario: conditions with operators, values and other branches
# Given uses under #if 0, #if defined(A) && !defined(B), #elif VERSION >= 3 and #else
# And a use under #if AT_LEAST(3), a macro with an argument that the file defines
# And the params define A and VERSION=3
# When the scanner runs
# Then it reads the uses of the branches that those values select, and no other
mkdir -p expr
{
  printf 'module e\n'
  printf '#if 0\n  use never\n#endif\n'
  printf '#if defined(A) && !defined(B)\n  use first\n#elif VERSION >= 3\n  use second\n#else\n  use third\n#endif\n'
  printf '#if defined(B)\n  use not_b\n#elif VERSION >= 3\n  use by_version\n#else\n  use by_else\n#endif\n'
  printf '#define AT_LEAST(x) (VERSION >= x)\n'
  printf '#if AT_LEAST(3) && (VERSION * 2 == 6 || 1 / 0)\n  use by_call\n#endif\n'
  printf '#if !AT_LEAST(3)\n  use not_by_call\n#endif\n'
  printf '#undef A\n#ifdef A\n  use after_undef\n#endif\n'
  printf 'end module\n'
} > expr/e.F90
params expr "define A" "define VERSION=3" "undefine B" "src expr/e.F90" "dump expr/dump"
"$scanner" expr/params || fail "expr: scanner failed"
[ "$(needs expr/dump expr/e.F90)" = "first by_version by_call " ] || fail "expr: needs were $(needs expr/dump expr/e.F90)"

# Scenario: a macro that an included header defines
# Given a declared header with #define HAVE_FAST behind an include guard, included twice by a source
# And uses under #ifdef HAVE_FAST and under #ifndef HAVE_FAST
# And the compiler's answer that the guard is no macro
# When the scanner runs
# Then it reads the first use only
mkdir -p header
printf '#ifndef CONFIG_H\n#define CONFIG_H\n#define HAVE_FAST 1\n#endif\n' > header/config.h
printf '#include "config.h"\n#include "config.h"\nmodule h\n#ifdef HAVE_FAST\n  use fast\n#endif\n#ifndef HAVE_FAST\n  use slow\n#endif\nend module\n' > header/h.F90
printf '      call rules_fortran_no_macro("CONFIG_H")\n' > header/answers
params header "answers header/answers" "file header/config.h" "src header/h.F90" "dump header/dump"
"$scanner" header/params || fail "header: scanner failed"
[ "$(needs header/dump header/h.F90)" = "fast " ] || fail "header: needs were $(needs header/dump header/h.F90)"

# Scenario: a header named through a macro
# Given a source with `# include APP_HEADER`, and the params define APP_HEADER="app.h"
# And that header defines WITH_FAST, and the source has uses under #ifdef WITH_FAST and under its #else
# When the scanner runs
# Then it reads the header and the first use only
mkdir -p named
printf '#define WITH_FAST\n' > named/app.h
printf 'module n\n#if defined APP_HEADER\n# include APP_HEADER\n#endif\n#ifdef WITH_FAST\n  use fast\n#else\n  use slow\n#endif\nend module\n' > named/n.F90
params named 'define APP_HEADER="app.h"' "file named/app.h" "src named/n.F90" "dump named/dump"
"$scanner" named/params || fail "named: scanner failed"
[ "$(needs named/dump named/n.F90)" = "fast " ] || fail "named: needs were $(needs named/dump named/n.F90)"

# Scenario: a module named through a macro
# Given `use BACKEND` and `module NAME`, and the params define BACKEND=backend_fast and NAME=Real_Name
# When the scanner runs
# Then it reads backend_fast as the use and real_name as the module
mkdir -p macro
printf 'module NAME\n  use BACKEND, only: run\nend module\n' > macro/m.F90
params macro "define BACKEND=backend_fast" "define NAME=Real_Name" "src macro/m.F90" "dump macro/dump"
"$scanner" macro/params || fail "macro: scanner failed"
[ "$(needs macro/dump macro/m.F90)" = "backend_fast " ] || fail "macro: needs were $(needs macro/dump macro/m.F90)"
[ "$(provides macro/dump macro/m.F90)" = "real_name " ] || fail "macro: provides were $(provides macro/dump macro/m.F90)"

# Scenario: a condition that nothing decides
# Given uses under #ifdef __SOME_COMPILER__ and under its #else
# And a use under a condition that follows an #include of a file outside the declared ones
# When the scanner runs with no answers from a compiler
# Then it reads the uses of every such branch, as it did before it read conditions
mkdir -p unknown
{
  printf 'module u\n'
  printf '#ifdef __SOME_COMPILER__\n  use one\n#else\n  use other\n#endif\n'
  printf '#include "not_declared.h"\n'
  printf '#ifdef FROM_THAT_HEADER\n  use maybe\n#endif\n'
  printf 'end module\n'
} > unknown/u.F90
params unknown "src unknown/u.F90" "dump unknown/dump"
"$scanner" unknown/params || fail "unknown: scanner failed"
[ "$(needs unknown/dump unknown/u.F90)" = "one other maybe " ] || fail "unknown: needs were $(needs unknown/dump unknown/u.F90)"

# Scenario: the scanner asks about the names it cannot decide
# Given sources that test __INTEL_COMPILER, _OPENMP and USE_A, and the params define USE_A
# When the scanner runs with an `ask` line
# Then it writes a source that tests __INTEL_COMPILER and _OPENMP, in that order, and not USE_A
# And it writes no order file
mkdir -p ask
printf 'module a\n#ifdef __INTEL_COMPILER\n  use b\n#endif\n#if defined(_OPENMP) && defined(USE_A)\n  use omp_part\n#endif\nend module\n' > ask/a.F90
printf 'module b\n  use a\nend module\n' > ask/b.F90
printf 'ask ask/probe.F90\ndefine USE_A\nsrc ask/b.F90\nsrc ask/a.F90\n' > ask/ask_params
"$scanner" ask/ask_params || fail "ask: scanner failed"
[ "$(grep -c '^#ifdef' ask/probe.F90)" = 2 ] || fail "ask: probe was $(cat ask/probe.F90)"
[ "$(grep '^#ifdef' ask/probe.F90 | tr '\n' ' ')" = "#ifdef _OPENMP #ifdef __INTEL_COMPILER " ] || fail "ask: order was $(grep '^#ifdef' ask/probe.F90 | tr '\n' ' ')"
grep -q 'call rules_fortran_macro("_OPENMP", _OPENMP)' ask/probe.F90 || fail "ask: no line for _OPENMP"
[ -e ask/order ] && fail "ask: wrote an order file"

# Scenario: the compiler's answers decide the rest
# Given the same sources, and the answers a compiler gives: __INTEL_COMPILER not defined, _OPENMP defined
# And the answer for _OPENMP continued over two lines, as flang prints a long line
# When the scanner runs with an `answers` line
# Then it reports no cycle, and reads omp_part and not b in the first source
printf '#line "ask/probe.F90" 1\n      subroutine rules_fortran_probe\n      call rules_fortran_no_macro("__INTEL_COMPILER")\n      call rules_fortran_macro("_OPENMP", 2020&\n     &11)\n      end subroutine\n' > ask/answers
params ask "answers ask/answers" "define USE_A" "src ask/b.F90" "src ask/a.F90" "dump ask/dump"
"$scanner" ask/params || fail "answers: scanner failed"
[ "$(needs ask/dump ask/a.F90)" = "omp_part " ] || fail "answers: needs were $(needs ask/dump ask/a.F90)"
[ "$(text ask/order)" = "$(printf '%s\n' '"ask/a.F90"' '"ask/b.F90"')" ] || fail "answers: order was $(text ask/order)"

# Scenario: the scanner asks about a name that follows an include it cannot read
# Given a source that includes a header outside the declared ones under #ifdef __VENDOR_LIB
# And a use under #ifdef WITH_PART after that include
# When the scanner runs with an `ask` line, then with answers that define neither name
# Then it asks about both names, and with the answers it reads no use
mkdir -p later
printf 'module l\n#ifdef __VENDOR_LIB\n#include <vendor_version.h>\n#endif\n#ifdef WITH_PART\n  use part\n#endif\nend module\n' > later/l.F90
printf 'ask later/probe.F90\nsrc later/l.F90\n' > later/ask_params
"$scanner" later/ask_params || fail "later: scanner failed on ask"
[ "$(grep '^#ifdef' later/probe.F90 | tr '\n' ' ')" = "#ifdef WITH_PART #ifdef __VENDOR_LIB " ] || fail "later: asked $(grep '^#ifdef' later/probe.F90 | tr '\n' ' ')"
printf '      call rules_fortran_no_macro("WITH_PART")\n      call rules_fortran_no_macro("__VENDOR_LIB")\n' > later/answers
params later "answers later/answers" "src later/l.F90" "dump later/dump"
"$scanner" later/params || fail "later: scanner failed"
[ "$(needs later/dump later/l.F90)" = "" ] || fail "later: needs were $(needs later/dump later/l.F90)"

# Scenario: a condition over two lines
# Given a source with `#if defined WITH_A || \` that continues with `defined WITH_B`, and the params define WITH_B
# And a `#define PICK \` that continues with `fast`, and `use PICK` under that #if, `use slow` under its #else
# When the scanner runs with answers that leave WITH_A undefined
# Then it reads the first use only, as `use fast`
mkdir -p joined
printf 'module j\n#define PICK \\\n  fast\n#if defined WITH_A || \\\n    defined WITH_B\n  use PICK\n#else\n  use slow\n#endif\nend module\n' > joined/j.F90
printf '      call rules_fortran_no_macro("WITH_A")\n' > joined/answers
params joined "define WITH_B" "answers joined/answers" "src joined/j.F90" "dump joined/dump"
"$scanner" joined/params || fail "joined: scanner failed"
[ "$(needs joined/dump joined/j.F90)" = "fast " ] || fail "joined: needs were $(needs joined/dump joined/j.F90)"

# Scenario: the scanner asks about a name that a branch it cannot decide defines
# Given a source with `#define DERIVED` under #ifdef WITH_BASE, and a use under #ifdef DERIVED
# When the scanner runs with an `ask` line, then with answers that define neither name
# Then it asks about both names, and with the answers it reads no use
mkdir -p derived
printf 'module v\n#ifdef WITH_BASE\n# define DERIVED\n#endif\n#ifdef DERIVED\n  use part\n#endif\nend module\n' > derived/v.F90
printf 'ask derived/probe.F90\nsrc derived/v.F90\n' > derived/ask_params
"$scanner" derived/ask_params || fail "derived: scanner failed on ask"
[ "$(grep '^#ifdef' derived/probe.F90 | tr '\n' ' ')" = "#ifdef DERIVED #ifdef WITH_BASE " ] || fail "derived: asked $(grep '^#ifdef' derived/probe.F90 | tr '\n' ' ')"
printf '      call rules_fortran_no_macro("DERIVED")\n      call rules_fortran_no_macro("WITH_BASE")\n' > derived/answers
params derived "answers derived/answers" "src derived/v.F90" "dump derived/dump"
"$scanner" derived/params || fail "derived: scanner failed"
[ "$(needs derived/dump derived/v.F90)" = "" ] || fail "derived: needs were $(needs derived/dump derived/v.F90)"

# Scenario: fixed form with a condition
# Given a fixed-form .F source with a continued use under #ifdef WITH_IO and a use under #else
# And the params define WITH_IO
# When the scanner runs
# Then it reads the continued use only
mkdir -p fixedcond
printf '      MODULE F\n#ifdef WITH_IO\n      USE\n     & IO_MOD\n#else\n      USE STUB\n#endif\n      END MODULE\n' > fixedcond/f.F
params fixedcond "define WITH_IO" "src fixedcond/f.F" "dump fixedcond/dump"
"$scanner" fixedcond/params || fail "fixedcond: scanner failed"
[ "$(needs fixedcond/dump fixedcond/f.F)" = "io_mod " ] || fail "fixedcond: needs were $(needs fixedcond/dump fixedcond/f.F)"

if ((failures > 0)); then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all passed"
