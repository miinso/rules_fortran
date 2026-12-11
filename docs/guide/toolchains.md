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

Register it in the root `MODULE.bazel`:

```starlark
register_toolchains("//toolchains:gfortran_toolchain")
```

A registration in the root module comes ahead of the ones rules_fortran makes, so Bazel picks yours where it matches. The build then downloads no Flang archive.

::: warning
A script that calls `/usr/bin/gfortran` makes the build depend on what that machine has installed. To keep the build hermetic, point the three attributes at a compiler that Bazel downloads instead.
:::

## Cover the machine that runs the build

Every Fortran target uses a small helper that orders modules inside the target. The helper is a Fortran program, built for the machine that runs the build.

So a toolchain of your own has to cover two cases:

| Case | What is built | The `toolchain` needs |
|------|---------------|-----------------------|
| Your code | for the target platform | `target_compatible_with` = the target |
| The helper | for the machine that runs the build | `target_compatible_with` = that machine |

In a native build one toolchain covers both, as in the example above. In a cross build, a toolchain for the target alone leaves the helper uncovered: Bazel then builds it with the Flang toolchain of rules_fortran and downloads that archive. A second toolchain for the build machine avoids the download.

A `toolchain` with no `exec_compatible_with` and no `target_compatible_with` matches every platform.

## Attributes that differ between compilers

| Attribute | Default | Meaning |
|-----------|---------|---------|
| `module_flag_format` | `-J{}` | flag that sets the directory for `.mod` files |
| `preprocessor_flag` | `-cpp` | flag that turns the preprocessor on |
| `compiler_flags` | `[]` | flags for every compile |
| `linker_flags` | `[]` | flags for every link |
| `runtime_libraries` | `[]` | runtime archives to link, for a compiler whose driver does not add them |
| `macos_minimum_os_from_cc` | `True` | on macOS, pass the C toolchain's `-mmacosx-version-min=`; turn off for a compiler without that flag |
| `msvc_runtime_libraries` | `{}` | on Windows, the Fortran runtime library for each MSVC C runtime; see [Interop](../examples/interop#c-runtime-on-windows) |

The defaults fit gfortran and Flang.
