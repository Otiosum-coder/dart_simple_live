#ifndef RUNNER_WINDOW_MESSAGE_LOOP_H_
#define RUNNER_WINDOW_MESSAGE_LOOP_H_

#include <cstdlib>
#include "quit_trace.h"
#include "win32_window.h"

inline int RunWindowMessageLoop(Win32Window& window) {
  MSG message{};
  BOOL result;
  while ((result = ::GetMessage(&message, nullptr, 0, 0)) > 0) {
    ::TranslateMessage(&message);
    ::DispatchMessage(&message);
  }
  if (result == -1) {
    TraceWindowsQuitPhase(L"message_loop_getmessage_error");
    return EXIT_FAILURE;
  }
  TraceWindowsQuitPhase(L"message_loop_received_wm_quit");
  // WM_QUIT stops dispatch before Flutter and its plugins are torn down.
  // Retire the visible UI while its owning thread can still handle the hide.
  if (HWND hwnd = window.GetHandle(); hwnd && ::IsWindowVisible(hwnd)) {
    TraceWindowsQuitPhase(L"message_loop_hide_begin");
    ::ShowWindow(hwnd, SW_HIDE);
    TraceWindowsQuitPhase(L"message_loop_hide_end");
  }
  TraceWindowsQuitPhase(L"message_loop_return");
  return EXIT_SUCCESS;
}

#endif  // RUNNER_WINDOW_MESSAGE_LOOP_H_
