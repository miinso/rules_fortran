#!/usr/bin/env bash
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

set -euo pipefail

cat > version.f90 << 'EOF'
subroutine print_version() bind(c)
  use, intrinsic :: iso_fortran_env, only: compiler_version
  implicit none

  print '(a)', compiler_version()
end subroutine
EOF

cat > main.c << 'EOF'
void print_version(void);

int main(void) {
  print_version();
  return 0;
}
EOF

cat > area.f90 << 'EOF'
program area
  use shapes, only: square
  implicit none

  print '(i0)', square(7)
end program
EOF

cat > shapes.f90 << 'EOF'
module shapes
  implicit none
contains
  pure integer function square(side)
    integer, intent(in) :: side

    square = side * side
  end function
end module
EOF

cat > BUILD.bazel << 'EOF'
load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("@rules_fortran//fortran:defs.bzl", "fortran_binary", "fortran_library")

platform(
    name = "wasm32",
    constraint_values = ["@platforms//cpu:wasm32"],
)

fortran_binary(
    name = "area",
    srcs = [
        "area.f90",
        "shapes.f90",
    ],
)

fortran_library(
    name = "version",
    srcs = ["version.f90"],
)

cc_binary(
    name = "main",
    srcs = ["main.c"],
    deps = [":version"],
)
EOF

cp MODULE.bazel MODULE.start
choose() {
  cp MODULE.start MODULE.bazel
  cat >> MODULE.bazel << EOF
bazel_dep(name = "platforms", version = "1.0.0")
bazel_dep(name = "rules_cc", version = "0.2.30")

flang = use_extension("@rules_fortran//fortran:extensions.bzl", "flang")
flang.version(version = "$1"${2:+, sha256 = $2})
use_repo(flang, "flang")
EOF
}

# Scenario: a workspace picks another compiler
# Given a workspace that asks for flang 20.1.8, without the v of the release tag
# And a C program that calls a Fortran library, which prints the version of its compiler
# When Bazel builds and runs the program
# Then the program links with the Fortran runtime of LLVM 20
# And it prints that version
choose 20.1.8
out=$(bazel run //:main)
case "$out" in
  *20.1.8*) ;;
  *) echo "FAIL: another compiler built the library: $out" >&2; exit 1 ;;
esac

# Scenario: flang 20 builds a Fortran program with a module
# Given a workspace that asks for flang 20.1.8
# And a program with a module in a second source
# When Bazel builds and runs the program
# Then the program prints what the module computes
out=$(bazel run //:area)
case "$out" in
  *49*) ;;
  *) echo "FAIL: the program printed: $out" >&2; exit 1 ;;
esac

# Scenario: flang 20 refuses WebAssembly
# Given a workspace that asks for flang 20.1.8, whose WebAssembly programs have wrong results
# When the wasm32 toolchain asks for its Fortran runtime
# Then the build fails
# And the error names a flang that works
#
# only the runtime, because a whole program needs emscripten too
if out=$(bazel build --platforms=//:wasm32 @flang//:wasm32_runtime_libraries 2>&1); then
  echo "FAIL: flang 20 has a runtime for wasm32" >&2
  exit 1
fi
case "$out" in
  *"wasm32 needs flang v21.1.8"*) ;;
  *) echo "FAIL: the error does not say what to do: $out" >&2; exit 1 ;;
esac

# Scenario: a workspace asks for a release that the rules do not know
# Given a workspace that asks for flang 21.1.7, which nobody published
# When Bazel builds the program
# Then the build fails
# And the error names that version, the known ones and the way to add another one
choose v21.1.7
if out=$(bazel build //:main 2>&1); then
  echo "FAIL: the build passed with a version that is not there" >&2
  exit 1
fi
for word in v21.1.7 v20.1.8 v21.1.8 sha256; do
  case "$out" in
    *"$word"*) ;;
    *) echo "FAIL: the error does not name $word: $out" >&2; exit 1 ;;
  esac
done

# Scenario: a workspace brings the checksums of a release that the rules do not know
# Given a workspace that asks for flang 21.1.7, with a checksum for each platform
# When Bazel builds the program
# Then the rules ask flang-releases for the archive of that version
sum=$(printf '0%.0s' {1..64})
sums="{
    \"aarch64-unknown-linux-gnu\": \"$sum\",
    \"arm64-apple-darwin\": \"$sum\",
    \"x86_64-apple-darwin\": \"$sum\",
    \"x86_64-pc-windows-msvc\": \"$sum\",
    \"x86_64-unknown-linux-gnu\": \"$sum\",
}"
choose v21.1.7 "$sums"
# nobody published that version, so the download fails. its address is what counts
out=$(bazel build //:main 2>&1) || true
case "$out" in
  */releases/download/v21.1.7/flang+llvm-21.1.7-*) ;;
  *) echo "FAIL: the rules did not ask for that release: $out" >&2; exit 1 ;;
esac

# Scenario: a download does not match the checksums of the workspace
# Given a workspace that asks for flang 20.1.8, with checksums of its own that are wrong
# When Bazel builds the program
# Then the build fails, because the archive has another checksum
choose v20.1.8 "$sums"
if out=$(bazel build //:main 2>&1); then
  echo "FAIL: the build passed with a wrong checksum" >&2
  exit 1
fi
case "$out" in
  *"but wanted $sum"*) ;;
  *) echo "FAIL: the build failed for another reason: $out" >&2; exit 1 ;;
esac
