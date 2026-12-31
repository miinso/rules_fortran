# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Reading a flang-releases tag."""

def llvm_version(tag):
    """The LLVM version a release tag names.

    A second build of one LLVM version carries a `.bcr.<n>` suffix in its tag.
    The archives inside keep the plain LLVM version in their names.

    Args:
        tag: a flang-releases tag, like "v21.1.8" or "v21.1.8.bcr.1"

    Returns:
        the LLVM version, like "21.1.8"
    """
    version = tag[1:] if tag.startswith("v") else tag
    return version.partition(".bcr.")[0]
