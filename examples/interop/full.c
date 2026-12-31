/* Copyright 2025-2026 Minseo Park and contributors
 * SPDX-License-Identifier: Apache-2.0 */

#include <lapacke.h>
#include <stdio.h>

int main() {
    float A[9] = {1, 2, 3, 4, 5, 6, 7, 8, 10};
    int ipiv[3];
    int info = LAPACKE_sgetrf(LAPACK_COL_MAJOR, 3, 3, A, 3, ipiv);

    printf(info ? "FAIL\n" : "OK\n");
    for (int i = 0; i < 9; i++)
        printf("%8.2f%c", A[i], (i+1)%3 ? ' ' : '\n');
    return info;
}
