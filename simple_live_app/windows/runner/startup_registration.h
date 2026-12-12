#ifndef RUNNER_STARTUP_REGISTRATION_H_
#define RUNNER_STARTUP_REGISTRATION_H_

#include <windows.h>

#include <string>
#include <vector>

struct StartupState {
  bool registered = false;
  bool matches_current = false;
  bool target_exists = false;
  std::wstring registered_path;
  std::wstring current_path;
};

// Never stores a machine path or startup permission in the portable Hive box.
// A separate key/name can be supplied by isolated native regression tests.
class StartupRegistration {
 public:
  explicit StartupRegistration(
      std::wstring current_path = ExecutablePath(),
      std::wstring key_path = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run",
      std::wstring value_name = L"SimpleLive");
  bool Read(StartupState* state, std::string* error) const;
  bool SetEnabled(bool enabled, bool replace_existing, StartupState* state,
                  std::string* error) const;
  static std::wstring ExecutablePath();
  static std::wstring CommandForPath(const std::wstring& path);
  static std::wstring PathFromCommand(const std::wstring& command);

 private:
  struct RawValue {
    bool exists = false;
    DWORD type = REG_NONE;
    std::vector<BYTE> bytes;
  };
  bool ReadRaw(RawValue* value, std::string* error) const;
  bool WriteRaw(const RawValue& value, std::string* error) const;
  StartupState Describe(const RawValue& value) const;
  std::wstring current_path_;
  std::wstring key_path_;
  std::wstring value_name_;
};

#endif  // RUNNER_STARTUP_REGISTRATION_H_
