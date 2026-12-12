#include <windows.h>
#include <winrt/Windows.Data.Xml.Dom.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.UI.Notifications.h>

#include <climits>
#include <ctime>
#include <iomanip>
#include <iostream>
#include <stdexcept>
#include <string>

#include "ffi_api.h"
#include "notification_fakes.hpp"

namespace native_tests {
Harness* activeHarness = nullptr;
}

// Replace only OS registration and interface acquisition. Real init, reconnect,
// atomic handle publication, XML/data construction and every FFI operation execute.
bool registerAppForTesting(
    NativePlugin* plugin, std::string const& aumid, std::string const& appName,
    std::string const& guid, std::optional<std::string> const& iconPath,
    NativeNotificationCallback callback) {
  auto* harness = native_tests::activeHarness;
  if (harness == nullptr || plugin != &harness->plugin) {
    throw std::logic_error("registration without matching fixture");
  }
  return harness->registerApp(plugin, aumid, appName, guid, iconPath, callback);
}
winrt::Windows::UI::Notifications::ToastNotifier createToastNotifierForTesting(
    bool hasIdentity, winrt::hstring const& aumid) {
  auto* harness = native_tests::activeHarness;
  if (harness == nullptr) throw std::logic_error("notifier factory without fixture");
  return harness->createNotifier(hasIdentity, aumid);
}

winrt::Windows::UI::Notifications::ToastNotificationHistory createToastHistoryForTesting() {
  auto* harness = native_tests::activeHarness;
  if (harness == nullptr) throw std::logic_error("history factory without fixture");
  return harness->createHistory();
}

namespace {
using namespace native_tests;
using winrt::Windows::Data::Xml::Dom::XmlDocument;

int checks = 0;

void check(bool condition, char const* expression, int line) {
  ++checks;
  if (!condition) {
    throw std::runtime_error(std::string("CHECK failed at line ") +
                             std::to_string(line) + ": " + expression);
  }
}

// assert() is intentionally not used: Release builds define NDEBUG.
#define CHECK(expression) check(static_cast<bool>(expression), #expression, __LINE__)

struct Fixture : Harness {
  explicit Fixture(Behavior initial = {}, bool fakeHistory = false, bool freshPlugin = false)
      : Harness(initial, fakeHistory, freshPlugin) {
    if (activeHarness != nullptr) throw std::logic_error("nested test fixture");
    activeHarness = this;
  }
  ~Fixture() { activeHarness = nullptr; }
};

char validXml[] =
    "<toast><visual><binding template=\"ToastGeneric\"><text>{name}</text>"
    "</binding></visual></toast>";
char brokenXml[] = "<toast><visual>";
StringMapEntry entries[] = {{"name", "native regression"}, {"status", "ready"}};
NativeStringMap bindings{entries, 2};
NativeStringMap noBindings{nullptr, 0};

int futureTime() {
  const auto now = std::time(nullptr);
  CHECK(now > 0 && now < INT_MAX - 3600);
  return static_cast<int>(now + 3600);
}

ToastNotification toast(winrt::hstring const& tag) {
  XmlDocument document;
  document.LoadXml(winrt::to_hstring(validXml));
  ToastNotification result(document);
  result.Tag(tag);
  return result;
}

ScheduledToastNotification scheduled(winrt::hstring const& tag) {
  XmlDocument document;
  document.LoadXml(winrt::to_hstring(validXml));
  ScheduledToastNotification result(document, winrt::clock::from_time_t(futureTime()));
  result.Tag(tag);
  return result;
}

void checkPreservedIdentity(Fixture const& fixture) {
  CHECK(fixture.plugin.isReady);
  CHECK(fixture.plugin.isRegistered);
  CHECK(fixture.plugin.hasIdentity);
  CHECK(fixture.plugin.aumid == L"native-regression-only");
  CHECK(fixture.plugin.callback == &preservedCallback);
}

void showSuccessTagAndData() {
  Fixture fixture;
  CHECK(isValidXml(validXml));
  CHECK(showNotification(&fixture.plugin, 42, validXml, bindings));
  CHECK(fixture.observed->showCalls == 1);
  CHECK(fixture.observed->showEffects == 1);
  CHECK(fixture.reconnectCalls == 0);
  CHECK(fixture.observed->lastShown.Tag() == L"42");
  CHECK(fixture.observed->lastShown.Data().Values().Size() == 2);
  CHECK(fixture.observed->lastShown.Data().Values().Lookup(L"name") == L"native regression");
  CHECK(fixture.observed->lastShown.Data().Values().Lookup(L"status") == L"ready");
  CHECK(fixture.plugin.history.has_value());
  CHECK(!fixture.plugin.history.value());
  checkPreservedIdentity(fixture);
}

void showEmptyDataAndNegativeTag() {
  Fixture fixture;
  CHECK(showNotification(&fixture.plugin, -42, validXml, noBindings));
  CHECK(fixture.observed->lastShown.Tag() == L"-42");
  CHECK(fixture.observed->lastShown.Data().Values().Size() == 0);
}

void checkShowRecovers(Failure failure) {
  Behavior initial;
  initial.show = failure;
  Fixture fixture(initial);
  CHECK(showNotification(&fixture.plugin, 1042, validXml, bindings));
  CHECK(fixture.observed->showCalls == 2);
  CHECK(fixture.reconnectCalls == 1);
  CHECK(fixture.generation == 2);
  CHECK(fixture.observed->showEffects == 1);
  CHECK(fixture.observed->shownGenerations == std::vector<int>({1, 2}));
  CHECK(fixture.observed->shownTags[0] == L"1042");
  CHECK(fixture.observed->shownTags[1] == L"1042");
  CHECK(fixture.reconnectSawEmptyHandles == std::vector<bool>({true}));
  CHECK(fixture.observed->lastShown.Data().Values().Lookup(L"status") == L"ready");
  CHECK(fixture.plugin.history.has_value() && !fixture.plugin.history.value());
  checkPreservedIdentity(fixture);
}

void showCoEObjectNotConnected() { checkShowRecovers(Failure::objectDisconnected); }
void showRpcDisconnected() { checkShowRecovers(Failure::rpcDisconnected); }

void showPersistentDisconnectIsBounded() {
  Behavior initial;
  initial.show = Failure::objectDisconnected;
  Fixture fixture(initial);
  fixture.reconnectBehavior.show = Failure::rpcDisconnected;
  CHECK(!showNotification(&fixture.plugin, 12, validXml, bindings));
  CHECK(fixture.observed->showCalls == 2);
  CHECK(fixture.reconnectCalls == 1);
  CHECK(!fixture.plugin.notifier && !fixture.plugin.history);
  checkPreservedIdentity(fixture);
  fixture.reconnectBehavior.show = Failure::none;
  CHECK(showNotification(&fixture.plugin, 13, validXml, bindings));
  CHECK(fixture.reconnectCalls == 2);
  CHECK(fixture.observed->showCalls == 3);
}

void showSideEffectBeforeDisconnectKeepsTag() {
  Behavior initial;
  initial.show = Failure::objectDisconnected;
  initial.showEffectBeforeFailure = true;
  Fixture fixture(initial);
  CHECK(showNotification(&fixture.plugin, 81, validXml, bindings));
  CHECK(fixture.observed->showCalls == 2);
  CHECK(fixture.observed->showEffects == 2);
  CHECK(fixture.reconnectCalls == 1);
  CHECK(fixture.observed->shownTags[0] == fixture.observed->shownTags[1]);
  CHECK(fixture.observed->shownTags[1] == L"81");
  // Same Tag is retained, but a server-side Show that took effect before the
  // disconnect can still alert twice. This test does not claim exactly-once UI.
}

void checkReconnectFailureCanRecover(Failure failure) {
  Behavior initial;
  initial.show = Failure::objectDisconnected;
  Fixture fixture(initial);
  fixture.reconnectFailure = failure;
  CHECK(!showNotification(&fixture.plugin, 5, validXml, bindings));
  CHECK(fixture.observed->showCalls == 1);
  CHECK(fixture.reconnectCalls == 1);
  CHECK(!fixture.plugin.notifier && !fixture.plugin.history);
  checkPreservedIdentity(fixture);
  fixture.reconnectFailure = Failure::none;
  CHECK(showNotification(&fixture.plugin, 6, validXml, bindings));
  CHECK(fixture.observed->showCalls == 2);
  CHECK(fixture.reconnectCalls == 2);
  CHECK(fixture.reconnectSawEmptyHandles == std::vector<bool>({true, true}));
}

void reconnectHresultFailureThenRecover() { checkReconnectFailureCanRecover(Failure::accessDenied); }
void reconnectStandardExceptionThenRecover() {
  checkReconnectFailureCanRecover(Failure::standardException);
}

void showOtherHresultDoesNotRetry() {
  Behavior initial;
  initial.show = Failure::accessDenied;
  Fixture fixture(initial);
  CHECK(!showNotification(&fixture.plugin, 9, validXml, bindings));
  CHECK(fixture.observed->showCalls == 1);
  CHECK(fixture.reconnectCalls == 0);
  CHECK(fixture.plugin.notifier && fixture.plugin.history);
}

void showStandardExceptionDoesNotEscape() {
  Behavior initial;
  initial.show = Failure::standardException;
  Fixture fixture(initial);
  CHECK(!showNotification(&fixture.plugin, 9, validXml, bindings));
  CHECK(fixture.observed->showCalls == 1);
  CHECK(fixture.reconnectCalls == 0);
}

void invalidXmlAndNullXmlNeverShow() {
  Fixture fixture;
  CHECK(!isValidXml(brokenXml));
  CHECK(!isValidXml(nullptr));
  CHECK(!showNotification(&fixture.plugin, 1, brokenXml, bindings));
  CHECK(!showNotification(&fixture.plugin, 1, nullptr, bindings));
  CHECK(fixture.observed->showCalls == 0);
  CHECK(fixture.reconnectCalls == 0);
}

void missingHandlesAreRebuiltLazily() {
  Fixture fixture;
  fixture.plugin.notifier.reset();
  fixture.plugin.history.reset();
  CHECK(showNotification(&fixture.plugin, 21, validXml, bindings));
  CHECK(fixture.reconnectCalls == 1);
  CHECK(fixture.observed->showCalls == 1);
}

void scheduleSuccessAndInvalidXml() {
  Fixture fixture;
  CHECK(scheduleNotification(&fixture.plugin, 36, validXml, futureTime()));
  CHECK(fixture.observed->scheduleCalls == 1);
  CHECK(fixture.observed->lastScheduled.Tag() == L"36");
  CHECK(!scheduleNotification(&fixture.plugin, 37, brokenXml, futureTime()));
  CHECK(!scheduleNotification(&fixture.plugin, 38, nullptr, futureTime()));
  CHECK(fixture.observed->scheduleCalls == 1);
  CHECK(fixture.reconnectCalls == 0);
}

void scheduleDisconnectDoesNotReplay() {
  Behavior initial;
  initial.schedule = Failure::objectDisconnected;
  initial.scheduleEffectBeforeFailure = true;
  Fixture fixture(initial);
  CHECK(!scheduleNotification(&fixture.plugin, 61, validXml, futureTime()));
  CHECK(fixture.observed->scheduleCalls == 1);
  CHECK(fixture.observed->scheduleEffects == 1);
  CHECK(fixture.reconnectCalls == 0);
  CHECK(!fixture.plugin.notifier && !fixture.plugin.history);
  checkPreservedIdentity(fixture);
  CHECK(scheduleNotification(&fixture.plugin, 62, validXml, futureTime()));
  CHECK(fixture.reconnectCalls == 1);
  CHECK(fixture.observed->scheduleCalls == 2);
  CHECK(fixture.observed->lastScheduled.Tag() == L"62");
}

void scheduleOtherErrorsStayContained() {
  for (auto failure : {Failure::accessDenied, Failure::standardException, Failure::rpcDisconnected}) {
    Behavior initial;
    initial.schedule = failure;
    Fixture fixture(initial);
    CHECK(!scheduleNotification(&fixture.plugin, 63, validXml, futureTime()));
    CHECK(fixture.observed->scheduleCalls == 1);
    CHECK(fixture.reconnectCalls == 0);
  }
}

void updateRecoversAndPreservesData() {
  Behavior initial;
  initial.update = Failure::rpcDisconnected;
  Fixture fixture(initial);
  CHECK(updateNotification(&fixture.plugin, 70, bindings) == NativeUpdateResult::success);
  CHECK(fixture.observed->updateCalls == 2);
  CHECK(fixture.reconnectCalls == 1);
  CHECK(fixture.observed->lastUpdatedTag == L"70");
  CHECK(fixture.observed->lastUpdatedData.Values().Lookup(L"name") == L"native regression");
}

void updatePersistentAndOtherErrorsReturnFailed() {
  for (auto failure : {Failure::objectDisconnected, Failure::accessDenied, Failure::standardException}) {
    Behavior initial;
    initial.update = failure;
    Fixture fixture(initial);
    fixture.reconnectBehavior.update = failure;
    CHECK(updateNotification(&fixture.plugin, 71, bindings) == NativeUpdateResult::failed);
    CHECK(fixture.observed->updateCalls == (failure == Failure::objectDisconnected ? 2 : 1));
    CHECK(fixture.reconnectCalls == (failure == Failure::objectDisconnected ? 1 : 0));
  }
}

void cancellationSuccessUsesOnlyFakes() {
  Fixture fixture({}, true);
  fixture.observed->pending.push_back(scheduled(L"22"));
  cancelNotification(&fixture.plugin, 22);
  CHECK(fixture.observed->removeCalls == 1);
  CHECK(fixture.observed->removeScheduledCalls == 1);
  cancelAll(&fixture.plugin);
  CHECK(fixture.observed->clearCalls == 1);
  CHECK(fixture.observed->removeScheduledCalls == 2);
  CHECK(fixture.reconnectCalls == 0);
}

void cancellationErrorsAreContainedAndBounded() {
  for (auto failure : {Failure::objectDisconnected, Failure::accessDenied, Failure::standardException}) {
    Behavior initial;
    initial.history = failure;
    Fixture fixture(initial, true);
    fixture.reconnectBehavior.history = failure;
    cancelAll(&fixture.plugin);
    CHECK(fixture.observed->clearCalls == (failure == Failure::objectDisconnected ? 2 : 1));
    CHECK(fixture.reconnectCalls == (failure == Failure::objectDisconnected ? 1 : 0));
    CHECK(fixture.observed->pendingCalls == 0);
  }
  Behavior initial;
  initial.history = Failure::rpcDisconnected;
  Fixture fixture(initial, true);
  fixture.reconnectBehavior.history = Failure::rpcDisconnected;
  cancelNotification(&fixture.plugin, 22);
  CHECK(fixture.observed->removeCalls == 2);
  CHECK(fixture.reconnectCalls == 1);
  CHECK(fixture.observed->pendingCalls == 0);
}

void queriesReturnActualIdsFromFakes() {
  Fixture fixture({}, true);
  fixture.observed->active.push_back(toast(L"101"));
  fixture.observed->pending.push_back(scheduled(L"202"));
  int activeSize = -1;
  auto* active = getActiveNotifications(&fixture.plugin, &activeSize);
  CHECK(active != nullptr && activeSize == 1);
  CHECK(active[0].id == 101);
  freeDetailsArray(active);
  int pendingSize = -1;
  auto* pending = getPendingNotifications(&fixture.plugin, &pendingSize);
  CHECK(pending != nullptr && pendingSize == 1);
  CHECK(pending[0].id == 202);
  freeDetailsArray(pending);
}

void queryHresultFailuresZeroSize() {
  for (auto failure : {Failure::objectDisconnected, Failure::accessDenied, Failure::standardException}) {
    Behavior initial;
    initial.pending = failure;
    initial.history = failure;
    Fixture fixture(initial, true);
    fixture.reconnectBehavior = initial;
    int size = 777;
    CHECK(getPendingNotifications(&fixture.plugin, &size) == nullptr);
    CHECK(size == 0);
    CHECK(fixture.observed->pendingCalls == (failure == Failure::objectDisconnected ? 2 : 1));
    size = 888;
    CHECK(getActiveNotifications(&fixture.plugin, &size) == nullptr);
    CHECK(size == 0);
    CHECK(fixture.observed->activeCalls == (failure == Failure::objectDisconnected ? 2 : 1));
  }
}

void queryParsingStandardExceptionsZeroSize() {
  Fixture fixture({}, true);
  fixture.observed->active.push_back(toast(L"not-a-number"));
  fixture.observed->pending.push_back(scheduled(L"not-a-number"));
  int size = 123;
  CHECK(getActiveNotifications(&fixture.plugin, &size) == nullptr);
  CHECK(size == 0);
  size = 456;
  CHECK(getPendingNotifications(&fixture.plugin, &size) == nullptr);
  CHECK(size == 0);
  CHECK(fixture.reconnectCalls == 0);
}

void nullAndNotReadyPluginsReturnFailures() {
  Fixture fixture({}, true);
  fixture.plugin.isReady = false;
  for (auto* plugin : {static_cast<NativePlugin*>(nullptr), &fixture.plugin}) {
    CHECK(!showNotification(plugin, 1, validXml, bindings));
    CHECK(!scheduleNotification(plugin, 1, validXml, futureTime()));
    CHECK(updateNotification(plugin, 1, bindings) == NativeUpdateResult::failed);
    cancelNotification(plugin, 1);
    cancelAll(plugin);
    int size = 100;
    CHECK(getPendingNotifications(plugin, &size) == nullptr);
    CHECK(size == 0);
    size = 200;
    CHECK(getActiveNotifications(plugin, &size) == nullptr);
    CHECK(size == 0);
  }
  CHECK(fixture.observed->showCalls == 0);
  CHECK(fixture.observed->scheduleCalls == 0);
  CHECK(fixture.observed->updateCalls == 0);
  CHECK(fixture.observed->removeCalls == 0 && fixture.observed->clearCalls == 0);
  CHECK(fixture.observed->activeCalls == 0 && fixture.observed->pendingCalls == 0);
  CHECK(fixture.reconnectCalls == 0);
}

void queryNullSizeAndUnpackagedPluginAreSafe() {
  Fixture fixture({}, true);
  CHECK(getPendingNotifications(&fixture.plugin, nullptr) == nullptr);
  CHECK(getActiveNotifications(&fixture.plugin, nullptr) == nullptr);
  CHECK(fixture.observed->activeCalls == 0 && fixture.observed->pendingCalls == 0);
  fixture.plugin.hasIdentity = false;
  int size = 100;
  CHECK(getActiveNotifications(&fixture.plugin, &size) == nullptr);
  CHECK(size == 0);
  CHECK(fixture.observed->activeCalls == 0);
}

void historyFactoryFailurePublishesNeitherHandle() {
  for (auto failure : {Failure::accessDenied, Failure::standardException}) {
    Behavior initial;
    initial.show = Failure::objectDisconnected;
    Fixture fixture(initial);
    fixture.historyFactoryFailure = failure;
    CHECK(!showNotification(&fixture.plugin, 51, validXml, bindings));
    CHECK(fixture.observed->showCalls == 1);
    CHECK(fixture.reconnectCalls == 1);
    CHECK(fixture.historyFactoryCalls == 1);
    CHECK(fixture.historySawUnpublishedHandles == std::vector<bool>({true}));
    CHECK(!fixture.plugin.notifier && !fixture.plugin.history);
    checkPreservedIdentity(fixture);
    fixture.historyFactoryFailure = Failure::none;
    CHECK(showNotification(&fixture.plugin, 52, validXml, bindings));
    CHECK(fixture.observed->showCalls == 2);
    CHECK(fixture.reconnectCalls == 2);
    CHECK(fixture.historyFactoryCalls == 2);
    CHECK(fixture.historySawUnpublishedHandles == std::vector<bool>({true, true}));
    CHECK(fixture.plugin.notifier && fixture.plugin.history);
  }
}

void identityAndAumidSurviveReconnect() {
  for (bool hasIdentity : {false, true}) {
    Behavior initial;
    initial.show = Failure::rpcDisconnected;
    Fixture fixture(initial);
    fixture.plugin.hasIdentity = hasIdentity;
    fixture.plugin.aumid = hasIdentity ? L"packaged-native-test" : L"unpackaged-native-test";
    const auto expectedAumid = fixture.plugin.aumid;
    CHECK(showNotification(&fixture.plugin, 53, validXml, bindings));
    CHECK(fixture.reconnectCalls == 1 && fixture.historyFactoryCalls == 1);
    CHECK(fixture.requestedIdentity == std::vector<bool>({hasIdentity}));
    CHECK(fixture.requestedAumid == std::vector<winrt::hstring>({expectedAumid}));
    CHECK(fixture.plugin.isReady && fixture.plugin.hasIdentity == hasIdentity);
    CHECK(fixture.plugin.aumid == expectedAumid);
    CHECK(fixture.plugin.isRegistered);
    CHECK(fixture.plugin.callback == &preservedCallback);
    CHECK(fixture.historySawUnpublishedHandles == std::vector<bool>({true}));
  }
}

char initAppName[] = "Native notification regression";
char initAumid[] = "native-regression-init-only";
char initGuid[] = "{6A73F12E-AB76-48E9-BA67-5715898C3E2A}";
char initIconPath[] = R"(C:\native-regression-only\icon.png)";

struct InitFixture : Fixture {
  InitFixture() : Fixture({}, false, true) {}
};

bool initialize(InitFixture& fixture, char* aumid = initAumid,
                char* iconPath = initIconPath) {
  return init(&fixture.plugin, initAppName, aumid, initGuid, iconPath, &preservedCallback);
}

void checkInitPublished(InitFixture const& fixture) {
  CHECK(fixture.plugin.isReady);
  CHECK(fixture.plugin.isRegistered);
  CHECK(fixture.plugin.aumid == winrt::to_hstring(initAumid));
  CHECK(fixture.plugin.notifier.has_value() && fixture.plugin.notifier.value());
  CHECK(fixture.plugin.history.has_value());
  CHECK(!fixture.plugin.history.value());
}

void initFreshRegistrationPrecedesFactories() {
  InitFixture fixture;
  CHECK(!fixture.plugin.isReady && !fixture.plugin.isRegistered);
  CHECK(!fixture.plugin.notifier && !fixture.plugin.history);
  CHECK(fixture.generation == 0);
  CHECK(initialize(fixture));
  checkInitPublished(fixture);
  CHECK(fixture.registrations.size() == 1);
  auto const& call = fixture.registrations.front();
  CHECK(call.target == &fixture.plugin);
  CHECK(call.aumid == initAumid);
  CHECK(call.appName == initAppName);
  CHECK(call.guid == initGuid);
  CHECK(call.iconPath.has_value() && call.iconPath.value() == initIconPath);
  CHECK(call.callback == &preservedCallback);
  CHECK(!call.readyBeforeCall && !call.registeredBeforeCall);
  CHECK(call.handlesEmptyBeforeCall);
  CHECK(call.identityBeforeCall == winrt::to_hstring(initAumid));
  CHECK(fixture.lifecycle == std::vector<std::string>({"register", "notifier", "history"}));
  CHECK(fixture.factorySawRegistered == std::vector<bool>({true, true}));
  CHECK(fixture.factorySawReady == std::vector<bool>({false, false}));
  CHECK(fixture.reconnectCalls == 1 && fixture.historyFactoryCalls == 1);
  CHECK(fixture.reconnectSawEmptyHandles == std::vector<bool>({true}));
  CHECK(fixture.historySawUnpublishedHandles == std::vector<bool>({true}));
  CHECK(fixture.requestedIdentity == std::vector<bool>({fixture.plugin.hasIdentity}));
  CHECK(fixture.requestedAumid == std::vector<winrt::hstring>({fixture.plugin.aumid}));
  CHECK(fixture.observed->showCalls == 0 && fixture.observed->scheduleCalls == 0);
}

void checkInitFactoryFailureThenRetry(bool historyFails, Failure failure) {
  InitFixture fixture;
  if (historyFails) fixture.historyFactoryFailure = failure;
  else fixture.reconnectFailure = failure;
  CHECK(!initialize(fixture));
  CHECK(!fixture.plugin.isReady);
  CHECK(fixture.plugin.isRegistered);
  CHECK(fixture.plugin.aumid == winrt::to_hstring(initAumid));
  CHECK(!fixture.plugin.notifier && !fixture.plugin.history);
  CHECK(fixture.registrations.size() == 1);
  CHECK(fixture.reconnectCalls == 1);
  CHECK(fixture.historyFactoryCalls == (historyFails ? 1 : 0));
  CHECK(!showNotification(&fixture.plugin, 90, validXml, bindings));
  CHECK(fixture.observed->showCalls == 0);
  CHECK(fixture.reconnectCalls == 1);
  if (historyFails) {
    CHECK(fixture.generation == 1);
    CHECK(fixture.historySawUnpublishedHandles == std::vector<bool>({true}));
    CHECK(fixture.lifecycle == std::vector<std::string>({"register", "notifier", "history"}));
  } else {
    CHECK(fixture.generation == 0);
    CHECK(fixture.lifecycle == std::vector<std::string>({"register", "notifier"}));
  }
  fixture.reconnectFailure = Failure::none;
  fixture.historyFactoryFailure = Failure::none;
  CHECK(initialize(fixture));
  checkInitPublished(fixture);
  CHECK(fixture.registrations.size() == 1);
  CHECK(fixture.reconnectCalls == 2);
  CHECK(fixture.historyFactoryCalls == (historyFails ? 2 : 1));
  CHECK(fixture.reconnectSawEmptyHandles == std::vector<bool>({true, true}));
  CHECK(fixture.requestedAumid == std::vector<winrt::hstring>(
      {winrt::to_hstring(initAumid), winrt::to_hstring(initAumid)}));
  for (bool registered : fixture.factorySawRegistered) CHECK(registered);
  for (bool ready : fixture.factorySawReady) CHECK(!ready);
  for (bool empty : fixture.historySawUnpublishedHandles) CHECK(empty);
  CHECK(showNotification(&fixture.plugin, 91, validXml, bindings));
  CHECK(fixture.observed->showCalls == 1);
  CHECK(fixture.registrations.size() == 1);
}

void initNotifierHresultFailureThenRetry() {
  checkInitFactoryFailureThenRetry(false, Failure::objectDisconnected);
}
void initNotifierStandardExceptionThenRetry() {
  checkInitFactoryFailureThenRetry(false, Failure::standardException);
}
void initHistoryHresultFailureThenRetry() {
  checkInitFactoryFailureThenRetry(true, Failure::accessDenied);
}
void initHistoryStandardExceptionThenRetry() {
  checkInitFactoryFailureThenRetry(true, Failure::standardException);
}

void checkInitRegistrationFailureThenRetry(Failure failure, bool result) {
  InitFixture fixture;
  fixture.registrationFailure = failure;
  fixture.registrationResult = result;
  CHECK(!initialize(fixture));
  CHECK(!fixture.plugin.isReady && !fixture.plugin.isRegistered);
  CHECK(!fixture.plugin.notifier && !fixture.plugin.history);
  CHECK(fixture.registrations.size() == 1);
  CHECK(fixture.reconnectCalls == 0 && fixture.historyFactoryCalls == 0);
  CHECK(fixture.lifecycle == std::vector<std::string>({"register"}));
  CHECK(fixture.generation == 0);
  CHECK(!showNotification(&fixture.plugin, 92, validXml, bindings));
  CHECK(fixture.observed->showCalls == 0);
  fixture.registrationFailure = Failure::none;
  fixture.registrationResult = true;
  CHECK(initialize(fixture));
  checkInitPublished(fixture);
  CHECK(fixture.registrations.size() == 2);
  CHECK(fixture.reconnectCalls == 1 && fixture.historyFactoryCalls == 1);
  CHECK(fixture.lifecycle == std::vector<std::string>(
      {"register", "register", "notifier", "history"}));
  CHECK(fixture.factorySawRegistered == std::vector<bool>({true, true}));
  CHECK(fixture.factorySawReady == std::vector<bool>({false, false}));
  for (auto const& call : fixture.registrations) {
    CHECK(!call.readyBeforeCall && !call.registeredBeforeCall);
    CHECK(call.handlesEmptyBeforeCall);
    CHECK(call.aumid == initAumid);
  }
}

void initRegistrationHresultFailureThenRetry() {
  checkInitRegistrationFailureThenRetry(Failure::accessDenied, true);
}
void initRegistrationStandardExceptionThenRetry() {
  checkInitRegistrationFailureThenRetry(Failure::standardException, true);
}
void initRegistrationFalseThenRetry() {
  checkInitRegistrationFailureThenRetry(Failure::none, false);
}

void initAlreadyReadyDoesNotRegisterAgain() {
  InitFixture fixture;
  CHECK(initialize(fixture));
  auto const notifier = fixture.plugin.notifier.value();
  for (int request = 0; request != 4; ++request) CHECK(initialize(fixture));
  checkInitPublished(fixture);
  CHECK(fixture.registrations.size() == 1);
  CHECK(fixture.reconnectCalls == 1 && fixture.historyFactoryCalls == 1);
  CHECK(fixture.generation == 1);
  CHECK(fixture.plugin.notifier.value() == notifier);
  CHECK(fixture.lifecycle == std::vector<std::string>({"register", "notifier", "history"}));
}

void initFailedHandleAcquisitionRejectsChangedAumid() {
  for (bool historyFails : {false, true}) {
    InitFixture fixture;
    if (historyFails) fixture.historyFactoryFailure = Failure::accessDenied;
    else fixture.reconnectFailure = Failure::accessDenied;
    CHECK(!initialize(fixture));
    CHECK(!fixture.plugin.isReady && fixture.plugin.isRegistered);
    CHECK(!fixture.plugin.notifier && !fixture.plugin.history);
    auto const lifecycle = fixture.lifecycle;
    fixture.reconnectFailure = Failure::none;
    fixture.historyFactoryFailure = Failure::none;
    char otherAumid[] = "native-regression-different-identity";
    CHECK(!initialize(fixture, otherAumid));
    CHECK(!fixture.plugin.isReady && fixture.plugin.isRegistered);
    CHECK(fixture.plugin.aumid == winrt::to_hstring(initAumid));
    CHECK(!fixture.plugin.notifier && !fixture.plugin.history);
    CHECK(fixture.registrations.size() == 1);
    CHECK(fixture.reconnectCalls == 1);
    CHECK(fixture.historyFactoryCalls == (historyFails ? 1 : 0));
    CHECK(fixture.lifecycle == lifecycle);
    CHECK(initialize(fixture));
    checkInitPublished(fixture);
    CHECK(fixture.registrations.size() == 1);
  }
}

void initInvalidArgumentsHaveNoSideEffects() {
  InitFixture fixture;
  CHECK(!init(nullptr, initAppName, initAumid, initGuid, nullptr, &preservedCallback));
  CHECK(!init(&fixture.plugin, nullptr, initAumid, initGuid, nullptr, &preservedCallback));
  CHECK(!init(&fixture.plugin, initAppName, nullptr, initGuid, nullptr, &preservedCallback));
  CHECK(!init(&fixture.plugin, initAppName, initAumid, nullptr, nullptr, &preservedCallback));
  CHECK(!fixture.plugin.isReady && !fixture.plugin.isRegistered);
  CHECK(!fixture.plugin.notifier && !fixture.plugin.history);
  CHECK(fixture.registrations.empty() && fixture.lifecycle.empty());
  CHECK(fixture.reconnectCalls == 0 && fixture.historyFactoryCalls == 0);
  CHECK(fixture.generation == 0);
}

void initWithoutIconStillRegistersBeforeFactories() {
  InitFixture fixture;
  CHECK(initialize(fixture, initAumid, nullptr));
  checkInitPublished(fixture);
  CHECK(fixture.registrations.size() == 1);
  // The real FFI converts a null icon argument to an empty string before registration.
  CHECK(fixture.registrations.front().iconPath.has_value());
  CHECK(fixture.registrations.front().iconPath.value().empty());
  CHECK(fixture.lifecycle == std::vector<std::string>({"register", "notifier", "history"}));
}

void creationAndSafeFreeDoNotRegisterAnything() {
  auto* plugin = createPlugin();
  CHECK(plugin != nullptr);
  CHECK(!plugin->isReady);
  CHECK(!plugin->notifier && !plugin->history);
  disposePlugin(plugin);
  disposePlugin(nullptr);
  freeDetailsArray(nullptr);
}

struct Test { char const* name; void (*run)(); };

int runTests() {
  const Test tests[] = {
      {"show_success_tag_data", showSuccessTagAndData},
      {"show_empty_data_negative_tag", showEmptyDataAndNegativeTag},
      {"show_CO_E_OBJNOTCONNECTED_rebuild", showCoEObjectNotConnected},
      {"show_RPC_E_DISCONNECTED_rebuild", showRpcDisconnected},
      {"show_persistent_disconnect_max_two", showPersistentDisconnectIsBounded},
      {"show_side_effect_before_disconnect_same_tag", showSideEffectBeforeDisconnectKeepsTag},
      {"reconnect_hresult_failure_then_recover", reconnectHresultFailureThenRecover},
      {"reconnect_standard_exception_then_recover", reconnectStandardExceptionThenRecover},
      {"show_other_hresult_no_retry", showOtherHresultDoesNotRetry},
      {"show_standard_exception_contained", showStandardExceptionDoesNotEscape},
      {"invalid_null_xml_never_show", invalidXmlAndNullXmlNeverShow},
      {"missing_handles_rebuilt_lazily", missingHandlesAreRebuiltLazily},
      {"schedule_success_and_bad_xml", scheduleSuccessAndInvalidXml},
      {"schedule_disconnect_no_same_call_replay", scheduleDisconnectDoesNotReplay},
      {"schedule_other_errors_contained", scheduleOtherErrorsStayContained},
      {"update_recovery_preserves_data", updateRecoversAndPreservesData},
      {"update_errors_return_failed", updatePersistentAndOtherErrorsReturnFailed},
      {"cancel_success_fake_history", cancellationSuccessUsesOnlyFakes},
      {"cancel_errors_contained_bounded", cancellationErrorsAreContainedAndBounded},
      {"queries_success_ids", queriesReturnActualIdsFromFakes},
      {"query_hresult_failures_size_zero", queryHresultFailuresZeroSize},
      {"query_std_parse_failures_size_zero", queryParsingStandardExceptionsZeroSize},
      {"null_unready_plugin_failures", nullAndNotReadyPluginsReturnFailures},
      {"query_null_size_unpacked_safe", queryNullSizeAndUnpackagedPluginAreSafe},
      {"history_factory_failure_atomic_publication", historyFactoryFailurePublishesNeitherHandle},
      {"identity_aumid_preserved_reconnect", identityAndAumidSurviveReconnect},
      {"init_fresh_registration_before_factories", initFreshRegistrationPrecedesFactories},
      {"init_notifier_hresult_failure_same_aumid_retry", initNotifierHresultFailureThenRetry},
      {"init_notifier_std_failure_same_aumid_retry", initNotifierStandardExceptionThenRetry},
      {"init_history_hresult_failure_same_aumid_retry", initHistoryHresultFailureThenRetry},
      {"init_history_std_failure_same_aumid_retry", initHistoryStandardExceptionThenRetry},
      {"init_registration_hresult_throw_then_retry", initRegistrationHresultFailureThenRetry},
      {"init_registration_std_throw_then_retry", initRegistrationStandardExceptionThenRetry},
      {"init_registration_false_then_retry", initRegistrationFalseThenRetry},
      {"init_ready_repeated_no_reregister", initAlreadyReadyDoesNotRegisterAgain},
      {"init_failed_factories_changed_aumid_rejected", initFailedHandleAcquisitionRejectsChangedAumid},
      {"init_invalid_arguments_no_effects", initInvalidArgumentsHaveNoSideEffects},
      {"init_null_icon_before_factories", initWithoutIconStillRegistersBeforeFactories},
      {"create_dispose_no_registration", creationAndSafeFreeDoNotRegisterAnything},
  };
  int passed = 0;
  int failed = 0;
  for (const auto& test : tests) {
    try {
      test.run();
      ++passed;
      std::cout << "PASS " << test.name << '\n';
    } catch (winrt::hresult_error const& error) {
      ++failed;
      std::cerr << "FAIL " << test.name << ": escaped WinRT HRESULT 0x"
                << std::hex << static_cast<unsigned long>(error.code()) << std::dec << '\n';
    } catch (std::exception const& error) {
      ++failed;
      std::cerr << "FAIL " << test.name << ": " << error.what() << '\n';
    } catch (...) {
      ++failed;
      std::cerr << "FAIL " << test.name << ": escaped unknown exception\n";
    }
  }
  std::cout << "RESULT " << passed << " passed, " << failed << " failed, "
            << checks << " explicit CHECKs\n";
  return failed == 0 ? 0 : 1;
}

struct Apartment {
  Apartment() { winrt::init_apartment(winrt::apartment_type::multi_threaded); }
  ~Apartment() { winrt::uninit_apartment(); }
};
}  // namespace

int main() {
  try {
    Apartment apartment;
#ifdef NDEBUG
    std::cout << "CONFIG Release/NDEBUG; explicit CHECKs enabled; WinRT MTA\n";
#else
    std::cout << "CONFIG Debug; explicit CHECKs enabled; WinRT MTA\n";
#endif
    return runTests();
  } catch (winrt::hresult_error const& error) {
    std::cerr << "FATAL WinRT initialization/runner failure: 0x" << std::hex
              << static_cast<unsigned long>(error.code()) << '\n';
  } catch (std::exception const& error) {
    std::cerr << "FATAL runner failure: " << error.what() << '\n';
  } catch (...) {
    std::cerr << "FATAL unknown runner failure\n";
  }
  return 1;
}
