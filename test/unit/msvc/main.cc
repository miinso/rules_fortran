// Copyright 2025-2026 Minseo Park and contributors
// SPDX-License-Identifier: Apache-2.0

#include <string>

extern "C" void greet();

int main() {
    std::string unused = "pulls in the c++ runtime";
    greet();
    return unused.empty();
}
