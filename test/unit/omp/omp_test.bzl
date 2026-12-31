# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for OpenMP compilation and linking."""

load("@rules_cc//cc:cc_import.bzl", "cc_import")
load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "TestingAspectInfo", "util")
load("//fortran:defs.bzl", "fortran_binary", "fortran_library", "fortran_test")

# a flag no toolchain adds by itself (linux/macos toolchains already pass
# -lpthread, which made a presence check vacuous there)
_CC_LINKOPT = "-lrules_fortran_test_marker"

def _mnemonics(target):
    return [action.mnemonic for action in target[TestingAspectInfo].actions]

# ----- then-steps, shared between scenarios -----

def _compile_line_has_fopenmp(env, target):
    env.expect.that_target(target).action_named("FortranCompile").argv().contains("-fopenmp")

def _link_line_has_fopenmp(env, target):
    env.expect.that_target(target).action_named("FortranLink").argv().contains("-fopenmp")

def _compile_and_link_lines_have_fopenmp(env, target):
    _compile_line_has_fopenmp(env, target)
    _link_line_has_fopenmp(env, target)

# ----- scenarios -----

# Scenario: -fopenmp in copts reaches the compile line
# Given a binary with -fopenmp in copts
# When Bazel analyzes the binary
# Then the compile line carries -fopenmp
def _test_fopenmp_copt_reaches_compile_line(name):
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["simple.f90"],
        copts = ["-fopenmp"],
    )
    analysis_test(name = name, impl = _compile_line_has_fopenmp, target = name + "_bin")

# Scenario: -fopenmp in linkopts reaches the link line
# Given a binary with -fopenmp in linkopts
# When Bazel analyzes the binary
# Then the link line carries -fopenmp
def _test_fopenmp_linkopt_reaches_link_line(name):
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["simple.f90"],
        linkopts = ["-fopenmp"],
    )
    analysis_test(name = name, impl = _link_line_has_fopenmp, target = name + "_bin")

# Scenario: -fopenmp in copts and linkopts reaches both lines
# Given a binary with -fopenmp in copts and in linkopts
# When Bazel analyzes the binary
# Then the compile line carries -fopenmp
# And the link line carries -fopenmp
def _test_fopenmp_reaches_compile_and_link_lines(name):
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["simple.f90"],
        copts = ["-fopenmp"],
        linkopts = ["-fopenmp"],
    )
    analysis_test(name = name, impl = _compile_and_link_lines_have_fopenmp, target = name + "_bin")

# Scenario: a binary links the static library of a cc_library
# Given a cc_library with a C source
# And a binary with -fopenmp in copts that depends on the cc_library
# When Bazel analyzes the binary
# Then the link action takes the cc_library's static library as an input
def _test_binary_links_static_cc_library(name):
    util.helper_target(
        cc_library,
        name = name + "_static_omp",
        srcs = ["helper.c"],
    )
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["simple.f90"],
        copts = ["-fopenmp"],
        deps = [name + "_static_omp"],
    )
    analysis_test(name = name, impl = _test_binary_links_static_cc_library_impl, target = name + "_bin")

def _test_binary_links_static_cc_library_impl(env, target):
    env.expect.that_target(target).action_named("FortranLink").inputs().contains_predicate(matching.all(
        matching.file_basename_contains("static_omp"),
        matching.file_extension_in(["a", "lib"]),
    ))

# Scenario: a binary links the shared library of a cc_import
# Given a cc_import with a shared library
# And a binary with -fopenmp in copts that depends on the cc_import
# When Bazel analyzes the binary
# Then the link action takes the shared library as an input
def _test_binary_links_shared_cc_import(name):
    util.helper_target(
        cc_import,
        name = name + "_shared_omp",
        shared_library = "fake_omp.so",
    )
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["simple.f90"],
        copts = ["-fopenmp"],
        deps = [name + "_shared_omp"],
    )
    analysis_test(name = name, impl = _test_binary_links_shared_cc_import_impl, target = name + "_bin")

def _test_binary_links_shared_cc_import_impl(env, target):
    env.expect.that_target(target).action_named("FortranLink").inputs().contains_predicate(matching.all(
        matching.file_basename_contains("fake_omp"),
        matching.file_extension_in(["so", "dll", "dylib"]),
    ))

# Scenario: a cc_library's linkopt reaches the binary that depends on it
# Given a cc_library with a linkopt
# When a binary depends on the cc_library
# Then the link line carries the linkopt
def _test_cc_library_linkopt_reaches_binary(name):
    util.helper_target(
        cc_library,
        name = name + "_cc",
        srcs = ["helper.c"],
        linkopts = [_CC_LINKOPT],
    )
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["simple.f90"],
        deps = [name + "_cc"],
    )
    analysis_test(name = name, impl = _test_cc_library_linkopt_reaches_binary_impl, target = name + "_bin")

def _test_cc_library_linkopt_reaches_binary_impl(env, target):
    env.expect.that_target(target).action_named("FortranLink").argv().contains(_CC_LINKOPT)

# Scenario: a library with -fopenmp has no link action
# Given a library with -fopenmp in copts
# When Bazel analyzes the library
# Then the library has no link action
def _test_library_has_no_link_action(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["simple.f90"],
        copts = ["-fopenmp"],
    )
    analysis_test(name = name, impl = _test_library_has_no_link_action_impl, target = name + "_lib")

def _test_library_has_no_link_action_impl(env, target):
    env.expect.that_collection(
        _mnemonics(target),
        expr = "action mnemonics",
    ).not_contains_predicate(matching.contains("Link"))

# Scenario: a fortran_test links under its own mnemonic
# Given a test with -fopenmp in copts and in linkopts
# When Bazel analyzes the test
# Then the test has a FortranLinkTest action
def _test_fortran_test_links_under_own_mnemonic(name):
    util.helper_target(
        fortran_test,
        name = name + "_subject",
        srcs = ["simple.f90"],
        copts = ["-fopenmp"],
        linkopts = ["-fopenmp"],
    )
    analysis_test(name = name, impl = _test_fortran_test_links_under_own_mnemonic_impl, target = name + "_subject")

def _test_fortran_test_links_under_own_mnemonic_impl(env, target):
    env.expect.that_collection(_mnemonics(target), expr = "action mnemonics").contains("FortranLinkTest")

def omp_test_suite(name):
    """Test suite for OpenMP analysis tests."""
    test_suite(
        name = name,
        tests = [
            _test_fopenmp_copt_reaches_compile_line,
            _test_fopenmp_linkopt_reaches_link_line,
            _test_fopenmp_reaches_compile_and_link_lines,
            _test_binary_links_static_cc_library,
            _test_binary_links_shared_cc_import,
            _test_cc_library_linkopt_reaches_binary,
            _test_library_has_no_link_action,
            _test_fortran_test_links_under_own_mnemonic,
        ],
    )
