#!/usr/bin/env bash
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0
# runs every scanner candidate over the fixture sources of this package
#
# usage: scanners_agree_test.sh name=scanner [name=scanner ...] -- fixture-file ...
# under bazel the paths are runfiles paths. with SCANNER_DIRECT=1 they are
# plain paths, to run it by hand
set -uo pipefail
export LC_ALL=C

if [ -z "${SCANNER_DIRECT:-}" ]; then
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
  resolve() { rlocation "$1"; }
else
  resolve() { echo "$1"; }
fi
set +e

names=()
scanners=()
while [ $# -gt 0 ] && [ "$1" != "--" ]; do
  names+=("${1%%=*}")
  scanner="$(resolve "${1#*=}")"
  [ -x "$scanner" ] || { echo "scanner not found: $1" >&2; exit 1; }
  scanners+=("$scanner")
  shift
done
shift

cd "${TEST_TMPDIR:?}" || exit 1
rm -rf fx out
for f in "$@"; do
  rel="${f#*test/unit/scanner/}"
  mkdir -p "fx/$(dirname "$rel")"
  cp "$(resolve "$f")" "fx/$rel" || exit 1
done

failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

# what one scanner did with one params file: exit code, its own error line, and
# a checksum of each file it wrote
record() {
  local scanner=$1 rc err sums="" f
  rm -rf out
  mkdir out
  err=$("$scanner" params.txt 2>&1 >/dev/null)
  rc=$?
  err=$(printf '%s\n' "$err" | tr -d '\015' | grep 'module_order:' | head -1)
  for f in order dump; do
    if [ -f "out/$f" ]; then
      sums="$sums $f=$(cksum < "out/$f" | tr -s ' \t' ' ')"
    else
      sums="$sums $f=none"
    fi
  done
  echo "rc=$rc [$err]$sums"
}

# Scenario: the candidates write the same bytes
# Given every fixture directory of this package as one target
# And three sets of options: none, openmp with cpp, d lines with 132 columns
# When each scanner candidate reads it
# Then all candidates give the same exit code, the same error line and the same files
# And the whole result has the checksum that it had before
: > all_records
for dir in $(ls fx | sort); do
  srcs=$(find "fx/$dir" -type f \( -name '*.f' -o -name '*.F' -o -name '*.f90' -o -name '*.F90' \) | sort)
  others=$(find "fx/$dir" -type f ! -name '*.f' ! -name '*.F' ! -name '*.f90' ! -name '*.F90' | sort)
  for variant in "base" "option openmp|option cpp" "option d-lines-as-code|option fixed-line-length 132"; do
    write_params() {
      echo "order out/order"
      echo "dump out/dump"
      echo "include fx/$dir"
      for f in $others; do echo "file $f"; done
      for f in $srcs; do echo "src $f"; done
      if [ "$variant" != "base" ]; then printf '%s\n' "$variant" | tr '|' '\n'; fi
    }
    reference=""
    for i in "${!scanners[@]}"; do
      write_params > params.txt
      got=$(record "${scanners[$i]}")
      if [ "$i" = 0 ]; then
        reference=$got
        echo "$dir [$variant] $got" >> all_records
      elif [ "$got" != "$reference" ]; then
        fail "$dir [$variant]: ${names[0]} gave $reference, ${names[$i]} gave $got"
      fi
    done
  done
done

total=$(cksum < all_records | tr -s ' \t' ' ')
echo "records: $(wc -l < all_records | tr -d ' '), checksum: $total"
if [ -n "${SCANNER_PRINT_RECORDS:-}" ]; then cat all_records; fi
[ "$total" = "1129206050 7204" ] || fail "the checksum of all records was $total"

if ((failures > 0)); then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all passed"
