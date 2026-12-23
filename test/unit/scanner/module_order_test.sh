#!/usr/bin/env bash
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0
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
sources() { sed -n 's/^src //p' "$1"; }  # the sources of an order file, in order

# writes a params file for the sources (and `file`/`include`/`option` lines) given
params() {
  local dir=$1; shift
  { echo "order $dir/order"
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
[ "$(sources chain/order | sed -n 1p)" = "chain/m02999.f90" ] || fail "chain: first is $(sources chain/order | sed -n 1p)"
[ "$(sources chain/order | wc -l | tr -d ' ')" = "$n" ] || fail "chain: expected $n sources"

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
[ "$(sources data/order)" = "$(printf '%s\n' data/kinds.f data/big.f)" ] || fail "data: order was $(cat data/order)"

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

# Scenario: an include file with a Korean name
# Given a source that includes such a file, and one byte of its name is A0, a Latin-1 non-breaking space
# And the file defines a module that an earlier source uses
# When the scanner runs
# Then it reads the file, so the source with the include comes first
mkdir -p korean
printf 'module settings\nend module\n' > 'korean/설정.inc'
printf "include '설정.inc'\n" > korean/z.f90
printf 'module a\n  use settings\nend module\n' > korean/a.f90
params korean "file korean/설정.inc" "src korean/a.f90" "src korean/z.f90"
"$scanner" korean/params || fail "korean: scanner failed"
[ "$(sources korean/order | tr '\n' ' ')" = 'korean/z.f90 korean/a.f90 ' ] || fail "korean: order was $(cat korean/order)"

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

# Scenario: a source that comes with the compiler's text
# Given a source with `use tuned` under #ifdef TUNED and `use plain` under its #else
# And a `text` line after it that names a file with `use tuned` alone
# When the scanner runs
# Then it reads the use of the text, and the order file names the source
mkdir -p cooked
printf 'module c\n#ifdef TUNED\n  use tuned\n#else\n  use plain\n#endif\nend module\n' > cooked/c.F90
printf '# 1 "cooked/c.F90"\nmodule c\n\n  use tuned\n\n\n\nend module\n' > cooked/c.txt
printf 'module tuned\nend module\n' > cooked/tuned.f90
params cooked "src cooked/c.F90" "text cooked/c.txt" "src cooked/tuned.f90" "dump cooked/dump"
"$scanner" cooked/params || fail "cooked: scanner failed"
[ "$(grep '^N ' cooked/dump | tr '\n' ' ')" = "N tuned " ] || fail "cooked: needs were $(grep '^N ' cooked/dump | tr '\n' ' ')"
[ "$(sources cooked/order | tr '\n' ' ')" = 'cooked/tuned.f90 cooked/c.F90 ' ] || fail "cooked: order was $(cat cooked/order)"

# Scenario: one header with a module, in the text of two sources
# Given two sources whose texts hold module shk after a line marker that names shared.h
# And one text has the markers of gfortran, the other those of flang
# When the scanner runs
# Then it succeeds, as one file is one definition
mkdir -p mark
printf '# 1 "mark/a.F90"\n# 1 "<built-in>"\n# 1 "mark/shared.h" 1\nmodule shk\nend module\n# 2 "mark/a.F90" 2\nmodule a\n  use shk\nend module\n' > mark/a.txt
printf '#line "./mark/b.F90" 1\n#line "mark/shared.h" 1\n      module shk\n      end module\n#line "./mark/b.F90" 2\n      module b\n      use shk\n      end module\n' > mark/b.txt
params mark "src mark/a.F90" "text mark/a.txt" "src mark/b.F90" "text mark/b.txt"
out=$("$scanner" mark/params 2>&1) || fail "mark: scanner failed: $out"

# Scenario: a module of a header and the same module in a source
# Given the two sources above, and a third whose own text defines module shk
# When the scanner runs
# Then it fails and names the header and the third source
printf '# 1 "mark/c.F90"\nmodule shk\nend module\n' > mark/c.txt
params mark "src mark/a.F90" "text mark/a.txt" "src mark/b.F90" "text mark/b.txt" "src mark/c.F90" "text mark/c.txt"
out=$("$scanner" mark/params 2>&1) && fail "mark: scanner succeeded with two definitions"
case "$out" in
  *"module 'shk' is defined by both mark/a.F90 (in mark/shared.h) and mark/c.F90"*) ;;
  *) fail "mark: message was: $out" ;;
esac

# Scenario: no source defines a module
# Given two sources with subroutines only
# When the scanner runs
# Then the order file is empty
mkdir -p nomod
printf 'subroutine x\nend subroutine\n' > nomod/x.f90
printf 'subroutine y\nend subroutine\n' > nomod/y.f90
params nomod "src nomod/x.f90" "src nomod/y.f90"
"$scanner" nomod/params || fail "nomod: scanner failed"
{ [ -f nomod/order ] && [ ! -s nomod/order ]; } || fail "nomod: order was $(cat nomod/order)"

# Scenario: what a source comes after, and the modules it defines
# Given a source that uses three modules, one of them twice and one that no source defines
# And a source with two modules, and a submodule in a source of its own
# When the scanner runs
# Then the order file names each source that another comes after, once
# And it names the modules of each source, and no submodule
mkdir -p deps
printf 'module top\n  use left\n  use right\n  use left\n  use elsewhere\nend module\n' > deps/a.f90
printf 'module left\nend module\nmodule left2\nend module\n' > deps/b.f90
printf 'module right\n  use left\nend module\n' > deps/c.f90
printf 'submodule (top) detail\nend submodule\n' > deps/d.f90
params deps "src deps/a.f90" "src deps/b.f90" "src deps/c.f90" "src deps/d.f90"
"$scanner" deps/params || fail "deps: scanner failed"
expected=$(printf '%s\n' \
  "src deps/b.f90" "module left" "module left2" \
  "src deps/c.f90" "after 0" "module right" \
  "src deps/a.f90" "after 0" "after 1" "module top" \
  "src deps/d.f90" "after 2")
[ "$(cat deps/order)" = "$expected" ] || fail "deps: order was $(cat deps/order)"

# Scenario: paths with a blank, a double quote or a - in front
# Given sources whose paths hold a blank or a double quote (not on windows), or start with -
# When the scanner runs
# Then the scanner writes each as it is, and puts ./ in front of the - one
mkdir -p -- "odd dir" -dash
printf 'module o1\nend module\n' > "odd dir/a.f90"
printf 'module o2\nend module\n' > -dash/b.f90
odd=("src odd dir/a.f90" "src -dash/b.f90")
expected=$(printf '%s\n' 'odd dir/a.f90' './-dash/b.f90')
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) ;;
  *)
    mkdir -p 'q"dir'
    printf 'module o3\nend module\n' > 'q"dir/c.f90'
    odd+=('src q"dir/c.f90')
    expected=$(printf '%s\n' "$expected" 'q"dir/c.f90')
    ;;
esac
params . "${odd[@]}"
"$scanner" params || fail "odd: scanner failed"
[ "$(sources order)" = "$expected" ] || fail "odd: order was $(cat order)"

# Scenario: the same bytes on every platform
# Given three sources, one with windows line ends
# When the scanner runs with a dump
# Then the order file and the dump hold no carriage return
# And together they have the checksum that every platform gets
mkdir -p bytes
printf 'module b1\r\n  use b2\r\nend module\r\n' > bytes/a.f90
printf 'module b2\nend module\n' > bytes/b.f90
printf 'module b3\n  use b1\nend module\n' > bytes/c.f90
params bytes "src bytes/c.f90" "src bytes/a.f90" "src bytes/b.f90" "dump bytes/dump"
"$scanner" bytes/params || fail "bytes: scanner failed"
for f in bytes/order bytes/dump; do
  [ "$(tr -cd '\015' < "$f" | wc -c | tr -d ' ')" = 0 ] || fail "bytes: $f holds a carriage return"
done
[ "$(sources bytes/order)" = "$(printf '%s\n' bytes/b.f90 bytes/a.f90 bytes/c.f90)" ] || fail "bytes: order was $(cat bytes/order)"
sum=$(cat bytes/order bytes/dump | cksum | tr -s ' \t' ' ')
[ "$sum" = "3502279507 161" ] || fail "bytes: checksum was $sum"

if ((failures > 0)); then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all passed"
