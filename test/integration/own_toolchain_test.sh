#!/usr/bin/env bash
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

# Scenario: a toolchain for one target platform alone fetches no flang
# Given a root module whose only fortran toolchain targets a platform of its own
# And a library of two sources, so the build orders its modules with the scanner
# When Bazel analyzes the library for that platform
# Then the compile action runs the root toolchain's compiler
# And Bazel fetches no flang archive, because the scanner needs no fortran toolchain
#
# Scenario: a root module with a toolchain of its own fetches no flang
# Given a root module that registers a fortran toolchain for every platform
# When Bazel analyzes the project
# Then the compile action runs the root toolchain's compiler
# And Bazel fetches no flang archive
#
# Scenario: the system gfortran builds and runs the project
# Given a linux host with /usr/bin/gfortran
# And a compiler script in the root package, so its path has no slash
# When Bazel builds and tests the same project, a library of two sources included
# Then the test passes

set -euo pipefail

mkdir -p toolchains app

# the launcher wrote MODULE.bazel with the rules_fortran dep; root registrations
# come ahead of the ones rules_fortran makes itself
cat >> MODULE.bazel << 'EOF'

register_toolchains("//toolchains:board_toolchain")
EOF

cat > gfortran.sh << 'EOF'
#!/bin/sh
exec /usr/bin/gfortran "$@"
EOF

echo 'exports_files(["gfortran.sh"])' > BUILD.bazel

cat > toolchains/ar.sh << 'EOF'
#!/bin/sh
exec /usr/bin/ar "$@"
EOF

chmod +x gfortran.sh toolchains/ar.sh

# no constraints: this toolchain matches every target and execution platform,
# so the check below holds on every ci host
cat > toolchains/BUILD.bazel << 'EOF'
load("@rules_fortran//fortran:toolchain.bzl", "fortran_toolchain")

fortran_toolchain(
    name = "gfortran",
    archiver = "ar.sh",
    compiler = "//:gfortran.sh",
    linker = "//:gfortran.sh",
)

toolchain(
    name = "gfortran_toolchain",
    toolchain = ":gfortran",
    toolchain_type = "@rules_fortran//fortran:toolchain_type",
)

# the host with one more constraint. board_toolchain alone targets it, while
# board_toolchain targets nothing else, the host included
constraint_setting(name = "board")

constraint_value(
    name = "our_board",
    constraint_setting = ":board",
)

platform(
    name = "board_platform",
    constraint_values = [":our_board"],
    parents = ["@bazel_tools//tools:host_platform"],
)

toolchain(
    name = "board_toolchain",
    target_compatible_with = [":our_board"],
    toolchain = ":gfortran",
    toolchain_type = "@rules_fortran//fortran:toolchain_type",
)
EOF

cat > app/arithmetic.f90 << 'EOF'
module arithmetic
  implicit none
  private

  public :: add

contains

  pure integer function add(a, b) result(value)
    integer, intent(in) :: a
    integer, intent(in) :: b

    value = a + b
  end function add

end module arithmetic
EOF

cat > app/arithmetic_test.f90 << 'EOF'
program arithmetic_test
  use arithmetic, only: add
  implicit none

  if (add(20, 22) /= 42) then
    write (*, *) "FAIL: expected 42, got", add(20, 22)
    stop 1
  end if
end program arithmetic_test
EOF

cat > app/BUILD.bazel << 'EOF'
load(
    "@rules_fortran//fortran:defs.bzl",
    "fortran_library",
    "fortran_test",
)

fortran_library(
    name = "arithmetic",
    srcs = ["arithmetic.f90"],
)

fortran_test(
    name = "arithmetic_test",
    srcs = ["arithmetic_test.f90"],
    deps = [":arithmetic"],
)

# two sources: the rules run the module scanner, a tool built for the host
fortran_library(
    name = "pair",
    srcs = [
        "pair_user.f90",
        "pair_kinds.f90",
    ],
)
EOF

cat > app/pair_kinds.f90 << 'EOF'
module pair_kinds
  implicit none
  integer, parameter :: wp = kind(1.0d0)
end module pair_kinds
EOF

cat > app/pair_user.f90 << 'EOF'
module pair_user
  use pair_kinds, only: wp
  implicit none
  real(wp) :: total = 0.0_wp
end module pair_user
EOF

# flang_<os>_<cpu> is an archive repo; flang_macos_sdk is the sdk probe and may exist
no_flang_archive() {
  local external fetched
  external="$(bazel info output_base)/external"
  fetched="$(ls "$external" | grep -E 'flang_(linux|macos|windows)_(x86_64|aarch64)$' || :)"
  if [ -n "$fetched" ]; then
    echo "FAIL: $1: flang archives were fetched:" >&2
    echo "$fetched" >&2
    exit 1
  fi
  echo "$1: no flang archive fetched"
}

# the board toolchain alone is registered so far. the scanner is a tool built
# for the host, where no root toolchain applies
board=(--platforms=//toolchains:board_platform)
bazel build --nobuild "${board[@]}" //app:pair --verbose_failures
# into a variable first: grep -q would close the pipe on its first match
actions="$(bazel aquery "${board[@]}" 'mnemonic("FortranCompile", //app:pair)')"
if ! grep -q "gfortran.sh" <<< "$actions"; then
  echo "FAIL: the compile action for the board does not use the root toolchain" >&2
  exit 1
fi
no_flang_archive "board platform"

cat >> MODULE.bazel << 'EOF'

register_toolchains("//toolchains:gfortran_toolchain")
EOF

# analysis resolves the toolchains and fetches what they name, nothing runs
bazel build --nobuild //... --verbose_failures

# the compile action runs the root compiler
if ! bazel aquery 'mnemonic("FortranCompile", //app:arithmetic)' | grep -q "gfortran.sh"; then
  echo "FAIL: the compile action does not use the root toolchain" >&2
  exit 1
fi

no_flang_archive "every platform"

if [ "$(uname -s)" = "Linux" ] && [ -x /usr/bin/gfortran ]; then
  echo "building with $(/usr/bin/gfortran --version | head -n 1)"
  bazel test //... --verbose_failures --test_output=errors
else
  echo "no /usr/bin/gfortran on this host, analysis only"
fi
