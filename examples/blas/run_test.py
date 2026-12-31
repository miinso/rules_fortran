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
PART = " Test of subprogram number  7            SNRM2"
PART_PASSED = "                                    ----- PASS -----"
PART_FAILED = "                                       FAIL"


def judge(*lines, ending="pass"):
    """runs a program that writes these lines to its file through run.py. returns if it passed, and the log"""
    # the first line of the input names the file of the results
    script = "'results.out'\nimport os\nopen('results.out', 'w').write(%r)\n%s\n" % ("\n".join(lines), ending)
    with tempfile.TemporaryDirectory() as tmp:
        with open(os.path.join(tmp, "input"), "w") as f:
            f.write(script)
        done = subprocess.run([sys.executable, RUN, sys.executable, "input"], cwd=tmp, capture_output=True, text=True)
    return done.returncode == 0, done.stdout + done.stderr


def judge_level_1(*lines, ending="pass"):
    """the same for a program of level 1. it has no input and prints its results"""
    script = "import os\nprint(%r, flush=True)\n%s\n" % ("\n".join(lines), ending)
    done = subprocess.run([sys.executable, RUN, sys.executable], input=script, capture_output=True, text=True)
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
    # Then the test fails, and the log has the exit code
    def test_dies(self):
        passed, log = judge(PASSED, END, ending="os._exit(3)")
        self.assertFalse(passed, log)
        self.assertIn("ERROR: exit code 3", log)

    # Scenario: a program that dies at once says so
    # Given a program that stops before it opens the file of its results
    # And the file of an older run in the same folder
    # When the runner looks for the results
    # Then the test fails, and the log has the exit code and nothing of the older run
    def test_dies_at_once(self):
        script = "'results.out'\nimport os\nos._exit(3)\n"
        for old in (None, PASSED + "\n" + END):
            with self.subTest(old=old), tempfile.TemporaryDirectory() as tmp:
                with open(os.path.join(tmp, "input"), "w") as f:
                    f.write(script)
                if old:
                    with open(os.path.join(tmp, "results.out"), "w") as f:
                        f.write(old)
                done = subprocess.run(
                    [sys.executable, RUN, sys.executable, "input"], cwd=tmp, capture_output=True, text=True
                )
                self.assertEqual(done.returncode, 1, done.stderr)
                self.assertIn("ERROR: exit code 3", done.stdout)
                self.assertNotIn("SGEMV", done.stdout)

    # Scenario: a program that ends early does not pass
    # Given a program that ends without an error, and without its last line
    # When the runner reads the results
    # Then the test fails, and the log says that the program did not finish
    def test_ends_early(self):
        passed, log = judge(PASSED)
        self.assertFalse(passed, log)
        self.assertIn("ERROR: the program did not finish", log)

    # Scenario: a failure fails the test
    # Given a program that writes a failed call, a ratio over its limit, or a routine that it left out
    # When the runner reads the results
    # Then the test fails, and the log has that line as an error
    def test_failures(self):
        for line in (
            " ******* SGEMV  FAILED ON CALL NUMBER:",
            " SGEMV  COMPLETED THE COMPUTATIONAL TESTS ( 3461 CALLS) ******* BUT WITH MAXIMUM TEST RATIO   17.20 - SUSPECT *******",
            " SGEMV  WAS NOT TESTED",
        ):
            with self.subTest(line=line):
                passed, log = judge(PASSED, line, END)
                self.assertFalse(passed, log)
                self.assertIn("ERROR: " + line.strip(), log)

    # Scenario: a program of level 1 that finds no fault passes
    # Given a program of level 1 that prints PASS for each of its parts
    # When the runner reads the output
    # Then the test passes
    def test_level_1_good(self):
        passed, log = judge_level_1(PART, PART_PASSED, PART, PART_PASSED)
        self.assertTrue(passed, log)

    # Scenario: a failed part of level 1 fails the test
    # Given a program of level 1 that ends without an error
    # And prints FAIL for a part, with or without a PASS below it
    # When the runner reads the output
    # Then the test fails, and the log does not say that all parts passed
    def test_level_1_failure(self):
        for lines in ((PART, PART_FAILED), (PART, PART_FAILED, PART_PASSED)):
            with self.subTest(lines=lines):
                passed, log = judge_level_1(PART, PART_PASSED, *lines)
                self.assertFalse(passed, log)
                self.assertIn("ERROR: FAIL", log)
                self.assertNotIn("2 of 2 parts passed", log)

    # Scenario: a program of level 1 that stops early does not pass
    # Given a program of level 1 that dies, prints nothing, or leaves a part without a result
    # When the runner reads the output
    # Then the test fails, and the log says why
    def test_level_1_stops_early(self):
        for lines, ending, why in (
            ((PART, PART_PASSED), "os._exit(3)", "exit code 3"),
            ((), "pass", "0 of 0 parts passed"),
            ((PART, PART_PASSED, PART), "pass", "1 of 2 parts passed"),
        ):
            with self.subTest(lines=lines, ending=ending):
                passed, log = judge_level_1(*lines, ending=ending)
                self.assertFalse(passed, log)
                self.assertIn(why, log)


if __name__ == "__main__":
    unittest.main()
