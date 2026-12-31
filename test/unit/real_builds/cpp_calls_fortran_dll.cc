// Copyright 2025-2026 Minseo Park and contributors
// SPDX-License-Identifier: Apache-2.0

// calls fortran twice: through the dll, and through the copy linked into this test
#include <cstdio>
#include <vector>

extern "C" double io_sum(int n, const double* values);
extern "C" double sum_from_dll(int count);

int main() {
    double from_dll = sum_from_dll(4);
    if (from_dll != 6.0) {
        std::printf("sum_from_dll = %f, expected 6.0\n", from_dll);
        return 1;
    }
    std::vector<double> values = {1.0, 2.0, 3.5};
    double direct = io_sum(static_cast<int>(values.size()), values.data());
    if (direct != 6.5) {
        std::printf("io_sum = %f, expected 6.5\n", direct);
        return 1;
    }
    return 0;
}
