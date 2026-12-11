"""Reads the MSVC C runtime out of a cc toolchain's command line."""

# cl flag -> the name flang takes in -fms-runtime-lib=
_RUNTIMES = {
    "MD": "dll",
    "MDd": "dll_dbg",
    "MT": "static",
    "MTd": "static_dbg",
}

MSVC_RUNTIMES = sorted(_RUNTIMES.values())

def msvc_runtime(argv):
    """the c runtime a cl / clang-cl command line compiles against.

    /MD and /MDd are the dll runtime, /MT and /MTd the static one. the last one
    on the line wins, as it does for cl.

    Args:
      argv: a cc compile command line of an msvc-style compiler. On a gcc-style
        line -MD writes a dependency file, so do not pass one.

    Returns:
      "dll", "dll_dbg", "static" or "static_dbg", or None when the line names no runtime.
    """
    found = None
    for arg in argv:
        if arg[:1] in ("/", "-"):
            found = _RUNTIMES.get(arg[1:], found)
    return found
