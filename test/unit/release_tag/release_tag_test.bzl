# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for reading a flang-releases tag."""

load("@rules_testing//lib:analysis_test.bzl", "test_suite")
load("@rules_testing//lib:unit_test.bzl", "unit_test")
load("//fortran/private:release_tag.bzl", "llvm_version", "release_tag")

# Scenario: a plain tag names its llvm version
# Given the tags v21.1.8, 21.1.8 and v22.1.0-rc1
# When the rules read the llvm version from each tag
# Then each tag gives its version without the leading v
def _test_plain_tag_names_its_llvm_version(name):
    unit_test(name = name, impl = _plain_tag_names_its_llvm_version)

def _plain_tag_names_its_llvm_version(env):
    env.expect.that_str(llvm_version("v21.1.8")).equals("21.1.8")
    env.expect.that_str(llvm_version("21.1.8")).equals("21.1.8")
    env.expect.that_str(llvm_version("v22.1.0-rc1")).equals("22.1.0-rc1")

# Scenario: a second build keeps the llvm version of the first
# Given the tags v21.1.8.bcr.1 and v21.1.8.bcr.12
# When the rules read the llvm version from each tag
# Then both give 21.1.8, with no suffix
def _test_second_build_keeps_llvm_version(name):
    unit_test(name = name, impl = _second_build_keeps_llvm_version)

def _second_build_keeps_llvm_version(env):
    env.expect.that_str(llvm_version("v21.1.8.bcr.1")).equals("21.1.8")
    env.expect.that_str(llvm_version("v21.1.8.bcr.12")).equals("21.1.8")

# Scenario: a version without its v names the same release
# Given the versions 21.1.8, 21.1.8.bcr.1 and v21.1.8
# When the rules look for the release tag of each
# Then the tags are v21.1.8, v21.1.8.bcr.1 and v21.1.8
def _test_version_without_v_names_the_release(name):
    unit_test(name = name, impl = _version_without_v_names_the_release)

def _version_without_v_names_the_release(env):
    env.expect.that_str(release_tag("21.1.8")).equals("v21.1.8")
    env.expect.that_str(release_tag("21.1.8.bcr.1")).equals("v21.1.8.bcr.1")
    env.expect.that_str(release_tag("v21.1.8")).equals("v21.1.8")

def release_tag_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_plain_tag_names_its_llvm_version,
            _test_second_build_keeps_llvm_version,
            _test_version_without_v_names_the_release,
        ],
    )
