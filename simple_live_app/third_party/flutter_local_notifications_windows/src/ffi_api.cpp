#include <windows.h>  // <-- This must be the first Windows header
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Data.Xml.Dom.h>
#include <memory>

#include "ffi_api.h"
#include "plugin.hpp"
#include "utils.hpp"
#include "notification_guard.hpp"

using winrt::Windows::Data::Xml::Dom::XmlDocument;

#ifdef FLNW_TESTING
// Only the two system factories are replaced in the regression executable.
ToastNotifier createToastNotifierForTesting(bool hasIdentity, const winrt::hstring& aumid);
ToastNotificationHistory createToastHistoryForTesting();
bool registerAppForTesting(NativePlugin* plugin, const string& aumid,
                           const string& appName, const string& guid,
                           const optional<string>& iconPath, NativeNotificationCallback callback);
#endif

namespace {

void reconnectNotificationHandles(NativePlugin* plugin) {
  // Acquire both before publishing either. Preserve app identity and activation
  // registration; a transient notification failure must not register callbacks again.
#ifdef FLNW_TESTING
  auto notifier = createToastNotifierForTesting(plugin->hasIdentity, plugin->aumid);
  auto history = createToastHistoryForTesting();
#else
  auto notifier = plugin->hasIdentity
    ? ToastNotificationManager::CreateToastNotifier()
    : ToastNotificationManager::CreateToastNotifier(plugin->aumid);
  auto history = ToastNotificationManager::History();
#endif
  plugin->notifier = std::move(notifier);
  plugin->history = std::move(history);
}

template <typename Result, typename Action>
Result notificationOperation(NativePlugin* plugin, const char* operation,
                             Result failure, Action&& action, bool retry = true) noexcept {
  if (plugin == nullptr || !plugin->isReady) return failure;
  return notification_safety::withRecovery(operation, failure, [&]() -> Result {
    if (!plugin->notifier || !plugin->history) reconnectNotificationHandles(plugin);
    return action();
  }, [&] {
    plugin->notifier.reset();
    plugin->history.reset();
  }, [&] {
    reconnectNotificationHandles(plugin);
  }, retry);
}

}  // namespace

bool hasPackageIdentity() {
  if (!IsWindows8OrGreater()) return false;
  uint32_t length = 0;
  int error = GetCurrentPackageFullName(&length, nullptr);
  return error != APPMODEL_ERROR_NO_PACKAGE;
}

NativePlugin* createPlugin() {
  return notification_safety::guard("createPlugin", static_cast<NativePlugin*>(nullptr), [] {
    return new NativePlugin();
  });
}

void disposePlugin(NativePlugin* plugin) { delete plugin; }

bool init(
  NativePlugin* plugin, char* appName, char* aumId, char* guid, char* iconPath,
  NativeNotificationCallback callback
) {
  if (plugin == nullptr || appName == nullptr || aumId == nullptr || guid == nullptr) return false;
  if (plugin->isReady) return true;
  plugin->notifier.reset();
  plugin->history.reset();
  return notification_safety::guard("init", false, [&] {
    string icon;
    if (iconPath != nullptr) icon = string(iconPath);
    const auto identity = winrt::to_hstring(aumId);
    if (plugin->isRegistered && plugin->aumid != identity) return false;
    plugin->hasIdentity = hasPackageIdentity();
    plugin->aumid = identity;
    // AUMID registration must precede CreateToastNotifier for a new install.
    // If handle acquisition fails, retry it without registering the callback again.
    if (!plugin->isRegistered) {
#ifdef FLNW_TESTING
      if (!registerAppForTesting(plugin, aumId, appName, guid, icon, callback)) return false;
#else
      if (!plugin->registerApp(aumId, appName, guid, icon, callback)) return false;
#endif
      plugin->isRegistered = true;
    }
    reconnectNotificationHandles(plugin);
    plugin->isReady = true;
    return true;
  });
}

bool isValidXml(char* xml) {
  if (xml == nullptr) return false;
  return notification_safety::guard("isValidXml", false, [&] {
    XmlDocument doc;
    doc.LoadXml(winrt::to_hstring(xml));
    return true;
  });
}

bool showNotification(NativePlugin* plugin, int id, char* xml, NativeStringMap bindings) {
  if (xml == nullptr) return false;
  return notificationOperation(plugin, "showNotification", false, [&] {
    XmlDocument doc;
    doc.LoadXml(winrt::to_hstring(xml));
    ToastNotification notification(doc);
    const auto data = dataFromMap(bindings);
    notification.Tag(winrt::to_hstring(id));
    notification.Data(data);
    plugin->notifier.value().Show(notification);
    return true;
  });
}

bool scheduleNotification(NativePlugin* plugin, int id, char* xml, int time) {
  if (xml == nullptr) return false;
  return notificationOperation(plugin, "scheduleNotification", false, [&] {
    XmlDocument doc;
    doc.LoadXml(winrt::to_hstring(xml));
    ScheduledToastNotification notification(doc, winrt::clock::from_time_t(time));
    notification.Tag(winrt::to_hstring(id));
    plugin->notifier.value().AddToSchedule(notification);
    return true;
  }, false);  // A lost response must not duplicate a submitted schedule.
}

NativeUpdateResult updateNotification(NativePlugin* plugin, int id, NativeStringMap bindings) {
  return notificationOperation(plugin, "updateNotification", NativeUpdateResult::failed, [&] {
    const auto tag = winrt::to_hstring(id);
    const auto data = dataFromMap(bindings);
    return static_cast<NativeUpdateResult>(plugin->notifier.value().Update(data, tag));
  });
}

void cancelAll(NativePlugin* plugin) {
  notificationOperation(plugin, "cancelAll", false, [&] {
    if (plugin->hasIdentity) {
      plugin->history.value().Clear();
    } else {
      plugin->history.value().Clear(plugin->aumid);
    }
    for (const auto notification : plugin->notifier.value().GetScheduledToastNotifications()) {
      plugin->notifier.value().RemoveFromSchedule(notification);
    }
    return true;
  });
}

void cancelNotification(NativePlugin* plugin, int id) {
  notificationOperation(plugin, "cancelNotification", false, [&] {
    const auto tag = winrt::to_hstring(id);
    if (plugin->hasIdentity) plugin->history.value().Remove(tag);
    for (const auto notification : plugin->notifier.value().GetScheduledToastNotifications()) {
      if (notification.Tag() == tag) {
        plugin->notifier.value().RemoveFromSchedule(notification);
        break;
      }
    }
    return true;
  });
}

NativeNotificationDetails* getActiveNotifications(NativePlugin* plugin, int* size) {
  if (size == nullptr) return nullptr;
  *size = 0;
  if (plugin == nullptr || !plugin->hasIdentity) return nullptr;
  return notificationOperation(plugin, "getActiveNotifications",
                               static_cast<NativeNotificationDetails*>(nullptr), [&] {
    const auto active = plugin->history.value().GetHistory();
    const auto count = active.Size();
    auto result = std::make_unique<NativeNotificationDetails[]>(count);
    int index = 0;
    for (const auto notification : active) {
      result[index++].id = std::stoi(winrt::to_string(notification.Tag()));
    }
    *size = static_cast<int>(count);
    return result.release();
  });
}

NativeNotificationDetails* getPendingNotifications(NativePlugin* plugin, int* size) {
  if (size == nullptr) return nullptr;
  *size = 0;
  return notificationOperation(plugin, "getPendingNotifications",
                               static_cast<NativeNotificationDetails*>(nullptr), [&] {
    const auto pending = plugin->notifier.value().GetScheduledToastNotifications();
    const auto count = pending.Size();
    auto result = std::make_unique<NativeNotificationDetails[]>(count);
    int index = 0;
    for (const auto notification : pending) {
      result[index++].id = std::stoi(winrt::to_string(notification.Tag()));
    }
    *size = static_cast<int>(count);
    return result.release();
  });
}

void freeDetailsArray(NativeNotificationDetails* ptr) { delete[] ptr; }

void freeLaunchDetails(NativeLaunchDetails details) {
  if (details.payload != nullptr) delete[] details.payload;
  for (int index = 0; index < details.data.size; index++) {
    const auto pair = details.data.entries[index];
    delete pair.key;
    delete pair.value;
  }
  if (details.data.entries != nullptr) delete[] details.data.entries;
}
