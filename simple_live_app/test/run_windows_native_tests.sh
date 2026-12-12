set -euo pipefail
cmake_tool='/c/Program Files/Microsoft Visual Studio/2022/Community/Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/cmake.exe'
ctest_tool='/c/Program Files/Microsoft Visual Studio/2022/Community/Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/ctest.exe'
"$cmake_tool" -S test -B build/windows_native_tests -G 'Visual Studio 17 2022' -A x64
"$cmake_tool" --build build/windows_native_tests --config Release --clean-first
"$ctest_tool" --test-dir build/windows_native_tests -C Release --output-on-failure
