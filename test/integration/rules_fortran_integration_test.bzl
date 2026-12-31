# Copyright 2026 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# From bazelbuild/rules_cc, changed for rules_fortran:
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Integration test rule for rules_fortran.

Wraps a shell test that runs a nested Bazel invocation against rules_fortran
as an external consumer (see test_launcher.sh).
"""

load("@rules_shell//shell:sh_test.bzl", "sh_test")

def rules_fortran_integration_test(
        name,
        test_script,
        data = [],
        env = {},
        **kwargs):
    """Integration test for rules_fortran.

    Args:
        name: The name of the test.
        test_script: The shell script for the test.
        data: (optional) Additional data dependencies required for the test.
        env: (optional) Additional environment variables to pass to the test.
        **kwargs: Additional arguments to pass to the test target.
    """

    bazel_bin = "@local_bazel//:bazel"

    test_env = {
        "BAZEL_BINARY": "$(rlocationpath %s)" % bazel_bin,
        "TEST_RUNNER": "$(rlocationpath %s)" % test_script,
    }
    test_env.update(env)

    sh_test(
        name = name,
        srcs = [
            "//test/integration:test_launcher.sh",
        ],
        data = [
            bazel_bin,
            test_script,
            "//test:test_utils_sh",
            "//:srcs",
            "@rules_shell//shell/runfiles",
        ] + data,
        env = test_env,
        **kwargs
    )
