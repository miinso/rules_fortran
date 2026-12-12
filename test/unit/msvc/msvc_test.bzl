"""Unit tests for the MSVC C runtime that Fortran follows on Windows."""

load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "fortran_binary", "fortran_library")

_WINDOWS_ONLY = ["@platforms//os:windows"]

# each scenario names its own c runtime, whatever the test run's command line says
_DLL_CRT = {
    "//command_line_option:compilation_mode": "fastbuild",
    "//command_line_option:features": [],
}
_STATIC_CRT = {
    "//command_line_option:compilation_mode": "fastbuild",
    "//command_line_option:features": ["static_link_msvcrt"],
}
_DLL_DEBUG_CRT = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:features": [],
}
_STATIC_DEBUG_CRT = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:features": ["static_link_msvcrt"],
}

# shared by the scenarios: a binary with one source, and c++ that links fortran
_HELLO = "hello"
_CPP = "cpp_links_fortran"

def _fixtures():
    util.helper_target(
        fortran_binary,
        name = _HELLO,
        srcs = ["hello.f90"],
    )
    util.helper_target(
        fortran_library,
        name = "greet",
        srcs = ["greet.f90"],
    )
    util.helper_target(
        cc_binary,
        name = _CPP,
        srcs = ["main.cc"],
        deps = ["greet"],
    )

# ----- then-steps -----

def _is_fortran_runtime(arg):
    name = arg.replace("\\", "/").rsplit("/", 1)[-1].lower()
    return name.endswith(".lib") and ("runtime." in name or "decimal." in name)

def _expect_runtime(env, target, flag, library, mnemonics = ["FortranCompile", "FortranLink"]):
    if flag:
        for mnemonic in mnemonics:
            env.expect.that_target(target).action_named(mnemonic).argv().contains("-fms-runtime-lib=" + flag)

    # every fortran runtime on the link line is the expected build: another one
    # would bring a second c runtime. llvm 20 splits it in two (runtime and decimal)
    runtimes = env.expect.that_target(target).action_named(mnemonics[-1]).argv().transform(
        desc = "fortran runtime libraries",
        filter = _is_fortran_runtime,
    )
    runtimes.contains_predicate(matching.str_endswith(library))
    runtimes.not_contains_predicate(matching.custom(
        "a fortran runtime other than *" + library,
        lambda arg: not arg.endswith(library),
    ))

def _follows_dll_runtime(env, target):
    _expect_runtime(env, target, "dll", ".dynamic.lib")

def _follows_static_runtime(env, target):
    _expect_runtime(env, target, "static", ".static.lib")

def _follows_dll_debug_runtime(env, target):
    _expect_runtime(env, target, "dll_dbg", ".dynamic_dbg.lib")

def _follows_static_debug_runtime(env, target):
    _expect_runtime(env, target, "static_dbg", ".static_dbg.lib")

def _cpp_link_takes_dll_runtime(env, target):
    _expect_runtime(env, target, None, ".dynamic.lib", mnemonics = ["CppLink"])

def _cpp_link_takes_static_runtime(env, target):
    _expect_runtime(env, target, None, ".static.lib", mnemonics = ["CppLink"])

# ----- scenarios -----

# Scenario: fortran follows the dll c runtime
# Given a fortran binary
# And a command line with the default features and compilation mode
# When Bazel analyzes the binary for windows
# Then the compile and the link carry -fms-runtime-lib=dll
# And the link takes the fortran runtime built for the dll c runtime, and no other
def _test_fortran_follows_dll_runtime(name):
    analysis_test(
        name = name,
        impl = _follows_dll_runtime,
        target = _HELLO,
        config_settings = _DLL_CRT,
        attr_values = {"target_compatible_with": _WINDOWS_ONLY},
    )

# Scenario: fortran follows the static c runtime
# Given a fortran binary
# And --features=static_link_msvcrt on the command line
# When Bazel analyzes the binary for windows
# Then the compile and the link carry -fms-runtime-lib=static
# And the link takes the fortran runtime built for the static c runtime, and no other
def _test_fortran_follows_static_runtime(name):
    analysis_test(
        name = name,
        impl = _follows_static_runtime,
        target = _HELLO,
        config_settings = _STATIC_CRT,
        attr_values = {"target_compatible_with": _WINDOWS_ONLY},
    )

# Scenario: fortran follows the debug dll c runtime
# Given a fortran binary
# And -c dbg on the command line
# When Bazel analyzes the binary for windows
# Then the compile and the link carry -fms-runtime-lib=dll_dbg
# And the link takes the fortran runtime built for the debug dll c runtime, and no other
def _test_fortran_follows_debug_runtime(name):
    analysis_test(
        name = name,
        impl = _follows_dll_debug_runtime,
        target = _HELLO,
        config_settings = _DLL_DEBUG_CRT,
        attr_values = {"target_compatible_with": _WINDOWS_ONLY},
    )

# Scenario: fortran follows the debug static c runtime
# Given a fortran binary
# And -c dbg and --features=static_link_msvcrt on the command line
# When Bazel analyzes the binary for windows
# Then the compile and the link carry -fms-runtime-lib=static_dbg
# And the link takes the fortran runtime built for the debug static c runtime, and no other
def _test_fortran_follows_static_debug_runtime(name):
    analysis_test(
        name = name,
        impl = _follows_static_debug_runtime,
        target = _HELLO,
        config_settings = _STATIC_DEBUG_CRT,
        attr_values = {"target_compatible_with": _WINDOWS_ONLY},
    )

# Scenario: a c++ link takes the fortran runtime of its c runtime
# Given a cc_binary that depends on a fortran library
# And a command line with the default features and compilation mode
# When Bazel analyzes the cc_binary for windows
# Then its link takes the fortran runtime built for the dll c runtime, and no other
def _test_cpp_link_takes_dll_runtime(name):
    analysis_test(
        name = name,
        impl = _cpp_link_takes_dll_runtime,
        target = _CPP,
        config_settings = _DLL_CRT,
        attr_values = {"target_compatible_with": _WINDOWS_ONLY},
    )

# Scenario: a static c++ link takes the static fortran runtime
# Given a cc_binary that depends on a fortran library
# And --features=static_link_msvcrt on the command line
# When Bazel analyzes the cc_binary for windows
# Then its link takes the fortran runtime built for the static c runtime, and no other
def _test_cpp_link_takes_static_runtime(name):
    analysis_test(
        name = name,
        impl = _cpp_link_takes_static_runtime,
        target = _CPP,
        config_settings = _STATIC_CRT,
        attr_values = {"target_compatible_with": _WINDOWS_ONLY},
    )

def msvc_test_suite(name):
    """Test suite for the MSVC C runtime that Fortran follows.

    Args:
      name: name of the test suite.
    """
    _fixtures()
    test_suite(
        name = name,
        tests = [
            _test_fortran_follows_dll_runtime,
            _test_fortran_follows_static_runtime,
            _test_fortran_follows_debug_runtime,
            _test_fortran_follows_static_debug_runtime,
            _test_cpp_link_takes_dll_runtime,
            _test_cpp_link_takes_static_runtime,
        ],
    )
