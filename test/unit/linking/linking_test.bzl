# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for linking behavior."""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "fortran_binary", "fortran_library")

# a flag no toolchain adds by itself (linux/macos toolchains already pass
# -lpthread, which made presence checks vacuous there)
_LINKOPT = "-lrules_fortran_test_marker"

# shared by most scenarios: a library with a source and the linkopt
_LIB_WITH_LINKOPT = "linking_lib_with_linkopt"

def _fixtures():
    util.helper_target(
        fortran_library,
        name = _LIB_WITH_LINKOPT,
        srcs = ["lib.f90"],
        linkopts = [_LINKOPT],
    )

# ----- then-steps, shared between scenarios -----

def _link_line_has_linkopt(env, target):
    env.expect.that_target(target).action_named("FortranLink").argv().contains(_LINKOPT)

def _link_line_has_linkopt_once(env, target):
    env.expect.that_target(target).action_named("FortranLink").argv().transform(
        "args equal to the linkopt",
        filter = lambda arg: arg == _LINKOPT,
    ).contains_exactly([_LINKOPT])

def _ccinfo_has_linkopt(env, target):
    flags = []
    for linker_input in target[CcInfo].linking_context.linker_inputs.to_list():
        flags.extend(linker_input.user_link_flags)
    env.expect.that_collection(flags, expr = "CcInfo user_link_flags").contains(_LINKOPT)

# ----- scenarios -----

# Scenario: a library's linkopt reaches the binary that depends on it
# Given a library with a linkopt
# When a binary depends on that library
# Then the linkopt is on the binary's link line
def _test_linkopt_reaches_binary(name):
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["main.f90"],
        deps = [_LIB_WITH_LINKOPT],
    )
    analysis_test(name = name, impl = _link_line_has_linkopt, target = name + "_bin")

# Scenario: a linkopt travels through an intermediate library
# Given a library with a linkopt
# And a second library that depends on it
# When a binary depends only on the second library
# Then the linkopt is on the binary's link line
def _test_linkopt_travels_through_library(name):
    util.helper_target(
        fortran_library,
        name = name + "_middle",
        srcs = ["base.f90"],
        deps = [_LIB_WITH_LINKOPT],
    )
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["main.f90"],
        deps = [name + "_middle"],
    )
    analysis_test(name = name, impl = _link_line_has_linkopt, target = name + "_bin")

# Scenario: a linkopt travels through a library without sources
# Given a library with a linkopt
# And a library with no sources that only groups it
# When a binary depends on the grouping library
# Then the linkopt is on the binary's link line
def _test_linkopt_travels_through_aggregator(name):
    util.helper_target(
        fortran_library,
        name = name + "_group",
        deps = [_LIB_WITH_LINKOPT],
    )
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["main.f90"],
        deps = [name + "_group"],
    )
    analysis_test(name = name, impl = _link_line_has_linkopt, target = name + "_bin")

# Scenario: a library with a linkopt and no sources still passes it on
# Given a library with a linkopt and no sources
# When a binary depends on that library
# Then the linkopt is on the binary's link line
def _test_linkopt_of_library_without_sources_reaches_binary(name):
    util.helper_target(
        fortran_library,
        name = name + "_flags",
        linkopts = [_LINKOPT],
    )
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["main.f90"],
        deps = [name + "_flags"],
    )
    analysis_test(name = name, impl = _link_line_has_linkopt, target = name + "_bin")

# Scenario: a linkopt from one dependency appears once
# Given a library with a linkopt
# When a binary depends on that library
# Then the link line holds the linkopt exactly once
def _test_linkopt_appears_once(name):
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["main.f90"],
        deps = [_LIB_WITH_LINKOPT],
    )
    analysis_test(name = name, impl = _link_line_has_linkopt_once, target = name + "_bin")

# Scenario: a linkopt reached by three paths appears once
# Given a library with a linkopt
# And two more libraries that each depend on it
# When a binary depends on all three
# Then the link line holds the linkopt exactly once
def _test_linkopt_reached_by_three_paths_appears_once(name):
    util.helper_target(
        fortran_library,
        name = name + "_middle",
        srcs = ["base.f90"],
        deps = [_LIB_WITH_LINKOPT],
    )
    util.helper_target(
        fortran_library,
        name = name + "_group",
        deps = [_LIB_WITH_LINKOPT],
    )
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["main.f90"],
        deps = [
            name + "_middle",
            name + "_group",
            _LIB_WITH_LINKOPT,
        ],
    )
    analysis_test(name = name, impl = _link_line_has_linkopt_once, target = name + "_bin")

# Scenario: cc rules see a library's linkopt
# Given a library with a linkopt
# When a rule reads the library's CcInfo
# Then the linkopt is among its user link flags
def _test_linkopt_is_in_ccinfo(name):
    analysis_test(name = name, impl = _ccinfo_has_linkopt, target = _LIB_WITH_LINKOPT)

# Scenario: cc rules see the linkopt of a library without sources
# Given a library with a linkopt and no sources
# When a rule reads the library's CcInfo
# Then the linkopt is among its user link flags
def _test_linkopt_of_library_without_sources_is_in_ccinfo(name):
    util.helper_target(
        fortran_library,
        name = name + "_flags",
        linkopts = [_LINKOPT],
    )
    analysis_test(name = name, impl = _ccinfo_has_linkopt, target = name + "_flags")

# Scenario: a binary links the archives of its whole dependency chain
# Given a base library
# And a middle library that depends on it
# When a binary depends only on the middle library
# Then the link action takes both archives as inputs
def _test_binary_links_transitive_archives(name):
    util.helper_target(
        fortran_library,
        name = name + "_base",
        srcs = ["base.f90"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_middle",
        srcs = ["middle.f90"],
        deps = [name + "_base"],
    )
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["main.f90"],
        deps = [name + "_middle"],
    )
    analysis_test(name = name, impl = _test_binary_links_transitive_archives_impl, target = name + "_bin")

def _test_binary_links_transitive_archives_impl(env, target):
    inputs = env.expect.that_target(target).action_named("FortranLink").inputs()
    inputs.contains_predicate(matching.file_basename_contains(target.label.name[:-len("_bin")] + "_base"))
    inputs.contains_predicate(matching.file_basename_contains(target.label.name[:-len("_bin")] + "_middle"))

def linking_test_suite(name):
    """Test suite for linking behavior."""
    _fixtures()
    test_suite(
        name = name,
        tests = [
            _test_linkopt_reaches_binary,
            _test_linkopt_travels_through_library,
            _test_linkopt_travels_through_aggregator,
            _test_linkopt_of_library_without_sources_reaches_binary,
            _test_linkopt_appears_once,
            _test_linkopt_reached_by_three_paths_appears_once,
            _test_linkopt_is_in_ccinfo,
            _test_linkopt_of_library_without_sources_is_in_ccinfo,
            _test_binary_links_transitive_archives,
        ],
    )
