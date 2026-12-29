"""Unit tests for how a source's extension picks source form and preprocessing."""

load("@bazel_skylib//rules:build_test.bzl", "build_test")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "fortran_library")

_EXTENSIONS = [
    "F",
    "F03",
    "F08",
    "F90",
    "F95",
    "FOR",
    "FPP",
    "f",
    "f03",
    "f08",
    "f90",
    "f95",
    "for",
    "fpp",
]

def _lib(extension):
    """Name of the fixture library whose one source has this extension."""

    # upper/ and lower/ keep F90 and f90 apart on case-insensitive filesystems
    case = "upper" if extension.isupper() else "lower"
    return "source_forms_{}_{}".format(case, extension.lower())

# shared by the scenario of each extension and the build scenario
def _fixtures():
    for extension in _EXTENSIONS:
        lib = _lib(extension)
        write_file(
            name = lib + "_src",
            out = "{}/src.{}".format(lib, extension),
            # leading blanks make this valid in both fixed and free form
            content = [
                "      subroutine " + lib,
                "      end",
                "",
            ],
        )
        util.helper_target(
            fortran_library,
            name = lib,
            srcs = [lib + "_src"],
        )

# ----- then-steps, shared between scenarios -----

def _compile_line(env, target):
    return env.expect.that_target(target).action_named("FortranCompile").argv()

def _fixed_form(env, target):
    _compile_line(env, target).contains("-ffixed-form")
    _compile_line(env, target).not_contains("-ffree-form")

def _free_form(env, target):
    _compile_line(env, target).contains("-ffree-form")
    _compile_line(env, target).not_contains("-ffixed-form")

def _fixed_form_with_preprocessor(env, target):
    _fixed_form(env, target)
    _compile_line(env, target).contains("-cpp")

def _fixed_form_without_preprocessor(env, target):
    _fixed_form(env, target)
    _compile_line(env, target).not_contains("-cpp")

def _free_form_with_preprocessor(env, target):
    _free_form(env, target)
    _compile_line(env, target).contains("-cpp")

def _free_form_without_preprocessor(env, target):
    _free_form(env, target)
    _compile_line(env, target).not_contains("-cpp")

# ----- scenarios -----

# Scenario: a .F source compiles in fixed form with the preprocessor
# Given a library with a .F source
# When Bazel analyzes the library
# Then the compile line carries -ffixed-form and not -ffree-form
# And the compile line carries -cpp
def _test_upper_f_compiles_in_fixed_form_with_preprocessor(name):
    analysis_test(name = name, impl = _fixed_form_with_preprocessor, target = _lib("F"))

# Scenario: a .F03 source compiles in free form with the preprocessor
# Given a library with a .F03 source
# When Bazel analyzes the library
# Then the compile line carries -ffree-form and not -ffixed-form
# And the compile line carries -cpp
def _test_upper_f03_compiles_in_free_form_with_preprocessor(name):
    analysis_test(name = name, impl = _free_form_with_preprocessor, target = _lib("F03"))

# Scenario: a .F08 source compiles in free form with the preprocessor
# Given a library with a .F08 source
# When Bazel analyzes the library
# Then the compile line carries -ffree-form and not -ffixed-form
# And the compile line carries -cpp
def _test_upper_f08_compiles_in_free_form_with_preprocessor(name):
    analysis_test(name = name, impl = _free_form_with_preprocessor, target = _lib("F08"))

# Scenario: a .F90 source compiles in free form with the preprocessor
# Given a library with a .F90 source
# When Bazel analyzes the library
# Then the compile line carries -ffree-form and not -ffixed-form
# And the compile line carries -cpp
def _test_upper_f90_compiles_in_free_form_with_preprocessor(name):
    analysis_test(name = name, impl = _free_form_with_preprocessor, target = _lib("F90"))

# Scenario: a .F95 source compiles in free form with the preprocessor
# Given a library with a .F95 source
# When Bazel analyzes the library
# Then the compile line carries -ffree-form and not -ffixed-form
# And the compile line carries -cpp
def _test_upper_f95_compiles_in_free_form_with_preprocessor(name):
    analysis_test(name = name, impl = _free_form_with_preprocessor, target = _lib("F95"))

# Scenario: a .FOR source compiles in fixed form with the preprocessor
# Given a library with a .FOR source
# When Bazel analyzes the library
# Then the compile line carries -ffixed-form and not -ffree-form
# And the compile line carries -cpp
def _test_upper_for_compiles_in_fixed_form_with_preprocessor(name):
    analysis_test(name = name, impl = _fixed_form_with_preprocessor, target = _lib("FOR"))

# Scenario: a .FPP source compiles in fixed form with the preprocessor
# Given a library with a .FPP source
# When Bazel analyzes the library
# Then the compile line carries -ffixed-form and not -ffree-form
# And the compile line carries -cpp
def _test_upper_fpp_compiles_in_fixed_form_with_preprocessor(name):
    analysis_test(name = name, impl = _fixed_form_with_preprocessor, target = _lib("FPP"))

# Scenario: a .f source compiles in fixed form without the preprocessor
# Given a library with a .f source
# When Bazel analyzes the library
# Then the compile line carries -ffixed-form and not -ffree-form
# And the compile line has no -cpp
def _test_lower_f_compiles_in_fixed_form_without_preprocessor(name):
    analysis_test(name = name, impl = _fixed_form_without_preprocessor, target = _lib("f"))

# Scenario: a .f03 source compiles in free form without the preprocessor
# Given a library with a .f03 source
# When Bazel analyzes the library
# Then the compile line carries -ffree-form and not -ffixed-form
# And the compile line has no -cpp
def _test_lower_f03_compiles_in_free_form_without_preprocessor(name):
    analysis_test(name = name, impl = _free_form_without_preprocessor, target = _lib("f03"))

# Scenario: a .f08 source compiles in free form without the preprocessor
# Given a library with a .f08 source
# When Bazel analyzes the library
# Then the compile line carries -ffree-form and not -ffixed-form
# And the compile line has no -cpp
def _test_lower_f08_compiles_in_free_form_without_preprocessor(name):
    analysis_test(name = name, impl = _free_form_without_preprocessor, target = _lib("f08"))

# Scenario: a .f90 source compiles in free form without the preprocessor
# Given a library with a .f90 source
# When Bazel analyzes the library
# Then the compile line carries -ffree-form and not -ffixed-form
# And the compile line has no -cpp
def _test_lower_f90_compiles_in_free_form_without_preprocessor(name):
    analysis_test(name = name, impl = _free_form_without_preprocessor, target = _lib("f90"))

# Scenario: a .f95 source compiles in free form without the preprocessor
# Given a library with a .f95 source
# When Bazel analyzes the library
# Then the compile line carries -ffree-form and not -ffixed-form
# And the compile line has no -cpp
def _test_lower_f95_compiles_in_free_form_without_preprocessor(name):
    analysis_test(name = name, impl = _free_form_without_preprocessor, target = _lib("f95"))

# Scenario: a .for source compiles in fixed form without the preprocessor
# Given a library with a .for source
# When Bazel analyzes the library
# Then the compile line carries -ffixed-form and not -ffree-form
# And the compile line has no -cpp
def _test_lower_for_compiles_in_fixed_form_without_preprocessor(name):
    analysis_test(name = name, impl = _fixed_form_without_preprocessor, target = _lib("for"))

# Scenario: a .fpp source compiles in fixed form with the preprocessor
# Given a library with a .fpp source
# When Bazel analyzes the library
# Then the compile line carries -ffixed-form and not -ffree-form
# And the compile line carries -cpp
def _test_lower_fpp_compiles_in_fixed_form_with_preprocessor(name):
    analysis_test(name = name, impl = _fixed_form_with_preprocessor, target = _lib("fpp"))

# Scenario: every supported extension compiles
# Given one library per supported extension
# When Bazel builds every library
# Then the compiler accepts the flags Bazel picked for each source
def _test_every_extension_compiles(name):
    build_test(
        name = name,
        targets = [_lib(extension) for extension in _EXTENSIONS],
    )

def source_forms_test_suite(name):
    """Test suite for source form and preprocessing selection.

    Args:
      name: name of the test suite.
    """
    _fixtures()
    test_suite(
        name = name,
        tests = [
            _test_upper_f_compiles_in_fixed_form_with_preprocessor,
            _test_upper_f03_compiles_in_free_form_with_preprocessor,
            _test_upper_f08_compiles_in_free_form_with_preprocessor,
            _test_upper_f90_compiles_in_free_form_with_preprocessor,
            _test_upper_f95_compiles_in_free_form_with_preprocessor,
            _test_upper_for_compiles_in_fixed_form_with_preprocessor,
            _test_upper_fpp_compiles_in_fixed_form_with_preprocessor,
            _test_lower_f_compiles_in_fixed_form_without_preprocessor,
            _test_lower_f03_compiles_in_free_form_without_preprocessor,
            _test_lower_f08_compiles_in_free_form_without_preprocessor,
            _test_lower_f90_compiles_in_free_form_without_preprocessor,
            _test_lower_f95_compiles_in_free_form_without_preprocessor,
            _test_lower_for_compiles_in_fixed_form_without_preprocessor,
            _test_lower_fpp_compiles_in_fixed_form_with_preprocessor,
            _test_every_extension_compiles,
        ],
    )
