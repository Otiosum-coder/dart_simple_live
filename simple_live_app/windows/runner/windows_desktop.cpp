#include "windows_desktop.h"

#include <shellapi.h>
#include <flutter/standard_method_codec.h>
#include <flutter/method_result_functions.h>

#include <atomic>
#include <string>
#include <utility>

#include "resource.h"
#include "quit_trace.h"

namespace {
constexpr UINT kTrayCallback = WM_APP + 42;
constexpr UINT kTrayId = 1;
constexpr UINT kMenuShow = 1001;
constexpr UINT kMenuSettings = 1002;
constexpr UINT kMenuStartup = 1003;
constexpr UINT kMenuQuit = 1004;
constexpr DWORD kSessionEndTimeoutMs = 3000;
// Stable for Explorer recovery; the process identity itself is scoped by user.
const GUID kTrayGuid = {0x583ce126, 0x1cb1, 0x43ba,
                       {0xa1, 0x8e, 0x71, 0x20, 0xb1, 0x68, 0x60, 0x1d}};

std::string Utf8(const std::wstring& text) {
  if (text.empty()) return {};
  const auto size = WideCharToMultiByte(CP_UTF8, 0, text.data(),
      static_cast<int>(text.size()), nullptr, 0, nullptr, nullptr);
  if (size <= 0) return {};
  std::string result(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                      result.data(), size, nullptr, nullptr);
  return result;
}

bool BoolArgument(const flutter::MethodCall<flutter::EncodableValue>& call,
                  const char* name) {
  const auto args = call.arguments();
  const auto map = args ? std::get_if<flutter::EncodableMap>(args) : nullptr;
  if (!map) return false;
  const auto found = map->find(flutter::EncodableValue(name));
  return found != map->end() && std::holds_alternative<bool>(found->second) &&
         std::get<bool>(found->second);
}

NOTIFYICONDATAW TrayData(HWND window) {
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window;
  data.uID = kTrayId;
  data.uFlags = NIF_GUID;
  data.guidItem = kTrayGuid;
  return data;
}
}  // namespace

// The result may arrive after the bounded wait, or after the nested pump has
// destroyed WindowsDesktop. Neither the pump nor any reply captures that owner.
struct WindowsDesktop::SessionEndState {
  const HANDLE response = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  std::atomic<bool> owner_alive{true};
  std::atomic<bool> replied{false};
  std::atomic<bool> acknowledged{false};

  ~SessionEndState() {
    if (response) CloseHandle(response);
  }

  void Complete(bool cleaned) {
    acknowledged = cleaned;
    replied = true;
    if (response) SetEvent(response);
  }

  bool Wait(ULONGLONG deadline) {
    TraceWindowsQuitPhase(L"session_wait_enter");
    if (!response) {
      TraceWindowsQuitPhase(L"session_wait_no_response_event");
      return false;
    }
    while (owner_alive && !replied) {
      const auto now = GetTickCount64();
      if (now >= deadline) {
        TraceWindowsQuitPhase(L"session_wait_deadline_expired");
        return false;
      }
      const auto wake = MsgWaitForMultipleObjectsEx(
          1, &response, static_cast<DWORD>(deadline - now), QS_ALLINPUT,
          MWMO_INPUTAVAILABLE);
      if (wake == WAIT_OBJECT_0) {
        TraceWindowsQuitPhase(L"session_wait_response_signaled");
        break;
      }
      if (wake != WAIT_OBJECT_0 + 1) {
        TraceWindowsQuitPhase(L"session_wait_unexpected_wake");
        return false;
      }
      MSG message{};
      while (owner_alive && !replied && GetTickCount64() < deadline &&
             PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
        if (message.message == WM_QUIT) {
          // Preserve the outer loop's exit code. This is not a cleanup ACK.
          TraceWindowsQuitPhase(L"session_wait_intercepted_wm_quit");
          PostQuitMessage(static_cast<int>(message.wParam));
          return false;
        }
        TranslateMessage(&message);
        DispatchMessageW(&message);
      }
    }
    const bool cleaned = owner_alive && replied && acknowledged;
    TraceWindowsQuitPhase(cleaned ? L"session_wait_acknowledged"
                                  : L"session_wait_finished_without_ack");
    return cleaned;
  }
};

WindowsDesktop::WindowsDesktop(HWND window, flutter::BinaryMessenger* messenger,
                               SingleInstance* instance, bool autostart,
                               StartupRegistration startup)
    : window_(window), instance_(instance), autostart_(autostart),
      startup_(std::move(startup)) {
  taskbar_created_ = RegisterWindowMessageW(L"TaskbarCreated");
  if (taskbar_created_ != 0)
    ChangeWindowMessageFilterEx(window_, taskbar_created_, MSGFLT_ALLOW, nullptr);
  channel_ = std::make_unique<flutter::MethodChannel<Value>>(
      messenger, "simple_live/windows_desktop",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandleMethod(call, std::move(result));
  });
  if (instance_) {
    instance_->SetShowHandler([this]() { RequestShow(); });
    force_show_ = instance_->TakePendingShow();
  }
}

WindowsDesktop::~WindowsDesktop() {
  if (session_end_) {
    session_end_->owner_alive = false;
    if (session_end_->response) SetEvent(session_end_->response);
  }
  if (instance_) instance_->SetShowHandler(nullptr);
  if (channel_) channel_->SetMethodCallHandler(nullptr);
  DestroyTray();
  if (icon_) DestroyIcon(icon_);
}

WindowsDesktop::Map WindowsDesktop::StartupMap(const StartupState& state) const {
  return Map{{Value("registered"), Value(state.registered)},
             {Value("matchesCurrent"), Value(state.matches_current)},
             {Value("targetExists"), Value(state.target_exists)},
             {Value("registeredPath"), Value(Utf8(state.registered_path))},
             {Value("currentPath"), Value(Utf8(state.current_path))}};
}

void WindowsDesktop::HandleMethod(const flutter::MethodCall<Value>& call,
                                 std::unique_ptr<flutter::MethodResult<Value>> result) {
  const auto& method = call.method_name();
  if (method == "initialize") {
    // Dart installs its handler before initialize; it queues menu actions until
    // navigation is ready, including Exit while a slow startup is in progress.
    channel_ready_ = true;
    tray_ready_ = CreateTray();
    StartupState state;
    std::string error;
    const bool startup_readable = startup_.Read(&state, &error);
    // A failed registry read must not make an invisible application unreachable.
    if (!startup_readable) state.current_path = StartupRegistration::ExecutablePath();
    result->Success(Value(Map{{Value("autostart"), Value(autostart_)},
                             {Value("trayReady"), Value(tray_ready_)},
                             {Value("startup"), Value(StartupMap(state))},
                             {Value("startupReadable"), Value(startup_readable)}}));
  } else if (method == "ready") {
    dart_ready_ = true;
    hide_on_ready_ = autostart_ && BoolArgument(call, "hideWindow");
    ApplyStartupVisibility();
    result->Success();
  } else if (method == "show") {
    force_show_ = true;
    ApplyStartupVisibility();
    result->Success();
  } else if (method == "hide") {
    if (!tray_ready_ || session_ending_) {
      force_show_ = true;
      ApplyStartupVisibility();
      result->Success(Value(false));
      return;
    }
    ShowWindow(window_, SW_HIDE);
    if (!tray_tip_shown_) {
      auto data = TrayData(window_);
      data.uFlags |= NIF_INFO;
      wcscpy_s(data.szInfoTitle, L"Simple Live 仍在运行");
      wcscpy_s(data.szInfo, L"点击托盘图标可重新打开，右键菜单可退出应用。");
      data.dwInfoFlags = NIIF_INFO;
      Shell_NotifyIconW(NIM_MODIFY, &data);
      tray_tip_shown_ = true;
    }
    result->Success(Value(true));
  } else if (method == "getStartup" || method == "setStartup") {
    StartupState state;
    std::string error;
    const bool success = method == "getStartup"
        ? startup_.Read(&state, &error)
        : startup_.SetEnabled(BoolArgument(call, "enabled"),
                              BoolArgument(call, "replaceExisting"), &state, &error);
    if (success) result->Success(Value(StartupMap(state)));
    else result->Error(error, "无法更新或读取当前用户的开机启动设置。");
  } else if (method == "destroyTray") {
    DestroyTray();
    result->Success();
  } else {
    result->NotImplemented();
  }
}

bool WindowsDesktop::CreateTray() {
  if (tray_ready_) return true;
  if (!icon_) {
    icon_ = static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr),
        MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
        GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR));
  }
  if (!icon_) return false;
  auto data = TrayData(window_);
  data.uFlags |= NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
  data.uCallbackMessage = kTrayCallback;
  data.hIcon = icon_;
  wcscpy_s(data.szTip, L"Simple Live");
  if (!Shell_NotifyIconW(NIM_ADD, &data)) return false;
  data.uVersion = NOTIFYICON_VERSION_4;
  Shell_NotifyIconW(NIM_SETVERSION, &data);
  tray_ready_ = true;
  return true;
}

void WindowsDesktop::DestroyTray() {
  if (tray_ready_) {
    auto data = TrayData(window_);
    Shell_NotifyIconW(NIM_DELETE, &data);
  }
  tray_ready_ = false;
}

void WindowsDesktop::Notify(const std::string& method, std::unique_ptr<Value> args) {
  if (channel_ready_ && channel_) channel_->InvokeMethod(method, std::move(args));
}

void WindowsDesktop::RequestSessionEnd() {
  TraceWindowsQuitPhase(L"session_request_enter");
  if (session_end_) {
    TraceWindowsQuitPhase(L"session_request_duplicate");
    return;  // Reentrant and later confirmations share one wait.
  }
  const auto state = std::make_shared<SessionEndState>();
  session_end_ = state;
  const auto deadline = GetTickCount64() + kSessionEndTimeoutMs;
  // Dart may already have installed its handler while initialize is pending.
  // Flutter buffers this request if startup has not installed that handler yet.
  if (channel_) {
    auto result = std::make_unique<flutter::MethodResultFunctions<Value>>(
        [state](const Value* value) {
          const auto cleaned = value ? std::get_if<bool>(value) : nullptr;
          TraceWindowsQuitPhase(cleaned && *cleaned
              ? L"session_dart_ack_true" : L"session_dart_ack_false");
          state->Complete(cleaned && *cleaned);
        },
        [state](const std::string&, const std::string&, const Value*) {
          TraceWindowsQuitPhase(L"session_dart_ack_error");
          state->Complete(false);
        },
        [state]() {
          TraceWindowsQuitPhase(L"session_dart_ack_not_implemented");
          state->Complete(false);
        });
    TraceWindowsQuitPhase(L"session_channel_invoke_begin");
    channel_->InvokeMethod("sessionEndRequested", nullptr, std::move(result));
    TraceWindowsQuitPhase(L"session_channel_invoke_returned");
  } else {
    TraceWindowsQuitPhase(L"session_channel_missing");
  }
  // InvokeMethod and DispatchMessage can destroy the owner. Only shared state
  // is used from here on; timeout/failure always releases Windows to proceed.
  // The outer runner loop exits on WM_QUIT. Only a successful cleanup ACK is
  // safe to post it; timeout or failure keeps the app alive for data safety.
  const bool cleaned = state->Wait(deadline);
  TraceWindowsQuitPhase(cleaned ? L"session_postquit_begin"
                                : L"session_postquit_skipped_cleanup_failed");
  if (cleaned) PostQuitMessage(0);
  TraceWindowsQuitPhase(L"session_request_return");
}

void WindowsDesktop::RequestShow() {
  force_show_ = true;
  ApplyStartupVisibility();
  Notify("showRequested");
}

void WindowsDesktop::ShowWindowNow() {
  ShowWindow(window_, IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  if (!SetForegroundWindow(window_)) {
    FLASHWINFO flash{sizeof(FLASHWINFO), window_, FLASHW_TRAY, 3, 0};
    FlashWindowEx(&flash);
  }
}

void WindowsDesktop::OnFirstFrame() {
  first_frame_ = true;
  ApplyStartupVisibility();
}

void WindowsDesktop::ApplyStartupVisibility() {
  if (!first_frame_ || !dart_ready_) return;
  if (hide_on_ready_ && tray_ready_ && !force_show_) {
    ShowWindow(window_, SW_HIDE);
  } else {
    ShowWindowNow();
  }
}

void WindowsDesktop::OpenTrayMenu() {
  const auto menu = CreatePopupMenu();
  if (!menu) return;
  StartupState state;
  std::string error;
  const bool startup_readable = startup_.Read(&state, &error);
  AppendMenuW(menu, MF_STRING, kMenuShow, L"显示主窗口");
  AppendMenuW(menu, MF_STRING, kMenuSettings, L"启动与托盘设置");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING | (state.registered ? MF_CHECKED : MF_UNCHECKED) |
                    (startup_readable ? MF_ENABLED : MF_GRAYED),
               kMenuStartup, L"开机启动");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kMenuQuit, L"退出 Simple Live");
  POINT point{};
  GetCursorPos(&point);
  SetForegroundWindow(window_);
  const auto selected = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY |
      TPM_RIGHTBUTTON, point.x, point.y, 0, window_, nullptr);
  DestroyMenu(menu);
  PostMessageW(window_, WM_NULL, 0, 0);
  switch (selected) {
    case kMenuShow: RequestShow(); break;
    case kMenuSettings:
      RequestShow();
      Notify("settingsRequested");
      break;
    case kMenuStartup:
      Notify("startupRequested", std::make_unique<Value>(Map{
          {Value("enabled"), Value(!state.registered)}}));
      break;
    case kMenuQuit: Notify("quitRequested"); break;
    default: break;
  }
}

std::optional<LRESULT> WindowsDesktop::HandleMessage(UINT message, WPARAM wparam,
                                                    LPARAM lparam) {
  if (taskbar_created_ != 0 && message == taskbar_created_) {
    tray_ready_ = false;
    if (!CreateTray()) {
      force_show_ = true;
      ApplyStartupVisibility();
      Notify("trayUnavailable");
    }
    return 0;
  }
  if (message == kTrayCallback) {
    const auto event = LOWORD(lparam);
    if (event == NIN_SELECT || event == NIN_KEYSELECT ||
        event == WM_LBUTTONUP || event == WM_LBUTTONDBLCLK) RequestShow();
    else if (event == WM_CONTEXTMENU || event == WM_RBUTTONUP) OpenTrayMenu();
    return 0;
  }
  if (message == WM_QUERYENDSESSION) {
    TraceWindowsQuitPhase(L"WM_QUERYENDSESSION_enter");
    // This query can still be cancelled by Windows or another application.
    // Suppress close-to-tray, but keep Dart and storage running until confirmed.
    session_ending_ = true;
    TraceWindowsQuitPhase(L"WM_QUERYENDSESSION_return_true");
    return TRUE;
  }
  if (message == WM_ENDSESSION) {
    TraceWindowsQuitPhase(wparam == FALSE ? L"WM_ENDSESSION_cancelled"
                                          : L"WM_ENDSESSION_confirmed_enter");
    if (wparam == FALSE) {
      // Only an unconfirmed query is cancellable; never undo accepted cleanup.
      if (!session_end_) session_ending_ = false;
      return 0;
    }
    session_ending_ = true;
    RequestSessionEnd();
    TraceWindowsQuitPhase(L"WM_ENDSESSION_request_returned");
    return 0;
  }
  if (message == WM_CLOSE && session_ending_) {
    // Suppress close until Dart has acknowledged cleanup; that path posts WM_QUIT.
    TraceWindowsQuitPhase(L"WM_CLOSE_suppressed_during_session_end");
    return 0;
  }
  return std::nullopt;
}
