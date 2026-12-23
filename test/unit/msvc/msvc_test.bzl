# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for the MSVC C runtime and toolset that Fortran follows on Windows."""

load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:unit_test.bzl", "unit_test")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "fortran_binary", "fortran_library")
load("//fortran/private:msvc.bzl", "msvc_toolset_env")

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

def _fortran_link_names_toolset_of_cpp_link(env, targets):
    fortran_link = env.expect.that_target(targets.fortran).action_named("FortranLink")
    fortran_link.env().keys().contains("VCToolsInstallDir")

    # a c++ link runs <toolset>\bin\HostX64\x64\link.exe
    toolset = fortran_link.actual.env.get("VCToolsInstallDir", "no toolset")
    cpp_link = env.expect.that_target(targets.cpp).action_named("CppLink")
    env.expect.that_str(cpp_link.actual.argv[0].replace("/", "\\")).contains(toolset + "\\bin\\")

def _expect_toolset(env, cc_link_env, expected):
    env.expect.that_dict(msvc_toolset_env(cc_link_env)).contains_exactly(expected)

def _link_env_of_cc_gives_toolset(env):
    toolset = "C:\\Program Files\\Microsoft Visual Studio\\2022\\Community\\VC\\Tools\\MSVC\\14.44.35207"
    sdk = "C:\\Program Files (x86)\\Windows Kits\\10\\lib\\10.0.26100.0\\ucrt\\x64"
    for folders in [
        [toolset + "\\ATLMFC\\lib\\x64", toolset + "\\lib\\x64", sdk],
        [sdk, toolset + "\\lib\\x64"],
    ]:
        _expect_toolset(env, {"LIB": ";".join(folders), "PATH": "C:\\bin"}, {"VCToolsInstallDir": toolset})

def _old_toolset_gives_nothing(env):
    msvc = "C:\\VS\\VC\\Tools\\MSVC\\"
    _expect_toolset(env, {"LIB": msvc + "14.29.30133\\lib\\x64"}, {})
    _expect_toolset(env, {"LIB": msvc + "14.33.31629\\lib\\x64"}, {"VCToolsInstallDir": msvc + "14.33.31629"})

def _link_env_without_toolset_gives_nothing(env):
    # rules_cc without visual studio, mingw, and a link on another system
    for cc_link_env in [{"LIB": "msvc_not_found"}, {"PATH": "C:\\mingw64\\bin"}, {}]:
        _expect_toolset(env, cc_link_env, {})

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

# Scenario: a fortran link takes the toolset of the c++ link
# Given a fortran binary and a cc_binary
# When Bazel analyzes both for windows
# Then the environment of the fortran link names a toolset, so flang does not search for one
# And the c++ link runs the linker of the same toolset
def _test_fortran_link_takes_toolset_of_cpp(name):
    analysis_test(
        name = name,
        impl = _fortran_link_names_toolset_of_cpp_link,
        targets = {
            "cpp": _CPP,
            "fortran": _HELLO,
        },
        attr_values = {"target_compatible_with": _WINDOWS_ONLY},
    )

# Scenario: the link environment of the cc toolchain gives the toolset
# Given the environment of a c++ link, with folders of one toolset in LIB
# When msvc_toolset_env reads the environment
# Then it returns that toolset in VCToolsInstallDir, and no other variable
def _test_link_env_of_cc_gives_toolset(name):
    unit_test(name = name, impl = _link_env_of_cc_gives_toolset)

# Scenario: a toolset too old for the fortran runtime gives no variable
# Given the environment of a c++ link with the toolset of visual studio 2019
# When msvc_toolset_env reads the environment
# Then it returns nothing, so flang looks for a newer toolset itself
# And the oldest toolset that the runtime links with still gives the variable
def _test_old_toolset_gives_nothing(name):
    unit_test(name = name, impl = _old_toolset_gives_nothing)

# Scenario: a cc toolchain without a toolset gives no variable
# Given the environment of a c++ link that names no toolset
# When msvc_toolset_env reads the environment
# Then it returns nothing, so flang looks for a toolset itself
def _test_link_env_without_toolset_gives_nothing(name):
    unit_test(name = name, impl = _link_env_without_toolset_gives_nothing)

def msvc_test_suite(name):
    """Test suite for the MSVC C runtime and toolset that Fortran follows.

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
            _test_fortran_link_takes_toolset_of_cpp,
            _test_link_env_of_cc_gives_toolset,
            _test_old_toolset_gives_nothing,
            _test_link_env_without_toolset_gives_nothing,
        ],
    )
