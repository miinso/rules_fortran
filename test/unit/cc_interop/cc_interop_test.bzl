# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for Fortran/C interoperability."""

load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "fortran_binary", "fortran_library")

# flags no toolchain adds by itself
_LINK_DIR = "-Lrules_fortran_test_marker_dir"
_LINKOPT = "-lrules_fortran_test_marker"

# shared by both scenarios: a C library with a library search path and a linkopt
_C_LIB = "cc_interop_c_lib"

def _fixtures():
    util.helper_target(
        cc_library,
        name = _C_LIB,
        srcs = ["c_helper.c"],
        hdrs = ["c_helper.h"],
        linkopts = [_LINK_DIR, _LINKOPT],
    )

def _own_archives(target):
    # archives of the target itself, picked like the link step picks them
    # (pic static, else static: the msvc and apple cc toolchains give no pic one)
    archives = []
    for linker_input in target[CcInfo].linking_context.linker_inputs.to_list():
        if linker_input.owner != target.label:
            continue
        for library in linker_input.libraries:
            archive = library.pic_static_library or library.static_library
            if archive != None:
                archives.append(archive)
    return archives

# Scenario: a C library's link flags stay off the Fortran compile line
# Given a C library with a library search path and a linkopt
# When a Fortran library depends on that C library
# Then the compile line of the Fortran library holds no -L flag
# And the compile line does not hold the linkopt
def _test_cc_link_flags_stay_off_compile_line(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["fortran_module.f90"],
        deps = [_C_LIB],
    )
    analysis_test(
        name = name,
        impl = _test_cc_link_flags_stay_off_compile_line_impl,
        target = name + "_lib",
    )

def _test_cc_link_flags_stay_off_compile_line_impl(env, target):
    argv = env.expect.that_target(target).action_named("FortranCompile").argv()
    argv.not_contains_predicate(matching.str_startswith("-L"))
    argv.not_contains(_LINKOPT)

# Scenario: a binary links the C library it depends on
# Given a C library with a library search path and a linkopt
# When a Fortran binary depends on that C library
# Then the link action takes the C library's archive as an input
# And the archive's path is on the link line
# And the search path and the linkopt are on the link line
def _test_binary_links_cc_library(name):
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["fortran_main.f90"],
        deps = [_C_LIB],
    )
    analysis_test(
        name = name,
        impl = _test_binary_links_cc_library_impl,
        targets = {
            "bin": name + "_bin",
            "c_lib": _C_LIB,
        },
    )

def _test_binary_links_cc_library_impl(env, targets):
    archives = _own_archives(targets.c_lib)
    env.expect.that_collection(archives, expr = "archives of the C library").has_size(1)

    link = env.expect.that_target(targets.bin).action_named("FortranLink")
    link.inputs().contains_at_least(archives)
    link.argv().contains_at_least([archive.path for archive in archives])
    link.argv().contains_at_least([_LINK_DIR, _LINKOPT])

def cc_interop_test_suite(name):
    """Test suite for Fortran/C interoperability."""
    _fixtures()
    test_suite(
        name = name,
        tests = [
            _test_cc_link_flags_stay_off_compile_line,
            _test_binary_links_cc_library,
        ],
    )
