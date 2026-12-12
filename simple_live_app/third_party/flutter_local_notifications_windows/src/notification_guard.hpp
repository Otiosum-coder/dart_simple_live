#pragma once

#include <windows.h>
#include <winrt/base.h>
#include <cstdio>

namespace notification_safety {

inline bool isDisconnected(winrt::hresult code) noexcept {
  return code == CO_E_OBJNOTCONNECTED || code == RPC_E_DISCONNECTED;
}

// Diagnostics contain the operation and HRESULT only, never notification content.
inline void reportFailure(const char* operation, HRESULT code) noexcept {
  char message[192]{};
  std::snprintf(message, sizeof(message),
                "[flutter_local_notifications_windows] %s failed: 0x%08lX\n",
                operation, static_cast<unsigned long>(code));
  OutputDebugStringA(message);
}

template <typename Result, typename Action>
Result guard(const char* operation, Result failure, Action&& action) noexcept {
  try {
    return action();
  } catch (const winrt::hresult_error& error) {
    reportFailure(operation, error.code());
  } catch (...) {
    reportFailure(operation, E_FAIL);
  }
  return failure;
}

// Retry only a disconnected COM object, at most once. Recovery itself is also
// inside the exception boundary. Other errors (including invalid XML) never retry.
template <typename Result, typename Action, typename Reset, typename Reconnect>
Result withRecovery(const char* operation, Result failure, Action&& action,
                    Reset&& reset, Reconnect&& reconnect, bool retry = true) noexcept {
  return guard(operation, failure, [&]() -> Result {
    for (int attempt = 0; attempt < 2; ++attempt) {
      try {
        return action();
      } catch (const winrt::hresult_error& error) {
        if (!isDisconnected(error.code())) throw;
        reset();
        if (!retry || attempt != 0) throw;
        reportFailure(operation, error.code());
        reconnect();
      }
    }
    return failure;
  });
}

}  // namespace notification_safety
