# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for Fortran module file propagation."""

load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "FortranInfo", "fortran_library", "fortran_test")

# shared by the same-basename scenarios: two libraries whose one source is
# named util.f90, in different directories
_UTIL_A = "module_propagation_util_a"
_UTIL_B = "module_propagation_util_b"

def _fixtures():
    util.helper_target(
        fortran_library,
        name = _UTIL_A,
        srcs = ["same_basename_a/util.f90"],
    )
    util.helper_target(
        fortran_library,
        name = _UTIL_B,
        srcs = ["same_basename_b/util.f90"],
    )

def _module_owners(target):
    # a module dir is owned by the library that compiled it
    return [module.owner.name for module in target[FortranInfo].transitive_modules.to_list()]

# Scenario: a C dependency adds nothing to a library's module list
# Given a chain of three Fortran libraries
# And a C library that the last library of the chain also depends on
# When a rule reads the FortranInfo of the last library
# Then its transitive modules hold one entry from each Fortran library and no other entry
# And every entry is a directory
# And no entry is an object file or an archive
def _test_cc_dep_adds_no_modules(name):
    util.helper_target(
        cc_library,
        name = name + "_c_lib",
        srcs = ["dummy.c"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_base",
        srcs = ["module_a.f90"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_middle",
        srcs = ["module_b.f90"],
        deps = [name + "_base"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_top",
        srcs = ["module_c.f90"],
        deps = [
            name + "_middle",
            name + "_c_lib",
        ],
    )
    analysis_test(
        name = name,
        impl = _test_cc_dep_adds_no_modules_impl,
        targets = {
            "base": name + "_base",
            "middle": name + "_middle",
            "top": name + "_top",
        },
    )

def _test_cc_dep_adds_no_modules_impl(env, targets):
    env.expect.that_target(targets.top).has_provider(FortranInfo)
    env.expect.that_collection(
        _module_owners(targets.top),
        expr = "owners of FortranInfo transitive_modules",
    ).contains_exactly([
        targets.base.label.name,
        targets.middle.label.name,
        targets.top.label.name,
    ])

    modules = targets.top[FortranInfo].transitive_modules.to_list()
    env.expect.that_collection(
        [module for module in modules if not module.is_directory],
        expr = "entries of transitive_modules that are not a directory",
    ).contains_exactly([])
    env.expect.that_collection(
        [module.path for module in modules],
        expr = "paths of FortranInfo transitive_modules",
    ).not_contains_predicate(matching.any(
        matching.str_endswith(".o"),
        matching.str_endswith(".a"),
    ))

# Scenario: module directories travel down a dependency chain
# Given a base library
# And a middle library that depends on it
# When a rule reads the FortranInfo of a library that depends only on the middle library
# Then its transitive modules hold a module directory of each of the three libraries
def _test_modules_travel_down_chain(name):
    util.helper_target(
        fortran_library,
        name = name + "_base",
        srcs = ["module_a.f90"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_middle",
        srcs = ["module_b.f90"],
        deps = [name + "_base"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_top",
        srcs = ["module_c.f90"],
        deps = [name + "_middle"],
    )
    analysis_test(
        name = name,
        impl = _test_modules_travel_down_chain_impl,
        targets = {
            "base": name + "_base",
            "middle": name + "_middle",
            "top": name + "_top",
        },
    )

def _test_modules_travel_down_chain_impl(env, targets):
    env.expect.that_collection(
        _module_owners(targets.top),
        expr = "owners of FortranInfo transitive_modules",
    ).contains_at_least([
        targets.base.label.name,
        targets.middle.label.name,
        targets.top.label.name,
    ])

# Scenario: two dependencies with a source of the same basename keep one module directory each
# Given two libraries that each compile one source named util.f90
# When a library with one source of its own depends on both
# Then its FortranInfo holds three module directories, one per source
# And each of the three libraries owns one of them
def _test_same_basename_deps_keep_their_module_dirs(name):
    util.helper_target(
        fortran_library,
        name = name + "_user",
        srcs = ["module_a.f90"],
        deps = [
            _UTIL_A,
            _UTIL_B,
        ],
    )
    analysis_test(
        name = name,
        impl = _test_same_basename_deps_keep_their_module_dirs_impl,
        target = name + "_user",
    )

def _test_same_basename_deps_keep_their_module_dirs_impl(env, target):
    owners = env.expect.that_collection(
        _module_owners(target),
        expr = "owners of FortranInfo transitive_modules",
    )
    owners.has_size(3)
    owners.contains_exactly([_UTIL_A, _UTIL_B, target.label.name])

# Scenario: a program uses the modules of two libraries whose sources share a basename
# Given two libraries that each compile one source named util.f90
# When a test program uses the module of each library
# Then the program compiles and links
# And the program reads both module values and exits with status 0
def _test_same_basename_in_two_targets_runs(name):
    fortran_test(
        name = name,
        srcs = ["same_basename_main.f90"],
        deps = [
            _UTIL_A,
            _UTIL_B,
        ],
    )

# Scenario: a program uses the modules of one library whose two sources share a basename
# Given one library with two sources named util.f90 in different directories
# When a test program uses the module of each source
# Then the program compiles and links
# And the program reads both module values and exits with status 0
def _test_same_basename_in_one_target_runs(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = [
            "same_basename_a/util.f90",
            "same_basename_b/util.f90",
        ],
    )
    fortran_test(
        name = name,
        srcs = ["same_basename_main.f90"],
        deps = [name + "_lib"],
    )

def module_propagation_test_suite(name):
    """Test suite for Fortran module propagation."""
    _fixtures()
    test_suite(
        name = name,
        tests = [
            _test_cc_dep_adds_no_modules,
            _test_modules_travel_down_chain,
            _test_same_basename_deps_keep_their_module_dirs,
            _test_same_basename_in_two_targets_runs,
            _test_same_basename_in_one_target_runs,
        ],
    )
