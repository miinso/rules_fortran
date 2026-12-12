"""Unit tests for preprocessor conditions in the sources of one target.

every library here lists its srcs against their dependency order, and holds a
module or a use on a branch that the macros turn off. the scan has to read
conditions the way the compiler does, or the build stops with a false
duplicate, a false cycle or a module that is not there yet.
"""

load("@bazel_skylib//rules:build_test.bzl", "build_test")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "TestingAspectInfo", "util")
load("//fortran:defs.bzl", "fortran_library")

def _builds(name, **kwargs):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        **kwargs
    )
    build_test(name = name, targets = [name + "_lib"])

# Scenario: a module with one variant per branch
# Given two sources that each define module impl, one under #ifdef USE_A, one under #ifndef USE_A
# And the library defines USE_A
# When Bazel builds the library
# Then the build passes, with no duplicate module
def _test_variants_behind_a_define(name):
    _builds(
        name,
        srcs = [
            "variants/user.F90",
            "variants/impl_a.F90",
            "variants/impl_b.F90",
        ],
        defines = ["USE_A"],
    )

# Scenario: a block under #if 0
# Given a source that keeps an old copy of module kept under #if 0
# And another source that defines kept
# When Bazel builds the library
# Then the build passes, with no duplicate module
def _test_module_under_if_zero(name):
    _builds(
        name,
        srcs = [
            "if_zero/user.F90",
            "if_zero/old.F90",
            "if_zero/kept.F90",
        ],
    )

# Scenario: a use that only another compiler's branch holds
# Given module a with `use b` under #ifdef __INTEL_COMPILER, and module b that uses a
# When Bazel builds the library
# Then the build passes, with no cycle: the compiler says that name is no macro
def _test_use_under_another_compilers_macro(name):
    _builds(
        name,
        srcs = [
            "other_compiler_cycle/b.F90",
            "other_compiler_cycle/a.F90",
        ],
    )

# Scenario: a use under the macro of the compiler in use
# Given a source that uses kinds_gnu under #ifdef __GFORTRAN__ and kinds_other otherwise
# And the library lists that source first
# When Bazel builds the library
# Then Bazel builds the module that this compiler reads before the source
def _test_use_under_this_compilers_macro(name):
    _builds(
        name,
        srcs = [
            "this_compiler_use/user.F90",
            "this_compiler_use/kinds_gnu.F90",
            "this_compiler_use/kinds_other.F90",
        ],
    )

# Scenario: a module named through a macro
# Given a source with `use BACKEND`, and the library defines BACKEND=backend_fast
# And the library lists that source before the one that defines backend_fast
# When Bazel builds the library
# Then Bazel builds backend_fast before the source
def _test_use_of_a_macro_name(name):
    _builds(
        name,
        srcs = [
            "macro_use/user.F90",
            "macro_use/fast.F90",
        ],
        defines = ["BACKEND=backend_fast"],
    )

# Scenario: conditions with operators and values
# Given variants of module solver under #if defined(A) && !defined(B), #elif VERSION >= 3 and #else
# And the library defines A and VERSION=3
# When Bazel builds the library
# Then the build passes: only the first variant counts
def _test_conditions_with_operators(name):
    _builds(
        name,
        srcs = [
            "expressions/user.F90",
            "expressions/solver_1.F90",
            "expressions/solver_2.F90",
        ],
        defines = [
            "A",
            "VERSION=3",
        ],
    )

# Scenario: a macro that a header defines
# Given a header with #define HAVE_FAST, included by two sources
# And each source defines module engine, one under #ifdef HAVE_FAST, one under #ifndef HAVE_FAST
# When Bazel builds the library
# Then the build passes, with no duplicate module
def _test_macro_from_a_header(name):
    _builds(
        name,
        srcs = [
            "header_define/user.F90",
            "header_define/engine_fast.F90",
            "header_define/engine_slow.F90",
        ],
        hdrs = ["header_define/config.h"],
    )

# Scenario: a macro that the compiler sets for an option
# Given variants of module threads under #ifdef _OPENMP and #ifndef _OPENMP
# And the library has copts = ["-fopenmp"]
# When Bazel builds the library
# Then the build passes: the compiler says _OPENMP is a macro under that option
def _test_macro_of_a_compiler_option(name):
    _builds(
        name,
        srcs = [
            "openmp_macro/user.F90",
            "openmp_macro/threads_omp.F90",
            "openmp_macro/threads_serial.F90",
        ],
        copts = ["-fopenmp"],
    )

# Scenario: fixed form with a condition and a continued use
# Given a fixed-form .F source with a use continued in column 6, under #ifdef WITH_IO
# And a second definition of module io_mod under #ifndef WITH_IO
# And the library defines WITH_IO
# When Bazel builds the library
# Then Bazel builds io_mod before the source, with no duplicate module
def _test_fixed_form_condition(name):
    _builds(
        name,
        srcs = [
            "fixed_form/user.F",
            "fixed_form/io.F",
            "fixed_form/io_stub.F",
        ],
        defines = ["WITH_IO"],
    )

# Scenario: a Fortran include line in a preprocessed source
# Given a source that includes body.inc with a Fortran include line, and body.inc uses module base
# And the library lists that source before the one that defines base
# When Bazel builds the library
# Then Bazel builds base before the source
def _test_fortran_include_in_preprocessed_source(name):
    _builds(
        name,
        srcs = [
            "fortran_include/user.F90",
            "fortran_include/base.F90",
        ],
        hdrs = ["fortran_include/body.inc"],
    )

# Scenario: a macro defined and tested in one file
# Given a source with #define LOCAL_FAST, then module pick under #ifdef LOCAL_FAST
# And another source that defines pick under #ifdef NEVER_SET
# When Bazel builds the library
# Then the build passes, with no duplicate module
def _test_define_in_the_file(name):
    _builds(
        name,
        srcs = [
            "local_define/user.F90",
            "local_define/pick.F90",
            "local_define/pick_other.F90",
        ],
    )

# Scenario: a macro with an argument in a condition
# Given module gate under #if AT_LEAST(3), with AT_LEAST(x) defined in the file
# And a second definition of gate under #if !AT_LEAST(3)
# And the library defines VERSION=4
# When Bazel builds the library
# Then the build passes, with no duplicate module
def _test_macro_with_an_argument(name):
    _builds(
        name,
        srcs = [
            "function_macro/user.F90",
            "function_macro/gate_new.F90",
            "function_macro/gate_old.F90",
        ],
        defines = ["VERSION=4"],
    )

_NAMES = "FortranMacroNames"
_PROBE = "FortranMacroProbe"

def _mnemonics(target):
    return [
        action.mnemonic
        for action in target[TestingAspectInfo].actions
        if action.mnemonic in (_NAMES, _PROBE)
    ]

# Scenario: one compiler run asks about macros
# Given a library of three preprocessed sources, with a define and a copt
# When Bazel analyzes the library
# Then the library has one action that reads the conditions and one that asks the compiler
# And the compiler's command has -E, the define and the copt
def _test_one_probe_for_preprocessed_sources(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = [
            "variants/user.F90",
            "variants/impl_a.F90",
            "variants/impl_b.F90",
        ],
        copts = ["-fopenmp"],
        defines = ["USE_A"],
    )
    analysis_test(name = name, impl = _test_one_probe_for_preprocessed_sources_impl, target = name + "_lib")

def _test_one_probe_for_preprocessed_sources_impl(env, target):
    env.expect.that_collection(_mnemonics(target), expr = "macro actions").contains_exactly([_NAMES, _PROBE])
    env.expect.that_target(target).action_named(_PROBE).argv().contains_at_least(["-E", "-DUSE_A", "-fopenmp"])

# Scenario: a library with no preprocessed source
# Given a library of two .f90 sources
# When Bazel analyzes the library
# Then the library has no action that asks the compiler about macros
def _test_no_probe_without_preprocessed_sources(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = [
            "plain/b.f90",
            "plain/a.f90",
        ],
    )
    analysis_test(name = name, impl = _test_no_probe_without_preprocessed_sources_impl, target = name + "_lib")

def _test_no_probe_without_preprocessed_sources_impl(env, target):
    env.expect.that_collection(_mnemonics(target), expr = "macro actions").contains_exactly([])

def conditions_test_suite(name):
    """Test suite for preprocessor conditions in the sources of one target.

    Args:
      name: name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _test_variants_behind_a_define,
            _test_module_under_if_zero,
            _test_use_under_another_compilers_macro,
            _test_use_under_this_compilers_macro,
            _test_use_of_a_macro_name,
            _test_conditions_with_operators,
            _test_macro_from_a_header,
            _test_macro_of_a_compiler_option,
            _test_fixed_form_condition,
            _test_fortran_include_in_preprocessed_source,
            _test_define_in_the_file,
            _test_macro_with_an_argument,
            _test_one_probe_for_preprocessed_sources,
            _test_no_probe_without_preprocessed_sources,
        ],
    )
