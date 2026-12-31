#!/usr/bin/env bash
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

set -euo pipefail

cat >> MODULE.bazel << 'EOF'

flang = use_extension("@rules_fortran//fortran:extensions.bzl", "flang")
use_repo(flang, "flang_linux_x86_64")
EOF

# Scenario: a host hands the compiler of another system to its executors
# Given a host of any system, whose remote executors run Linux on x86_64
# When Bazel fetches the compiler of those executors
# Then it is a Linux program, and not one of the host
bazel build @flang_linux_x86_64//:flang-new
compiler=$(bazel cquery --output=files @flang_linux_x86_64//:flang-new)
magic=$(head -c 4 "$(bazel info execution_root)/$compiler" | tail -c 3)
if [[ "$magic" != ELF ]]; then
  echo "FAIL: $compiler is no Linux program: $magic" >&2
  exit 1
fi
