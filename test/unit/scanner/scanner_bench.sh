#!/usr/bin/env bash
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0
# times every scanner candidate on one generated target and prints a table.
# not a pass/fail test of speed: it fails only if a candidate fails or the
# candidates disagree
#
# usage: scanner_bench.sh name=scanner [name=scanner ...]
set -uo pipefail
export LC_ALL=C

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

cd "${TEST_TMPDIR:?}" || exit 1
sources=${SCANNER_BENCH_SOURCES:-4000}

# Scenario: the candidates on one large target
# Given a target of 4000 sources, each a module of 200 lines that uses up to four earlier ones
# And the sources listed against their dependency order
# When each scanner candidate orders it, three times
# Then each candidate succeeds and all write the same order file and dump
# And the log holds one BENCH line per candidate with its best time and its size
body=""
for ((k = 0; k < 200; k++)); do body+="  real :: v$k = $k.0  ! filler"$'\n'; done
mkdir -p src
{
  echo "order order"
  echo "dump dump"
  for ((i = sources - 1; i >= 0; i--)); do echo "src src/m$i.f90"; done
} > params
for ((i = 0; i < sources; i++)); do
  uses=""
  if ((i > 0)); then
    for k in 1 2 3 4; do uses+="  use m$(((i * 7919 + k * 104729) % i))"$'\n'; done
  fi
  printf 'module m%d\n%s  implicit none\n%send module m%d\n' "$i" "$uses" "$body" "$i" > "src/m$i.f90"
done

failures=0
reference=""
TIMEFORMAT=%R
for candidate in "$@"; do
  name="${candidate%%=*}"
  scanner="$(rlocation "${candidate#*=}")"
  [ -x "$scanner" ] || { echo "scanner not found: $candidate" >&2; exit 1; }
  best=""
  for run in 1 2 3; do
    rm -f order dump
    took=$({ time "$scanner" params > /dev/null 2>&1; } 2>&1)
    [ -f order ] || { echo "FAIL: $name wrote no order file" >&2; failures=$((failures + 1)); }
    best=$(echo "$took ${best:-999999}" | awk '{print ($1 < $2) ? $1 : $2}')
  done
  sum=$(cat order dump | cksum | tr -s ' \t' ' ')
  if [ -z "$reference" ]; then
    reference=$sum
  elif [ "$sum" != "$reference" ]; then
    echo "FAIL: $name wrote other bytes: $sum, expected $reference" >&2
    failures=$((failures + 1))
  fi
  echo "BENCH $(uname -s | cut -c1-10) $name sources=$sources best=${best}s size=$(wc -c < "$scanner" | tr -d ' ') output=$sum"
done

if ((failures > 0)); then
  exit 1
fi
