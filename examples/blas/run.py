#!/usr/bin/env python3
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0
"""runs a test program of BLAS, and fails if the program finds a fault. level 2 and 3 have an input file."""
import os
import subprocess
import sys

# windows starts a program by a path with backslashes only
binary, *inputs = [os.path.normpath(arg) for arg in sys.argv[1:]]

if inputs:
    # the first line names the file of the results, in quotes
    with open(inputs[0]) as f:
        output_file = f.readline().split("'")[1]
    # a program that dies at once leaves the file of an older run in place
    if os.path.exists(output_file):
        os.remove(output_file)
    with open(inputs[0]) as f:
        done = subprocess.run([binary], stdin=f)
    results = ''
    if os.path.exists(output_file):
        with open(output_file) as f:
            results = f.read()
else:
    done = subprocess.run([binary], stdout=subprocess.PIPE, text=True)
    results = done.stdout
print(results)

# the programs exit with 0 whatever they find. SUSPECT: a ratio over its limit
faults = ('FAIL', 'SUSPECT', 'NOT TESTED')
errors = [line.strip() for line in results.splitlines() if any(word in line for word in faults)]
if done.returncode != 0:
    errors.append(f"exit code {done.returncode}")
if inputs and 'END OF TESTS' not in results:
    errors.append("the program did not finish")
if not inputs:
    # each part of level 1 ends with PASS or FAIL
    parts = results.count('Test of subprogram')
    passed = results.count('- PASS -')
    if not 0 < parts == passed:
        errors.append(f"{passed} of {parts} parts passed")

for error in errors:
    print(f"ERROR: {error}")
sys.exit(1 if errors else 0)
