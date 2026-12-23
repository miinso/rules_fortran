# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for sources of one target that use each other's modules."""

load("@bazel_skylib//rules:copy_file.bzl", "copy_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "TestingAspectInfo", "util")
load("//fortran:defs.bzl", "FortranInfo", "fortran_library", "fortran_test")

# shared by two scenarios: a module, a module that uses it and a submodule
_SOLVER = "intra_target_modules_solver"

def _fixtures():
    # srcs listed against their dependency order on purpose
    util.helper_target(
        fortran_library,
        name = _SOLVER,
        srcs = [
            "solver_sub.f90",
            "solver.f90",
            "types.f90",
        ],
    )

_SCAN = "FortranModuleOrder"
_MODULE_PASS = "FortranModules"
_COMPILE = "FortranCompile"

def _expect_scan_pass_and_compile_actions(env, target, expected):
    # archive and other actions of the target are left out
    mnemonics = [
        action.mnemonic
        for action in target[TestingAspectInfo].actions
        if action.mnemonic in (_SCAN, _MODULE_PASS, _COMPILE)
    ]
    env.expect.that_collection(
        mnemonics,
        expr = "scan, module pass and compile actions",
    ).contains_exactly(expected)

# Scenario: a library's sources use each other's modules
# Given a library with a module, a module that uses it and a submodule
# And the library lists its sources in the reverse of their dependency order
# When Bazel builds and runs a test that links the library
# Then the test returns the value computed through all three sources
def _test_library_sources_use_each_other(name):
    fortran_test(
        name = name,
        srcs = ["main.f90"],
        deps = [_SOLVER],
    )

# Scenario: a program and its modules in one target
# Given a test whose srcs hold the program and every module the program uses
# When Bazel builds and runs the test
# Then the program sees the modules of its sibling sources
def _test_program_and_modules_in_one_target(name):
    fortran_test(
        name = name,
        srcs = [
            "main.f90",
            "solver_sub.f90",
            "solver.f90",
            "types.f90",
        ],
    )

# Scenario: fixed form, free form and preprocessed sources together
# Given a test with a .f source, a .F90 module with a define and a .f90 module
# And each source uses a module from one of the others
# When Bazel builds and runs the test
# Then the compiler reads every source in its own form
# And the define reaches the .F90 module
def _test_mixed_source_forms_use_each_other(name):
    fortran_test(
        name = name,
        srcs = [
            "mixed_main.f90",
            "legacy.f",
            "scaled.F90",
            "types.f90",
        ],
        defines = ["SCALE=3"],
    )

# Scenario: source names beyond ASCII
# Given the sources of the scenario above under Korean names, two of them of the same length
# When Bazel builds and runs the test
# Then the test passes
def _test_source_names_beyond_ascii(name):
    names = {
        "mixed_main.f90": "계산.f90",
        "legacy.f": "옛날.f",
        "scaled.F90": "크기.F90",
        "types.f90": "출력.f90",
    }
    for src, korean in names.items():
        copy_file(
            name = "{}_{}".format(name, src),
            src = src,
            out = "{}_srcs/{}".format(name, korean),
        )
    fortran_test(
        name = name,
        srcs = ["{}_{}".format(name, src) for src in names],
        defines = ["SCALE=3"],
    )

# Scenario: more directories than a Windows command line holds
# Given a test with four sources and 1000 include directories
# When Bazel builds and runs the test
# Then the test passes
def _test_more_directories_than_a_command_line_holds(name):
    fortran_test(
        name = name,
        srcs = [
            "main.f90",
            "solver_sub.f90",
            "solver.f90",
            "types.f90",
        ],
        includes = ["a_directory_that_need_not_exist_{}".format(k) for k in range(1000)],
    )

# Scenario: a library builds its modules once, up front
# Given a library with three sources
# When Bazel analyzes the library
# Then the library has one scan action and one module pass action
# And the library has one compile action per source
# And dependents receive a single module directory
def _test_three_sources_get_one_module_pass(name):
    analysis_test(name = name, impl = _test_three_sources_get_one_module_pass_impl, target = _SOLVER)

def _test_three_sources_get_one_module_pass_impl(env, target):
    _expect_scan_pass_and_compile_actions(env, target, [_SCAN, _MODULE_PASS] + 3 * [_COMPILE])

    modules = target[FortranInfo].transitive_modules.to_list()
    env.expect.that_collection(modules, expr = "module directories for dependents").has_size(1)

# Scenario: a single source skips the module pass
# Given a library with one source
# When Bazel analyzes the library
# Then the library has one compile action
# And the library has no scan action and no module pass action
def _test_one_source_gets_no_module_pass(name):
    util.helper_target(
        fortran_library,
        name = name + "_single",
        srcs = ["single.f90"],
    )
    analysis_test(name = name, impl = _test_one_source_gets_no_module_pass_impl, target = name + "_single")

def _test_one_source_gets_no_module_pass_impl(env, target):
    _expect_scan_pass_and_compile_actions(env, target, [_COMPILE])

def intra_target_modules_test_suite(name):
    """Test suite for modules shared between the sources of one target.

    Args:
      name: name of the test suite.
    """
    _fixtures()
    test_suite(
        name = name,
        tests = [
            _test_library_sources_use_each_other,
            _test_program_and_modules_in_one_target,
            _test_mixed_source_forms_use_each_other,
            _test_source_names_beyond_ascii,
            _test_more_directories_than_a_command_line_holds,
            _test_three_sources_get_one_module_pass,
            _test_one_source_gets_no_module_pass,
        ],
    )
