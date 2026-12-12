#pragma once

#include <windows.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.UI.Notifications.h>

#include <memory>
#include <stdexcept>
#include <utility>
#include <vector>

#include "plugin.hpp"

namespace native_tests {

using namespace winrt::Windows::UI::Notifications;
using winrt::Windows::Foundation::Collections::IVectorView;

static_assert(static_cast<unsigned long>(CO_E_OBJNOTCONNECTED) == 0x800401FDUL);
static_assert(static_cast<unsigned long>(RPC_E_DISCONNECTED) == 0x80010108UL);

enum class Failure { none, objectDisconnected, rpcDisconnected, accessDenied, standardException };

inline void injectFailure(Failure failure) {
  switch (failure) {
    case Failure::none: return;
    case Failure::objectDisconnected: throw winrt::hresult_error(CO_E_OBJNOTCONNECTED);
    case Failure::rpcDisconnected: throw winrt::hresult_error(RPC_E_DISCONNECTED);
    case Failure::accessDenied: throw winrt::hresult_error(E_ACCESSDENIED);
    case Failure::standardException: throw std::runtime_error("injected standard exception");
  }
  throw std::logic_error("unknown injected failure");
}

struct Behavior {
  Failure show = Failure::none;
  Failure schedule = Failure::none;
  Failure update = Failure::none;
  Failure pending = Failure::none;
  Failure history = Failure::none;
  bool showEffectBeforeFailure = false;
  bool scheduleEffectBeforeFailure = false;
};

struct Observations {
  int showCalls = 0;
  int showEffects = 0;
  int scheduleCalls = 0;
  int scheduleEffects = 0;
  int updateCalls = 0;
  int pendingCalls = 0;
  int removeScheduledCalls = 0;
  int clearCalls = 0;
  int removeCalls = 0;
  int activeCalls = 0;
  std::vector<winrt::hstring> shownTags;
  std::vector<int> shownGenerations;
  ToastNotification lastShown{nullptr};
  ScheduledToastNotification lastScheduled{nullptr};
  NotificationData lastUpdatedData{nullptr};
  winrt::hstring lastUpdatedTag;
  std::vector<ToastNotification> active;
  std::vector<ScheduledToastNotification> pending;
};

// Real C++/WinRT producers convert the thrown hresult_error to an ABI HRESULT.
// The production consumer then throws a real hresult_error at the FFI call site.
struct FakeNotifier : winrt::implements<FakeNotifier, IToastNotifier, IToastNotifier2> {
  std::shared_ptr<Observations> observed;
  Behavior behavior;
  int generation;

  FakeNotifier(std::shared_ptr<Observations> state, Behavior plan, int instance)
      : observed(std::move(state)), behavior(plan), generation(instance) {}

  void Show(ToastNotification const& notification) {
    ++observed->showCalls;
    observed->shownTags.push_back(notification.Tag());
    observed->shownGenerations.push_back(generation);
    observed->lastShown = notification;
    if (behavior.show == Failure::none || behavior.showEffectBeforeFailure) {
      ++observed->showEffects;
    }
    injectFailure(behavior.show);
  }

  void Hide(ToastNotification const&) { throw winrt::hresult_not_implemented(); }
  NotificationSetting Setting() const { return NotificationSetting::Enabled; }

  void AddToSchedule(ScheduledToastNotification const& notification) {
    ++observed->scheduleCalls;
    observed->lastScheduled = notification;
    if (behavior.schedule == Failure::none || behavior.scheduleEffectBeforeFailure) {
      ++observed->scheduleEffects;
    }
    injectFailure(behavior.schedule);
  }

  void RemoveFromSchedule(ScheduledToastNotification const&) {
    ++observed->removeScheduledCalls;
    injectFailure(behavior.pending);
  }

  IVectorView<ScheduledToastNotification> GetScheduledToastNotifications() {
    ++observed->pendingCalls;
    injectFailure(behavior.pending);
    return winrt::single_threaded_vector<ScheduledToastNotification>(
        std::vector<ScheduledToastNotification>(observed->pending)).GetView();
  }

  NotificationUpdateResult Update(NotificationData const& data, winrt::hstring const& tag) {
    ++observed->updateCalls;
    observed->lastUpdatedData = data;
    observed->lastUpdatedTag = tag;
    injectFailure(behavior.update);
    return NotificationUpdateResult::Succeeded;
  }

  NotificationUpdateResult Update(NotificationData const& data, winrt::hstring const& tag,
                                  winrt::hstring const&) {
    return Update(data, tag);
  }
};

struct FakeHistory : winrt::implements<FakeHistory, IToastNotificationHistory,
                                       IToastNotificationHistory2> {
  std::shared_ptr<Observations> observed;
  Behavior behavior;

  FakeHistory(std::shared_ptr<Observations> state, Behavior plan)
      : observed(std::move(state)), behavior(plan) {}

  void RemoveGroup(winrt::hstring const&) { Remove(L""); }
  void RemoveGroup(winrt::hstring const&, winrt::hstring const&) { Remove(L""); }
  void Remove(winrt::hstring const&) {
    ++observed->removeCalls;
    injectFailure(behavior.history);
  }
  void Remove(winrt::hstring const& tag, winrt::hstring const&) { Remove(tag); }
  void Remove(winrt::hstring const& tag, winrt::hstring const&, winrt::hstring const&) {
    Remove(tag);
  }
  void Clear() {
    ++observed->clearCalls;
    injectFailure(behavior.history);
  }
  void Clear(winrt::hstring const&) { Clear(); }
  IVectorView<ToastNotification> GetHistory() {
    ++observed->activeCalls;
    injectFailure(behavior.history);
    return winrt::single_threaded_vector<ToastNotification>(
        std::vector<ToastNotification>(observed->active)).GetView();
  }
  IVectorView<ToastNotification> GetHistory(winrt::hstring const&) { return GetHistory(); }
};

inline void preservedCallback(NativeLaunchDetails) {}

struct RegistrationCall {
  NativePlugin* target;
  std::string aumid;
  std::string appName;
  std::string guid;
  std::optional<std::string> iconPath;
  NativeNotificationCallback callback;
  bool readyBeforeCall;
  bool registeredBeforeCall;
  bool handlesEmptyBeforeCall;
  winrt::hstring identityBeforeCall;
};

struct Harness {
  NativePlugin plugin;
  std::shared_ptr<Observations> observed = std::make_shared<Observations>();
  Behavior reconnectBehavior;
  Failure reconnectFailure = Failure::none;
  Failure historyFactoryFailure = Failure::none;
  Failure registrationFailure = Failure::none;
  bool registrationResult = true;
  std::vector<RegistrationCall> registrations;
  std::vector<std::string> lifecycle;
  std::vector<bool> factorySawRegistered;
  std::vector<bool> factorySawReady;
  bool withHistory;
  int reconnectCalls = 0;
  int historyFactoryCalls = 0;
  int generation = 0;
  std::vector<bool> reconnectSawEmptyHandles;
  std::vector<bool> historySawUnpublishedHandles;
  std::vector<bool> requestedIdentity;
  std::vector<winrt::hstring> requestedAumid;

  explicit Harness(Behavior initial = {}, bool fakeHistory = false, bool freshPlugin = false)
      : withHistory(fakeHistory) {
    plugin.callback = nullptr;
    if (freshPlugin) return;
    plugin.isReady = true;
    plugin.isRegistered = true;
    plugin.hasIdentity = true;
    plugin.aumid = L"native-regression-only";
    plugin.callback = &preservedCallback;
    install(&plugin, initial);
  }

  ToastNotifier makeNotifier(Behavior behavior) {
    ++generation;
    return winrt::make<FakeNotifier>(observed, behavior, generation).as<ToastNotifier>();
  }

  ToastNotificationHistory makeHistory(Behavior behavior) {
    if (withHistory) {
      return winrt::make<FakeHistory>(observed, behavior).as<ToastNotificationHistory>();
    }
    // Engaged optional, null WinRT value: Show never accesses history.
    return ToastNotificationHistory{nullptr};
  }

  void install(NativePlugin* target, Behavior behavior) {
    auto notifier = makeNotifier(behavior);
    auto history = makeHistory(behavior);
    target->notifier = std::move(notifier);
    target->history = std::move(history);
  }

  bool registerApp(NativePlugin* target, std::string const& aumid, std::string const& appName,
                   std::string const& guid, std::optional<std::string> const& iconPath,
                   NativeNotificationCallback callback) {
    lifecycle.push_back("register");
    registrations.push_back({target, aumid, appName, guid, iconPath, callback, target->isReady,
                             target->isRegistered, !target->notifier && !target->history,
                             target->aumid});
    injectFailure(registrationFailure);
    return registrationResult;
  }

  ToastNotifier createNotifier(bool hasIdentity, winrt::hstring const& aumid) {
    lifecycle.push_back("notifier");
    factorySawRegistered.push_back(plugin.isRegistered);
    factorySawReady.push_back(plugin.isReady);
    ++reconnectCalls;
    reconnectSawEmptyHandles.push_back(!plugin.notifier && !plugin.history);
    requestedIdentity.push_back(hasIdentity);
    requestedAumid.push_back(aumid);
    injectFailure(reconnectFailure);  // Direct C++ exception, outside the fake COM ABI.
    return makeNotifier(reconnectBehavior);
  }

  ToastNotificationHistory createHistory() {
    lifecycle.push_back("history");
    factorySawRegistered.push_back(plugin.isRegistered);
    factorySawReady.push_back(plugin.isReady);
    ++historyFactoryCalls;
    historySawUnpublishedHandles.push_back(!plugin.notifier && !plugin.history);
    injectFailure(historyFactoryFailure);
    return makeHistory(reconnectBehavior);
  }
};

}  // namespace native_tests
