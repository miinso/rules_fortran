# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for fortran_binary rule."""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "fortran_binary", "fortran_library")

# ----- then-steps, shared between scenarios -----

def _binary_provides_no_ccinfo(env, target):
    # a binary is a final artifact: nothing links it
    env.expect.that_bool(CcInfo in target, expr = "CcInfo in the binary").equals(False)

# ----- scenarios -----

# Scenario: a binary does not offer itself for linking
# Given a binary with one source and no dependencies
# When a rule reads the binary's providers
# Then the binary provides no CcInfo
def _test_binary_provides_no_ccinfo(name):
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["simple_main.f90"],
    )
    analysis_test(name = name, impl = _binary_provides_no_ccinfo, target = name + "_bin")

# Scenario: a binary does not pass on the CcInfo of its dependencies
# Given a library with one source
# And a binary that depends on that library
# When a rule reads the binary's providers
# Then the binary provides no CcInfo
def _test_binary_with_deps_provides_no_ccinfo(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["simple_lib.f90"],
    )
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["simple_main.f90"],
        deps = [name + "_lib"],
    )
    analysis_test(name = name, impl = _binary_provides_no_ccinfo, target = name + "_bin")

def fortran_binary_test_suite(name):
    """Test suite for fortran_binary rule."""
    test_suite(
        name = name,
        tests = [
            _test_binary_provides_no_ccinfo,
            _test_binary_with_deps_provides_no_ccinfo,
        ],
    )
