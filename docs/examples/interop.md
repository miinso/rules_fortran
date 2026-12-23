# Interop

Source: [`examples/interop/`](https://github.com/miinso/rules_fortran/tree/master/examples/interop)

`fortran_library` provides `CcInfo`, enabling bidirectional linking between Fortran and C/C++ targets.

One direction has a limit on Linux and macOS: a `fortran_binary` over a C++ library that uses the C++ standard library does not link, because Flang's link does not bring that library. Make the Fortran code a `fortran_library` and the program a `cc_binary`.

## 2.A. Fortran Calls C

```
interop/
├── BUILD.bazel
├── c_math.c
├── c_math.h
└── fortran_calls_c.f90
```

<<< @/../examples/interop/c_math.h{c}

<<< @/../examples/interop/c_math.c{c}

<<< @/../examples/interop/fortran_calls_c.f90{fortran}

```starlark
load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@rules_fortran//fortran:defs.bzl", "fortran_test")

cc_library(
    name = "c_math",
    srcs = ["c_math.c"],
    hdrs = ["c_math.h"],
)

fortran_test(
    name = "fortran_calls_c",
    srcs = ["fortran_calls_c.f90"],
    deps = [":c_math"],
)
```

```bash
bazel test //interop:fortran_calls_c --test_output=all
```

```
PASS: c_add_doubles(2.0, 3.0) = 5.0
```

## 2.B. C Calls Fortran

```
interop/
├── BUILD.bazel
├── c_calls_fortran.c
└── fortran_math.f90
```

<<< @/../examples/interop/fortran_math.f90{fortran}

<<< @/../examples/interop/c_calls_fortran.c{c}

```starlark
load("@rules_cc//cc:cc_test.bzl", "cc_test")
load("@rules_fortran//fortran:defs.bzl", "fortran_library")

fortran_library(
    name = "fortran_math",
    srcs = ["fortran_math.f90"],
)

cc_test(
    name = "c_calls_fortran",
    srcs = ["c_calls_fortran.c"],
    deps = [":fortran_math"],
)
```

```bash
bazel test //interop:c_calls_fortran --test_output=all
```

```
PASS: fortran_square(5.0) = 25.0
```

## 2.C. Fortran Runtime Features

C calling Fortran subroutines that use runtime features -- I/O, intrinsics, dynamic arrays, formatted output, strings.

```
interop/
├── BUILD.bazel
├── c_calls_fortran_runtime.c
└── fortran_runtime_features.f90
```

<<< @/../examples/interop/fortran_runtime_features.f90{fortran}

<<< @/../examples/interop/c_calls_fortran_runtime.c{c}

```starlark
load("@rules_cc//cc:cc_test.bzl", "cc_test")
load("@rules_fortran//fortran:defs.bzl", "fortran_library")

fortran_library(
    name = "fortran_runtime_features",
    srcs = ["fortran_runtime_features.f90"],
)

cc_test(
    name = "c_calls_fortran_runtime",
    srcs = ["c_calls_fortran_runtime.c"],
    deps = [":fortran_runtime_features"],
)
```

```bash
bazel test //interop:c_calls_fortran_runtime --test_output=all
```

```
Test 1: Fortran I/O
PASS: test_io(42.0) = 84.0

Test 2: Fortran intrinsic functions (sqrt, exp, log, sin, cos)
PASS: test_intrinsics(4.0) returned finite value 0.614300

Test 3: Dynamic array allocation and operations
PASS: test_array_ops(10) = 38.500000

Test 4: Formatted I/O
PASS: test_formatted_io = 5.859870

Test 5: String operations
PASS: test_string_ops = 11

Test 6: Runtime checks (positive value)
PASS: test_runtime_checks(16.0) = 4.0

Test 7: Runtime checks (negative value)
PASS: test_runtime_checks(-5.0) = 0.0
```

## 2.D. LAPACKE from C

Pure C client using LAPACKE to call LAPACK routines (LU factorization). Requires `@blas`, `@lapack`, and `@lapacke` repos -- see [`examples/MODULE.bazel`](https://github.com/miinso/rules_fortran/tree/master/examples/MODULE.bazel).

```
interop/
├── BUILD.bazel
└── full.c
```

<<< @/../examples/interop/full.c{c}

```starlark
load("@rules_cc//cc:cc_test.bzl", "cc_test")

cc_test(
    name = "full",
    srcs = ["full.c"],
    deps = [
        "@blas//:single",
        "@lapack//:single",
        "@lapacke//:single",
    ],
)
```

```bash
bazel test //interop:full --test_output=all
```

```
OK
    3.00     0.33     0.67
    6.00     2.00     0.50
   10.00     3.67    -0.50
```

## C runtime on Windows

MSVC builds each object for one C runtime, and the linker refuses to mix them:

```
error LNK2038: mismatch detected for 'RuntimeLibrary': value 'MT_StaticRelease' doesn't match value 'MD_DynamicRelease'
```

The Flang toolchain follows the switch of the C++ toolchain, the `static_link_msvcrt` feature and the compilation mode, so C++ and Fortran objects agree.

| Build | C++ compiles with | Fortran runtime linked |
|-------|-------------------|------------------------|
| default | `/MD` | `flang_rt.runtime.dynamic.lib` |
| `--features=static_link_msvcrt` | `/MT` | `flang_rt.runtime.static.lib` |
| `-c dbg` | `/MDd` | `flang_rt.runtime.dynamic_dbg.lib` |
| `-c dbg --features=static_link_msvcrt` | `/MTd` | `flang_rt.runtime.static_dbg.lib` |

Set the feature for the whole build, in `.bazelrc` or on the command line. `features = ["static_link_msvcrt"]` on one `cc_binary` changes that target alone, and its Fortran dependencies keep the other runtime.

A program built with `/MD`, the default, needs the Visual C++ runtime DLLs where it runs, as a `cc_binary` does. Install the Visual C++ Redistributable on that machine, or build with `--features=static_link_msvcrt`.

All four are static libraries: "dynamic" names the C runtime they call, not the library itself. Flang has no Fortran runtime DLL on Windows, so each executable and each DLL with Fortran code holds its own copy of the Fortran runtime.

The copies share no state, with either C runtime:

- A unit opened on one side is not open on the other. `write(10, *)` in a DLL goes to `fort.10`, not to the file the program opened as unit 10.
- Each side buffers standard output on its own. When output goes to a file or a pipe, lines of the DLL and of the program can come out of order.
- `command_argument_count()` returns 0 in a DLL. Only the program's copy gets the command line.

The names above are those of LLVM 21. LLVM 20 ships the same four as `FortranRuntime.*.lib` and `FortranDecimal.*.lib`.
