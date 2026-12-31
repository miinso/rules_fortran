# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0
"""what run.py says about a test program. python takes the place of the program, and its script that of the input."""
import os
import subprocess
import sys
import tempfile
import unittest

RUN = os.path.join(os.path.dirname(os.path.abspath(__file__)), "run.py")
PASSED = " All tests for CGE routines passed the threshold (  3653 tests run)"
END = " End of tests"


def judge(*lines, ending="pass"):
    """runs a program that prints these lines through run.py. returns if it passed, and the log"""
    script = "import os\nprint(%r, flush=True)\n%s\n" % ("\n".join(lines), ending)
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "input")
        with open(path, "w") as f:
            f.write(script)
        done = subprocess.run([sys.executable, RUN, sys.executable, path], capture_output=True, text=True)
    return done.returncode == 0, done.stdout + done.stderr


class RunTest(unittest.TestCase):
    # Scenario: a program that finds no fault passes
    # Given a program that prints its count and its last line
    # When the runner reads the output
    # Then the test passes
    def test_good(self):
        passed, log = judge(PASSED, END)
        self.assertTrue(passed, log)

    # Scenario: a program that dies does not pass
    # Given a program that stops with an error after its first results
    # When the runner reads the output
    # Then the test fails, and the log has the exit code
    def test_dies(self):
        passed, log = judge(PASSED, ending="os._exit(3)")
        self.assertFalse(passed, log)
        self.assertIn("did not finish, exit code 3", log)

    # Scenario: a program that ends early does not pass
    # Given a program that ends without an error, and without its last line
    # When the runner reads the output
    # Then the test fails, and the log says that the program did not finish
    def test_ends_early(self):
        passed, log = judge(PASSED)
        self.assertFalse(passed, log)
        self.assertIn("did not finish", log)

    # Scenario: a failure with a count fails the test
    # Given a program that prints that 3 of its tests failed
    # When the runner reads the output
    # Then the test fails, and the log has the count
    def test_count(self):
        passed, log = judge(" CGE:      3 out of   3653 tests failed to pass the threshold", END)
        self.assertFalse(passed, log)
        self.assertIn("Tests failed: 3", log)
        self.assertNotIn("tested nothing", log)

    # Scenario: a failure in words fails the test
    # Given a program that states a failure without a count
    # When the runner reads the output
    # Then the test fails, and the log has that line as an error
    def test_words(self):
        for line in (
            "Error in SLALN2: RMAX =   0.622E+07",
            "*** Error code from CGESV = 3",
            "SEC: 2 error messages recorded",
            "1 of 1 Tests FAILED",
            "Input parameter: Invalid input value",
            "DDRGES: S not in Schur form at eigenvalue      2.",
            "XYZ:  Unrecognized path name",
            "*** Invalid integer value in column  3 of input line:",
            "*** Invalid input  for GLM:  M =      6, P =      0, N =      5;",
            "SGE routines were not tested",
            "SLS driver routines were not tested",
            "*** Not enough matrix types on input line",
            "*** Invalid type request for SGE, type    99: must satisfy  1 <= type <=  11",
            "info is not zero = 2",
            "largest test error = 0.500E+02",
        ):
            with self.subTest(line=line):
                passed, log = judge(PASSED, line, END)
                self.assertFalse(passed, log)
                self.assertIn("ERROR: " + line, log)

    # Scenario: the last line of an input is not a skipped routine
    # Given a program that reads a blank line of its input, and says so with no name
    # When the runner reads the output
    # Then the test passes
    def test_blank_line_of_input(self):
        passed, log = judge(PASSED, "    routines were not tested", END)
        self.assertTrue(passed, log)

    # Scenario: a program that tests nothing does not pass
    # Given a program that comes to its last line without a count of tests
    # When the runner reads the output
    # Then the test fails, and the log says that nothing ran
    def test_nothing(self):
        for lines in ((), ("total number of examples tested = 0",)):
            with self.subTest(lines=lines):
                passed, log = judge(*lines, END)
                self.assertFalse(passed, log)
                self.assertIn("ERROR: the program tested nothing", log)

    # Scenario: a program that counts in words of its own passes
    # Given a program that counts examples, or that says that all passed
    # When the runner reads the output
    # Then the test passes
    def test_other_counts(self):
        for line in ("total number of examples tested =   13", ">>>> SGEDMD :: ALL TESTS PASSED."):
            with self.subTest(line=line):
                passed, log = judge(line, END)
                self.assertTrue(passed, log)

    # Scenario: a large error of the balance test does not fail it
    # Given a program that compares gebal with values of an old compiler
    # And a largest error over the limit
    # When the runner reads the output
    # Then the test passes, and the log says that the error does not count
    def test_balance(self):
        passed, log = judge(
            ".. test output of CGEBAL ..",
            "largest test error = 0.500E+02",
            "info is not zero = 0",
            "total number of examples tested = 13",
            END,
        )
        self.assertTrue(passed, log)
        self.assertIn("NOTE: not counted: largest test error = 0.500E+02", log)


if __name__ == "__main__":
    unittest.main()
