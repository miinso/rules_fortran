# Toolchains

rules_fortran registers its prebuilt Flang toolchains by default, so most projects need nothing here. This page is for a project that wants another Fortran compiler.

## Register a toolchain of your own

A toolchain is two targets: a `fortran_toolchain` that names the tools, and a `toolchain` that says where it applies. The example below uses the gfortran of a Linux x86_64 machine.

```
toolchains/
├── BUILD.bazel
├── ar.sh
└── gfortran.sh
```

`compiler`, `linker` and `archiver` each take the label of one executable file. For a system compiler, a two-line script in your repository does it:

```sh
#!/bin/sh
exec /usr/bin/gfortran "$@"
```

`ar.sh` is the same with `/usr/bin/ar`. Both need the executable bit.

```starlark
# toolchains/BUILD.bazel
load("@rules_fortran//fortran:toolchain.bzl", "fortran_toolchain")

fortran_toolchain(
    name = "gfortran",
    archiver = "ar.sh",
    compiler = "gfortran.sh",
    linker = "gfortran.sh",
)

toolchain(
    name = "gfortran_toolchain",
    exec_compatible_with = [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
    target_compatible_with = [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
    toolchain = ":gfortran",
    toolchain_type = "@rules_fortran//fortran:toolchain_type",
)
```

Register it in the root `MODULE.bazel`. The labels of the example need `platforms`:

```starlark
bazel_dep(name = "platforms", version = "1.0.0")

register_toolchains("//toolchains:gfortran_toolchain")
```

A registration in the root module comes ahead of the ones rules_fortran makes, so Bazel picks yours where it matches. The build then downloads no Flang archive.

::: warning
A script that calls `/usr/bin/gfortran` makes the build depend on what that machine has installed. To avoid that, point the three attributes at a compiler that Bazel downloads, and list its other files in `tool_deps`.
:::

## C programs that call Fortran

`cc_binary` links with the C++ toolchain, which does not know the runtime of your compiler. Add it to the library, for gfortran:

```starlark
fortran_library(
    name = "solver",
    srcs = ["solver.f90"],
    linkopts = ["-lgfortran"],
)
```

Without it the link fails on symbols such as `_gfortran_st_write`.

## Windows and its C++ compilers

Flang writes objects in the MSVC form. What you have to set up depends on the C++ compiler of the build:

| C++ compiler | Set up for Fortran |
|--------------|--------------------|
| MSVC | nothing |
| clang-cl, as in the [Bazel guide](https://bazel.build/configure/windows#clang) | nothing |
| MinGW | a gfortran toolchain, as below |

With MinGW a program that mixes C++ with Flang's objects does not link. These steps use the gcc and gfortran of [MSYS2](https://www.msys2.org).

For C++, set the environment variable `BAZEL_SH` to `C:\msys64\usr\bin\bash.exe`, and add:

```starlark
# MODULE.bazel
bazel_dep(name = "platforms", version = "1.0.0")
bazel_dep(name = "rules_cc", version = "0.2.30")

cc_configure = use_extension("@rules_cc//cc:extensions.bzl", "cc_configure_extension")
use_repo(cc_configure, "local_config_cc")
```

```starlark
# BUILD.bazel
platform(
    name = "windows_mingw",
    constraint_values = [
        "@platforms//os:windows",
        "@platforms//cpu:x86_64",
        "@bazel_tools//tools/cpp:mingw",
    ],
)
```

```
# .bazelrc
build --extra_toolchains=@local_config_cc//:cc-toolchain-x64_windows_mingw
build --extra_execution_platforms=//:windows_mingw
```

For Fortran, register a toolchain like the one above, with two batch files in place of the scripts. `gfortran.bat` is this, and `ar.bat` is the same with `ar.exe`:

```bat
@echo off
set "PATH=C:\msys64\mingw64\bin;%PATH%"
gfortran.exe %*
```

```starlark
# toolchains/BUILD.bazel
load("@rules_fortran//fortran:toolchain.bzl", "fortran_toolchain")

fortran_toolchain(
    name = "gfortran",
    archiver = "ar.bat",
    compiler = "gfortran.bat",
    linker = "gfortran.bat",
    linker_flags = ["-lstdc++"],  # for programs that call C++
)

toolchain(
    name = "gfortran_toolchain",
    # with this third value, a build with MSVC still takes Flang
    exec_compatible_with = [
        "@platforms//os:windows",
        "@platforms//cpu:x86_64",
        "@bazel_tools//tools/cpp:mingw",
    ],
    target_compatible_with = [
        "@platforms//os:windows",
        "@platforms//cpu:x86_64",
    ],
    toolchain = ":gfortran",
    toolchain_type = "@rules_fortran//fortran:toolchain_type",
)
```

A program built this way finds its DLLs on `PATH`, so `C:\msys64\mingw64\bin` has to be there when it runs. That holds for C++ alone too.

## Cross builds

A toolchain for the target platform is enough. For a target with more than one source the rules also run two small C programs, which order and build its modules. The C++ toolchain of the machine that runs the build compiles them, so they need no Fortran compiler.

A `toolchain` with no `exec_compatible_with` and no `target_compatible_with` matches every platform.

## What the compiler must accept

The rules write command lines in the style of gfortran:

- `-ffree-form`, `-ffixed-form`, `-I<dir>`, `-c`, `-o`, `-E`, and `-fsyntax-only`, which still has to write the module files
- arguments from a file, `@<file>`
- a flag that names the directory for module files, see `module_flag_format`

The archiver gets `rcs <archive> <objects>` from a file too, as GNU ar and llvm-ar take it.

## Attributes that differ between compilers

| Attribute | Default | Meaning |
|-----------|---------|---------|
| `module_flag_format` | `-J{}` | flag that sets the directory for `.mod` files, with `{}` for the path |
| `preprocessor_flag` | `-cpp` | flag that turns the preprocessor on |
| `preprocessor_flags` | `[]` | flags for every source that is preprocessed |
| `compiler_flags` | `[]` | flags for every compile |
| `fastbuild_compiler_flags` | `[]` | flags for every compile in the default mode |
| `dbg_compiler_flags` | `["-g"]` | flags for every compile with `-c dbg` |
| `opt_compiler_flags` | `["-O2"]` | flags for every compile with `-c opt` |
| `linker_flags` | `[]` | flags for every link |
| `runtime_libraries` | `[]` | runtime archives to link, for a compiler whose driver does not add them |
| `tool_deps` | `[]` | other files the tools read, so that they are in the sandbox |
| `macos_minimum_os_from_cc` | `True` | on macOS, pass the C toolchain's `-mmacosx-version-min=`; turn off for a compiler without that flag |

The defaults fit gfortran and Flang.
