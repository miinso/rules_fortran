# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Bzlmod extensions for rules_fortran."""

load("//fortran:repositories.bzl", "flang_register_toolchains")
load("//fortran/private:release_tag.bzl", "release_tag")

# Default configuration
_DEFAULT_VERSION = "v21.1.8"
_DEFAULT_REPO_OWNER = "miinso"
_DEFAULT_REPO_NAME = "flang-releases"

# the published releases, from the SHA256SUMS.txt of each
_CHECKSUMS = {
    "v20.1.8": {
        "aarch64-unknown-linux-gnu": "43178c1d9409677a4896ec567ce72f9e80460b43f7d1afa7e4b16ec8695b625d",
        "arm64-apple-darwin": "cb93b5a2bde91662dbcef3c3e3796535f434b0d1e9ea99b5360ec6d491a688aa",
        "x86_64-apple-darwin": "19b5b80b8ddbc6f67e374ce73d8b1f70a4f4bfa49c6b7c683ff6b1c5adbc0873",
        "x86_64-pc-windows-msvc": "c1ad08683754beb2dea7702230346d526adb0fa3c8b7ab9d967d3b526b25cedb",
        "x86_64-unknown-linux-gnu": "7acd5ca9d0b282130126964acf61ef9cc85e86f818ed659edc2db4523ee3346f",
    },
    "v21.1.8": {
        "aarch64-unknown-linux-gnu": "0b2f6a9e4192c04644f51c067b449405e00b1e4e8d8ee9bd510657130fdb7290",
        "arm64-apple-darwin": "89cbbe09bb35fac6ec1781b74637e40a58eddc89475d6a6a1e49c0b15a6c5eb5",
        "x86_64-apple-darwin": "646569273468ead05343c8497f21dd9a2dcf75bff6e40ff6b71090e27ba6f866",
        "x86_64-pc-windows-msvc": "b25e8c506e1b1851d2b80518205a7a750e0363408919566e90b4ff7b8b367e6c",
        "x86_64-unknown-linux-gnu": "673f4dc1e95d09b1253ca32078ae058540d68b533bdcbcbf72b7242fbed82dc6",
    },
}

_version_tag = tag_class(attrs = {
    "sha256": attr.string_dict(
        doc = "Checksums for a release that this version of the rules does not know: " +
              "target triple to sha256, from the SHA256SUMS.txt of that release.",
    ),
    "version": attr.string(
        default = _DEFAULT_VERSION,
        doc = "Tag of a [flang-releases](https://github.com/miinso/flang-releases/releases) release. " +
              "With `v20.1.8` a WebAssembly program does not link, and `--macos_minimum_os` has no effect.",
    ),
})

def _flang_impl(module_ctx):
    """Implementation of flang extension."""
    version = _DEFAULT_VERSION
    sha256 = {}
    for mod in module_ctx.modules:
        if not mod.is_root:
            continue
        for tag in mod.tags.version:
            version = release_tag(tag.version)
            sha256 = tag.sha256

    if not sha256:
        if version not in _CHECKSUMS:
            fail("no checksums for flang {}. known: {}. any other release needs flang.version(version = ..., sha256 = ...), with the values of its SHA256SUMS.txt".format(
                version,
                ", ".join(_CHECKSUMS.keys()),
            ))
        sha256 = _CHECKSUMS[version]

    flang_register_toolchains(
        name = "flang",
        version = version,
        repo_owner = _DEFAULT_REPO_OWNER,
        repo_name = _DEFAULT_REPO_NAME,
        sha256 = sha256,
    )

    # keeps the extension out of the lock file of every user
    return module_ctx.extension_metadata(reproducible = True)

flang = module_extension(
    implementation = _flang_impl,
    tag_classes = {"version": _version_tag},
    doc = """Module extension for Flang toolchains.

    Invoked by rules_fortran. You just need:

        bazel_dep(name = "rules_fortran")

    Another version, in the root module:

        flang = use_extension("@rules_fortran//fortran:extensions.bzl", "flang")
        flang.version(version = "v20.1.8")
    """,
)
