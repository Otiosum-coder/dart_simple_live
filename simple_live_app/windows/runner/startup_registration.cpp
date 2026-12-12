#include "startup_registration.h"

#include <shellapi.h>

#include <algorithm>
#include <cstring>
#include <utility>

namespace {
bool SamePath(std::wstring left, std::wstring right) {
  std::replace(left.begin(), left.end(), L'/', L'\\');
  std::replace(right.begin(), right.end(), L'/', L'\\');
  return !left.empty() && _wcsicmp(left.c_str(), right.c_str()) == 0;
}
bool AbsolutePath(const std::wstring& path) {
  return path.size() > 3 &&
      ((path[1] == L':' && (path[2] == L'\\' || path[2] == L'/')) ||
       (path[0] == L'\\' && path[1] == L'\\'));
}
}  // namespace

StartupRegistration::StartupRegistration(std::wstring current_path,
                                         std::wstring key_path,
                                         std::wstring value_name)
    : current_path_(std::move(current_path)), key_path_(std::move(key_path)),
      value_name_(std::move(value_name)) {}

std::wstring StartupRegistration::ExecutablePath() {
  std::wstring path(32768, L'\0');
  const auto count = GetModuleFileNameW(nullptr, path.data(),
                                        static_cast<DWORD>(path.size()));
  if (count == 0 || count >= path.size()) return {};
  path.resize(count);
  return path;
}

std::wstring StartupRegistration::CommandForPath(const std::wstring& path) {
  if (!AbsolutePath(path) || path.find(L'"') != std::wstring::npos ||
      path.find(L'\0') != std::wstring::npos) return {};
  return L"\"" + path + L"\" --autostart";
}

std::wstring StartupRegistration::PathFromCommand(const std::wstring& command) {
  // Refuse unknown switches and unquoted space-containing paths: they are not
  // an entry created by this application, even if their first token matches.
  if (command.empty() || command.front() != L'"' ||
      command.find(L'\0') != std::wstring::npos) return {};
  int count = 0;
  auto args = CommandLineToArgvW(command.c_str(), &count);
  std::wstring result;
  if (args && count == 2 && std::wstring(args[1]) == L"--autostart" &&
      AbsolutePath(args[0])) result = args[0];
  if (args) LocalFree(args);
  return result;
}

bool StartupRegistration::ReadRaw(RawValue* value, std::string* error) const {
  *value = RawValue{};
  HKEY key = nullptr;
  auto status = RegOpenKeyExW(HKEY_CURRENT_USER, key_path_.c_str(), 0,
                               KEY_QUERY_VALUE, &key);
  if (status == ERROR_FILE_NOT_FOUND) return true;
  if (status != ERROR_SUCCESS) {
    *error = "startup_read_failed";
    return false;
  }
  DWORD size = 0;
  status = RegQueryValueExW(key, value_name_.c_str(), nullptr, &value->type,
                            nullptr, &size);
  if (status == ERROR_FILE_NOT_FOUND) {
    RegCloseKey(key);
    return true;
  }
  if (status != ERROR_SUCCESS || size > 65536) {
    RegCloseKey(key);
    *error = "startup_read_failed";
    return false;
  }
  value->bytes.resize(size);
  status = RegQueryValueExW(key, value_name_.c_str(), nullptr, &value->type,
                            value->bytes.data(), &size);
  RegCloseKey(key);
  if (status != ERROR_SUCCESS) {
    *error = "startup_read_failed";
    return false;
  }
  value->bytes.resize(size);
  value->exists = true;
  return true;
}

StartupState StartupRegistration::Describe(const RawValue& value) const {
  StartupState state;
  state.registered = value.exists;
  state.current_path = current_path_;
  if (value.exists && value.type == REG_SZ && !value.bytes.empty() &&
      value.bytes.size() % sizeof(wchar_t) == 0) {
    std::wstring command(reinterpret_cast<const wchar_t*>(value.bytes.data()),
                          value.bytes.size() / sizeof(wchar_t));
    if (!command.empty() && command.back() == L'\0') command.pop_back();
    state.registered_path = PathFromCommand(command);
    state.matches_current = SamePath(state.registered_path, current_path_);
    const auto attributes = GetFileAttributesW(state.registered_path.c_str());
    state.target_exists = attributes != INVALID_FILE_ATTRIBUTES &&
                            (attributes & FILE_ATTRIBUTE_DIRECTORY) == 0;
  }
  return state;
}

bool StartupRegistration::Read(StartupState* state, std::string* error) const {
  RawValue value;
  if (!ReadRaw(&value, error)) return false;
  *state = Describe(value);
  return true;
}

bool StartupRegistration::WriteRaw(const RawValue& value,
                                    std::string* error) const {
  HKEY key = nullptr;
  auto status = RegCreateKeyExW(HKEY_CURRENT_USER, key_path_.c_str(), 0, nullptr,
                                0, KEY_SET_VALUE, nullptr, &key, nullptr);
  if (status != ERROR_SUCCESS) {
    *error = "startup_write_failed";
    return false;
  }
  if (value.exists) {
    status = RegSetValueExW(key, value_name_.c_str(), 0, value.type,
                            value.bytes.data(),
                            static_cast<DWORD>(value.bytes.size()));
  } else {
    status = RegDeleteValueW(key, value_name_.c_str());
    if (status == ERROR_FILE_NOT_FOUND) status = ERROR_SUCCESS;
  }
  RegCloseKey(key);
  if (status != ERROR_SUCCESS) {
    *error = "startup_write_failed";
    return false;
  }
  return true;
}

bool StartupRegistration::SetEnabled(bool enabled, bool replace_existing,
                                      StartupState* state,
                                      std::string* error) const {
  RawValue before;
  if (!ReadRaw(&before, error)) return false;
  *state = Describe(before);
  if (before.exists && !state->matches_current && !replace_existing) {
    *error = "startup_path_conflict";
    return false;
  }
  if (enabled && state->matches_current) return true;
  if (!enabled && !before.exists) return true;
  RawValue desired;
  desired.exists = enabled;
  if (enabled) {
    const auto command = CommandForPath(current_path_);
    // Windows' Run contract limits the command line to 260 characters.
    if (command.empty() || command.size() > 260) {
      *error = "startup_path_invalid";
      return false;
    }
    desired.type = REG_SZ;
    desired.bytes.resize((command.size() + 1) * sizeof(wchar_t));
    std::memcpy(desired.bytes.data(), command.c_str(), desired.bytes.size());
  }
  if (!WriteRaw(desired, error)) return false;
  RawValue after;
  if (ReadRaw(&after, error) && after.exists == desired.exists &&
      (!after.exists || (after.type == desired.type && after.bytes == desired.bytes))) {
    *state = Describe(after);
    return true;
  }
  // Best-effort rollback only while the value is still observed as ours.
  // Win32 registry reads/writes do not provide CAS against external writers.
  RawValue observed;
  std::string ignored;
  if (ReadRaw(&observed, &ignored) && observed.exists == desired.exists &&
      (!observed.exists ||
       (observed.type == desired.type && observed.bytes == desired.bytes))) {
    WriteRaw(before, &ignored);
  }
  *error = "startup_verify_failed";
  return false;
}
