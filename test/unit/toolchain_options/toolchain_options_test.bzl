"""Unit tests for fortran_toolchain options, using toolchains whose tools are never run."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "TestingAspectInfo", "util")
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

# a toolchain that turns the preprocessor on for every source
_CPP_TOOLCHAIN = "cpp_toolchain"
_WITH_CPP_TOOLCHAIN = {
    "//command_line_option:extra_toolchains": [_PACKAGE + ":" + _CPP_TOOLCHAIN],
}

def _fixtures():
    util.helper_target(
        fortran_toolchain,
        name = _CPP_TOOLCHAIN + "_impl",
        archiver = "fake_tool.sh",
        compiler = "fake_tool.sh",
        compiler_flags = ["-cpp"],
        linker = "fake_tool.sh",
        preprocessor_flags = [
            "-DFROM_TOOLCHAIN",
            "-P",
        ],
    )
    util.helper_target(
        native.toolchain,
        name = _CPP_TOOLCHAIN,
        toolchain = _CPP_TOOLCHAIN + "_impl",
        toolchain_type = "//fortran:toolchain_type",
    )

    # no runtime libraries, and tools that analysis never runs
    util.helper_target(
        fortran_toolchain,
        name = _CUSTOM_TOOLCHAIN + "_impl",
        archiver = "fake_tool.sh",
        compiler = "fake_tool.sh",
        compiler_flags = ["-custom-compile"],
        dbg_compiler_flags = ["-custom-dbg"],
        linker = "fake_tool.sh",
        linker_flags = ["-custom-link"],
        module_flag_format = "-module={}",
        opt_compiler_flags = ["-custom-opt"],
        preprocessor_flag = "-fpp",
        preprocessor_flags = ["-DFROM_TOOLCHAIN"],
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

def _alias_exposes_custom_tools(env, target):
    env.expect.that_target(target).default_outputs().contains_predicate(
        matching.file_basename_equals("fake_tool.sh"),
    )

def _compile_line_has_mode_flags(env, target):
    compile_line = env.expect.that_target(target).action_named("FortranCompile").argv()
    compile_line.contains_at_least(env.ctx.attr.present)
    for flag in env.ctx.attr.absent:
        compile_line.not_contains(flag)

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

# Scenario: a toolchain turns the preprocessor on for every source
# Given a toolchain with -cpp in compiler_flags
# And a library with two .f90 sources and a define
# When Bazel analyzes the library under that toolchain
# Then each source has a preprocess action for the module order
# And the compile lines and the module pass have the define
# And the preprocess actions have no -P of the toolchain, which leaves out the line markers
def _test_toolchain_cpp_flag_preprocesses_every_source(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["dep.f90", "main.f90"],
        defines = ["FROM_TARGET"],
    )
    analysis_test(
        name = name,
        impl = _test_toolchain_cpp_flag_preprocesses_every_source_impl,
        target = name + "_lib",
        config_settings = _WITH_CPP_TOOLCHAIN,
    )

def _test_toolchain_cpp_flag_preprocesses_every_source_impl(env, target):
    actions = target[TestingAspectInfo].actions
    for mnemonic in ["FortranPreprocess", "FortranCompile"]:
        env.expect.that_collection(
            [a for a in actions if a.mnemonic == mnemonic and "-DFROM_TARGET" in a.argv],
            expr = mnemonic + " actions with the define",
        ).has_size(2)
    env.expect.that_target(target).action_named("FortranModules").argv().contains("-DFROM_TARGET")
    env.expect.that_collection(
        [a for a in actions if a.mnemonic == "FortranPreprocess" and "-P" in a.argv],
        expr = "preprocess actions with -P",
    ).has_size(0)

# Scenario: a target turns the toolchain's preprocessor flag off
# Given a toolchain with -cpp in compiler_flags
# And a library with two .f90 sources and copts = ["-nocpp"]
# When Bazel analyzes the library under that toolchain
# Then no source has a preprocess action
# And the module pass runs the compiler without -cpp, as -nocpp overrides it in each compile
def _test_nocpp_copt_overrides_toolchain_cpp_flag(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["dep.f90", "main.f90"],
        copts = ["-nocpp"],
    )
    analysis_test(
        name = name,
        impl = _test_nocpp_copt_overrides_toolchain_cpp_flag_impl,
        target = name + "_lib",
        config_settings = _WITH_CPP_TOOLCHAIN,
    )

def _test_nocpp_copt_overrides_toolchain_cpp_flag_impl(env, target):
    env.expect.that_collection(
        [a for a in target[TestingAspectInfo].actions if a.mnemonic == "FortranPreprocess"],
        expr = "preprocess actions",
    ).has_size(0)
    env.expect.that_target(target).action_named("FortranModules").argv().not_contains("-cpp")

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
            _test_toolchain_cpp_flag_preprocesses_every_source,
            _test_nocpp_copt_overrides_toolchain_cpp_flag,
            _test_toolchain_link_flags_reach_linker,
            _test_toolchain_alias_follows_resolution,
            _test_fastbuild_adds_no_mode_flags,
            _test_dbg_adds_debug_flag,
            _test_opt_adds_optimization_flag,
            _test_toolchain_opt_flags_replace_default,
            _test_toolchain_dbg_flags_replace_default,
        ],
    )
