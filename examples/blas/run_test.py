# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0
"""what run.py says about a test program. python takes the place of the program, and its script that of the input."""
import os
import subprocess
import sys
import tempfile
import unittest

RUN = os.path.join(os.path.dirname(os.path.abspath(__file__)), "run.py")
PASSED = " SGEMV  PASSED THE COMPUTATIONAL TESTS (  3461 CALLS)"
END = " END OF TESTS"


def judge(*lines, ending="pass"):
    """runs a program that writes these lines to its file through run.py. returns if it passed, and the log"""
    # the first line of the input names the file of the results
    script = "'results.out'\nimport os\nopen('results.out', 'w').write(%r)\n%s\n" % ("\n".join(lines), ending)
    with tempfile.TemporaryDirectory() as tmp:
        with open(os.path.join(tmp, "input"), "w") as f:
            f.write(script)
        done = subprocess.run([sys.executable, RUN, sys.executable, "input"], cwd=tmp, capture_output=True, text=True)
    return done.returncode == 0, done.stdout + done.stderr


class RunTest(unittest.TestCase):
    # Scenario: a program that finds no fault passes
    # Given a program that writes its results and its last line
    # When the runner reads the results
    # Then the test passes
    def test_good(self):
        passed, log = judge(PASSED, END)
        self.assertTrue(passed, log)

    # Scenario: a program that dies does not pass
    # Given a program that stops with an error after its results
    # When the runner reads the results
    # Then the test fails
    def test_dies(self):
        passed, log = judge(PASSED, END, ending="os._exit(3)")
        self.assertFalse(passed, log)

    # Scenario: a program that ends early does not pass
    # Given a program that ends without an error, and without its last line
    # When the runner reads the results
    # Then the test fails
    def test_ends_early(self):
        passed, log = judge(PASSED)
        self.assertFalse(passed, log)

    # Scenario: a failure fails the test
    # Given a program that writes a failed call, or a ratio over its limit
    # When the runner reads the results
    # Then the test fails
    def test_failures(self):
        for line in (
            " ******* SGEMV  FAILED ON CALL NUMBER:",
            " SGEMV  COMPLETED THE COMPUTATIONAL TESTS ( 3461 CALLS) ******* BUT WITH MAXIMUM TEST RATIO   17.20 - SUSPECT *******",
        ):
            with self.subTest(line=line):
                passed, log = judge(PASSED, line, END)
                self.assertFalse(passed, log)


if __name__ == "__main__":
    unittest.main()
