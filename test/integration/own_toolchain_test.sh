#!/usr/bin/env bash

# Scenario: a root module with a toolchain of its own fetches no flang
#   Given the root module registers a fortran toolchain that covers the
#     target platform and the execution platform
#   When the project is analyzed
#   Then the root toolchain is the one resolved
#   And no flang archive is fetched
#
# Scenario: the system gfortran builds and runs the project
#   Given /usr/bin/gfortran exists on a linux host
#   When the same project is built and tested
#   Then the test passes

set -euo pipefail

mkdir -p toolchains app

# the launcher wrote MODULE.bazel with the rules_fortran dep; root registrations
# come ahead of the ones rules_fortran makes itself
cat >> MODULE.bazel << 'EOF'

register_toolchains("//toolchains:gfortran_toolchain")
EOF

cat > toolchains/gfortran.sh << 'EOF'
#!/bin/sh
exec /usr/bin/gfortran "$@"
EOF

cat > toolchains/ar.sh << 'EOF'
#!/bin/sh
exec /usr/bin/ar "$@"
EOF

chmod +x toolchains/gfortran.sh toolchains/ar.sh

# no constraints: this toolchain matches every target and execution platform,
# so the check below holds on every ci host
cat > toolchains/BUILD.bazel << 'EOF'
load("@rules_fortran//fortran:toolchain.bzl", "fortran_toolchain")

fortran_toolchain(
    name = "gfortran",
    archiver = "ar.sh",
    compiler = "gfortran.sh",
    linker = "gfortran.sh",
)

toolchain(
    name = "gfortran_toolchain",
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
EOF

# analysis resolves the toolchains and fetches what they name, nothing runs
bazel build --nobuild //... --verbose_failures

# the compile action runs the root compiler
if ! bazel aquery 'mnemonic("FortranCompile", //app:arithmetic)' | grep -q "toolchains/gfortran.sh"; then
  echo "FAIL: the compile action does not use the root toolchain" >&2
  exit 1
fi

# flang_<os>_<cpu> is an archive repo; flang_macos_sdk is the sdk probe and may exist
external="$(bazel info output_base)/external"
fetched="$(ls "$external" | grep -E 'flang_(linux|macos|windows)_(x86_64|aarch64)$' || :)"
if [ -n "$fetched" ]; then
  echo "FAIL: flang archives were fetched:" >&2
  echo "$fetched" >&2
  exit 1
fi
echo "no flang archive fetched"

if [ "$(uname -s)" = "Linux" ] && [ -x /usr/bin/gfortran ]; then
  echo "building with $(/usr/bin/gfortran --version | head -n 1)"
  bazel test //... --verbose_failures --test_output=errors
else
  echo "no /usr/bin/gfortran on this host, analysis only"
fi
