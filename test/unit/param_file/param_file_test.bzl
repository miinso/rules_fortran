# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for arguments in a param file."""

load("@rules_testing//lib:analysis_test.bzl", "test_suite")
load("@rules_testing//lib:unit_test.bzl", "unit_test")
load("//fortran/private:param_file.bzl", "param_file_arg")

# Scenario: a plain argument stays as it is
# Given arguments without a blank, a quote or a backslash
# When the rules write them for a param file
# Then each one is unchanged
def _test_plain_argument_stays(name):
    unit_test(name = name, impl = _plain_argument_stays)

def _plain_argument_stays(env):
    for arg in ["-O2", "-DLIMIT=10", "-Wl,-rpath,$ORIGIN/app_solibs", "a/b.f90"]:
        env.expect.that_str(param_file_arg(arg)).equals(arg)

# Scenario: an argument with a blank stays one argument
# Given arguments with a space and with a tab
# When the rules write them for a param file
# Then a backslash is in front of each blank
def _test_blank_does_not_split(name):
    unit_test(name = name, impl = _blank_does_not_split)

def _blank_does_not_split(env):
    env.expect.that_str(param_file_arg("-Ia dir/b")).equals("-Ia\\ dir/b")
    env.expect.that_str(param_file_arg("a\tb")).equals("a\\\tb")

# Scenario: an argument keeps its line breaks
# Given an argument with a line break
# When the rules write it for a param file
# Then the line break is inside quotes, because gcc 15 drops one after a backslash
def _test_line_breaks_stay(name):
    unit_test(name = name, impl = _line_breaks_stay)

def _line_breaks_stay(env):
    env.expect.that_str(param_file_arg("a\nb")).equals("a'\n'b")

# Scenario: an argument keeps its quotes
# Given arguments with double quotes and with an apostrophe
# When the rules write them for a param file
# Then a backslash is in front of each quote
def _test_quotes_stay(name):
    unit_test(name = name, impl = _quotes_stay)

def _quotes_stay(env):
    env.expect.that_str(param_file_arg('-DNAME="x"')).equals('-DNAME=\\"x\\"')
    env.expect.that_str(param_file_arg("-DNAME='x'")).equals("-DNAME=\\'x\\'")

# Scenario: an argument keeps its backslashes
# Given an argument with a backslash inside and one at its end
# When the rules write it for a param file
# Then each backslash is there twice, and no other character changes
def _test_backslashes_stay(name):
    unit_test(name = name, impl = _backslashes_stay)

def _backslashes_stay(env):
    env.expect.that_str(param_file_arg("-IC:\\include\\")).equals("-IC:\\\\include\\\\")

# Scenario: an empty argument stays an argument
# Given an empty argument
# When the rules write it for a param file
# Then it is a pair of quotes, not an empty line
def _test_empty_argument_stays(name):
    unit_test(name = name, impl = _empty_argument_stays)

def _empty_argument_stays(env):
    env.expect.that_str(param_file_arg("")).equals("''")

def param_file_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_plain_argument_stays,
            _test_blank_does_not_split,
            _test_line_breaks_stay,
            _test_quotes_stay,
            _test_backslashes_stay,
            _test_empty_argument_stays,
        ],
    )
