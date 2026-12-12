#ifndef RUNNER_WINDOWS_DESKTOP_H_
#define RUNNER_WINDOWS_DESKTOP_H_

#include <windows.h>
#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>
#include <optional>
#include <string>

#include "single_instance.h"
#include "startup_registration.h"

class WindowsDesktop {
 public:
  WindowsDesktop(HWND window, flutter::BinaryMessenger* messenger,
                 SingleInstance* instance, bool autostart,
                 StartupRegistration startup = StartupRegistration());
  ~WindowsDesktop();
  void OnFirstFrame();
  std::optional<LRESULT> HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  using Value = flutter::EncodableValue;
  using Map = flutter::EncodableMap;
  void HandleMethod(const flutter::MethodCall<Value>& call,
                    std::unique_ptr<flutter::MethodResult<Value>> result);
  bool CreateTray();
  void DestroyTray();
  void OpenTrayMenu();
  void RequestShow();
  void RequestSessionEnd();
  struct SessionEndState;
  void ShowWindowNow();
  void ApplyStartupVisibility();
  void Notify(const std::string& method, std::unique_ptr<Value> args = nullptr);
  Map StartupMap(const StartupState& state) const;

  HWND window_;
  SingleInstance* instance_;
  bool autostart_;
  bool first_frame_ = false;
  bool dart_ready_ = false;
  bool channel_ready_ = false;
  bool hide_on_ready_ = false;
  bool force_show_ = false;
  bool tray_ready_ = false;
  bool session_ending_ = false;
  bool tray_tip_shown_ = false;
  HICON icon_ = nullptr;
  UINT taskbar_created_ = 0;
  StartupRegistration startup_;
  std::unique_ptr<flutter::MethodChannel<Value>> channel_;
  std::shared_ptr<SessionEndState> session_end_;
};

#endif  // RUNNER_WINDOWS_DESKTOP_H_
