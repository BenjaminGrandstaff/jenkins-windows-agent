cmake_minimum_required(VERSION 3.20)
project(hello_windows LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(greeting src/greeting.cpp)
target_include_directories(greeting PUBLIC src)

add_executable(hello src/main.cpp)
target_link_libraries(hello PRIVATE greeting)

enable_testing()
add_executable(greeting_test src/greeting_test.cpp)
target_link_libraries(greeting_test PRIVATE greeting)
add_test(NAME greeting_test COMMAND greeting_test)
add_test(NAME hello_runs COMMAND hello Jenkins)
