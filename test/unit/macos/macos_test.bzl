# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for the macOS SDK and minimum OS flags."""

load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@rules_shell//shell:sh_test.bzl", "sh_test")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:unit_test.bzl", "unit_test")
load("@rules_testing//lib:util.bzl", "TestingAspectInfo", "util")
load("//fortran:defs.bzl", "fortran_binary", "fortran_library")
load("//fortran:toolchain.bzl", "fortran_toolchain")
load("//fortran/private:macos.bzl", "macos_min_os_flags")

_PACKAGE = "//test/unit/macos"

_MACOS_ONLY = ["@platforms//os:macos"]

# the minimum os the cc toolchain gets, and the one a target asks for itself
_CC_MIN_OS_FLAG = "-mmacosx-version-min=11.0"
_USER_MIN_OS_FLAG = "-mmacosx-version-min=12.0"

_WITH_MIN_OS = {"//command_line_option:macos_minimum_os": "11.0"}

# shared by the scenarios: a binary with one source and default flags
_HELLO = "hello"

def _fixtures():
    util.helper_target(
        fortran_binary,
        name = _HELLO,
        srcs = ["hello.f90"],
    )

# ----- then-steps -----

def _expect_sdk_and_min_os(env, action):
    line = env.expect.that_action(action).argv()
    line.contains(_CC_MIN_OS_FLAG)
    line.contains("-isysroot")
    argv = action.argv
    if "-isysroot" in argv:
        sdk = argv.index("-isysroot") + 1
        env.expect.that_collection(
            argv[sdk:sdk + 1],
            expr = "sdk path after -isysroot",
        ).contains_predicate(matching.str_startswith("/"))

    # a hard-coded -syslibroot would pin the link to one sdk
    line.not_contains_predicate(matching.contains("syslibroot"))

def _module_pass_and_compiles_target_sdk_and_min_os(env, target):
    for mnemonic in ["FortranModules", "FortranCompile"]:
        actions = [a for a in target[TestingAspectInfo].actions if a.mnemonic == mnemonic]
        env.expect.that_int(
            len(actions),
            expr = "number of {} actions".format(mnemonic),
        ).is_greater_than(0)
        for action in actions:
            _expect_sdk_and_min_os(env, action)

def _link_targets_sdk_and_min_os(env, target):
    _expect_sdk_and_min_os(env, env.expect.that_target(target).action_named("FortranLink").actual)

def _user_min_os_comes_after_cc_min_os(env, target):
    # flang takes the last one, so the user's flag wins
    for mnemonic in ["FortranCompile", "FortranLink"]:
        env.expect.that_target(target).action_named(mnemonic).argv().contains_at_least([
            _CC_MIN_OS_FLAG,
            _USER_MIN_OS_FLAG,
        ]).in_order()

def _no_min_os_flag(env, target):
    for mnemonic in ["FortranCompile", "FortranLink"]:
        env.expect.that_target(target).action_named(mnemonic).argv().not_contains_predicate(
            matching.contains("version-min"),
        )

def _expect_min_os_flags(env, cases):
    for argv, expected in cases:
        env.expect.that_collection(
            macos_min_os_flags(argv),
            expr = "macos_min_os_flags({})".format(argv),
        ).contains_exactly(expected)

def _version_flag_gives_min_os(env):
    # rules_cc local toolchain
    _expect_min_os_flags(env, [
        (["clang", "-mmacosx-version-min=26.5", "-c"], ["-mmacosx-version-min=26.5"]),
        (["-mmacos-version-min=13.0"], ["-mmacosx-version-min=13.0"]),
    ])

def _target_triple_gives_min_os(env):
    # apple_support puts it in the triple
    _expect_min_os_flags(env, [
        (["-target", "arm64-apple-macosx15.0", "-c"], ["-mmacosx-version-min=15.0"]),
        (["--target=x86_64-apple-macos11.0"], ["-mmacosx-version-min=11.0"]),
        (["-target", "arm64-apple-macosx15.0.1"], ["-mmacosx-version-min=15.0.1"]),
    ])

def _last_min_os_wins(env):
    _expect_min_os_flags(env, [
        (["-mmacosx-version-min=26.5", "-target", "arm64-apple-macosx12.0"], ["-mmacosx-version-min=12.0"]),
        (["-target", "arm64-apple-macosx12.0", "-mmacosx-version-min=13.0"], ["-mmacosx-version-min=13.0"]),
    ])

def _no_version_gives_no_flag(env):
    _expect_min_os_flags(env, [
        (["-target", "arm64-apple-darwin"], []),
        (["-target", "arm64-apple-macosx"], []),
        (["--target=wasm32-unknown-emscripten", "-O2"], []),
        (["-target"], []),
        ([], []),
    ])

# ----- scenarios -----

# Scenario: a library's compiles target the sdk and the minimum os
# Given a library with two sources
# And --macos_minimum_os=11.0 on the command line
# When Bazel analyzes the library for macos
# Then the module pass and each compile carry the 11.0 minimum os flag
# And each carries -isysroot with an absolute sdk path
# And none carries a -syslibroot flag
def _test_library_compiles_target_sdk_and_min_os(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["user.f90", "kinds.f90"],
    )
    analysis_test(
        name = name,
        impl = _module_pass_and_compiles_target_sdk_and_min_os,
        target = name + "_lib",
        config_settings = _WITH_MIN_OS,
        attr_values = {"target_compatible_with": _MACOS_ONLY},
    )

# Scenario: a binary's link targets the sdk and the minimum os
# Given a binary
# And --macos_minimum_os=11.0 on the command line
# When Bazel analyzes the binary for macos
# Then the link line carries the 11.0 minimum os flag
# And the link line carries -isysroot with an absolute sdk path
# And the link line carries no -syslibroot flag
def _test_link_targets_sdk_and_min_os(name):
    analysis_test(
        name = name,
        impl = _link_targets_sdk_and_min_os,
        target = _HELLO,
        config_settings = _WITH_MIN_OS,
        attr_values = {"target_compatible_with": _MACOS_ONLY},
    )

# Scenario: fortran and c code record the same build version
# Given a fortran binary and a cc_library that Bazel builds with default flags
# When the test reads the minimum os and the sdk that each one records
# Then the fortran binary's values equal the cc object's values
def _test_fortran_and_c_record_same_build_version(name):
    # equal values mean ld gives no version warnings when it links the two
    util.helper_target(
        cc_library,
        name = name + "_c_side",
        srcs = ["c_side.c"],
    )
    sh_test(
        name = name,
        srcs = ["build_version_test.sh"],
        args = ["$(rootpath :{})".format(_HELLO), "$(rootpaths :{}_c_side)".format(name)],
        data = [_HELLO, name + "_c_side"],
        target_compatible_with = _MACOS_ONLY,
    )

# Scenario: a version flag on the cc command line gives the minimum os
# Given a cc command line with -mmacosx-version-min or -mmacos-version-min
# When macos_min_os_flags reads the command line
# Then it returns -mmacosx-version-min with the same version
def _test_version_flag_gives_min_os(name):
    unit_test(name = name, impl = _version_flag_gives_min_os)

# Scenario: a target triple on the cc command line gives the minimum os
# Given a cc command line whose target triple ends in a macos version
# When macos_min_os_flags reads the command line
# Then it returns -mmacosx-version-min with the triple's version
def _test_target_triple_gives_min_os(name):
    unit_test(name = name, impl = _target_triple_gives_min_os)

# Scenario: the last minimum os on the cc command line wins
# Given a cc command line with a version flag and a target triple of different versions
# When macos_min_os_flags reads the command line
# Then it returns the version that comes last
def _test_last_min_os_wins(name):
    unit_test(name = name, impl = _last_min_os_wins)

# Scenario: a cc command line without a macos version gives no flag
# Given a cc command line with no version flag and no macos version in its triple
# When macos_min_os_flags reads the command line
# Then it returns no flag
def _test_no_version_gives_no_flag(name):
    unit_test(name = name, impl = _no_version_gives_no_flag)

# Scenario: the user's minimum os overrides the toolchain's
# Given a binary with -mmacosx-version-min=12.0 in copts and linkopts
# And --macos_minimum_os=11.0 on the command line
# When Bazel analyzes the binary for macos
# Then the compile line carries the 11.0 flag before the 12.0 flag
# And the link line carries the 11.0 flag before the 12.0 flag
def _test_user_min_os_overrides_cc_min_os(name):
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["hello.f90"],
        copts = [_USER_MIN_OS_FLAG],
        linkopts = [_USER_MIN_OS_FLAG],
    )
    analysis_test(
        name = name,
        impl = _user_min_os_comes_after_cc_min_os,
        target = name + "_bin",
        config_settings = _WITH_MIN_OS,
        attr_values = {"target_compatible_with": _MACOS_ONLY},
    )

# Scenario: a toolchain opts out of the cc minimum os
# Given a toolchain with macos_minimum_os_from_cc = False
# And --macos_minimum_os=11.0 on the command line
# When Bazel analyzes a binary for macos under that toolchain
# Then the compile line carries no minimum os flag
# And the link line carries no minimum os flag
def _test_toolchain_opts_out_of_cc_min_os(name):
    # for compilers that do not take -mmacosx-version-min
    util.helper_target(
        fortran_toolchain,
        name = name + "_toolchain_impl",
        archiver = "fake_tool.sh",
        compiler = "fake_tool.sh",
        linker = "fake_tool.sh",
        macos_minimum_os_from_cc = False,
    )
    util.helper_target(
        native.toolchain,
        name = name + "_toolchain",
        toolchain = name + "_toolchain_impl",
        toolchain_type = "//fortran:toolchain_type",
    )
    analysis_test(
        name = name,
        impl = _no_min_os_flag,
        target = _HELLO,
        config_settings = {
            "//command_line_option:extra_toolchains": ["{}:{}_toolchain".format(_PACKAGE, name)],
            "//command_line_option:macos_minimum_os": "11.0",
        },
        attr_values = {"target_compatible_with": _MACOS_ONLY},
    )

def macos_test_suite(name):
    """Test suite for the macOS SDK and minimum OS flags.

    Args:
      name: name of the test suite.
    """
    _fixtures()
    test_suite(
        name = name,
        tests = [
            _test_library_compiles_target_sdk_and_min_os,
            _test_link_targets_sdk_and_min_os,
            _test_fortran_and_c_record_same_build_version,
            _test_version_flag_gives_min_os,
            _test_target_triple_gives_min_os,
            _test_last_min_os_wins,
            _test_no_version_gives_no_flag,
            _test_user_min_os_overrides_cc_min_os,
            _test_toolchain_opts_out_of_cc_min_os,
        ],
    )
