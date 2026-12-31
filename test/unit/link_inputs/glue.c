/* Copyright 2025-2026 Minseo Park and contributors
 * SPDX-License-Identifier: Apache-2.0 */

void only_glue(int *n);

int glue_fn(void) {
    int n = 0;
    only_glue(&n);
    return n;
}
