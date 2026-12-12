cmake_minimum_required(VERSION 3.14)
project(windows_notification_native_tests LANGUAGES CXX)

if(NOT WIN32 OR NOT MSVC)
  message(FATAL_ERROR "Native notification regression tests require Windows and MSVC")
endif()

add_executable(notification_native_tests
  notification_native_tests.cpp
  notification_fakes.hpp
  ../../src/ffi_api.cpp
  ../../src/plugin.cpp
  ../../src/utils.cpp
)
target_compile_features(notification_native_tests PRIVATE cxx_std_17)
target_compile_definitions(notification_native_tests PRIVATE FLNW_TESTING)
target_compile_options(notification_native_tests PRIVATE /W4 /EHsc)
target_include_directories(notification_native_tests PRIVATE ../../src)
target_link_libraries(notification_native_tests PRIVATE runtimeobject)

# Compile the real FFI and registration implementation, but replace only OS
# registration and interface acquisition. Tests execute real init/FFI logic.
enable_testing()
add_test(NAME notifications_native_regression COMMAND notification_native_tests)
set_tests_properties(notifications_native_regression PROPERTIES TIMEOUT 30)
