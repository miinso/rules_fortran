#include <string>

extern "C" void greet();

int main() {
    std::string unused = "pulls in the c++ runtime";
    greet();
    return unused.empty();
}
