@echo off
rem Configure, build and test with MSVC. Usage: build.bat Release^|Debug
setlocal
set CONFIG=%~1
if "%CONFIG%"=="" set CONFIG=Release
cmake -S . -B build -G "Visual Studio 17 2022" -A x64 || exit /b 1
cmake --build build --config %CONFIG% --parallel || exit /b 1
ctest --test-dir build -C %CONFIG% --output-on-failure || exit /b 1
build\%CONFIG%\hello.exe Jenkins
