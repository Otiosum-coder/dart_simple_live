#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>

#include "flutter_window.h"
#include "single_instance.h"
#include "utils.h"
#include "window_message_loop.h"
#include "quit_trace.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  TraceWindowsQuitPhase(L"process_entry");
  std::vector<std::string> command_line_arguments = GetCommandLineArguments();
  const bool autostart = std::find(command_line_arguments.begin(),
      command_line_arguments.end(), "--autostart") != command_line_arguments.end();
  // Claim the per-user identity before Flutter/plugins/Hive open any app data.
  SingleInstance single_instance;
  const auto instance_result = single_instance.Start(autostart);
  if (instance_result == SingleInstance::Result::kForwarded) return EXIT_SUCCESS;
  if (instance_result != SingleInstance::Result::kPrimary) return EXIT_FAILURE;

  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }
  if (FAILED(::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) {
    MessageBoxW(nullptr, L"Windows 组件初始化失败，请重新启动 Simple Live。",
                L"Simple Live 启动失败", MB_OK | MB_ICONERROR);
    return EXIT_FAILURE;
  }

  TraceWindowsQuitPhase(L"com_initialized");
  int exit_code = EXIT_SUCCESS;
  {
    flutter::DartProject project(L"data");
    project.set_dart_entrypoint_arguments(std::move(command_line_arguments));
    FlutterWindow window(project, &single_instance, autostart);
    Win32Window::Point origin(10, 10);
    Win32Window::Size size(1280, 720);
    if (!window.Create(L"simple_live_app", origin, size)) {
      TraceWindowsQuitPhase(L"window_create_failed");
      MessageBoxW(nullptr, L"窗口初始化失败，请重新启动 Simple Live。",
                  L"Simple Live 启动失败", MB_OK | MB_ICONERROR);
      exit_code = EXIT_FAILURE;
    } else {
      TraceWindowsQuitPhase(L"window_created");
      window.SetQuitOnClose(true);
      TraceWindowsQuitPhase(L"message_loop_enter");
      exit_code = RunWindowMessageLoop(window);
      TraceWindowsQuitPhase(L"message_loop_returned_to_main");
    }
  }
  TraceWindowsQuitPhase(L"flutter_window_scope_destroyed");
  // Release Flutter/plugin COM users before the apartment is uninitialized.
  ::CoUninitialize();
  TraceWindowsQuitPhase(L"com_uninitialized");
  return exit_code;
}
