// Copyright 2025-2026 Minseo Park and contributors
// SPDX-License-Identifier: Apache-2.0

// the standard library headers make msvc record which c runtime this object wants
#include <cstdio>
#include <vector>

extern "C" double io_sum(int n, const double* values);

int main() {
    std::vector<double> values = {1.0, 2.0, 3.5};
    double total = io_sum(static_cast<int>(values.size()), values.data());
    if (total != 6.5) {
        std::printf("io_sum = %f, expected 6.5\n", total);
        return 1;
    }
    return 0;
}
