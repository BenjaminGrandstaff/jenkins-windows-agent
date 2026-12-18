#include "greeting.h"

std::string greeting(std::string_view name) {
    return "Hello, " + std::string(name.empty() ? "world" : name) + "!";
}

std::string compiler_description() {
#if defined(_MSC_VER)
    return "MSVC " + std::to_string(_MSC_VER);
#elif defined(__clang__)
    return "Clang " __clang_version__;
#elif defined(__GNUC__)
    return "GCC " __VERSION__;
#else
    return "an unknown compiler";
#endif
}
