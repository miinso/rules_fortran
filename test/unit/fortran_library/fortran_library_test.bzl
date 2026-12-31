# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for fortran_library rule."""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "FortranInfo", "fortran_library")

# shared by every scenario: a library with one source and no other attrs
_LIB = "fortran_library_simple"

def _fixtures():
    util.helper_target(
        fortran_library,
        name = _LIB,
        srcs = ["simple.f90"],
    )

def _own_linker_inputs(target):
    # the rest of the linker inputs is the fortran runtime
    return [
        linker_input
        for linker_input in target[CcInfo].linking_context.linker_inputs.to_list()
        if linker_input.owner == target.label
    ]

def _own_libraries(target):
    return [
        library
        for linker_input in _own_linker_inputs(target)
        for library in linker_input.libraries
    ]

# Scenario: cc rules get a linker input from a Fortran library
# Given a library with one source
# When a rule reads the library's providers
# Then the library provides CcInfo
# And the CcInfo holds one linker input that the library owns
def _test_library_provides_ccinfo(name):
    analysis_test(name = name, impl = _test_library_provides_ccinfo_impl, target = _LIB)

def _test_library_provides_ccinfo_impl(env, target):
    env.expect.that_target(target).has_provider(CcInfo)
    env.expect.that_collection(
        _own_linker_inputs(target),
        expr = "linker inputs owned by the library",
    ).has_size(1)

# Scenario: a library offers its module directory to dependents
# Given a library with one source
# When a rule reads the library's providers
# Then the library provides FortranInfo
# And the FortranInfo holds one module directory that the library owns
def _test_library_provides_fortran_info(name):
    analysis_test(name = name, impl = _test_library_provides_fortran_info_impl, target = _LIB)

def _test_library_provides_fortran_info_impl(env, target):
    env.expect.that_target(target).has_provider(FortranInfo)
    modules = target[FortranInfo].transitive_modules.to_list()
    env.expect.that_collection(
        [module.owner.name for module in modules],
        expr = "owners of FortranInfo transitive_modules",
    ).contains_exactly([target.label.name])
    env.expect.that_collection(
        [module.is_directory for module in modules],
        expr = "is_directory of FortranInfo transitive_modules",
    ).contains_exactly([True])

# Scenario: a library's CcInfo carries its static archive
# Given a library with one source
# When a rule reads the library's CcInfo
# Then the linker input that the library owns holds one library to link
# And the static library of that entry is the library's archive
def _test_ccinfo_has_static_library(name):
    analysis_test(name = name, impl = _test_ccinfo_has_static_library_impl, target = _LIB)

def _test_ccinfo_has_static_library_impl(env, target):
    env.expect.that_collection(
        [
            library.static_library.basename if library.static_library else None
            for library in _own_libraries(target)
        ],
        expr = "static libraries owned by the library",
    ).contains_exactly(["lib{}.a".format(target.label.name)])

# Scenario: a library leaves alwayslink off by default
# Given a library that does not set alwayslink
# When a rule reads the library's CcInfo
# Then the library's one library to link has alwayslink off
def _test_ccinfo_alwayslink_is_off_by_default(name):
    analysis_test(name = name, impl = _test_ccinfo_alwayslink_is_off_by_default_impl, target = _LIB)

def _test_ccinfo_alwayslink_is_off_by_default_impl(env, target):
    env.expect.that_collection(
        [library.alwayslink for library in _own_libraries(target)],
        expr = "alwayslink of the libraries owned by the library",
    ).contains_exactly([False])

def fortran_library_test_suite(name):
    """Test suite for fortran_library rule."""
    _fixtures()
    test_suite(
        name = name,
        tests = [
            _test_library_provides_ccinfo,
            _test_library_provides_fortran_info,
            _test_ccinfo_has_static_library,
            _test_ccinfo_alwayslink_is_off_by_default,
        ],
    )
