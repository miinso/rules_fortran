# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for fortran_toolchain options, using toolchains whose tools are never run."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "fortran_binary", "fortran_library")
load("//fortran:toolchain.bzl", "fortran_toolchain", "fortran_toolchain_alias")

_PACKAGE = "//test/unit/toolchain_options"

# shared by the scenarios: a toolchain with every option set away from its
# default, and a library with one plain source
_CUSTOM_TOOLCHAIN = "custom_toolchain"
_DEP = "dep"

_WITH_CUSTOM_TOOLCHAIN = {
    "//command_line_option:extra_toolchains": [_PACKAGE + ":" + _CUSTOM_TOOLCHAIN],
}

def _fixtures():
    # no runtime libraries, and tools that analysis never runs
    util.helper_target(
        fortran_toolchain,
        name = _CUSTOM_TOOLCHAIN + "_impl",
        archiver = "fake_tool.sh",
        compiler = "fake_tool.sh",
        compiler_flags = ["-custom-compile", "-I/tool dir"],
        dbg_compiler_flags = ["-custom-dbg"],
        linker = "fake_tool.sh",
        linker_flags = ["-custom-link", "-L/tool dir"],
        module_flag_format = "-module={}",
        opt_compiler_flags = ["-custom-opt"],
        preprocessor_flag = "-fpp",
        preprocessor_flags = ["-DFROM_TOOLCHAIN", "-DTOOL=two words"],
    )
    util.helper_target(
        native.toolchain,
        name = _CUSTOM_TOOLCHAIN,
        toolchain = _CUSTOM_TOOLCHAIN + "_impl",
        toolchain_type = "//fortran:toolchain_type",
    )
    util.helper_target(
        fortran_library,
        name = _DEP,
        srcs = ["dep.f90"],
    )

# ----- then-steps -----

def _compile_line_uses_toolchain_settings(env, target):
    compile_line = env.expect.that_target(target).action_named("FortranCompile").argv()
    compile_line.contains_at_least(["-custom-compile", "-fpp", "-DFROM_TOOLCHAIN"])
    compile_line.not_contains("-cpp")
    compile_line.contains_predicate(matching.str_startswith("-module="))
    compile_line.not_contains_predicate(matching.str_startswith("-J"))

def _link_line_has_toolchain_flag(env, target):
    env.expect.that_target(target).action_named("FortranLink").argv().contains("-custom-link")

def _toolchain_flags_with_blanks_are_one_argument(env, target):
    compile_line = env.expect.that_target(target).action_named("FortranCompile").argv()
    compile_line.contains_at_least(["-I/tool\\ dir", "-DTOOL=two\\ words"])
    link_line = env.expect.that_target(target).action_named("FortranLink").argv()
    link_line.contains("-L/tool\\ dir")

def _alias_exposes_custom_tools(env, target):
    env.expect.that_target(target).default_outputs().contains_predicate(
        matching.file_basename_equals("fake_tool.sh"),
    )

def _compile_line_has_mode_flags(env, target):
    compile_line = env.expect.that_target(target).action_named("FortranCompile").argv()
    compile_line.contains_at_least(env.ctx.attr.present)
    for flag in env.ctx.attr.absent:
        compile_line.not_contains(flag)

def _target_flag_comes_last(env, target):
    compile_line = env.expect.that_target(target).action_named("FortranCompile").argv()
    compile_line.contains_at_least(["-custom-opt", "-custom-compile", "-O0"]).in_order()

def _mode_flags_test(name, mode, present, absent, toolchain_settings = None):
    """analyzes the shared library in a compilation mode and checks its compile line.

    Args:
      name: name of the test.
      mode: value of --compilation_mode.
      present: flags the compile line must hold.
      absent: flags the compile line must not hold.
      toolchain_settings: flags that select a toolchain other than the registered one.
    """
    settings = {"//command_line_option:compilation_mode": mode}
    if toolchain_settings:
        settings.update(toolchain_settings)
    analysis_test(
        name = name,
        impl = _compile_line_has_mode_flags,
        target = _DEP,
        attrs = {
            "absent": attr.string_list(),
            "present": attr.string_list(),
        },
        attr_values = {
            "absent": absent,
            "present": present,
        },
        config_settings = settings,
    )

# ----- scenarios -----

# Scenario: toolchain compile settings reach the compiler
# Given a toolchain with its own compiler flags, preprocessor flag and module flag format
# When Bazel analyzes a library with a preprocessed source under that toolchain
# Then the compile line carries the toolchain's compiler and preprocessor flags
# And the compile line names the module directory in the toolchain's format
# And the compile line holds neither -cpp nor a -J flag
def _test_toolchain_compile_settings_reach_compiler(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["preprocessed.F90"],
        deps = [_DEP],
    )
    analysis_test(
        name = name,
        impl = _compile_line_uses_toolchain_settings,
        target = name + "_lib",
        config_settings = _WITH_CUSTOM_TOOLCHAIN,
    )

# Scenario: toolchain link flags reach the linker
# Given a toolchain with linker_flags
# When Bazel analyzes a binary under that toolchain
# Then the link line carries the toolchain's linker flag
def _test_toolchain_link_flags_reach_linker(name):
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["main.f90"],
    )
    analysis_test(
        name = name,
        impl = _link_line_has_toolchain_flag,
        target = name + "_bin",
        config_settings = _WITH_CUSTOM_TOOLCHAIN,
    )

# Scenario: a toolchain flag with a blank is one argument
# Given a toolchain with a blank in one compiler, preprocessor and linker flag each
# When Bazel analyzes a binary with a preprocessed source under that toolchain
# Then the param files of the compile and the link have a backslash before each blank
def _test_toolchain_flag_with_blank_is_one_argument(name):
    util.helper_target(
        fortran_binary,
        name = name + "_bin",
        srcs = ["preprocessed.F90"],
    )
    analysis_test(
        name = name,
        impl = _toolchain_flags_with_blanks_are_one_argument,
        target = name + "_bin",
        config_settings = _WITH_CUSTOM_TOOLCHAIN,
    )

# Scenario: the toolchain alias follows toolchain resolution
# Given a fortran_toolchain_alias
# When the build selects a custom toolchain
# Then the alias exposes that toolchain's tools
def _test_toolchain_alias_follows_resolution(name):
    util.helper_target(
        fortran_toolchain_alias,
        name = name + "_alias",
    )
    analysis_test(
        name = name,
        impl = _alias_exposes_custom_tools,
        target = name + "_alias",
        config_settings = _WITH_CUSTOM_TOOLCHAIN,
    )

# Scenario: the default build adds no optimization or debug flags
# Given the registered toolchain
# When Bazel analyzes a library in fastbuild mode
# Then the compile line has neither -O2 nor -g
def _test_fastbuild_adds_no_mode_flags(name):
    _mode_flags_test(name, "fastbuild", present = [], absent = ["-O2", "-g"])

# Scenario: dbg mode asks for debug info
# Given the registered toolchain
# When Bazel analyzes a library in dbg mode
# Then the compile line has -g
# And the compile line has no -O2
def _test_dbg_adds_debug_flag(name):
    _mode_flags_test(name, "dbg", present = ["-g"], absent = ["-O2"])

# Scenario: opt mode optimizes
# Given the registered toolchain
# When Bazel analyzes a library in opt mode
# Then the compile line has -O2
# And the compile line has no -g
def _test_opt_adds_optimization_flag(name):
    _mode_flags_test(name, "opt", present = ["-O2"], absent = ["-g"])

# Scenario: a target has the last word on its flags
# Given a toolchain with opt_compiler_flags and compiler_flags
# And a library with -O0 in its copts
# When Bazel analyzes the library in opt mode under that toolchain
# Then the compile line has the opt flags, then the compiler flags, and -O0 after both
def _test_copts_come_after_mode_flags(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["dep.f90"],
        copts = ["-O0"],
    )
    analysis_test(
        name = name,
        impl = _target_flag_comes_last,
        target = name + "_lib",
        config_settings = {"//command_line_option:compilation_mode": "opt"} | _WITH_CUSTOM_TOOLCHAIN,
    )

# Scenario: a toolchain sets its own opt flags
# Given a toolchain with opt_compiler_flags and dbg_compiler_flags
# When Bazel analyzes a library in opt mode under that toolchain
# Then the compile line has the toolchain's opt flags and its compiler flags
# And the compile line has neither the default -O2 nor the toolchain's dbg flags
def _test_toolchain_opt_flags_replace_default(name):
    _mode_flags_test(
        name,
        "opt",
        present = ["-custom-opt", "-custom-compile"],
        absent = ["-O2", "-custom-dbg"],
        toolchain_settings = _WITH_CUSTOM_TOOLCHAIN,
    )

# Scenario: a toolchain sets its own dbg flags
# Given a toolchain with opt_compiler_flags and dbg_compiler_flags
# When Bazel analyzes a library in dbg mode under that toolchain
# Then the compile line has the toolchain's dbg flags and its compiler flags
# And the compile line has neither the default -g nor the toolchain's opt flags
def _test_toolchain_dbg_flags_replace_default(name):
    _mode_flags_test(
        name,
        "dbg",
        present = ["-custom-dbg", "-custom-compile"],
        absent = ["-g", "-custom-opt"],
        toolchain_settings = _WITH_CUSTOM_TOOLCHAIN,
    )

def toolchain_options_test_suite(name):
    """Test suite for fortran_toolchain options.

    Args:
      name: name of the test suite.
    """
    _fixtures()
    test_suite(
        name = name,
        tests = [
            _test_toolchain_compile_settings_reach_compiler,
            _test_toolchain_link_flags_reach_linker,
            _test_toolchain_flag_with_blank_is_one_argument,
            _test_toolchain_alias_follows_resolution,
            _test_fastbuild_adds_no_mode_flags,
            _test_dbg_adds_debug_flag,
            _test_opt_adds_optimization_flag,
            _test_copts_come_after_mode_flags,
            _test_toolchain_opt_flags_replace_default,
            _test_toolchain_dbg_flags_replace_default,
        ],
    )
