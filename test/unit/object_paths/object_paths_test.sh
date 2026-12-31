#!/usr/bin/env bash
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0
# Scenario: an object holds no path of the build machine
# Given a program that prints, so its object names the source file
# When Bazel builds the program on Linux
# Then the program names the source file
# And the program holds no path into the directory in which Bazel ran the compiler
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

program="$(rlocation "$1")"
[ -f "$program" ] || { echo "program not found: $1" >&2; exit 1; }

names=$(grep -a -o "/[[:print:]]*says\.f90" "$program" | sort -u)
[ -n "$names" ] || { echo "the program does not name its source file" >&2; exit 1; }
case "$names" in
  */execroot/*) echo "the program holds a path of the build: $names" >&2; exit 1 ;;
esac
