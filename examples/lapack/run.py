#!/usr/bin/env python3
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0
"""Driver script to run LAPACK tests with input redirection."""
import os
import sys
import subprocess
import re

binary = sys.argv[1]
input_file = sys.argv[2]
output_file = sys.argv[3] if len(sys.argv) > 3 else None

# windows starts a program by a path with backslashes only
if os.name == 'nt':
    binary = os.path.normpath(binary)
    input_file = os.path.normpath(input_file)

# Run test with input file redirection
with open(input_file, 'r') as f_in:
    result = subprocess.run([binary], stdin=f_in, capture_output=True, text=True)

# Combine stdout and stderr
output = result.stdout + result.stderr

# Print test output
print(output)

# Save to output file if specified
if output_file:
    with open(output_file, 'w') as f_out:
        f_out.write(output)

# Parse results to determine pass/fail
# Look for "tests run" and "out of" patterns
tests_run = 0
tests_failed = 0
has_illegal = False
has_info_error = False

for line in output.split('\n'):
    # Count tests run: matches like "12345 tests run)"
    if 'run)' in line:
        match = re.search(r'(\d+)\s+tests?\s+run\)', line)
        if match:
            tests_run += int(match.group(1))
    # Count failures: matches like "3 out of"
    if 'out of' in line:
        match = re.search(r'(\d+)\s+out\s+of', line)
        if match:
            tests_failed += int(match.group(1))
    # Check for illegal operations
    if 'illegal' in line.lower():
        has_illegal = True
    # Check for INFO errors
    if ' INFO' in line:
        has_info_error = True

# Print summary
print("\n--- Summary ---")
print(f"Tests run: {tests_run}")
print(f"Tests failed: {tests_failed}")

# a crash leaves no failure line behind, so the program must also reach its end
finished = result.returncode == 0 and ('End of tests' in output or 'Test completed.' in output)
if not finished:
    print(f"ERROR: the program did not finish, exit code {result.returncode}")

# some failures have no count, the drivers only put them in words:
# "Error in SLALN2: RMAX = ...", "Error code from ...", "TESTS FAILED"
in_words = re.compile(
    r'Error in |Failure in |Error code from|Error\(s\)|error messages? recorded|failed the tests|failed test'
    r'|fail the threshold|inconsistent|Bits of error|FAILED|input errors|do not match|not in Schur form'
    # a program goes on after a line of its input that it does not know
    r'|Unrecognized path name|Invalid (input|integer) value|Invalid type request|Not enough matrix types'
    r'|Invalid input +for|[A-Z]{3} (driver )?routines were not tested'
    # the balance tests give numbers and no verdict
    r'|(info is not (0|zero)|ILO or IHI (is )?wrong) *= *[1-9]'
)
other_failures = [line.strip() for line in output.splitlines() if in_words.search(line)]
# the same for their largest error. 20 is our limit, upstream has none
largest = re.search(r'largest test error += +(\S+)', output)
if largest and 'GEBAL' in output:
    # its expected values are from before 3.6.0, https://github.com/Reference-LAPACK/lapack/issues/42
    print(f"NOTE: not counted: {largest.group(0)}")
elif largest and not float(largest.group(1).replace('D', 'E')) < 20:
    other_failures.append(largest.group(0))
# the balance tests count examples, and the dmd tests do not count
if tests_run + tests_failed == 0 and not re.search(r'examples tested += +[1-9]|ALL TESTS PASSED', output):
    other_failures.append("the program tested nothing")
for line in other_failures:
    print(f"ERROR: {line}")

# Return non-zero exit code if any failures
if tests_failed > 0 or has_illegal or has_info_error or other_failures or not finished:
    if has_illegal:
        print("ERROR: Illegal operation detected")
    if has_info_error:
        print("ERROR: INFO error detected")
    sys.exit(1)
