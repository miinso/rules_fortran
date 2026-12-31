#!/usr/bin/env bash
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0
# compares the `after` and `ended` lines of order files with the edges that a test expects
# usage: compare_edges.sh <edges file> <package> <library>=<order file>...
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

expected="$(rlocation "$1")"
package=$2
shift 2
[ -f "$expected" ] || { echo "the edges file is missing" >&2; exit 1; }

# "<library>: <source> after <source>", with each path as the package has it
actual=""
for pair in "$@"; do
  library=${pair%%=*}
  order="$(rlocation "${pair#*=}")"
  [ -f "$order" ] || { echo "the order file of $library is missing" >&2; exit 1; }
  sources=()
  while IFS= read -r line; do
    case "$line" in
      "src "*) sources+=("${line#*"$package"/}") ;;
      "after "* | "ended "*) actual+="$library: ${sources[${#sources[@]} - 1]} after ${sources[${line#* }]}"$'\n' ;;
    esac
  done < "$order"
done
actual=$(printf '%s' "$actual" | LC_ALL=C sort)

if [ "$actual" != "$(cat "$expected")" ]; then
  printf 'the order has:\n%s\n\nexpected:\n%s\n' "$actual" "$(cat "$expected")" >&2
  exit 1
fi
