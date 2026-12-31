// Copyright 2025-2026 Minseo Park and contributors
// SPDX-License-Identifier: Apache-2.0

// passes while the limit holds: the dll buffers standard output on its own
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <string>

extern "C" void program_print();
extern "C" void program_flush();
extern "C" void dll_print();

// runs with standard output sent to the file at `path`
static int print_and_check(const std::string& path) {
    program_print();
    dll_print();
    program_print();
    program_flush();

    std::ifstream in(path);
    std::string line, seen;
    while (std::getline(in, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        seen += line + "\n";
    }
    if (seen.find("printed by the dll") != std::string::npos) {
        std::fprintf(stderr, "the program's flush wrote the dll's line: the limit is gone, "
                             "update docs/examples/interop.md\n%s", seen.c_str());
        return 1;
    }
    if (seen != "printed by the program\nprinted by the program\n") {
        std::fprintf(stderr, "setup: expected the program's two lines, got:\n%s", seen.c_str());
        return 1;
    }
    return 0;
}

int main(int argc, char** argv) {
    if (argc == 3 && std::string(argv[1]) == "--print-and-check") {
        return print_and_check(argv[2]);
    }

    // a file, not a console, so both copies of the runtime buffer what they print
    const char* tmp = std::getenv("TEST_TMPDIR");
    std::string path = std::string(tmp ? tmp : ".") + "/stdout.txt";
    std::string self = argv[0];
    for (std::string* name : {&path, &self}) {
        for (char& c : *name) {
            if (c == '/') c = '\\';
        }
    }
    // cmd strips the outer pair of quotes
    std::string command = "\"\"" + self + "\" --print-and-check \"" + path + "\" > \"" + path + "\"\"";
    return std::system(command.c_str()) == 0 ? 0 : 1;
}
