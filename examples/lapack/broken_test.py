# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0
"""the eigenvalue tests see a fault in lapack. @lapack_broken has two of them, see broken-eigenvalues.patch

usage: broken_test.py <runner> <test program> <its input> <the tests that must fail>
"""
import re
import subprocess
import sys

# Scenario: a wrong eigenvalue fails the suite
# Given a lapack whose sggev gives a wrong first eigenvalue when nobody asks for vectors
# When the sgd tests run
# Then the tests of sggev fail, with a count

# Scenario: a nan fails the suite
# Given a lapack whose sgeev gives a nan as first eigenvalue when nobody asks for vectors
# When the sed tests run
# Then the tests of sgeev fail, with a count

runner, program, source, tests = sys.argv[1:]
done = subprocess.run([sys.executable, runner, program, source], capture_output=True, text=True)
failed = re.search(tests + r":? +(\d+) out of +\d+ tests failed", done.stdout)
print("\n".join(line for line in done.stdout.splitlines() if "out of" in line or "passed the threshold" in line))
if done.returncode == 0 or not failed:
    print("FAIL: exit code %d, and no count of failed %s tests" % (done.returncode, tests))
    sys.exit(1)
