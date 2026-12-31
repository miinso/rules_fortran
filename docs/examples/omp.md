# OpenMP

Source: [`examples/omp/`](https://github.com/miinso/rules_fortran/tree/master/examples/omp)

Link against [`@libomp`](https://github.com/miinso/omp) for OpenMP support.

## Prerequisites

Add libomp to your `MODULE.bazel`. It is in no registry yet, so it needs an override:

```starlark
bazel_dep(name = "libomp", version = "21.1.8")
git_override(
    module_name = "libomp",
    remote = "https://github.com/miinso/omp.git",
    commit = "4095ab47928ff185c5651a402416924e74f1feaa",
)
```

An OpenMP target then takes two lines: `copts = ["-fopenmp"]` and `deps = ["@libomp"]`. wasm32 takes the same two lines plus `-pthread`, see the [WebAssembly example](/examples/wasm).

## 4.A. Hello OpenMP

```
omp/
├── BUILD.bazel
└── hello_omp.f90
```

<<< @/../examples/omp/hello_omp.f90{fortran}

```starlark
load("@rules_fortran//fortran:defs.bzl", "fortran_test")

fortran_test(
    name = "hello_omp",
    srcs = ["hello_omp.f90"],
    copts = ["-fopenmp"],
    deps = ["@libomp"],
)
```

```bash
bazel test //omp:hello_omp --test_output=all
```

```
 thread 0 of 16
 thread 2 of 16
 thread 1 of 16
 thread 3 of 16
 thread 8 of 16
 thread 9 of 16
 thread 11 of 16
 thread 7 of 16
 thread 4 of 16
 thread 10 of 16
 thread 5 of 16
 thread 12 of 16
 thread 13 of 16
 thread 14 of 16
 thread 6 of 16
 thread 15 of 16
```

## Troubleshooting

### Undefined `__kmpc_` symbols at link time

`-fopenmp` in `copts` makes the compiler emit calls into the OpenMP runtime. The rules add no runtime on their own, so a target without one fails at link:

```
# Linux
undefined reference to `__kmpc_fork_call'
undefined reference to `omp_get_thread_num'

# Windows
error LNK2019: unresolved external symbol __kmpc_fork_call referenced in function _QQmain
```

Fix: add the runtime to `deps`.

```starlark
load("@rules_fortran//fortran:defs.bzl", "fortran_test")

fortran_test(
    name = "hello_omp",
    srcs = ["hello_omp.f90"],
    copts = ["-fopenmp"],
    deps = ["@libomp"],  # the missing line
)
```

`linkopts = ["-fopenmp"]` also links on Linux and Windows, with the runtime of the compiler driver instead. Use one or the other, not both.
