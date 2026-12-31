# Installation

## Requirements

- Bazel 8, 9 or 10, with Bzlmod (the default)
- On macOS: the Xcode Command Line Tools (`xcode-select --install`). Linking uses the macOS SDK from their default location, `/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk`.

## Setup

Add to your `MODULE.bazel`:

```starlark
bazel_dep(name = "rules_fortran")
git_override(
    module_name = "rules_fortran",
    remote = "https://github.com/miinso/rules_fortran.git",
    commit = "76c948c52ee3a735eb4670da885ef3907281c952",
)
```

The Flang toolchain registers automatically. No additional setup required. To use another compiler, see [Toolchains](/guide/toolchains).

::: info Flang Toolchain
rules_fortran downloads prebuilt LLVM Flang binaries from [miinso/flang-releases](https://github.com/miinso/flang-releases). It does not use any system-installed Fortran compiler. No `apt install gfortran`, no "works on my machine."
:::

## Supported Platforms

| Host | Target |
|------|--------|
| Linux x86_64 | x86_64-unknown-linux-gnu |
| Linux ARM64 | aarch64-unknown-linux-gnu |
| macOS x86_64 | x86_64-apple-darwin |
| macOS ARM64 | arm64-apple-darwin |
| Windows x86_64 | x86_64-pc-windows-msvc |

## Another Flang Version

The rules know the releases `v20.1.8` and `v21.1.8`, and take `v21.1.8` by default. To pick another one, add this to the `MODULE.bazel` of your project:

```starlark
flang = use_extension("@rules_fortran//fortran:extensions.bzl", "flang")
flang.version(version = "v20.1.8")
```

With `v20.1.8` there is no WebAssembly, and `--macos_minimum_os` has no effect.

For a release that the rules do not know, give its checksums too. They are in the `SHA256SUMS.txt` of the release, and one entry per platform that you build on is enough:

```starlark
flang.version(
    version = "<tag of the release>",
    sha256 = {
        "x86_64-unknown-linux-gnu": "<sha256 of that archive>",
    },
)
```

## WebAssembly Cross-Compilation

All host platforms can cross-compile to `wasm32-unknown-emscripten`.

Each Flang release from `v21.1.8` on includes `libflang_rt.runtime.wasm32.a`, the Fortran runtime library compiled for WebAssembly. Combined with [emsdk](https://github.com/emscripten-core/emsdk), you can compile Fortran code to run in browsers or Node.js.

See the [WebAssembly example](/examples/wasm) for details.

## WORKSPACE

Not supported. Use Bzlmod.
