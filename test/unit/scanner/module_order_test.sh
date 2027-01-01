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

# Scenario: a source that comes without a text
# Given a .f90 source with a use under #ifdef and another one under its #else
# When the scanner runs
# Then it reads both, as it does not know which branch is on
mkdir -p plain
printf 'module p\n#ifdef TUNED\n  use tuned\n#else\n  use untuned\n#endif\nend module\n' > plain/p.f90
params plain "src plain/p.f90" "dump plain/dump"
"$scanner" plain/params || fail "plain: scanner failed"
[ "$(grep '^N ' plain/dump | tr '\n' ' ')" = "N tuned N untuned " ] || fail "plain: needs were $(grep '^N ' plain/dump | tr '\n' ' ')"

# Scenario: a source that is not preprocessed names its module in two branches
# Given a .f90 source with `module fast` under #ifdef, `module slow` under its #else, and one end module
# When the scanner runs
# Then it finds both modules, and no error
mkdir -p branches
printf '#ifdef TUNED\nmodule fast\n#else\nmodule slow\n#endif\nend module\n' > branches/b.f90
params branches "src branches/b.f90"
"$scanner" branches/params || fail "branches: scanner failed"
[ "$(cat branches/order)" = "$(printf '%s\n' "src branches/b.f90" "module fast" "module slow")" ] || fail "branches: order was $(cat branches/order)"

# Scenario: an #include in a source that is not preprocessed
# Given a source with an #include of a file with a module, which flang reads in any source
# And an earlier source that uses the module
# When the scanner runs
# Then the source with the #include comes first
mkdir -p hash
printf 'module body\nend module\n' > hash/body.inc
printf '#include "body.inc"\n' > hash/b.f90
printf 'module a\n  use body\nend module\n' > hash/a.f90
params hash "file hash/body.inc" "src hash/a.f90" "src hash/b.f90"
"$scanner" hash/params || fail "hash: scanner failed"
[ "$(sources hash/order | tr '\n' ' ')" = "hash/b.f90 hash/a.f90 " ] || fail "hash: order was $(cat hash/order)"

# Scenario: a file that includes itself
# Given a source with an #include of a file that includes itself six times, as templates do for their variants
# When the scanner runs
# Then it ends within ten seconds, and has the use of that file
mkdir -p self
{ for i in 1 2 3 4 5 6; do echo '#include "self.inc"'; done; echo 'use deep'; } > self/self.inc
printf 'module a\n#include "self.inc"\nend module\n' > self/a.f90
params self "file self/self.inc" "src self/a.f90" "dump self/dump"
"$scanner" self/params &
pid=$!
for ((i = 0; i < 100; i++)); do kill -0 $pid 2> /dev/null || break; sleep 0.1; done
if kill $pid 2> /dev/null; then fail "self: it still ran after ten seconds"; fi
wait $pid 2> /dev/null
[ "$(grep '^N ' self/dump)" = "N deep" ] || fail "self: needs were $(grep '^N ' self/dump)"

# Scenario: a #define over two lines in a source that is not preprocessed
# Given a source with a #define that goes on in the next line, which reads like a module
# When the scanner runs
# Then it has the module behind the #define alone
mkdir -p define
printf '#define GHOST \\\n  module ghost\nmodule real_one\nend module\n' > define/a.f90
params define "src define/a.f90" "dump define/dump"
"$scanner" define/params || fail "define: scanner failed"
[ "$(grep '^P ' define/dump | tr '\n' ' ')" = "P real_one " ] || fail "define: modules were $(grep '^P ' define/dump | tr '\n' ' ')"

# Scenario: one header with a module, in the text of two sources
# Given two sources whose texts hold module shk after a line marker that names shared.h
# And one text has the markers of gfortran, the other those of flang
# When the scanner runs
# Then it succeeds, as one file is one definition
mkdir -p mark
printf '# 1 "mark/a.F90"\n# 1 "<built-in>"\n# 1 "mark/shared.h" 1\nmodule shk\nend module\n# 2 "mark/a.F90" 2\nmodule a\n  use shk\nend module\n' > mark/a.txt
printf '#line "./mark/b.F90" 1\n#line "mark/shared.h" 1\n      module shk\n      end module\n#line "./mark/b.F90" 2\n      module b\n      use shk\n      end module\n' > mark/b.txt
params mark "file mark/shared.h" "src mark/a.F90" "text mark/a.txt" "src mark/b.F90" "text mark/b.txt"
out=$("$scanner" mark/params 2>&1) || fail "mark: scanner failed: $out"

# Scenario: a module of a header and the same module in a source
# Given the two sources above, and a third whose own text defines module shk
# When the scanner runs
# Then it fails and names the header and the third source
printf '# 1 "mark/c.F90"\nmodule shk\nend module\n' > mark/c.txt
params mark "file mark/shared.h" "src mark/a.F90" "text mark/a.txt" "src mark/b.F90" "text mark/b.txt" "src mark/c.F90" "text mark/c.txt"
out=$("$scanner" mark/params 2>&1) && fail "mark: scanner succeeded with two definitions"
case "$out" in
  *"module 'shk' is defined by both mark/a.F90 (in mark/shared.h) and mark/c.F90"*) ;;
  *) fail "mark: message was: $out" ;;
esac

# Scenario: a fixed-form statement right before a header
# Given a fixed-form text with `module dup` as the last statement before a header's marker
# And a second source that defines module dup
# When the scanner runs
# Then it fails and names the two sources, not the header
mkdir -p before
printf '# 1 "before/a.F"\n      module dup\n# 1 "before/impl.h" 1\n      integer i\n# 3 "before/a.F" 2\n      end module\n' > before/a.txt
printf '# 1 "before/b.F"\n      module dup\n# 1 "before/impl.h" 1\n      integer i\n# 3 "before/b.F" 2\n      end module\n' > before/b.txt
params before "file before/impl.h" "src before/a.F" "text before/a.txt" "src before/b.F" "text before/b.txt"
out=$("$scanner" before/params 2>&1) && fail "before: scanner succeeded with two definitions"
case "$out" in
  *"module 'dup' is defined by both before/a.F and before/b.F"*) ;;
  *) fail "before: message was: $out" ;;
esac

# Scenario: a marker inside a continued statement
# Given a fixed-form text with `use k` on one line, a marker, and `inds` on a continuation line
# When the scanner runs
# Then it reads one use of kinds
mkdir -p inside
printf '# 1 "inside/a.F"\n      module a\n      use k\n# 12 "inside/a.F"\n     &inds\n      end module\n' > inside/a.txt
params inside "src inside/a.F" "text inside/a.txt" "dump inside/dump"
"$scanner" inside/params || fail "inside: scanner failed"
[ "$(grep '^N ' inside/dump)" = "N kinds" ] || fail "inside: needs were $(grep '^N ' inside/dump)"

# Scenario: a source that another tool generated from a template
# Given a text whose markers name a template that is no input of the target
# And an INCLUDE line for a file next to the source, which uses module zed
# And an include dir with another file of that name
# When the scanner runs
# Then it finds the file next to the source, and reads the use
mkdir -p made/other
printf 'use zed\n' > made/body.inc
printf 'use other\n' > made/other/body.inc
printf '# 1 "made/a.F90"\n# 1 "/tmpl/foo.fypp"\nmodule a\n  include "body.inc"\nend module\n' > made/a.txt
params made "include made/other" "file made/other/body.inc" "file made/body.inc" "src made/a.F90" "text made/a.txt" "dump made/dump"
"$scanner" made/params || fail "made: scanner failed"
[ "$(grep '^N ' made/dump)" = "N zed" ] || fail "made: needs were $(grep '^N ' made/dump)"

# Scenario: a header that another tool generated from a template
# Given two texts with a module of one header, whose markers name the template of the header
# And one text has the markers of gfortran, which name the header first, the other those of flang
# When the scanner runs
# Then it succeeds, as one file is one definition
printf '# 1 "made/h1.F90"\n# 1 "made/shared.h" 1\n# 1 "/tmpl/shared.fypp"\nmodule shk\nend module\n# 2 "made/h1.F90" 2\n' > made/h1.txt
printf '#line "/tmpl/shared.fypp" 1\n      module shk\n      end module\n#line "./made/h2.F90" 2\n' > made/h2.txt
params made "file made/shared.h" "src made/h1.F90" "text made/h1.txt" "src made/h2.F90" "text made/h2.txt"
out=$("$scanner" made/params 2>&1) || fail "made: scanner failed: $out"

# Scenario: an INCLUDE line in a header of another directory
# Given a text with the lines of a header, one of which INCLUDEs a file next to the header
# When the scanner runs
# Then it finds the file next to the header, and reads the use in it
mkdir -p made/hdr
printf 'use next_to_header\n' > made/hdr/more.inc
printf '# 1 "made/i.F90"\nmodule i\n# 1 "made/hdr/par.h" 1\n  include "more.inc"\n# 3 "made/i.F90" 2\nend module\n' > made/i.txt
params made "file made/hdr/par.h" "file made/hdr/more.inc" "src made/i.F90" "text made/i.txt" "dump made/dump"
"$scanner" made/params || fail "made: scanner failed"
[ "$(grep '^N ' made/dump)" = "N next_to_header" ] || fail "made: needs next to the header were $(grep '^N ' made/dump)"

# Scenario: every place where a compiler looks for an include file
# Given a source that includes by a path from the working directory, as flang finds it
# And a file of an include dir that includes one next to the source, as gfortran finds it
# And a file with the name of the first one in the include dir too
# When the scanner runs
# Then it reads the file of the working directory, and the one next to the source
mkdir -p places/src places/hdr/places/src
printf "module a\ninclude 'places/src/root.inc'\ninclude 'outer.inc'\nend module\n" > places/src/a.f90
printf 'use from_root\n' > places/src/root.inc
printf 'use from_include_dir\n' > places/hdr/places/src/root.inc
printf "include 'inner.inc'\n" > places/hdr/outer.inc
printf 'use next_to_source\n' > places/src/inner.inc
params places "include places/hdr" "file places/src/root.inc" "file places/hdr/places/src/root.inc" "file places/hdr/outer.inc" \
  "file places/src/inner.inc" "src places/src/a.f90" "dump places/dump"
"$scanner" places/params || fail "places: scanner failed"
[ "$(grep '^N ' places/dump | tr '\n' ' ')" = "N from_root N next_to_source " ] || fail "places: needs were $(grep '^N ' places/dump)"

# Scenario: a text that flang wrapped at column 72
# Given a fixed-form line width of 132, and a use whose name flang split with & in column 73
# And a name of gfortran's text that runs past column 72 on one line
# When the scanner runs
# Then it reads both names whole
mkdir -p wrap
printf '%-60s use mod_pas&\n     &t_column_72\n      end\n' '      subroutine s;' > wrap/a.txt
printf '%-60s use other_past_column_72\n      end\n' '      subroutine s;' > wrap/b.txt
[ "$(head -n 1 wrap/a.txt | tr -d '\n' | wc -c | tr -d ' ')" = 73 ] || fail "wrap: the & is not in column 73"
params wrap "option fixed-line-length 132" "src wrap/a.F" "text wrap/a.txt" "src wrap/b.F" "text wrap/b.txt" "dump wrap/dump"
"$scanner" wrap/params || fail "wrap: scanner failed"
[ "$(grep '^N ' wrap/dump | tr '\n' ' ')" = "N mod_past_column_72 N other_past_column_72 " ] ||
  fail "wrap: needs were $(grep '^N ' wrap/dump | tr '\n' ' ')"

# Scenario: a double quote in the path of a header
# Given two texts with a module of one header, whose path holds a double quote
# And one text has gfortran's marker, with \" in it, the other flang's, with " alone
# When the scanner runs
# Then it succeeds, as one file is one definition
mkdir -p quoted
printf '# 1 "quoted/a.F90"\n# 1 "quoted/in\\"ch.h" 1\nmodule shk\nend module\n# 2 "quoted/a.F90" 2\n' > quoted/a.txt
printf '#line "./quoted/in"ch.h" 1\n      module shk\n      end module\n#line "./quoted/b.F90" 2\n' > quoted/b.txt
params quoted 'file quoted/in"ch.h' "src quoted/a.F90" "text quoted/a.txt" "src quoted/b.F90" "text quoted/b.txt"
out=$("$scanner" quoted/params 2>&1) || fail "quoted: scanner failed: $out"

# Scenario: two headers whose paths differ after a double quote
# Given the two texts above, and a third one with the same module, from another such header
# When the scanner runs
# Then it fails and names both headers
printf '# 1 "quoted/c.F90"\n# 1 "quoted/in\\"ner.h" 1\nmodule shk\nend module\n# 2 "quoted/c.F90" 2\n' > quoted/c.txt
echo "src quoted/c.F90" >> quoted/params
echo "text quoted/c.txt" >> quoted/params
out=$("$scanner" quoted/params 2>&1) && fail "quoted: scanner succeeded with two definitions"
case "$out" in
  *"module 'shk' is defined by both quoted/a.F90 (in quoted/in\"ch.h) and quoted/c.F90 (in quoted/in\"ner.h)"*) ;;
  *) fail "quoted: message was: $out" ;;
esac

# Scenario: a comment that ends in a backslash, in a file that a text INCLUDEs
# Given a text with an INCLUDE line, which the compiler leaves in its -E output
# And the included file has a use after a comment that ends in a backslash
# When the scanner runs
# Then it reads the use, as a comment does not go on in the next line
mkdir -p slash
printf '! a path: C:\\dir\\\nuse zed\n' > slash/u.inc
printf '# 1 "slash/a.F90"\nmodule a\n  include "u.inc"\nend module\n' > slash/a.txt
params slash "file slash/u.inc" "src slash/a.F90" "text slash/a.txt" "dump slash/dump"
"$scanner" slash/params || fail "slash: scanner failed"
[ "$(grep '^N ' slash/dump)" = "N zed" ] || fail "slash: needs were $(grep '^N ' slash/dump)"

# Scenario: a header that ends in a backslash
# Given a text whose header ends in a comment with a backslash, and the marker of the source after it
# And an INCLUDE line after that, for a file next to the source
# When the scanner runs
# Then it reads the marker, and finds the file
mkdir -p slash/inc
printf '# 1 "slash/b.F90"\n# 1 "slash/inc/h.h" 1\n! art \\\n# 2 "slash/b.F90" 2\nmodule b\n  include "u.inc"\nend module\n' > slash/b.txt
params slash "file slash/u.inc" "file slash/inc/h.h" "src slash/b.F90" "text slash/b.txt" "dump slash/dump"
"$scanner" slash/params || fail "slash: scanner failed"
[ "$(grep '^N ' slash/dump)" = "N zed" ] || fail "slash: needs after the header were $(grep '^N ' slash/dump)"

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
# And it names the modules and the submodules of each source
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
  "src deps/d.f90" "after 2" "submodule top:detail")
[ "$(cat deps/order)" = "$expected" ] || fail "deps: order was $(cat deps/order)"

# Scenario: sources that include one file with a module and a submodule
# Given a.f90 and b.f90, which both include the file of module shk and its submodule impl
# When the scanner runs
# Then the order file names both under each source, as the compile of each one writes their files
mkdir -p twice
printf 'module shk\nend module\nsubmodule (shk) impl\nend submodule\n' > twice/shk.inc
for m in a b; do printf "include 'shk.inc'\nmodule $m\nend module\n" > "twice/$m.f90"; done
params twice "file twice/shk.inc" "src twice/a.f90" "src twice/b.f90"
"$scanner" twice/params || fail "twice: scanner failed"
expected=$(printf '%s\n' \
  "src twice/a.f90" "module shk" "submodule shk:impl" "module a" \
  "src twice/b.f90" "module shk" "submodule shk:impl" "module b")
[ "$(cat twice/order)" = "$expected" ] || fail "twice: order was $(cat twice/order)"

# Scenario: a source with the module of an include file has to wait for another source with it
# Given c.f90 and a.f90, which both include the file of module shk, and c.f90 comes first in the list
# And u.f90, which uses shk, and whose module c.f90 uses
# When the scanner runs
# Then it finds no cycle: u.f90 comes after a.f90, and c.f90 after u.f90
mkdir -p choice
printf 'module shk\nend module\n' > choice/shk.inc
printf "include 'shk.inc'\nmodule c\n  use u\nend module\n" > choice/c.f90
printf 'module u\n  use shk\nend module\n' > choice/u.f90
printf "include 'shk.inc'\nmodule a\nend module\n" > choice/a.f90
params choice "file choice/shk.inc" "src choice/c.f90" "src choice/u.f90" "src choice/a.f90"
"$scanner" choice/params || fail "choice: scanner failed"
expected=$(printf '%s\n' \
  "src choice/a.f90" "module shk" "module a" \
  "src choice/u.f90" "after 0" "module u" \
  "src choice/c.f90" "after 1" "module shk" "module c")
[ "$(cat choice/order)" = "$expected" ] || fail "choice: order was $(cat choice/order)"

# Scenario: a cycle through the module of an include file
# Given the sources above, and a.f90 also uses the module of u.f90
# When the scanner runs
# Then it fails and names the cycle, as each source with shk waits for u.f90
printf "include 'shk.inc'\nmodule a\n  use u\nend module\n" > choice/a.f90
out=$("$scanner" choice/params 2>&1) && fail "choice: scanner succeeded with a cycle"
case "$out" in
  *"cycle: choice/c.f90 -> choice/u.f90 -> choice/c.f90"*) ;;
  *) fail "choice: message was: $out" ;;
esac

# Scenario: a module whose name is a keyword of a procedure
# Given a fixed-form source that breaks the line between `module` and the name `function`
# And a free-form source that does so between `module` and `procedure x`, which is no module
# When the scanner runs
# Then it reads the module function alone
mkdir -p keyword
printf '      module\n     &function\n      end\n' > keyword/a.f
printf 'module b\ninterface g\nmodule&\n&procedure x\nend interface\nend module\n' > keyword/b.f90
params keyword "src keyword/a.f" "src keyword/b.f90"
"$scanner" keyword/params || fail "keyword: scanner failed"
expected=$(printf '%s\n' "src keyword/a.f" "module function" "src keyword/b.f90" "module b")
[ "$(cat keyword/order)" = "$expected" ] || fail "keyword: order was $(cat keyword/order)"

# Scenario: a module procedure whose line broke behind the keyword
# Given two sources where flang wrote `module procedureswap` for `module procedure swap`, one of them in an include file
# And two submodules and a free-form source where the lines read `module procedures` for `module procedure s`
# And a source with a real module procedures, which another one uses
# When the scanner runs
# Then it finds no module in the broken lines, as a module holds no other one
# And the use finds the real module
mkdir -p joined
printf '      module a\n      interface g\n      module subroutine t()\n      end subroutine\n      module procedureswap\n\n      end interface\n      end\n' > joined/a.F
printf '      module b\n      interface g\n      include "joined/b.inc"\n      end interface\n      end module b\n' > joined/b.F
printf '      module procedureswap\n' > joined/b.inc
printf '      submodule (a) c\n      contains\n      module procedures\n\n      end procedure\n      end submodule\n' > joined/c.F
printf '      submodule (a:c) d\n      contains\n      module procedures\n\n      end procedure\n      end submodule\n' > joined/d.F
printf 'module e\n  interface g\n    module &\n      &procedure&\n      &s\n  end interface\nend module\n' > joined/e.f90
printf '      module procedures\n      end\n' > joined/p.f
printf 'module u\n  use procedures\nend module\n' > joined/u.f90
params joined "file joined/b.inc" "src joined/a.F" "text joined/a.F" "src joined/b.F" "text joined/b.F" "src joined/c.F" "text joined/c.F" \
  "src joined/d.F" "text joined/d.F" "src joined/e.f90" "src joined/u.f90" "src joined/p.f"
"$scanner" joined/params || fail "joined: scanner failed"
expected=$(printf '%s\n' "src joined/a.F" "module a" "src joined/b.F" "module b" "src joined/c.F" "after 0" "submodule a:c" \
  "src joined/d.F" "after 0" "after 2" "submodule a:d" "src joined/e.f90" "module e" \
  "src joined/p.f" "module procedures" "src joined/u.f90" "after 5" "module u")
[ "$(cat joined/order)" = "$expected" ] || fail "joined: order was $(cat joined/order)"

# Scenario: a module whose name starts with a keyword of a procedure
# Given one include file with a module functions, in a fixed-form source and in a free-form one
# When the scanner runs
# Then it succeeds, as one file is one definition
mkdir -p named
printf '      module functions\n      end module\n' > named/functions.inc
printf "      include 'functions.inc'\n" > named/a.f
printf "include 'functions.inc'\n" > named/b.f90
params named "file named/functions.inc" "src named/a.f" "src named/b.f90"
"$scanner" named/params || fail "named: scanner failed"

# Scenario: a line that breaks behind `module`, before a name that starts with a keyword of a procedure
# Given a source that ends its module in a file the target does not declare
# And a fixed-form and a free-form source with such a line, each at the start of a module
# And one with such a line inside a module, for a module procedure
# When the scanner runs
# Then it finds the module of the first three, and none in the last line
printf 'module h\ninclude "undeclared.inc"\n' > named/h.f90
printf '      module\n     &functions\n      end\n' > named/e.f
printf 'module &\n  subroutines\nend module\n' > named/f.f90
printf '      module g\n      interface s\n      module\n     &procedure\n     &s1\n      end interface\n      end\n' > named/g.f
params named "src named/h.f90" "src named/e.f" "src named/f.f90" "src named/g.f"
"$scanner" named/params || fail "named: scanner failed"
expected=$(printf '%s\n' "src named/h.f90" "module h" "src named/e.f" "module functions" "src named/f.f90" "module subroutines" \
  "src named/g.f" "module g")
[ "$(cat named/order)" = "$expected" ] || fail "named: order was $(cat named/order)"

# Scenario: such modules behind other ones of the same file
# Given a file whose modules and submodule end in `end`, `end module`, `endmodule` and `End Submodule d2`
# When the scanner runs
# Then it finds each of them
printf '      module functions\n      end\n      module procedures\n      end module procedures\n      module subroutines\n      endmodule\n' > named/c.f
printf 'module d1\nend module\nsubmodule (d1) d2\nEnd Submodule d2\nmodule pure_math\nend module\n' > named/d.f90
params named "src named/c.f" "src named/d.f90"
"$scanner" named/params || fail "named: scanner failed"
expected=$(printf '%s\n' "src named/c.f" "module functions" "module procedures" "module subroutines" \
  "src named/d.f90" "module d1" "submodule d1:d2" "module pure_math")
[ "$(cat named/order)" = "$expected" ] || fail "named: order was $(cat named/order)"

# Scenario: two fixed-form sources that define one such module
# Given two fixed-form sources that each define module functions
# When the scanner runs
# Then it fails, and names the module and both sources
printf '      module functions\n      end\n' > named/i.f
params named "src named/c.f" "src named/i.f"
out=$("$scanner" named/params 2>&1) && fail "named: scanner succeeded"
[ "$out" = "module_order: module 'functions' is defined by both named/c.f and named/i.f" ] || fail "named: message was: $out"

# Scenario: a double colon or an arrow that flang wrote with a blank inside
# Given a fixed-form text with `use : : base`, `use, non_intrinsic : : other` and `usethird, a= > b`, for lines that broke there
# And a source for each of the three modules
# When the scanner runs
# Then the first source comes after the other ones
mkdir -p colons
printf '      module u\n      use : : base\n      use, non_intrinsic : : other\n      usethird, a= > b\n      end\n' > colons/u.F
printf 'module base\nend module\n' > colons/b.f90
printf 'module other\nend module\n' > colons/o.f90
printf 'module third\ninteger :: b\nend module\n' > colons/t.f90
params colons "src colons/u.F" "text colons/u.F" "src colons/b.f90" "src colons/o.f90" "src colons/t.f90"
"$scanner" colons/params || fail "colons: scanner failed"
expected=$(printf '%s\n' "src colons/b.f90" "module base" "src colons/o.f90" "module other" "src colons/t.f90" "module third" \
  "src colons/u.F" "after 0" "after 1" "after 2" "module u")
[ "$(cat colons/order)" = "$expected" ] || fail "colons: order was $(cat colons/order)"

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
