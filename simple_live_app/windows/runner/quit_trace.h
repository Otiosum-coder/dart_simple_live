#ifndef RUNNER_QUIT_TRACE_H_
#define RUNNER_QUIT_TRACE_H_

#include <windows.h>

#include <cwchar>

// Diagnostic-build-only shutdown trace. It is independent of the buffered Dart
// IOSink log and records only timestamps, PID, and phase labels; it does not
// force a disk flush, keeping instrumentation latency low.
inline void TraceWindowsQuitPhase(const wchar_t* phase) noexcept {
  wchar_t temp_path[MAX_PATH]{};
  const DWORD temp_length = GetTempPathW(MAX_PATH, temp_path);
  if (temp_length == 0 || temp_length >= MAX_PATH) return;

  wchar_t path[MAX_PATH + 64]{};
  if (_snwprintf_s(path, _countof(path), _TRUNCATE,
                   L"%lsSimpleLive-QuitTrace-13149.log", temp_path) < 0) {
    return;
  }
  HANDLE file = CreateFileW(path, FILE_APPEND_DATA,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
      OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return;

  SYSTEMTIME now{};
  GetLocalTime(&now);
  wchar_t line[512]{};
  const int length = swprintf_s(
      line, _countof(line),
      L"%04u-%02u-%02u %02u:%02u:%02u.%03u pid=%lu tick=%llu %ls\r\n",
      now.wYear, now.wMonth, now.wDay, now.wHour, now.wMinute, now.wSecond,
      now.wMilliseconds, GetCurrentProcessId(),
      static_cast<unsigned long long>(GetTickCount64()), phase);
  if (length > 0) {
    DWORD bytes_written = 0;
    WriteFile(file, line, static_cast<DWORD>(length * sizeof(wchar_t)),
              &bytes_written, nullptr);
  }
  CloseHandle(file);
}

#endif  // RUNNER_QUIT_TRACE_H_
