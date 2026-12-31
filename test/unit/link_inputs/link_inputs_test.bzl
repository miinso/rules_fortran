# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for what the executable rules put on the link line."""

load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("@rules_cc//cc:cc_import.bzl", "cc_import")
load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@rules_cc//cc:find_cc_toolchain.bzl", "find_cc_toolchain", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "fortran_binary", "fortran_library", "fortran_test")

_NOT_WINDOWS = select({
    "@platforms//os:windows": ["@platforms//:incompatible"],
    "//conditions:default": [],
})

# fixtures shared between scenarios. the then-steps find them on the link line
# by these names, so no target on the same link line may hold one in its name
_PLAIN_C = "plain_c"
_ALWAYS_C = "always_c"
_BIN_WITH_CC_DEPS = "bin_with_cc_deps"
_GLUE_BASE = "glue_base"
_GLUE_C = "glue_c"
_BLOCK_DATA = "block_data"

def _fixtures():
    util.helper_target(
        cc_library,
        name = _PLAIN_C,
        srcs = ["plain.c"],
    )
    util.helper_target(
        cc_library,
        name = _ALWAYS_C,
        srcs = ["always.c"],
        alwayslink = True,
    )
    util.helper_target(
        fortran_binary,
        name = _BIN_WITH_CC_DEPS,
        srcs = ["main.f90"],
        deps = [_PLAIN_C, _ALWAYS_C],
    )

    # c code that calls a fortran routine the main program never names
    util.helper_target(
        fortran_library,
        name = _GLUE_BASE,
        srcs = ["base.f90"],
    )
    util.helper_target(
        cc_library,
        name = _GLUE_C,
        srcs = ["glue.c"],
        deps = [_GLUE_BASE],
    )

    # holds nothing but a BLOCK DATA unit, which no program names
    util.helper_target(
        fortran_library,
        name = _BLOCK_DATA,
        srcs = ["block_data.f90"],
        alwayslink = True,
    )

def _symlink_dep_impl(ctx):
    # a linkable dep with nothing to link, whose runfiles hold a symlink
    return [
        CcInfo(),
        DefaultInfo(runfiles = ctx.runfiles(symlinks = {"link_inputs/alias.txt": ctx.file.target})),
    ]

_symlink_dep = rule(
    implementation = _symlink_dep_impl,
    attrs = {"target": attr.label(allow_single_file = True)},
)

def _two_archives_impl(ctx):
    # what a cc_library offers with -c opt on linux: one library, two archives
    def archive_of(dep):
        library = dep[CcInfo].linking_context.linker_inputs.to_list()[0].libraries[0]
        return library.pic_static_library or library.static_library

    def named(suffix, dep):
        out = ctx.actions.declare_file("lib{}{}".format(ctx.label.name, suffix))
        ctx.actions.symlink(output = out, target_file = archive_of(dep))
        return out

    cc_toolchain = find_cc_toolchain(ctx)
    library = cc_common.create_library_to_link(
        actions = ctx.actions,
        cc_toolchain = cc_toolchain,
        feature_configuration = cc_common.configure_features(ctx = ctx, cc_toolchain = cc_toolchain),
        static_library = named(".a", ctx.attr.non_pic),
        pic_static_library = named(".pic.a", ctx.attr.pic),
    )
    linker_input = cc_common.create_linker_input(owner = ctx.label, libraries = depset([library]))
    return CcInfo(linking_context = cc_common.create_linking_context(linker_inputs = depset([linker_input])))

_two_archives = rule(
    implementation = _two_archives_impl,
    attrs = {
        "non_pic": attr.label(providers = [CcInfo]),
        "pic": attr.label(providers = [CcInfo]),
    },
    fragments = ["cpp"],
    toolchains = use_cc_toolchain(),
)

# ----- then-steps -----

def _link_line(env, target, mnemonic = "FortranLink"):
    return env.expect.that_target(target).action_named(mnemonic).argv()

def _objects_of(cc_lib):
    # rules_cc puts a cc_library's objects under _objs/<name>/
    return matching.contains("/_objs/{}/".format(cc_lib))

def _link_line_has_archive_without_objects(env, target):
    link_line = _link_line(env, target)
    link_line.not_contains_predicate(_objects_of(_PLAIN_C))
    link_line.transform(
        "args naming " + _PLAIN_C,
        filter = matching.contains(_PLAIN_C),
    ).has_size(1)

def _link_line_has_alwayslink_object(env, target):
    _link_line(env, target).transform(
        "objects of " + _ALWAYS_C,
        filter = _objects_of(_ALWAYS_C),
    ).has_size(1)

def _link_line_has_pic_code_only(env, target):
    link_line = _link_line(env, target)
    link_line.transform(
        "args naming " + _PLAIN_C,
        filter = matching.contains(_PLAIN_C),
    ).contains_exactly_predicates([matching.str_endswith("lib{}.pic.a".format(_PLAIN_C))])
    link_line.transform(
        "objects of " + _ALWAYS_C,
        filter = _objects_of(_ALWAYS_C),
    ).contains_exactly_predicates([matching.str_endswith(".pic.o")])

def _runfiles_have_no_shared_library(env, target):
    env.expect.that_target(target).runfiles().not_contains_predicate(matching.any(
        matching.str_endswith(".so"),
        matching.str_endswith(".dll"),
        matching.str_endswith(".dylib"),
    ))

def _executable_name_follows_target_platform(env, target):
    is_windows = env.ctx.target_platform_has_constraint(
        env.ctx.attr._windows_constraint[platform_common.ConstraintValueInfo],
    )
    env.expect.that_str(target[DefaultInfo].files_to_run.executable.basename).equals(
        target.label.name + (".exe" if is_windows else ""),
    )

def _cc_archive_precedes_fortran_archive(env, target):
    _link_line(env, target).transform(
        "args naming {} or {}".format(_GLUE_C, _GLUE_BASE),
        filter = matching.any(matching.contains(_GLUE_C), matching.contains(_GLUE_BASE)),
    ).contains_exactly_predicates([
        matching.contains(_GLUE_C),
        matching.contains(_GLUE_BASE),
    ]).in_order()

def _link_line_has_whole_archive(env, target):
    link_line = _link_line(env, target, "FortranLinkTest")

    # gnu ld / wasm-ld bracket the archive, macos and windows take it in one flag
    link_line.contains_predicate(matching.any(
        matching.contains("--whole-archive"),
        matching.contains("-force_load"),
        matching.contains("/WHOLEARCHIVE:"),
    ))
    link_line.transform(
        "args naming the archive",
        filter = matching.contains("lib{}.a".format(_BLOCK_DATA)),
    ).has_size(1)

def _runfiles_have_dep_symlink(env, target):
    symlinks = [s.path for s in target[DefaultInfo].default_runfiles.symlinks.to_list()]
    env.expect.that_collection(symlinks, expr = "runfiles symlinks").contains("link_inputs/alias.txt")

# ----- scenarios -----

# Scenario: a cc library reaches the link line as its archive alone
# Given a cc_library without alwayslink
# When a binary depends on the library
# Then the link line names the library exactly once
# And the link line holds none of the library's objects
def _test_cc_library_links_as_archive_only(name):
    analysis_test(name = name, impl = _link_line_has_archive_without_objects, target = _BIN_WITH_CC_DEPS)

# Scenario: an alwayslink cc library puts its object on the link line
# Given a cc_library with alwayslink and one source
# When a binary depends on the library
# Then the link line holds the library's one object
def _test_alwayslink_cc_library_links_its_object(name):
    analysis_test(name = name, impl = _link_line_has_alwayslink_object, target = _BIN_WITH_CC_DEPS)

# Scenario: an opt build links the position independent code of a c library
# Given a linux target, where flang links a position independent executable
# And cc_library deps, which offer a pic and a non-pic archive with -c opt
# When Bazel analyzes the binary with -c opt
# Then the link line names the pic archive and not the other one
# And the alwayslink library gives its pic object alone
def _test_opt_build_links_pic_code(name):
    analysis_test(
        name = name,
        impl = _link_line_has_pic_code_only,
        target = _BIN_WITH_CC_DEPS,
        attr_values = {"target_compatible_with": ["@platforms//os:linux"]},
        config_settings = {
            "//command_line_option:compilation_mode": "opt",
            # with it a cc_library offers the pic archive alone
            "//command_line_option:force_pic": False,
        },
    )

# Scenario: a c library with a pic and a non-pic archive links and runs
# Given a linux target, where flang links a position independent executable
# And a c library with two archives, one of code that only a fixed address program can hold
# When Bazel builds and runs a test that depends on the library
# Then the linker accepts the archive
# And the program gets the value from the c code
def _test_library_with_two_archives_links_and_runs(name):
    # the flag gives the code that gcc writes by default on fedora and rhel.
    # x86_64 only: arm64 code without pic links into any program
    linux_x86_64 = ["@platforms//cpu:x86_64", "@platforms//os:linux"]
    util.helper_target(
        cc_library,
        name = name + "_non_pic",
        srcs = ["table.c"],
        copts = ["-fno-pie"],
        target_compatible_with = linux_x86_64,
    )
    util.helper_target(
        cc_library,
        name = name + "_pic",
        srcs = ["table.c"],
        copts = ["-fPIC"],
        target_compatible_with = linux_x86_64,
    )
    util.helper_target(
        _two_archives,
        name = name + "_lib",
        non_pic = name + "_non_pic",
        pic = name + "_pic",
    )
    fortran_test(
        name = name,
        srcs = ["table_main.f90"],
        target_compatible_with = linux_x86_64,
        deps = [name + "_lib"],
    )

# Scenario: statically linked deps ship no shared library
# Given a binary whose cc_library deps link statically
# When Bazel collects the binary's runfiles
# Then the runfiles hold no .so, .dll or .dylib file
def _test_static_deps_add_no_shared_library_to_runfiles(name):
    analysis_test(name = name, impl = _runfiles_have_no_shared_library, target = _BIN_WITH_CC_DEPS)

# Scenario: the executable takes the target platform's extension
# Given a binary
# When Bazel analyzes the binary for a target platform
# Then the executable's name ends in .exe on windows
# And the executable's name equals the target's name on every other platform
def _test_executable_name_follows_target_platform(name):
    analysis_test(
        name = name,
        impl = _executable_name_follows_target_platform,
        target = _BIN_WITH_CC_DEPS,
        attrs = {"_windows_constraint": attr.label(default = Label("@platforms//os:windows"))},
    )

# Scenario: archives keep dependency order on the link line
# Given a fortran library
# And a cc_library that calls a routine of the fortran library
# When a binary depends on both libraries
# Then the link line names each archive exactly once
# And the cc archive comes before the fortran archive
def _test_cc_archive_precedes_fortran_archive(name):
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["glue_main.f90"],
        deps = [_GLUE_C, _GLUE_BASE],
    )
    analysis_test(name = name, impl = _cc_archive_precedes_fortran_archive, target = name + "_bin")

# Scenario: c glue that calls fortran links and runs
# Given a cc_library that calls a fortran routine the main program never names
# When Bazel builds and runs a test that depends on the cc_library and the fortran library
# Then a single-pass linker resolves the routine
# And the program gets the fortran value through the c glue
def _test_c_glue_calling_fortran_links_and_runs(name):
    fortran_test(
        name = name,
        srcs = ["glue_main.f90"],
        deps = [_GLUE_C, _GLUE_BASE],
    )

# Scenario: a whole-archive link works on every platform
# Given a fortran_library with alwayslink that holds only a BLOCK DATA unit
# And a program that reads the COMMON block and never names that unit
# When Bazel builds and runs the program
# Then the platform's linker accepts the whole-archive flag
# And the COMMON block holds the initialized value
def _test_alwayslink_block_data_initializes_common_block(name):
    fortran_test(
        name = name,
        srcs = ["block_data_main.f90"],
        deps = [_BLOCK_DATA],
    )

# Scenario: alwayslink keeps an object nothing references
# Given a fortran_library with alwayslink
# And a cc_library that holds only a weak reference to the library's routine
# When Bazel builds and runs a program that depends on both on linux
# Then the weak reference resolves and the routine returns its value
def _test_alwayslink_keeps_unreferenced_routine(name):
    # linux only: msvc has no weak references, and macos rejects undefined weak ones
    util.helper_target(
        fortran_library,
        name = name + "_unreferenced",
        srcs = ["unreferenced.f90"],
        alwayslink = True,
    )
    util.helper_target(
        cc_library,
        name = name + "_weak_probe",
        srcs = ["weak_probe.c"],
        target_compatible_with = ["@platforms//os:linux"],
    )
    fortran_test(
        name = name,
        srcs = ["weak_probe_main.f90"],
        target_compatible_with = ["@platforms//os:linux"],
        deps = [name + "_weak_probe", name + "_unreferenced"],
    )

# Scenario: an alwayslink fortran library links as a whole archive
# Given a fortran_library with alwayslink
# When a test depends on the library
# Then the link line carries the platform's whole-archive flag
# And the link line names the library's archive exactly once
def _test_alwayslink_fortran_library_links_whole(name):
    util.helper_target(
        fortran_test,
        name = name + "_bin",
        srcs = ["block_data_main.f90"],
        deps = [_BLOCK_DATA],
    )
    analysis_test(name = name, impl = _link_line_has_whole_archive, target = name + "_bin")

# Scenario: the loader finds a shared-only dependency at run time
# Given a dependency that provides only a shared library
# When Bazel builds and runs a test that links the dependency
# Then the loader finds the library through the executable's rpath
def _test_shared_only_dependency_loads_at_run_time(name):
    # not on windows: a dll cannot be linked without its import library
    # macos: a dylib records its own load path, and the loader uses that, not
    # the rpath, unless it starts with @rpath. bazel links it that way
    shared_lib = "lib{}_impl.so".format(name)
    util.helper_target(
        cc_binary,
        name = shared_lib,
        srcs = ["shared.c"],
        linkshared = True,
        target_compatible_with = _NOT_WINDOWS,
    )
    util.helper_target(
        cc_import,
        name = name + "_shared_only",
        shared_library = shared_lib,
        target_compatible_with = _NOT_WINDOWS,
    )
    fortran_test(
        name = name,
        srcs = ["shared_main.f90"],
        target_compatible_with = _NOT_WINDOWS,
        deps = [name + "_shared_only"],
    )

# Scenario: a binary keeps the runfiles symlinks of its deps
# Given a dep whose runfiles hold a symlink
# When a binary depends on that dep
# Then the binary's runfiles hold the same symlink
def _test_dep_runfiles_symlinks_reach_binary(name):
    util.helper_target(
        _symlink_dep,
        name = name + "_dep",
        target = "payload.txt",
    )
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["main.f90"],
        deps = [name + "_dep"],
    )
    analysis_test(name = name, impl = _runfiles_have_dep_symlink, target = name + "_bin")

def link_inputs_test_suite(name):
    """Test suite for link inputs.

    Args:
      name: name of the test suite.
    """
    _fixtures()
    test_suite(
        name = name,
        tests = [
            _test_cc_library_links_as_archive_only,
            _test_alwayslink_cc_library_links_its_object,
            _test_opt_build_links_pic_code,
            _test_library_with_two_archives_links_and_runs,
            _test_static_deps_add_no_shared_library_to_runfiles,
            _test_executable_name_follows_target_platform,
            _test_cc_archive_precedes_fortran_archive,
            _test_c_glue_calling_fortran_links_and_runs,
            _test_alwayslink_block_data_initializes_common_block,
            _test_alwayslink_keeps_unreferenced_routine,
            _test_alwayslink_fortran_library_links_whole,
            _test_shared_only_dependency_loads_at_run_time,
            _test_dep_runfiles_symlinks_reach_binary,
        ],
    )
