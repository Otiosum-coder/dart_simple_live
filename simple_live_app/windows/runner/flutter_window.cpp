#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "quit_trace.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             SingleInstance* single_instance, bool autostart)
    : project_(project), single_instance_(single_instance), autostart_(autostart) {}

FlutterWindow::~FlutterWindow() {
  TraceWindowsQuitPhase(L"FlutterWindow_destructor_enter");
  desktop_.reset();
  TraceWindowsQuitPhase(L"FlutterWindow_desktop_destroyed");
  flutter_controller_.reset();
  TraceWindowsQuitPhase(L"FlutterWindow_controller_destroyed");
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) return false;
  RECT frame = GetClientArea();
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) return false;

  // Register the lifecycle channel before Dart can await desktop.initialize.
  desktop_ = std::make_unique<WindowsDesktop>(GetHandle(),
      flutter_controller_->engine()->messenger(), single_instance_, autostart_);
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  flutter_controller_->engine()->SetNextFrameCallback([this]() {
    if (desktop_) desktop_->OnFirstFrame();
  });
  flutter_controller_->ForceRedraw();
  return true;
}

void FlutterWindow::OnDestroy() {
  TraceWindowsQuitPhase(L"FlutterWindow_OnDestroy_enter");
  desktop_.reset();
  TraceWindowsQuitPhase(L"FlutterWindow_OnDestroy_desktop_reset");
  flutter_controller_.reset();
  TraceWindowsQuitPhase(L"FlutterWindow_OnDestroy_controller_reset");
  Win32Window::OnDestroy();
  TraceWindowsQuitPhase(L"FlutterWindow_OnDestroy_return");
}

LRESULT FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                                     WPARAM const wparam,
                                     LPARAM const lparam) noexcept {
  if (message == WM_DESTROY) {
    TraceWindowsQuitPhase(L"FlutterWindow_WM_DESTROY_enter");
  }
  // Logoff/shutdown must bypass window_manager's close-to-tray prevention.
  if (desktop_) {
    const auto result = desktop_->HandleMessage(message, wparam, lparam);
    if (result) return *result;
  }
  if (flutter_controller_) {
    const auto result = flutter_controller_->HandleTopLevelWindowProc(
        hwnd, message, wparam, lparam);
    if (result) return *result;
  }
  if (message == WM_FONTCHANGE && flutter_controller_ &&
      flutter_controller_->engine()) {
    flutter_controller_->engine()->ReloadSystemFonts();
  }
  const auto result = Win32Window::MessageHandler(hwnd, message, wparam, lparam);
  if (message == WM_DESTROY) {
    TraceWindowsQuitPhase(L"FlutterWindow_WM_DESTROY_return");
  }
  return result;
}
