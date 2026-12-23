#!/usr/bin/env python3
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0
"""driver script to run BLAS tests with input redirection."""
import os
import sys
import subprocess

binary = sys.argv[1]
input_file = sys.argv[2]

# windows starts a program by a path with backslashes only
if os.name == 'nt':
    binary = os.path.normpath(binary)
    input_file = os.path.normpath(input_file)

# Parse output filename from input file (first line, quoted)
with open(input_file, 'r') as f:
    first_line = f.readline()
    output_file = first_line.split("'")[1]

with open(input_file, 'r') as f:
    subprocess.run([binary], stdin=f, check=True, text=True)

# Print test results
with open(output_file, 'r') as f:
    results = f.read()
print(results)

# the level 2 and 3 drivers exit with 0 whatever they find. SUSPECT: a ratio over its limit
if 'FAILED' in results or 'SUSPECT' in results or 'END OF TESTS' not in results:
    sys.exit(1)
