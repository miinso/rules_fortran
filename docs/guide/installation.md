# Installation

## Requirements

- Bazel 8, 9 or 10, with Bzlmod (the default)
- On Linux: a C and C++ compiler. The packages are `build-essential` on Debian and Ubuntu, `gcc gcc-c++` on Fedora and RHEL.
- On macOS: Xcode or its Command Line Tools (`xcode-select --install`). The SDK is the one `SDKROOT` names, else the one `xcrun` finds, else the one of the Command Line Tools.
- On Windows: Visual Studio 2022 17.9 or newer, or its Build Tools, with the C++ workload and a Windows SDK.

## Setup

rules_fortran is not in the Bazel Central Registry yet, so it needs an override. Add to your `MODULE.bazel`:

```starlark
bazel_dep(name = "rules_fortran")
git_override(
    module_name = "rules_fortran",
    remote = "https://github.com/miinso/rules_fortran.git",
    commit = "366f16ba04e0f6560b319b85db17132a273223f1",
)
```

The Flang toolchain registers automatically. No additional setup required. To use another compiler, see [Toolchains](/guide/toolchains).

::: info Flang Toolchain
rules_fortran downloads a prebuilt LLVM Flang from [miinso/flang-releases](https://github.com/miinso/flang-releases), 45 to 90 MB for your host. It uses no Fortran compiler of the system. The linker, the C library and the SDK are those of the system.
:::

## Supported Platforms

| Host | Target |
|------|--------|
| Linux x86_64 | x86_64-unknown-linux-gnu |
| Linux ARM64 | aarch64-unknown-linux-gnu |
| macOS x86_64 | x86_64-apple-darwin |
| macOS ARM64 | arm64-apple-darwin |
| Windows x86_64 | x86_64-pc-windows-msvc |

## WebAssembly Cross-Compilation

All host platforms can cross-compile to `wasm32-unknown-emscripten`. There are no other cross builds: Linux, macOS and Windows targets need a host of the same kind.

Each Flang release includes `libflang_rt.runtime.wasm32.a`, the Fortran runtime library compiled for WebAssembly. Combined with [emsdk](https://github.com/emscripten-core/emsdk), you can compile Fortran code to run in browsers or Node.js.

See the [WebAssembly example](/examples/wasm) for details.

## WORKSPACE

Not supported. Use Bzlmod.
