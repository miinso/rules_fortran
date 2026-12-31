# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for the data attribute."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "fortran_binary", "fortran_library", "fortran_test")

# ----- then-steps, shared between scenarios -----

def _runfiles_hold_data_file(env, target):
    env.expect.that_target(target).runfiles().contains("{workspace}/test/unit/data/input.txt")

# ----- scenarios -----

# Scenario: a binary carries its data files
# Given a binary with a file in data
# When Bazel collects the binary's runfiles
# Then the runfiles hold the file
def _test_binary_runfiles_hold_data(name):
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["main.f90"],
        data = ["input.txt"],
    )
    analysis_test(name = name, impl = _runfiles_hold_data_file, target = name + "_bin")

# Scenario: a test carries its data files
# Given a test with a file in data
# When Bazel collects the test's runfiles
# Then the runfiles hold the file
def _test_test_runfiles_hold_data(name):
    util.helper_target(
        fortran_test,
        name = name + "_subject",
        srcs = ["main.f90"],
        data = ["input.txt"],
    )
    analysis_test(name = name, impl = _runfiles_hold_data_file, target = name + "_subject")

# Scenario: a library's data files reach the binary that links it
# Given a library with a file in data
# And a binary that depends on the library through a second library
# When Bazel collects the binary's runfiles
# Then the runfiles hold the file
def _test_library_data_reaches_binary_runfiles(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["lib.f90"],
        data = ["input.txt"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_middle",
        deps = [name + "_lib"],
    )
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["main.f90"],
        deps = [name + "_middle"],
    )
    analysis_test(name = name, impl = _runfiles_hold_data_file, target = name + "_bin")

# Scenario: a test reads its data file at run time
# Given a test with a file in data
# When the test opens the file by its workspace-relative path
# Then the test reads the expected value
def _test_reads_data_at_run_time(name):
    fortran_test(
        name = name,
        srcs = ["reads_data.f90"],
        data = ["input.txt"],
        # windows has no runfiles tree unless --enable_runfiles is set, so skip there
        target_compatible_with = select({
            "@platforms//os:windows": ["@platforms//:incompatible"],
            "//conditions:default": [],
        }),
    )

def data_test_suite(name):
    """Test suite for the data attribute.

    Args:
      name: name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _test_binary_runfiles_hold_data,
            _test_test_runfiles_hold_data,
            _test_library_data_reaches_binary_runfiles,
            _test_reads_data_at_run_time,
        ],
    )
