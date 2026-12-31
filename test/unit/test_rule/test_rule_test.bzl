# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for fortran_test: its attributes must behave as they do on fortran_binary."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "fortran_test")

# a flag no toolchain adds by itself
_LINKOPT = "-lrules_fortran_test_marker"

# shared by the run and the provider scenario, so both look at the same env
_ENV = {
    "CONSTS": "$(location include/consts.inc)",
    "RULES_FORTRAN_ENV_PROBE": "expected",
}
_ENV_INHERIT = ["HOME"]

# Scenario: fortran_test attributes reach its actions
# Given a test with copts, defines, includes, hdrs and linkopts
# When Bazel analyzes the test
# Then the compile line carries the copt, the define and the include path
# And the compile action takes the header as an input
# And the link line carries the linkopt
def _test_attrs_reach_actions(name):
    util.helper_target(
        fortran_test,
        name = name + "_subject",
        srcs = ["main.F90"],
        hdrs = ["include/consts.inc"],
        copts = ["-O3"],
        defines = ["EXPECTED_DEFINE"],
        includes = ["include"],
        linkopts = [_LINKOPT],
    )
    analysis_test(name = name, impl = _test_attrs_reach_actions_impl, target = name + "_subject")

def _test_attrs_reach_actions_impl(env, target):
    compile = env.expect.that_target(target).action_named("FortranCompile")
    compile.argv().contains("-O3")
    compile.argv().contains("-DEXPECTED_DEFINE")
    compile.argv().contains("-Itest/unit/test_rule/include")
    compile.inputs().contains_predicate(matching.file_basename_equals("consts.inc"))

    env.expect.that_target(target).action_named("FortranLinkTest").argv().contains(_LINKOPT)

# Scenario: env reaches the running test
# Given a test with a variable in env
# When Bazel runs the test
# Then the program sees that variable with that value
def _test_env_reaches_test_run(name):
    fortran_test(
        name = name,
        srcs = ["env_check.f90"],
        data = ["include/consts.inc"],
        env = _ENV,
        env_inherit = _ENV_INHERIT,
    )

# Scenario: a test declares env and env_inherit to Bazel
# Given a test with a variable in env, a $(location) value in env and a name in env_inherit
# When a rule reads the test's RunEnvironmentInfo
# Then the provider holds the variable and the path that $(location) expands to
# And the provider lists the name from env_inherit
def _test_env_is_in_run_environment_info(name):
    util.helper_target(
        fortran_test,
        name = name + "_subject",
        srcs = ["env_check.f90"],
        data = ["include/consts.inc"],
        env = _ENV,
        env_inherit = _ENV_INHERIT,
    )
    analysis_test(name = name, impl = _test_env_is_in_run_environment_info_impl, target = name + "_subject")

def _test_env_is_in_run_environment_info_impl(env, target):
    info = env.expect.that_target(target).provider(RunEnvironmentInfo)
    info.environment().contains_at_least({
        "CONSTS": "test/unit/test_rule/include/consts.inc",
        "RULES_FORTRAN_ENV_PROBE": "expected",
    })
    info.inherited_environment().contains_exactly(_ENV_INHERIT)

def test_rule_test_suite(name):
    """Test suite for the fortran_test rule.

    Args:
      name: name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _test_attrs_reach_actions,
            _test_env_reaches_test_run,
            _test_env_is_in_run_environment_info,
        ],
    )
