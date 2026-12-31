#!/usr/bin/env bash
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0
# compares the presubmit file for the registry with the workflow of our CI
# usage: presubmit_test.sh <presubmit.yml> <ci.yaml>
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

presubmit="$(rlocation "$1")"
ci="$(rlocation "$2")"
{ [ -f "$presubmit" ] && [ -f "$ci" ]; } || { echo "not found: $1 or $2" >&2; exit 1; }

failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

# Scenario: every task of the registry runs in the smoke module
# Given the presubmit file for the registry
# When the test reads its keys at the top, and its module path
# Then the test module is the one key, as a task beside it finds no `//test/...`
# And the path is that of the smoke module
keys=$(tr -d '\r' < "$presubmit" | grep -oE '^[a-z_]+:')
[ "$keys" = "bcr_test_module:" ] || fail "the presubmit file has these keys at the top: $keys"
grep -q 'module_path: "e2e/smoke"' "$presubmit" || fail "the presubmit file does not name the smoke module"

# Scenario: the registry tests the Bazel lines of our CI
# Given the presubmit file, and the workflow of our CI
# When the test reads the list of Bazel lines in each
# Then both lists are the same, with 10.* read as 10.x
lines() { tr -d '\r' < "$1" | sed -n 's/^ *bazel: *\[\(.*\)\]$/\1/p' | head -n 1 | sed "s/\.\*/.x/g; s/'//g; s/ //g"; }
[ -n "$(lines "$ci")" ] || fail "no list of Bazel lines in $2"
[ "$(lines "$presubmit")" = "$(lines "$ci")" ] || fail "the registry has $(lines "$presubmit"), CI has $(lines "$ci")"

[ "$failures" = 0 ] || exit 1
echo "all passed"
