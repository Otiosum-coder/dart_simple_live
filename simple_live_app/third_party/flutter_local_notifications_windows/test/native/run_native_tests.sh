#!/usr/bin/env bash
# Run from the repository root in MSYS Bash. No source files are read or edited.
set -euo pipefail

task_cmake='/c/Program Files/Microsoft Visual Studio/2022/Community/Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/cmake.exe'
task_ctest='/c/Program Files/Microsoft Visual Studio/2022/Community/Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/ctest.exe'
task_source='simple_live_app/third_party/flutter_local_notifications_windows/test/native'
task_build='simple_live_app/build/windows-notification-native-tests'

run_command() {
  local phase="$1"
  shift
  local result=0
  "$@" || result=$?
  printf '%s exitcode=%s\n' "$phase" "$result"
  return "$result"
}

run_command configure "$task_cmake" -S "$task_source" -B "$task_build" -G 'Visual Studio 17 2022' -A x64
run_command build "$task_cmake" --build "$task_build" --config Release --clean-first --parallel 2
run_command ctest "$task_ctest" --test-dir "$task_build" -C Release --output-on-failure -V
