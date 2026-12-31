/* Copyright 2025-2026 Minseo Park and contributors */
/* SPDX-License-Identifier: Apache-2.0 */

static const int table[] = {2, 3, 5, 7};

/* without pic, x86_64 code holds the 32 bit address of the table */
int table_entry(int i) { return table[i]; }
