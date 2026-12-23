# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Reads the MSVC toolset out of a cc toolchain's link environment."""

# the fortran runtime needs the c++ library of visual studio 2022 17.3
_OLDEST_TOOLSET = "14.33"

def msvc_toolset_env(cc_link_env):
    """the cc toolchain's msvc toolset, in the variable that flang reads first.

    on its own, flang takes the newest visual studio, and in it the toolset that a
    default file names. it finds none when that toolset is not installed, or when the
    newest product has no c++ (sql server management studio). c++ still links there.

    Args:
      cc_link_env: the environment of a c++ link.

    Returns:
      {"VCToolsInstallDir": <toolset>}, or {} when the environment names no toolset
      (mingw, no visual studio, another system) or one that is too old for the
      fortran runtime. flang then looks for one itself.
    """

    # LIB = <visual studio>\VC\Tools\MSVC\<version>\lib\x64;<more folders>, for msvc-cl
    # and clang-cl alike. the toolset is the part up to the version
    for folder in cc_link_env.get("LIB", "").split(";"):
        root, toolsets, rest = folder.partition("\\VC\\Tools\\MSVC\\")
        if toolsets:
            version = rest.partition("\\")[0]
            if version < _OLDEST_TOOLSET:
                return {}
            return {"VCToolsInstallDir": root + toolsets + version}
    return {}
