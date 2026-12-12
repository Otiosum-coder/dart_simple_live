cmake_minimum_required(VERSION 3.14)
project(simple_live_windows_native_tests LANGUAGES CXX)
add_executable(windows_native_test windows_native_test.cpp
  ../windows/runner/single_instance.cpp ../windows/runner/startup_registration.cpp)
target_compile_features(windows_native_test PRIVATE cxx_std_17)
target_compile_definitions(windows_native_test PRIVATE UNICODE _UNICODE NOMINMAX)
target_compile_options(windows_native_test PRIVATE /W4 /WX /wd4100 /utf-8)
target_include_directories(windows_native_test PRIVATE ../windows/runner)
target_link_libraries(windows_native_test PRIVATE advapi32 shell32 user32 dwmapi)
set(FLUTTER_TEST_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../windows/flutter/ephemeral")
target_sources(windows_native_test PRIVATE
  ../windows/runner/win32_window.cpp
  ../windows/runner/windows_desktop.cpp
  "${FLUTTER_TEST_ROOT}/cpp_client_wrapper/core_implementations.cc"
  "${FLUTTER_TEST_ROOT}/cpp_client_wrapper/standard_codec.cc")
target_include_directories(windows_native_test PRIVATE
  "${FLUTTER_TEST_ROOT}/cpp_client_wrapper/include" "${FLUTTER_TEST_ROOT}")
target_link_libraries(windows_native_test PRIVATE "${FLUTTER_TEST_ROOT}/flutter_windows.dll.lib")
add_custom_command(TARGET windows_native_test POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E copy_if_different
  "${FLUTTER_TEST_ROOT}/flutter_windows.dll" "$<TARGET_FILE_DIR:windows_native_test>")
enable_testing()
add_test(NAME windows_native_regression COMMAND windows_native_test)
