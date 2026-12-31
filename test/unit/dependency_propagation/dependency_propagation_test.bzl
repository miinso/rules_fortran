# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for dependency propagation in fortran_library."""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "FortranInfo", "fortran_library")

def _archive_names(target):
    # basenames of the static archives the target hands to a linker (via CcInfo)
    return [
        library.static_library.basename
        for linker_input in target[CcInfo].linking_context.linker_inputs.to_list()
        for library in linker_input.libraries
        if library.static_library != None
    ]

def _archive_of(target):
    return "lib{}.a".format(target.label.name)

# Scenario: a library carries the archives of its whole dependency chain
# Given a base library
# And a middle library that depends on it
# When a top library depends only on the middle library
# Then the top library's CcInfo holds the archives of all three libraries
def _test_library_carries_transitive_archives(name):
    util.helper_target(
        fortran_library,
        name = name + "_base",
        srcs = ["lib_a.f90"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_middle",
        srcs = ["lib_b.f90"],
        deps = [name + "_base"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_top",
        srcs = ["lib_c.f90"],
        deps = [name + "_middle"],
    )
    analysis_test(
        name = name,
        impl = _test_library_carries_transitive_archives_impl,
        targets = {
            "base": name + "_base",
            "middle": name + "_middle",
            "top": name + "_top",
        },
    )

def _test_library_carries_transitive_archives_impl(env, targets):
    env.expect.that_collection(
        _archive_names(targets.top),
        expr = "archives in the top library's CcInfo",
    ).contains_at_least([
        _archive_of(targets.base),
        _archive_of(targets.middle),
        _archive_of(targets.top),
    ])

# Scenario: a library reached by two paths appears once
# Given a base library
# And a left library and a right library that each depend on it
# When a top library depends on the left library and the right library
# Then the top library's CcInfo holds each of the four archives exactly once
# And no archive name in the CcInfo repeats
def _test_diamond_archives_appear_once(name):
    #      top
    #     /   \
    #  left   right
    #     \   /
    #     base
    util.helper_target(
        fortran_library,
        name = name + "_base",
        srcs = ["diamond_base.f90"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_left",
        srcs = ["diamond_left.f90"],
        deps = [name + "_base"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_right",
        srcs = ["diamond_right.f90"],
        deps = [name + "_base"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_top",
        srcs = ["diamond_top.f90"],
        deps = [
            name + "_left",
            name + "_right",
        ],
    )
    analysis_test(
        name = name,
        impl = _test_diamond_archives_appear_once_impl,
        targets = {
            "base": name + "_base",
            "left": name + "_left",
            "right": name + "_right",
            "top": name + "_top",
        },
    )

def _test_diamond_archives_appear_once_impl(env, targets):
    # the order of left and right is not part of the claim
    diamond = [
        _archive_of(targets.base),
        _archive_of(targets.left),
        _archive_of(targets.right),
        _archive_of(targets.top),
    ]
    names = _archive_names(targets.top)
    env.expect.that_collection(
        names,
        expr = "archives in the top library's CcInfo",
    ).transform(
        "archives of the diamond",
        filter = lambda archive: archive in diamond,
    ).contains_exactly(diamond)

    # the fortran runtime archives count here too
    unique = {archive: True for archive in names}
    env.expect.that_int(len(names), expr = "number of archives").equals(len(unique))

# Scenario: a library without sources passes on what its dependencies offer
# Given a base library
# And a second library that depends on it
# When a library with no sources depends on both
# Then the library with no sources provides FortranInfo and CcInfo
# And its CcInfo holds the archives of both dependencies
# And its FortranInfo holds the module directories of both dependencies
def _test_library_without_sources_passes_on_deps(name):
    util.helper_target(
        fortran_library,
        name = name + "_base",
        srcs = ["lib_a.f90"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_second",
        srcs = ["lib_b.f90"],
        deps = [name + "_base"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_group",
        deps = [
            name + "_base",
            name + "_second",
        ],
    )
    analysis_test(
        name = name,
        impl = _test_library_without_sources_passes_on_deps_impl,
        targets = {
            "base": name + "_base",
            "group": name + "_group",
            "second": name + "_second",
        },
    )

def _test_library_without_sources_passes_on_deps_impl(env, targets):
    group = env.expect.that_target(targets.group)
    group.has_provider(FortranInfo)
    group.has_provider(CcInfo)

    env.expect.that_collection(
        _archive_names(targets.group),
        expr = "archives in the grouping library's CcInfo",
    ).contains_at_least([
        _archive_of(targets.base),
        _archive_of(targets.second),
    ])

    # a module dir is owned by the library that compiled it
    modules = targets.group[FortranInfo].transitive_modules.to_list()
    env.expect.that_collection(
        [module.owner.name for module in modules],
        expr = "owners of the module directories in FortranInfo",
    ).contains_exactly([
        targets.base.label.name,
        targets.second.label.name,
    ])

def dependency_propagation_test_suite(name):
    """Test suite for dependency propagation."""
    test_suite(
        name = name,
        tests = [
            _test_library_carries_transitive_archives,
            _test_diamond_archives_appear_once,
            _test_library_without_sources_passes_on_deps,
        ],
    )
