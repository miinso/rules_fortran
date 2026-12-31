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

# the list of Bazel lines in the matrix of our CI. while a line has no release, CI
# runs another one for it: `matrix.bazel == '10.x' && '10.*'`
lines=$(tr -d '\r' < "$ci" | sed -n "s/^ *bazel: *\[\(.*\)\]$/\1/p" | head -n 1 | tr -d "'")
[ -n "$lines" ] || fail "no list of Bazel lines in $2"
instead=$(tr -d '\r' < "$ci" | sed -n "s/^ *USE_BAZEL_VERSION: .*matrix.bazel == '\(.*\)' && '\(.*\)' || .*/\1 \2/p")
[ -z "$instead" ] || lines="${lines/${instead% *}/${instead#* }}"

# Scenario: the registry runs the smoke module alone, on the Bazel lines of our CI
# Given the presubmit file for the registry, and the workflow of our CI
# When the test reads the presubmit file without its comments
# Then it holds one task, of the smoke module, for each platform and Bazel line
# And no task beside the test module, as the registry finds no `//test/...`
expected="bcr_test_module:
  module_path: \"e2e/smoke\"
  matrix:
    platform:
      - ubuntu2404
      - ubuntu2404_arm64
      - debian13
      - fedora45
      - macos
      - macos_arm64
      - windows
    bazel: [$lines]
  tasks:
    run_smoke:
      name: \"Run smoke module\"
      platform: \${{ platform }}
      bazel: \${{ bazel }}
      test_targets:
        - \"//...\""
actual=$(tr -d '\r' < "$presubmit" | grep -vE '^ *(#|$)')
[ "$actual" = "$expected" ] || fail "the presubmit file is not as expected:
$(diff <(echo "$expected") <(echo "$actual"))"

# Scenario: our CI runs the distributions of the registry that no runner has
# Given the Fedora and Debian platforms in the presubmit file
# When the test looks for each in the workflow of our CI
# Then a job runs in that container, with its version fixed as the registry does
for platform in $(echo "$actual" | sed -n 's/^ *- \(fedora.*\|debian.*\)/\1/p'); do
    grep -qE "^ *(- )?image: $platform(-java[0-9]+)?@sha256:[0-9a-f]{64}" "$ci" || fail "no job of CI runs in a fixed container for $platform"
done

[ "$failures" = 0 ] || exit 1
echo "all passed"
