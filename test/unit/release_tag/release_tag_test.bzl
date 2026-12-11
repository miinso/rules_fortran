"""Unit tests for reading a flang-releases tag."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//fortran/private:release_tag.bzl", "llvm_version")

# Scenario: a plain tag names its llvm version
#   Given the tag v21.1.8
#   When the rules build an archive name from it
#   Then the name carries 21.1.8
#
# Scenario: a second build keeps the archive name of the first
#   Given the tag v21.1.8.bcr.1
#   When the rules build an archive name from it
#   Then the name carries 21.1.8, with no suffix
def _llvm_version_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "21.1.8", llvm_version("v21.1.8"))
    asserts.equals(env, "21.1.8", llvm_version("21.1.8"))
    asserts.equals(env, "21.1.8", llvm_version("v21.1.8.bcr.1"))
    asserts.equals(env, "21.1.8", llvm_version("v21.1.8.bcr.12"))
    asserts.equals(env, "22.1.0-rc1", llvm_version("v22.1.0-rc1"))
    return unittest.end(env)

_llvm_version_test = unittest.make(_llvm_version_test_impl)

def release_tag_test_suite(name):
    unittest.suite(name, _llvm_version_test)
