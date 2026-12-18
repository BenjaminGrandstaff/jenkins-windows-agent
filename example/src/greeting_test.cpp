#include <iostream>
#include "greeting.h"

int main() {
    int failures = 0;
    auto check = [&](const std::string& got, const std::string& want) {
        if (got != want) {
            std::cerr << "expected \"" << want << "\", got \"" << got << "\"\n";
            ++failures;
        }
    };
    check(greeting("Jenkins"), "Hello, Jenkins!");
    check(greeting(""), "Hello, world!");
    return failures == 0 ? 0 : 1;
}
