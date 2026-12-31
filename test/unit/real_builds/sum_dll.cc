// Copyright 2025-2026 Minseo Park and contributors
// SPDX-License-Identifier: Apache-2.0

// built into a dll on windows. std::vector makes msvc record a c runtime here too
#include <vector>

extern "C" double io_sum(int n, const double* values);

#ifdef _WIN32
#define SUM_DLL_EXPORT __declspec(dllexport)
#else
#define SUM_DLL_EXPORT __attribute__((visibility("default")))
#endif

extern "C" SUM_DLL_EXPORT double sum_from_dll(int count) {
    std::vector<double> values(count, 1.5);
    return io_sum(count, values.data());
}
