# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for edge cases."""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "FortranInfo", "fortran_binary", "fortran_library")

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

# Scenario: a library with no sources and no dependencies keeps its providers
# Given a library with no sources and no dependencies
# When a rule reads the library's providers
# Then the library provides FortranInfo and CcInfo
# And the FortranInfo holds no module directory
# And the CcInfo holds no linker input
def _test_empty_library_keeps_providers(name):
    util.helper_target(
        fortran_library,
        name = name + "_empty",
    )
    analysis_test(
        name = name,
        impl = _test_empty_library_keeps_providers_impl,
        target = name + "_empty",
    )

def _test_empty_library_keeps_providers_impl(env, target):
    subject = env.expect.that_target(target)
    subject.has_provider(FortranInfo)
    subject.has_provider(CcInfo)

    env.expect.that_collection(
        target[FortranInfo].transitive_modules.to_list(),
        expr = "FortranInfo transitive_modules",
    ).contains_exactly([])
    env.expect.that_collection(
        target[CcInfo].linking_context.linker_inputs.to_list(),
        expr = "CcInfo linker_inputs",
    ).contains_exactly([])

# Scenario: a library with only dependencies passes on their archives
# Given a library with one source
# When a library with no sources depends on it
# Then the CcInfo of the library with no sources holds the dependency's archive
def _test_library_with_only_deps_passes_on_archive(name):
    util.helper_target(
        fortran_library,
        name = name + "_dep",
        srcs = ["dep_a.f90"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_group",
        deps = [name + "_dep"],
    )
    analysis_test(
        name = name,
        impl = _test_library_with_only_deps_passes_on_archive_impl,
        targets = {
            "dep": name + "_dep",
            "group": name + "_group",
        },
    )

def _test_library_with_only_deps_passes_on_archive_impl(env, targets):
    env.expect.that_collection(
        _archive_names(targets.group),
        expr = "archives in the grouping library's CcInfo",
    ).contains(_archive_of(targets.dep))

# Scenario: a binary with no dependencies compiles and links its source
# Given a binary with one source and no dependencies
# When Bazel analyzes the binary
# Then the binary's one compile action takes the source
# And the binary's one link action takes the compiled object as an input
def _test_binary_without_deps_compiles_and_links(name):
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["standalone.f90"],
    )
    analysis_test(
        name = name,
        impl = _test_binary_without_deps_compiles_and_links_impl,
        target = name + "_bin",
    )

def _test_binary_without_deps_compiles_and_links_impl(env, target):
    # action_named fails unless the target has exactly one such action
    subject = env.expect.that_target(target)
    subject.action_named("FortranCompile").inputs().contains_predicate(
        matching.file_basename_equals("standalone.f90"),
    )
    subject.action_named("FortranLink").inputs().contains_predicate(
        matching.file_basename_equals("standalone_f90.o"),
    )

# Scenario: a library with one source offers one archive of its own
# Given a library with one source
# When a rule reads the library's CcInfo
# Then the CcInfo holds the library's own archive exactly once
def _test_single_source_library_offers_one_archive(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["single.f90"],
    )
    analysis_test(
        name = name,
        impl = _test_single_source_library_offers_one_archive_impl,
        target = name + "_lib",
    )

def _test_single_source_library_offers_one_archive_impl(env, target):
    # the rest of the archives is the fortran runtime
    own = _archive_of(target)
    env.expect.that_collection(
        _archive_names(target),
        expr = "archives in CcInfo",
    ).transform(
        "archives of the library itself",
        filter = lambda archive: archive == own,
    ).contains_exactly([own])

def edge_cases_test_suite(name):
    """Test suite for edge cases."""
    test_suite(
        name = name,
        tests = [
            _test_empty_library_keeps_providers,
            _test_library_with_only_deps_passes_on_archive,
            _test_binary_without_deps_compiles_and_links,
            _test_single_source_library_offers_one_archive,
        ],
    )
