#include <windows.h>

#include <functional>
#include <iostream>
#include <memory>
#include <utility>
#include <string>
#include <vector>

#include "window_message_loop.h"
#include "single_instance.h"
#include "startup_registration.h"
#include "windows_desktop.h"
#include <flutter/standard_method_codec.h>

namespace {
int failures = 0;
void Check(bool passed, const char* label) {
  std::cout << (passed ? "PASS " : "FAIL ") << label << std::endl;
  if (!passed) ++failures;
}

bool TakeQuitMessage(WPARAM expected_exit_code) {
  MSG message{};
  return PeekMessageW(&message, nullptr, WM_QUIT, WM_QUIT, PM_REMOVE) &&
         message.message == WM_QUIT && message.wParam == expected_exit_code;
}

bool RunSecondary(const std::wstring& identity, bool autostart) {
  const auto executable = StartupRegistration::ExecutablePath();
  auto command = L"\"" + executable + L"\" --secondary " + identity +
                 (autostart ? L" --autostart" : L"");
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION process{};
  if (!CreateProcessW(executable.c_str(), command.data(), nullptr, nullptr, FALSE,
                      CREATE_NO_WINDOW, nullptr, nullptr, &startup, &process)) return false;
  CloseHandle(process.hThread);
  const auto deadline = GetTickCount64() + 6000;
  while (WaitForSingleObject(process.hProcess, 0) == WAIT_TIMEOUT &&
         GetTickCount64() < deadline) {
    MsgWaitForMultipleObjects(1, &process.hProcess, FALSE, 100, QS_ALLINPUT);
    MSG message;
    while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
      TranslateMessage(&message);
      DispatchMessageW(&message);
    }
  }
  DWORD result = 1;
  GetExitCodeProcess(process.hProcess, &result);
  if (result == STILL_ACTIVE) {
    // This is the exact process created above, never a user application.
    TerminateProcess(process.hProcess, 90);
    WaitForSingleObject(process.hProcess, 2000);
  }
  CloseHandle(process.hProcess);
  return result == 0;
}

StartupRegistration TestRegistration() {
  return StartupRegistration(StartupRegistration::ExecutablePath(),
      L"Software\\SimpleLiveNativeTests\\" + std::to_wstring(GetCurrentProcessId()),
      L"DesktopStartup");
}

// A private off-screen HWND delivers a delayed reply through DispatchMessage,
// not a worker shortcut or a real Flutter/application window.
class PumpWindow {
 public:
  explicit PumpWindow(std::function<void()> action) : action_(std::move(action)) {
    WNDCLASSW window_class{};
    window_class.lpfnWndProc = WindowProc;
    window_class.hInstance = GetModuleHandleW(nullptr);
    window_class.lpszClassName = L"SimpleLiveNativeSessionEndTest";
    RegisterClassW(&window_class);
    window_ = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
        window_class.lpszClassName, L"Session end regression", WS_POPUP,
        10000, 10000, 160, 80, nullptr, nullptr, window_class.hInstance, this);
  }
  ~PumpWindow() {
    if (window_) DestroyWindow(window_);
  }
  HWND window() const { return window_; }
  bool After(UINT delay_ms) const {
    return window_ && SetTimer(window_, 1, delay_ms, nullptr) != 0;
  }

 private:
  static LRESULT CALLBACK WindowProc(HWND window, UINT message,
                                    WPARAM wparam, LPARAM lparam) {
    if (message == WM_NCCREATE) {
      const auto create = reinterpret_cast<CREATESTRUCTW*>(lparam);
      SetWindowLongPtrW(window, GWLP_USERDATA,
          reinterpret_cast<LONG_PTR>(create->lpCreateParams));
    }
    const auto self = reinterpret_cast<PumpWindow*>(
        GetWindowLongPtrW(window, GWLP_USERDATA));
    if (message == WM_TIMER && self) {
      KillTimer(window, wparam);
      self->action_();
      return 0;
    }
    return DefWindowProcW(window, message, wparam, lparam);
  }
  HWND window_ = nullptr;
  std::function<void()> action_;
};

class TestMessenger : public flutter::BinaryMessenger {
 public:
  mutable std::vector<std::string> events;
  bool defer_session_end = false;
  bool session_end_cleaned = true;
  mutable std::vector<flutter::BinaryReply> session_replies;
  void Send(const std::string& channel, const uint8_t* message, size_t size,
            flutter::BinaryReply reply = nullptr) const override {
    const auto call = flutter::StandardMethodCodec::GetInstance().DecodeMethodCall(message, size);
    if (call) events.push_back(call->method_name());
    const bool session_end = call && call->method_name() == "sessionEndRequested";
    if (session_end && defer_session_end) {
      session_replies.push_back(std::move(reply));
      return;
    }
    if (reply) {
      const flutter::EncodableValue cleaned(session_end_cleaned);
      const auto encoded = flutter::StandardMethodCodec::GetInstance()
          .EncodeSuccessEnvelope(session_end ? &cleaned : nullptr);
      reply(encoded->data(), encoded->size());
    }
  }
  void SetMessageHandler(const std::string& channel,
                         flutter::BinaryMessageHandler handler) override {
    handler_ = std::move(handler);
  }
  bool ReplySessionEnd(size_t index) {
    if (index >= session_replies.size() || !session_replies[index]) return false;
    auto reply = std::move(session_replies[index]);
    const flutter::EncodableValue cleaned(true);
    const auto encoded = flutter::StandardMethodCodec::GetInstance()
        .EncodeSuccessEnvelope(&cleaned);
    reply(encoded->data(), encoded->size());
    return true;
  }
  bool Invoke(const std::string& method,
              std::unique_ptr<flutter::EncodableValue> arguments = nullptr) {
    if (!handler_) return false;
    const auto call = flutter::MethodCall<flutter::EncodableValue>(method, std::move(arguments));
    const auto encoded = flutter::StandardMethodCodec::GetInstance().EncodeMethodCall(call);
    bool succeeded = false;
    handler_(encoded->data(), encoded->size(), [&succeeded](const uint8_t* reply, size_t size) {
      succeeded = reply && size > 0 && reply[0] == 0;
    });
    return succeeded;
  }
 private:
  flutter::BinaryMessageHandler handler_;
};

// window_manager posts WM_QUIT before engine teardown. Check the native HWND
// at the boundary where the runner stops dispatching window messages.
void CheckQuitWindowVisibility(bool initially_visible) {
  Win32Window window;
  if (!window.Create(L"Quit visibility regression", {10000, 10000}, {160, 80})) {
    Check(false, "create isolated runner window");
    return;
  }
  HWND hwnd = window.GetHandle();
  if (initially_visible) ShowWindow(hwnd, SW_SHOWNOACTIVATE);
  Check((IsWindowVisible(hwnd) != FALSE) == initially_visible, "pre-quit visibility");
  PostQuitMessage(0);
  Check(RunWindowMessageLoop(window) == EXIT_SUCCESS, "WM_QUIT accepted");
  Check(!IsWindowVisible(hwnd), "no visible unpumped window during engine teardown");
}

void CheckDesktop() {
  const auto identity = L"com.xycz.simple_live_app.desktop.regression." +
                        std::to_wstring(GetCurrentProcessId());
  SingleInstance primary(identity);
  Check(primary.Start(false, false) == SingleInstance::Result::kPrimary,
        "desktop fixture owns only isolated test identity");
  const auto window = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, L"STATIC",
      L"Simple Live native regression", WS_POPUP, 10000, 10000, 160, 80,
      nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
  Check(window != nullptr, "isolated off-screen native window created");
  if (!window) return;
  {
    TestMessenger messenger;
    WindowsDesktop desktop(window, &messenger, &primary, false, TestRegistration());
    Check(messenger.Invoke("initialize"), "desktop channel initializes without Flutter engine");
    Check(messenger.Invoke("ready"), "Dart readiness accepted before native first frame");
    Check(messenger.Invoke("show"), "direct show request accepted before native first frame");
    Check(!IsWindowVisible(window), "direct show cannot expose an unpainted window");
    Check(RunSecondary(identity, false), "second process wakes desktop before first frame");
    Check(!IsWindowVisible(window), "manual wake still waits for native first frame");
    desktop.OnFirstFrame();
    Check(IsWindowVisible(window) != FALSE, "queued reveal appears after both readiness gates");
    ShowWindow(window, SW_HIDE);
    Check(RunSecondary(identity, false) && IsWindowVisible(window),
          "manual second launch restores a ready hidden window");
    messenger.events.clear();
    Check(desktop.HandleMessage(WM_QUERYENDSESSION, 0, 0).value_or(FALSE) == TRUE,
          "session-end query is acknowledged");
    Check(messenger.events.empty(), "cancellable query starts no Dart shutdown");
    desktop.HandleMessage(WM_CLOSE, 0, 0);
    Check(IsWindow(window) != FALSE, "close during query does not destroy the window");
    desktop.HandleMessage(WM_ENDSESSION, FALSE, 0);
    Check(messenger.events.empty(), "cancelled session end emits no quit request");
    Check(!desktop.HandleMessage(WM_CLOSE, 0, 0).has_value(),
          "cancel restores ordinary Dart close handling");
    desktop.HandleMessage(WM_QUERYENDSESSION, 0, 0);
    desktop.HandleMessage(WM_ENDSESSION, TRUE, 0);
    desktop.HandleMessage(WM_ENDSESSION, TRUE, 0);
    Check(messenger.events == std::vector<std::string>{"sessionEndRequested"},
          "confirmed session end requests cleanup with one result callback");
    Check(TakeQuitMessage(0),
          "successful cleanup ACK posts WM_QUIT to close the runner process");
  }
  ShowWindow(window, SW_HIDE);
  {
    TestMessenger messenger;
    WindowsDesktop desktop(window, &messenger, &primary, false, TestRegistration());
    desktop.OnFirstFrame();
    Check(!IsWindowVisible(window), "native first frame alone does not expose startup");
    Check(RunSecondary(identity, false), "wake before channel readiness is retained natively");
    Check(!IsWindowVisible(window), "early wake still waits for Dart readiness");
    Check(messenger.Invoke("initialize") && messenger.Invoke("ready") && IsWindowVisible(window),
          "Dart readiness reveals a previously rendered manually awakened window");
  }
  DestroyWindow(window);
}

void CheckSessionEndWait() {
  {
    TestMessenger messenger;
    PumpWindow pump([]() {});
    Check(pump.window() != nullptr, "early shutdown fixture off-screen HWND created");
    if (pump.window()) {
      WindowsDesktop desktop(pump.window(), &messenger, nullptr, false,
                             TestRegistration());
      desktop.HandleMessage(WM_ENDSESSION, TRUE, 0);
      Check(messenger.events == std::vector<std::string>{"sessionEndRequested"},
            "confirmed shutdown requests ACK even before initialize finishes");
      Check(TakeQuitMessage(0),
            "successful early cleanup ACK posts WM_QUIT");
    }
  }
  {
    TestMessenger messenger;
    messenger.session_end_cleaned = false;
    PumpWindow pump([]() {});
    Check(pump.window() != nullptr, "failed-cleanup fixture off-screen HWND created");
    if (pump.window()) {
      WindowsDesktop desktop(pump.window(), &messenger, nullptr, false,
                             TestRegistration());
      desktop.HandleMessage(WM_ENDSESSION, TRUE, 0);
      Check(!TakeQuitMessage(0),
            "failed cleanup ACK does not terminate the runner");
    }
  }
  {
    TestMessenger messenger;
    messenger.defer_session_end = true;
    std::unique_ptr<WindowsDesktop> desktop;
    bool acknowledged = false;
    PumpWindow pump([&]() {
      desktop->HandleMessage(WM_ENDSESSION, TRUE, 0);
      Check(messenger.events == std::vector<std::string>{"sessionEndRequested"},
            "nested confirmation does not issue another cleanup request");
      acknowledged = messenger.ReplySessionEnd(0);
    });
    Check(pump.window() != nullptr, "delayed ACK uses a private off-screen HWND");
    if (pump.window()) {
      desktop = std::make_unique<WindowsDesktop>(pump.window(), &messenger,
          nullptr, false, TestRegistration());
      messenger.Invoke("initialize");
      messenger.events.clear();
      Check(pump.After(40), "delayed ACK timer is scheduled");
      const auto started = GetTickCount64();
      desktop->HandleMessage(WM_ENDSESSION, TRUE, 0);
      const auto elapsed = GetTickCount64() - started;
      Check(acknowledged && elapsed >= 20 && elapsed < 2500,
            "session end pumps messages until a delayed Flutter ACK completes");
      Check(TakeQuitMessage(0),
            "delayed successful cleanup ACK posts WM_QUIT only after replying");
      desktop.reset();
    }
  }
  {
    TestMessenger messenger;
    messenger.defer_session_end = true;
    PumpWindow pump([]() {});
    if (pump.window()) {
      auto desktop = std::make_unique<WindowsDesktop>(pump.window(), &messenger,
          nullptr, false, TestRegistration());
      messenger.Invoke("initialize");
      messenger.events.clear();
      const auto started = GetTickCount64();
      desktop->HandleMessage(WM_ENDSESSION, TRUE, 0);
      const auto elapsed = GetTickCount64() - started;
      Check(elapsed >= 2800 && elapsed < 4000,
            "missing ACK releases OS shutdown at the three-second bound");
      Check(!TakeQuitMessage(0),
            "missing cleanup ACK leaves the runner process alive");
      const auto repeated = GetTickCount64();
      desktop->HandleMessage(WM_ENDSESSION, TRUE, 0);
      Check(GetTickCount64() - repeated < 500 && messenger.events.size() == 1,
            "confirmation after timeout neither retries cleanup nor restarts wait");
      Check(!TakeQuitMessage(0),
            "repeated confirmation after timeout does not terminate the runner");
      desktop.reset();
      Check(messenger.ReplySessionEnd(0),
            "late ACK remains safe after both timeout and owner destruction");
      Check(!TakeQuitMessage(0),
            "late cleanup ACK after timeout does not post WM_QUIT");
    } else {
      Check(false, "timeout fixture off-screen HWND created");
    }
  }
  {
    TestMessenger messenger;
    messenger.defer_session_end = true;
    PumpWindow pump([]() { PostQuitMessage(37); });
    if (pump.window()) {
      WindowsDesktop desktop(pump.window(), &messenger, nullptr, false,
                             TestRegistration());
      messenger.Invoke("initialize");
      Check(pump.After(40), "WM_QUIT is scheduled inside session-end wait");
      const auto started = GetTickCount64();
      desktop.HandleMessage(WM_ENDSESSION, TRUE, 0);
      MSG message{};
      Check(GetTickCount64() - started < 2500 &&
            PeekMessageW(&message, nullptr, WM_QUIT, WM_QUIT, PM_REMOVE) &&
            message.wParam == 37,
            "WM_QUIT aborts bounded wait and preserves the outer exit code");
      Check(messenger.session_replies.size() == 1 &&
            static_cast<bool>(messenger.session_replies[0]),
            "WM_QUIT does not manufacture a cleanup acknowledgement");
    } else {
      Check(false, "WM_QUIT fixture off-screen HWND created");
    }
  }
  {
    TestMessenger messenger;
    messenger.defer_session_end = true;
    std::unique_ptr<WindowsDesktop> desktop;
    PumpWindow pump([&]() { desktop.reset(); });
    if (pump.window()) {
      desktop = std::make_unique<WindowsDesktop>(pump.window(), &messenger,
          nullptr, false, TestRegistration());
      messenger.Invoke("initialize");
      Check(pump.After(40), "owner destruction is scheduled inside nested pump");
      const auto started = GetTickCount64();
      desktop->HandleMessage(WM_ENDSESSION, TRUE, 0);
      Check(!desktop && GetTickCount64() - started < 2500,
            "destroying native owner in nested pump releases wait safely");
      Check(messenger.ReplySessionEnd(0),
            "reply after nested-pump owner destruction has no dangling capture");
      Check(!TakeQuitMessage(0),
            "late cleanup ACK after owner destruction does not post WM_QUIT");
    } else {
      Check(false, "owner destruction fixture off-screen HWND created");
    }
  }
}

void CheckStartup() {
  const auto key_path = L"Software\\SimpleLiveNativeTests\\" +
      std::to_wstring(GetCurrentProcessId());
  const auto path = StartupRegistration::ExecutablePath();
  StartupRegistration registration(path, key_path, L"Startup");
  StartupState state;
  std::string error;
  Check(registration.Read(&state, &error) && !state.registered, "startup default absent");
  Check(registration.SetEnabled(true, false, &state, &error) && state.registered &&
        state.matches_current && state.target_exists, "startup enable and verified readback");
  Check(registration.SetEnabled(true, false, &state, &error), "enable is idempotent");
  const std::wstring moved_path = L"C:\\不存在的目录\\Simple Live\\simple_live_app.exe";
  StartupRegistration moved(moved_path, key_path, L"Startup");
  Check(moved.Read(&state, &error) && state.registered && !state.matches_current,
        "moved executable detects old path");
  Check(!moved.SetEnabled(true, false, &state, &error) && error == "startup_path_conflict",
        "moved path requires explicit replacement");
  Check(!moved.SetEnabled(false, false, &state, &error) && error == "startup_path_conflict",
        "other path cannot be silently removed");
  Check(moved.SetEnabled(true, true, &state, &error) && state.matches_current &&
        !state.target_exists, "explicit repair preserves quoted unicode path");
  Check(moved.SetEnabled(false, false, &state, &error) && !state.registered,
        "disable removes only owned entry");
  Check(moved.SetEnabled(false, false, &state, &error), "disable is idempotent");
  const auto command = StartupRegistration::CommandForPath(moved_path);
  Check(StartupRegistration::PathFromCommand(command) == moved_path,
        "unicode and spaces roundtrip through real Windows argv parser");
  Check(StartupRegistration::PathFromCommand(L"C:\\Simple Live\\app.exe --autostart").empty(),
        "unsafe unquoted registration rejected");
  Check(StartupRegistration::PathFromCommand(L"\"C:\\Simple Live\\app.exe\" --other").empty(),
        "unknown switches rejected");
  Check(StartupRegistration::CommandForPath(L"relative.exe").empty(), "relative executable rejected");
  Check(StartupRegistration::CommandForPath(L"C:\\bad\"path.exe").empty(), "quoted executable rejected");
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, key_path.c_str(), 0, KEY_SET_VALUE, &key) == ERROR_SUCCESS) {
    const auto unknown = L"\"C:\\another.exe\" --unknown";
    RegSetValueExW(key, L"Startup", 0, REG_SZ, reinterpret_cast<const BYTE*>(unknown),
                   static_cast<DWORD>((wcslen(unknown) + 1) * sizeof(wchar_t)));
    RegCloseKey(key);
  }
  Check(!registration.SetEnabled(false, false, &state, &error),
        "unknown registry value left untouched");
  Check(registration.SetEnabled(false, true, &state, &error), "explicit conflict removal succeeds");
  RegDeleteKeyW(HKEY_CURRENT_USER, key_path.c_str());
}
}  // namespace

int wmain(int argc, wchar_t** argv) {
  if (argc >= 3 && std::wstring(argv[1]) == L"--secondary") {
    SingleInstance secondary(argv[2]);
    const bool autostart = argc >= 4 && std::wstring(argv[3]) == L"--autostart";
    return secondary.Start(autostart, false) == SingleInstance::Result::kForwarded ? 0 : 2;
  }
  CheckQuitWindowVisibility(true);
  CheckQuitWindowVisibility(false);
  CheckDesktop();
  CheckSessionEndWait();
  CheckStartup();
  const auto identity = L"com.xycz.simple_live_app.regression." +
                        std::to_wstring(GetCurrentProcessId());
  {
    SingleInstance primary(identity);
    Check(primary.Start(false, false) == SingleInstance::Result::kPrimary,
          "first process owns lock before any Flutter initialization");
    Check(RunSecondary(identity, false), "second process forwards during startup");
    Check(primary.TakePendingShow(), "startup wake is queued");
    int wakes = 0;
    primary.SetShowHandler([&wakes]() { ++wakes; });
    Check(RunSecondary(identity, true), "autostart duplicate exits without UI");
    Check(wakes == 0 && !primary.TakePendingShow(), "autostart never steals focus");
    for (int i = 0; i < 3; ++i) Check(RunSecondary(identity, false), "repeated manual wake acknowledged");
    Check(wakes == 3, "all manual wakes reach same primary");
  }
  {
    SingleInstance restarted(identity);
    Check(restarted.Start(false, false) == SingleInstance::Result::kPrimary,
          "normal exit releases instance identity");
  }
  std::cout << "Failures: " << failures << std::endl;
  return failures == 0 ? 0 : 1;
}
