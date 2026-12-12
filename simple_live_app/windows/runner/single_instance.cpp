#include "single_instance.h"

#include <sddl.h>

#include <utility>
#include <vector>

namespace {
constexpr ULONG_PTR kWakeProtocol = 0x534C0001;
constexpr DWORD kWakeRequest = 1;
constexpr DWORD kForwardTimeoutMs = 3000;

std::wstring CurrentUserSid() {
  HANDLE token = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return {};
  DWORD size = 0;
  GetTokenInformation(token, TokenUser, nullptr, 0, &size);
  std::vector<BYTE> data(size);
  const bool ok = size != 0 &&
      GetTokenInformation(token, TokenUser, data.data(), size, &size);
  CloseHandle(token);
  if (!ok) return {};
  LPWSTR sid = nullptr;
  if (!ConvertSidToStringSidW(
          reinterpret_cast<TOKEN_USER*>(data.data())->User.Sid, &sid)) return {};
  std::wstring result(sid);
  LocalFree(sid);
  return result;
}
}  // namespace

SingleInstance::SingleInstance(std::wstring identity)
    : identity_(std::move(identity)) {}

SingleInstance::~SingleInstance() {
  if (broker_) DestroyWindow(broker_);
  if (session_marker_) CloseHandle(session_marker_);
  if (owns_mutex_) ReleaseMutex(mutex_);
  if (mutex_) CloseHandle(mutex_);
}

void SingleInstance::Report(const wchar_t* message, bool enabled) {
  if (enabled) MessageBoxW(nullptr, message, L"Simple Live", MB_OK | MB_ICONWARNING);
}

SingleInstance::Result SingleInstance::Start(bool autostart, bool report_errors) {
  user_sid_ = CurrentUserSid();
  if (user_sid_.empty()) {
    Report(L"无法确认当前 Windows 用户，未启动应用。", report_errors);
    return Result::kError;
  }
  class_name_ = identity_ + L".InstanceBroker." + user_sid_;
  // Explicit medium integrity allows an ordinary launch to find an instance
  // that was started elevated, without granting access to other users.
  const auto security = L"D:P(A;;GA;;;SY)(A;;GA;;;" + user_sid_ +
      L")S:(ML;;NW;;;ME)";
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
          security.c_str(), SDDL_REVISION_1, &descriptor, nullptr)) {
    Report(L"无法建立应用实例保护，未启动应用。", report_errors);
    return Result::kError;
  }
  SECURITY_ATTRIBUTES attributes{sizeof(SECURITY_ATTRIBUTES), descriptor, FALSE};
  const auto name = L"Global\\" + identity_ + L"." + user_sid_;
  mutex_ = CreateMutexW(&attributes, TRUE, name.c_str());
  const DWORD error = GetLastError();
  LocalFree(descriptor);
  if (!mutex_) {
    Report(L"无法取得应用实例保护。请检查是否有其他权限的 Simple Live 正在运行。",
           report_errors && !autostart);
    return Result::kError;
  }
  owns_mutex_ = error != ERROR_ALREADY_EXISTS;
  if (!owns_mutex_) {
    const DWORD state = WaitForSingleObject(mutex_, 0);
    // An abandoned/crashed process must not leave a permanent startup lock.
    owns_mutex_ = state == WAIT_ABANDONED || state == WAIT_OBJECT_0;
  }
  if (!owns_mutex_) return Forward(autostart, report_errors);

  const auto marker_name = L"Local\\" + identity_ + L".Session." + user_sid_;
  session_marker_ = CreateMutexW(nullptr, FALSE, marker_name.c_str());
  if (!session_marker_ || !CreateBroker()) {
    Report(L"无法建立应用唤回通道，未启动应用。", report_errors);
    return Result::kError;
  }
  return Result::kPrimary;
}

bool SingleInstance::CreateBroker() {
  WNDCLASSW window_class{};
  window_class.lpfnWndProc = BrokerProc;
  window_class.hInstance = GetModuleHandleW(nullptr);
  window_class.lpszClassName = class_name_.c_str();
  if (!RegisterClassW(&window_class) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS)
    return false;
  broker_ = CreateWindowExW(0, class_name_.c_str(), L"", 0, 0, 0, 0, 0,
                            HWND_MESSAGE, nullptr, window_class.hInstance, this);
  if (!broker_) return false;
  // Only a bounded, data-free wake request is accepted by this window.
  ChangeWindowMessageFilterEx(broker_, WM_COPYDATA, MSGFLT_ALLOW, nullptr);
  return true;
}

SingleInstance::Result SingleInstance::Forward(bool autostart, bool report_errors) {
  if (autostart) return Result::kForwarded;
  const ULONGLONG deadline = GetTickCount64() + kForwardTimeoutMs;
  while (GetTickCount64() < deadline) {
    const HWND other = FindWindowExW(HWND_MESSAGE, nullptr, class_name_.c_str(), nullptr);
    if (other) {
      DWORD pid = 0;
      GetWindowThreadProcessId(other, &pid);
      if (pid != 0) AllowSetForegroundWindow(pid);
      DWORD request = kWakeRequest;
      COPYDATASTRUCT packet{kWakeProtocol, sizeof(request), &request};
      DWORD_PTR acknowledged = 0;
      const auto now = GetTickCount64();
      if (now >= deadline) break;
      const auto remaining = static_cast<UINT>(deadline - now);
      if (SendMessageTimeoutW(other, WM_COPYDATA, 0,
                             reinterpret_cast<LPARAM>(&packet),
                             SMTO_ABORTIFHUNG | SMTO_BLOCK, remaining,
                             &acknowledged) && acknowledged == 1) {
        return Result::kForwarded;
      }
      break;
    }
    Sleep(40);
  }
  const auto marker_name = L"Local\\" + identity_ + L".Session." + user_sid_;
  const HANDLE marker = OpenMutexW(SYNCHRONIZE, FALSE, marker_name.c_str());
  if (marker) CloseHandle(marker);
  Report(marker ? L"Simple Live 正在启动或暂未响应，请稍后重试。未启动第二个实例。"
                : L"Simple Live 已在此用户的另一个 Windows 登录会话中运行。请先在该会话退出。",
         report_errors);
  return Result::kError;
}

LRESULT CALLBACK SingleInstance::BrokerProc(HWND window, UINT message,
                                            WPARAM wparam, LPARAM lparam) {
  if (message == WM_NCCREATE) {
    const auto create = reinterpret_cast<CREATESTRUCTW*>(lparam);
    SetWindowLongPtrW(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(create->lpCreateParams));
  }
  const auto self = reinterpret_cast<SingleInstance*>(
      GetWindowLongPtrW(window, GWLP_USERDATA));
  if (self && message == WM_COPYDATA) {
    const auto packet = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
    if (!packet || packet->dwData != kWakeProtocol ||
        packet->cbData != sizeof(DWORD) || !packet->lpData ||
        *static_cast<const DWORD*>(packet->lpData) != kWakeRequest) return 0;
    self->pending_show_ = true;
    if (self->show_handler_) self->show_handler_();
    return 1;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

void SingleInstance::SetShowHandler(std::function<void()> handler) {
  show_handler_ = std::move(handler);
}

bool SingleInstance::TakePendingShow() {
  const bool pending = pending_show_;
  pending_show_ = false;
  return pending;
}
