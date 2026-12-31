# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for the directory that the compiler takes for the current one."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "TestingAspectInfo", "util")
load("//fortran:defs.bzl", "fortran_library")

def _names_no_build_path(env, target):
    for mnemonic in ["FortranPreprocess", "FortranCompile"]:
        actions = [a for a in target[TestingAspectInfo].actions if a.mnemonic == mnemonic]
        env.expect.that_int(len(actions), expr = "number of {} actions".format(mnemonic)).equals(2)
        for action in actions:
            env.expect.that_action(action).env().contains_at_least({"PWD": "/proc/self/cwd"})

# Scenario: neither the preprocessor nor the compiler sees where the build runs
# Given a library with two sources that need the preprocessor
# When Bazel analyzes the library
# Then each run of the preprocessor and of the compiler takes /proc/self/cwd for its directory
def _test_preprocess_and_compile_name_no_build_path(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = [
            "one.F90",
            "two.F90",
        ],
    )
    analysis_test(
        name = name,
        impl = _names_no_build_path,
        target = name + "_lib",
    )

def object_paths_test_suite(name):
    """Test suite for the directory that the compiler takes for the current one.

    Args:
      name: name of the test suite.
    """
    test_suite(
        name = name,
        tests = [_test_preprocess_and_compile_name_no_build_path],
    )
