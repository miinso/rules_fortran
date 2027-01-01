#!/usr/bin/env bash
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0
# runs module_pass directly, with a shell script in the place of the compiler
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

pass="$(rlocation "$1")"
[ -x "$pass" ] || { echo "module_pass not found: $1" >&2; exit 1; }
cd "$TEST_TMPDIR" || exit 1

failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

# the shell that runs the compiler script, as a path that module_pass can start
shell=$BASH
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) shell=$(cygpath -m "$BASH") ;;
esac

# the compiler: <source> is a script of its own. it runs with $out as the
# module dir, and `need x` fails the way a compiler does without x.mod
cat > cc.sh << 'EOF'
out=$1; src=${!#}
need() { [ -f "$out/$1.mod" ] || { echo "$src: cannot find module $1"; exit 1; }; }
. "./$src"
EOF

: > no_dirs

# run <case> <jobs> [<other dir>...]: the pass over <case>/order, modules in <case>/out
run() {
  local dir=$1 jobs=$2; shift 2
  rm -rf "$dir/out"; mkdir -p "$dir/out"
  : > "$dir/dirs"
  [ $# -eq 0 ] || printf '%s\n' "$@" > "$dir/dirs"
  "$pass" "$dir/order" "$dir/out" "$jobs" "$dir/dirs" -- "$shell" cc.sh "$dir/out" > "$dir/log" 2>&1
}

# Scenario: a source starts after the sources whose modules it uses
# Given four sources: top uses left and right, both use base
# And base takes a second, so a run that does not wait for it fails
# When the pass runs with up to 8 at a time
# Then it succeeds, every module file is there, and nothing else is
mkdir -p diamond
printf 'sleep 1; echo > "$out/base.mod"\n' > diamond/base
printf 'need base; echo > "$out/left.mod"\n' > diamond/left
printf 'need base; echo > "$out/right.mod"\n' > diamond/right
printf 'need left; need right; echo > "$out/top.mod"\n' > diamond/top
printf '%s\n' "src diamond/base" "module base" "src diamond/left" "after 0" "module left" \
  "src diamond/right" "after 0" "module right" "src diamond/top" "after 1" "after 2" "module top" > diamond/order
run diamond 8 || fail "diamond: failed: $(cat diamond/log)"
[ "$(ls diamond/out | tr '\n' ' ')" = "base.mod left.mod right.mod top.mod " ] || fail "diamond: wrote $(ls diamond/out)"
[ ! -s diamond/log ] || fail "diamond: printed $(cat diamond/log)"

# Scenario: sources that do not wait for each other run at once
# Given two sources, each of which fails unless the other runs at the same time
# When the pass runs with up to 2 at a time
# Then it succeeds
mkdir -p both
for pair in "a b" "b a"; do
  # shellcheck disable=SC2086
  set -- $pair
  # a second try must not find what the first one left, so a failure cleans up
  printf 'echo > both/%s.on; for i in $(seq 50); do [ -f both/%s.on ] && exit 0; sleep 0.1; done; rm both/%s.on; exit 1\n' "$1" "$2" "$1" > "both/$1"
done
printf '%s\n' "src both/a" "module a" "src both/b" "module b" > both/order
cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo "${NUMBER_OF_PROCESSORS:-1}")
if [ "$cores" -gt 1 ]; then
  run both 2 || fail "both: did not run at once: $(cat both/log)"
fi

# Scenario: no more at a time than asked for
# Given six sources, each of which leaves a note when it finds another one running
# When the pass runs with 1 at a time
# Then it succeeds, and no source left a note
mkdir -p one
: > one/order
for k in 1 2 3 4 5 6; do
  printf 'mkdir one/lock 2> /dev/null || echo > one/note; sleep 0.1; rmdir one/lock; echo > "$out/m%s.mod"\n' "$k" > "one/s$k"
  printf '%s\n' "src one/s$k" "module m$k" >> one/order
done
run one 1 || fail "one: failed: $(cat one/log)"
[ ! -e one/note ] || fail "one: two ran at once"

# Scenario: a target replaces a module of a dep
# Given a source for module fluxes that takes a second, and comes after another such source
# And a dep dir that has a module fluxes too
# And a source in front of them that uses fluxes, and an order file that does not say so
# When the pass runs with up to 8 at a time
# Then that source finds the fluxes of the target
mkdir -p replaced/dep replaced/other
echo > replaced/dep/fluxes.mod
echo > replaced/other/unrelated.mod
printf 'if [ -f "$out/fluxes.mod" ]; then echo own; else echo dep; fi > "$out/user.mod"\n' > replaced/user
printf 'sleep 1; echo > "$out/base.mod"\n' > replaced/base
printf 'need base; sleep 1; echo > "$out/fluxes.mod"\n' > replaced/fluxes
printf '%s\n' "src replaced/user" "module user" "src replaced/base" "module base" \
  "src replaced/fluxes" "after 1" "module fluxes" > replaced/order
run replaced 8 replaced/other replaced/dep || fail "replaced: failed: $(cat replaced/log)"
[ "$(cat replaced/out/user.mod)" = own ] || fail "replaced: the user read the module of the dep"

# Scenario: a target replaces a module of a dep, and two of its sources write that module
# Given the source in front and the dep above
# And a source that takes a second to write heat, and a later one that writes heat and the module replacing another of the dep
# When the pass runs with up to 8 at a time
# Then the source in front finds the modules of the target
# And heat is from the last source in the order that writes it
echo > replaced/dep/winds.mod
printf 'if [ -f "$out/winds.mod" ]; then echo own; else echo dep; fi > "$out/user.mod"\n' > replaced/user
printf 'sleep 1; echo heat > "$out/heat.mod"\n' > replaced/heat
printf 'echo winds > "$out/heat.mod"; echo > "$out/winds.mod"\n' > replaced/winds
printf '%s\n' "src replaced/user" "module user" "src replaced/heat" "module heat" \
  "src replaced/winds" "module heat" "module winds" > replaced/order
run replaced 8 replaced/dep || fail "replaced: failed: $(cat replaced/log)"
[ "$(cat replaced/out/user.mod)" = own ] || fail "replaced: the user read the module of the dep next to a shared one"
[ "$(cat replaced/out/heat.mod)" = winds ] || fail "replaced: heat is from $(cat replaced/out/heat.mod)"

# Scenario: a target replaces a module of a dep, and the source in front of its writer fails
# Given the sources above, and a module that the first writer of heat needs, from a source further down that the order file does not name
# When the pass runs with up to 8 at a time
# Then the source in front finds the modules of the target
printf 'need base; echo > "$out/heat.mod"\n' > replaced/heat
printf 'echo > "$out/base.mod"\n' > replaced/base
printf '%s\n' "src replaced/base" "module base" >> replaced/order
run replaced 8 replaced/dep || fail "replaced: failed after a failure: $(cat replaced/log)"
[ "$(cat replaced/out/user.mod)" = own ] || fail "replaced: the user read the module of the dep after a failure"

# Scenario: a target replaces two modules of a dep
# Given two sources that do so, each of which leaves a note when the other one runs
# When the pass runs with up to 2 at a time
# Then it succeeds, and no source left a note
mkdir -p pair
alone='mkdir pair/lock 2> /dev/null || echo > pair/note; sleep 0.3; rmdir pair/lock 2> /dev/null'
for k in fluxes winds; do printf '%s; echo > "$out/%s.mod"\n' "$alone" $k > "pair/$k"; done
printf '%s\n' "src pair/fluxes" "module fluxes" "src pair/winds" "module winds" > pair/order
run pair 2 replaced/dep || fail "pair: failed: $(cat pair/log)"
[ ! -e pair/note ] || fail "pair: the two ran at once"

# Scenario: a replaced module does not hold up the rest
# Given the two sources above that need each other to run
# And a third source, whose module the dep has too
# When the pass runs with up to 2 at a time
# Then it succeeds, so the first two still ran at once
rm -f both/*.on
printf 'echo > "$out/fluxes.mod"\n' > both/c
printf '%s\n' "src both/c" "module fluxes" >> both/order
if [ "$cores" -gt 1 ]; then
  run both 2 replaced/dep || fail "both: did not run at once next to a replaced module: $(cat both/log)"
fi

# Scenario: two sources that write one module file
# Given two sources that write one file, and a source that reads it, each of which leaves a note when another one runs
# When the pass runs with up to 3 at a time
# Then it succeeds, and no source left a note
# And the file is from the last source in the order that writes it
mkdir -p shared
alone='mkdir shared/lock 2> /dev/null || echo > shared/note; sleep 0.3; rmdir shared/lock 2> /dev/null'
printf '%s; echo a > "$out/same.mod"\n' "$alone" > shared/a
printf 'need same; %s; echo > "$out/reader.mod"\n' "$alone" > shared/reader
printf '%s; echo b > "$out/same.mod"\n' "$alone" > shared/b
printf '%s\n' "src shared/a" "module same" "src shared/reader" "after 0" "module reader" \
  "src shared/b" "module same" "module b" > shared/order
if [ "$cores" -gt 1 ]; then
  run shared 3 || fail "shared: failed: $(cat shared/log)"
  [ ! -e shared/note ] || fail "shared: two of them ran at once"
  [ "$(cat shared/out/same.mod)" = b ] || fail "shared: the module file is from $(cat shared/out/same.mod)"
fi

# Scenario: the last writer of a module file is ready first
# Given two sources that write one file, the first of which has to wait a second for another source
# When the pass runs with up to 3 at a time
# Then it succeeds, and the file is from the last source in the order that writes it
mkdir -p late
printf 'sleep 1; echo > "$out/base.mod"\n' > late/base
printf 'need base; echo a > "$out/same.mod"\n' > late/a
printf 'echo b > "$out/same.mod"\n' > late/b
printf '%s\n' "src late/base" "module base" "src late/a" "after 0" "module same" "src late/b" "module same" > late/order
run late 3 || fail "late: failed: $(cat late/log)"
[ "$(cat late/out/same.mod)" = b ] || fail "late: the module file is from $(cat late/out/same.mod)"

# Scenario: sources that write one module file, and a missed use between them
# Given three sources that write one file, the first of which needs a module of the third, and an order file that does not say so
# And a source that reads the file, and each of the four leaves a note when another one runs
# When the pass runs with up to 4 at a time
# Then it succeeds: the later ones run after the failure, and the first one gets another try
# And no source left a note
mkdir -p freed
alone='mkdir freed/lock 2> /dev/null || echo > freed/note; sleep 0.3; rmdir freed/lock 2> /dev/null'
printf 'need c; %s; echo > "$out/same.mod"\n' "$alone" > freed/a
printf 'need same; %s; echo > "$out/reader.mod"\n' "$alone" > freed/reader
printf '%s; echo > "$out/same.mod"\n' "$alone" > freed/b
printf '%s; echo > "$out/same.mod"; echo > "$out/c.mod"\n' "$alone" > freed/c
printf '%s\n' "src freed/a" "module same" "src freed/reader" "after 0" "module reader" \
  "src freed/b" "module same" "src freed/c" "module same" "module c" > freed/order
run freed 4 || fail "freed: failed: $(cat freed/log)"
[ "$(ls freed/out | tr '\n' ' ')" = "c.mod reader.mod same.mod " ] || fail "freed: wrote $(ls freed/out)"
[ ! -e freed/note ] || fail "freed: two of them ran at once"

# Scenario: another try for two sources that write one module file
# Given three sources that write one file, each of which leaves a note when another one runs
# And the first two need a module of the third, and an order file that does not say so
# When the pass runs with up to 3 at a time
# Then it succeeds: the first two fail, and both get another try
# And no source left a note
mkdir -p tries
alone='mkdir tries/lock 2> /dev/null || echo > tries/note; sleep 0.3; rmdir tries/lock 2> /dev/null'
for k in a b; do printf 'need c; %s; echo > "$out/same.mod"\n' "$alone" > "tries/$k"; done
printf '%s; echo > "$out/same.mod"; echo > "$out/c.mod"\n' "$alone" > tries/c
printf '%s\n' "src tries/a" "module same" "src tries/b" "module same" "src tries/c" "module same" "module c" > tries/order
if [ "$cores" -gt 1 ]; then
  run tries 3 || fail "tries: failed: $(cat tries/log)"
  [ ! -e tries/note ] || fail "tries: two of them ran at once"
fi

# Scenario: another try comes before a later writer of the same module file
# Given two sources that write one file, the first of which needs a module of a source further down
# And an order file that does not say so
# When the pass runs with up to 3 at a time
# Then it succeeds, and the file is from the last source in the order that writes it
mkdir -p turn
printf 'need far; echo a > "$out/same.mod"\n' > turn/a
printf 'echo b > "$out/same.mod"\n' > turn/b
printf 'sleep 0.5; echo > "$out/far.mod"\n' > turn/far
printf '%s\n' "src turn/a" "module same" "src turn/b" "module same" "src turn/far" "module far" > turn/order
run turn 3 || fail "turn: failed: $(cat turn/log)"
[ "$(cat turn/out/same.mod)" = b ] || fail "turn: the module file is from $(cat turn/out/same.mod)"

# Scenario: an error in the first of two sources that write one module file
# Given two sources that write one file, the first of which has an error
# And two sources that use a module of the second, and each fail unless the other one runs at the same time
# When the pass runs with up to 3 at a time
# Then it fails, and the two ran at the same time
# And the source with the error ran twice, not once more for each source that succeeded
mkdir -p broken
printf 'echo >> broken/runs; echo "a: syntax error"; exit 1\n' > broken/a
printf 'echo > "$out/same.mod"; echo > "$out/b.mod"\n' > broken/b
for k in c d; do
  other=$([ $k = c ] && echo d || echo c)
  # a second try must not find what the first one left, so a failure cleans up
  printf 'need b; echo > broken/%s.on; for i in $(seq 50); do [ -f broken/%s.on ] && { echo > "$out/%s.mod"; exit 0; }; sleep 0.1; done; rm broken/%s.on; exit 1\n' \
    $k $other $k $k > "broken/$k"
done
printf '%s\n' "src broken/a" "module same" "src broken/b" "module same" "module b" \
  "src broken/c" "after 1" "module c" "src broken/d" "after 1" "module d" > broken/order
if [ "$cores" -gt 1 ]; then
  run broken 3 && fail "broken: succeeded"
  [ -f broken/out/c.mod ] && [ -f broken/out/d.mod ] || fail "broken: the two did not run at once: $(cat broken/log)"
  [ "$(wc -l < broken/runs | tr -d ' ')" = 2 ] || fail "broken: the source with the error ran $(wc -l < broken/runs) times"
fi

# Scenario: two sources that write the file of one submodule
# Given two sources that write it, each of which leaves a note when the other one runs
# When the pass runs with up to 2 at a time
# Then it succeeds, and no source left a note
mkdir -p leaves
alone='mkdir leaves/lock 2> /dev/null || echo > leaves/note; sleep 0.3; rmdir leaves/lock 2> /dev/null'
printf 'echo > "$out/par.mod"\n' > leaves/par
for k in a b; do printf 'need par; %s; echo > "$out/par@mid.smod"\n' "$alone" > "leaves/$k"; done
printf '%s\n' "src leaves/par" "module par" "src leaves/a" "after 0" "submodule par:mid" "submodule par:a" \
  "src leaves/b" "after 0" "submodule par:mid" "submodule par:b" > leaves/order
run leaves 2 || fail "leaves: failed: $(cat leaves/log)"
[ ! -e leaves/note ] || fail "leaves: the two ran at once"

# Scenario: another try for a source that writes a module file and one that reads it
# Given two sources that write one file, and a source that reads it and comes after the second one
# And a source that takes a second and comes after the second one
# And the first and the reader need a module of that source, and an order file that does not say so
# When the pass runs with up to 4 at a time
# Then it succeeds, and the first and the reader never ran at the same time
mkdir -p reread
alone='mkdir reread/lock 2> /dev/null || echo > reread/note; sleep 0.3; rmdir reread/lock 2> /dev/null'
printf 'need slow; %s; echo > "$out/same.mod"\n' "$alone" > reread/a
printf 'echo > "$out/same.mod"\n' > reread/b
printf 'need slow; need same; %s; echo > "$out/reader.mod"\n' "$alone" > reread/reader
printf 'sleep 1; echo > "$out/slow.mod"\n' > reread/slow
printf '%s\n' "src reread/a" "module same" "src reread/b" "module same" "src reread/reader" "after 1" \
  "module reader" "src reread/slow" "after 1" "module slow" > reread/order
if [ "$cores" -gt 1 ]; then
  run reread 4 || fail "reread: failed: $(cat reread/log)"
  [ ! -e reread/note ] || fail "reread: the two ran at once"
fi

# Scenario: a use that the scanner missed
# Given a source that needs a module of a later source, which takes a second
# And an order file that does not say so
# When the pass runs with up to 8 at a time
# Then it tries the source again after the other one, and succeeds
# And it does not print the error of the first try
mkdir -p missed
printf 'need late; echo > "$out/early.mod"\n' > missed/early
printf 'sleep 1; echo > "$out/late.mod"\n' > missed/late
printf 'need early; echo > "$out/user.mod"\n' > missed/user
printf '%s\n' "src missed/early" "module early" "src missed/user" "after 0" "module user" \
  "src missed/late" "module late" > missed/order
run missed 8 || fail "missed: failed: $(cat missed/log)"
[ "$(ls missed/out | tr '\n' ' ')" = "early.mod late.mod user.mod " ] || fail "missed: wrote $(ls missed/out)"
[ ! -s missed/log ] || fail "missed: printed $(cat missed/log)"

# Scenario: errors of the compiler
# Given two sources with an error, the first of which takes a second, and a source with a warning
# And a source that comes after one of the two with an error
# When the pass runs with up to 8 at a time
# Then it fails, and prints each error and the warning once, in the order of the order file
# And it does not run the source that comes after the error
mkdir -p wrong
printf 'sleep 1; echo "error one" >&2; exit 1\n' > wrong/a
printf 'echo "error two"; exit 3\n' > wrong/b
printf 'echo "warning three"; echo > "$out/c.mod"\n' > wrong/c
printf 'echo "ran the user"\n' > wrong/d
printf '%s\n' "src wrong/a" "module a" "src wrong/b" "module b" "src wrong/c" "module c" \
  "src wrong/d" "after 0" "module d" > wrong/order
run wrong 8 && fail "wrong: succeeded"
[ "$(tr -d '\r' < wrong/log)" = "$(printf '%s\n' "error one" "error two" "warning three")" ] || fail "wrong: printed $(cat wrong/log)"
[ -z "$(ls wrong/out | grep -v 'c.mod')" ] || fail "wrong: left $(ls wrong/out)"

# Scenario: a file that is still in use after the compiler ended
# Given a source whose compiler leaves a process behind, which prints one more line a second later
# When the pass runs
# Then it succeeds, and leaves the module file alone
mkdir -p held
printf '(sleep 1; echo late) & echo > "$out/held.mod"\n' > held/s
printf '%s\n' "src held/s" "module held" > held/order
run held 1 || fail "held: failed: $(cat held/log)"
[ "$(ls held/out)" = "held.mod" ] || fail "held: left $(ls held/out)"

# Scenario: a second try while the output of the first one is still in use
# Given a source with an error, whose compiler leaves a process behind that prints one more line a second later
# And a second source that ends after the first one, so the pass tries the first one again
# When the pass runs both at a time
# Then it fails, and prints the error
mkdir -p again
printf '(sleep 1; echo late) & echo "error in a"; exit 1\n' > again/a
printf 'sleep 0.3; echo > "$out/b.mod"\n' > again/b
printf '%s\n' "src again/a" "module a" "src again/b" "module b" > again/order
run again 2 && fail "again: succeeded"
grep -q "error in a" again/log || fail "again: printed $(cat again/log)"
[ "$(ls again/out)" = "b.mod" ] || fail "again: left $(ls again/out)"

# Scenario: arguments with blanks, quotes and backslashes
# Given a source whose path holds a blank
# And compiler arguments with a blank, with double quotes and with a backslash at the end
# When the pass runs the compiler
# Then the compiler gets each of them as it was
mkdir -p "args/a dir" args/out
printf 'src %s\n' "args/a dir/s" > args/order
printf 'printf "%%s\\n" "$@"\n' > args/show.sh
"$pass" args/order args/out 2 no_dirs -- "$shell" args/show.sh 'two words' 'say "hi"' 'end\' 'q\"' '' last > args/log 2>&1 || fail "args: failed: $(cat args/log)"
[ "$(tr -d '\r' < args/log)" = "$(printf '%s\n' 'two words' 'say "hi"' 'end\' 'q\"' '' last 'args/a dir/s')" ] || fail "args: got $(cat args/log)"

# Scenario: no source defines a module
# Given an empty order file
# When the pass runs
# Then it succeeds and starts no compiler
mkdir -p none
: > none/order
"$pass" none/order none 8 no_dirs -- no_such_compiler || fail "none: failed"

# Scenario: a compiler that is not there
# Given one source and a compiler path that no file has
# When the pass runs
# Then it fails and names the compiler
printf 'src none/s\n' > none/order
out=$("$pass" none/order none 8 no_dirs -- none/no_such_compiler 2>&1) && fail "missing: succeeded"
case "$out" in
  *no_such_compiler*) ;;
  *) fail "missing: message was: $out" ;;
esac

if ((failures > 0)); then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all passed"
