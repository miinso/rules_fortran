#!/usr/bin/env bash
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

# Scenario: fortran and c code record the same build version
# Given a fortran binary and a cc_library archive that Bazel builds with default flags
# When the test reads the LC_BUILD_VERSION minimum os and sdk of each file
# Then the fortran binary's values equal the cc object's values

# compares the LC_BUILD_VERSION (minos, sdk) of a fortran binary with a cc_library's objects
set -eu

bin=$1; shift
archive=""
for f in "$@"; do case "$f" in *.a) archive=$f ;; esac; done
[ -n "$archive" ] || { echo "no cc archive in: $*" >&2; exit 1; }

# prints "minos sdk" of the first LC_BUILD_VERSION in a mach-o file or archive
build_version() {
  local out
  out=$(otool -l "$1")
  awk '/LC_BUILD_VERSION/{f=1} f&&$1=="minos"{m=$2} f&&$1=="sdk"{print m, $2; exit}' <<< "$out"
}

fortran=$(build_version "$bin")
c=$(build_version "$archive")
echo "fortran binary: $fortran"
echo "cc object:      $c"
[ -n "$fortran" ] && [ "$fortran" = "$c" ] || { echo "FAIL: minos/sdk differ" >&2; exit 1; }
echo "all passed"
