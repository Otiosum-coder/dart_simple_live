#ifndef RUNNER_SINGLE_INSTANCE_H_
#define RUNNER_SINGLE_INSTANCE_H_

#include <windows.h>

#include <functional>
#include <string>

// Owns the application lock before Flutter, plugins, or Hive can be started.
// The identity is deliberately independent of the executable's directory/version.
class SingleInstance {
 public:
  enum class Result { kPrimary, kForwarded, kError };
  explicit SingleInstance(std::wstring identity = L"com.xycz.simple_live_app");
  ~SingleInstance();
  SingleInstance(const SingleInstance&) = delete;
  SingleInstance& operator=(const SingleInstance&) = delete;

  Result Start(bool autostart, bool report_errors = true);
  void SetShowHandler(std::function<void()> handler);
  bool TakePendingShow();

 private:
  static LRESULT CALLBACK BrokerProc(HWND window, UINT message, WPARAM wparam,
                                     LPARAM lparam);
  bool CreateBroker();
  Result Forward(bool autostart, bool report_errors);
  void Report(const wchar_t* message, bool enabled);

  std::wstring identity_;
  std::wstring user_sid_;
  std::wstring class_name_;
  HANDLE mutex_ = nullptr;
  HANDLE session_marker_ = nullptr;
  HWND broker_ = nullptr;
  bool owns_mutex_ = false;
  bool pending_show_ = false;
  std::function<void()> show_handler_;
};

#endif  // RUNNER_SINGLE_INSTANCE_H_
