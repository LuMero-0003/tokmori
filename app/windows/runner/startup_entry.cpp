#include "startup_entry.h"

#include <windows.h>

namespace {

// Same value name the launch_at_startup plugin used in 0.1.0, so existing
// entries are found and updated.
constexpr wchar_t kValueName[] = L"io.github.lumero.tokmori";
constexpr wchar_t kRunKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kApprovedKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StartupApproved"
    L"\\Run";

// Explorer keeps 12 bytes; the first is 2 (or 6) when allowed, 3 (or 7)
// when the user disabled the entry.
constexpr DWORD kApprovedSize = 12;
constexpr BYTE kApprovedOn = 2;

}  // namespace

std::optional<std::wstring> ReadStartupCommand() {
  DWORD bytes = 0;
  if (::RegGetValueW(HKEY_CURRENT_USER, kRunKey, kValueName, RRF_RT_REG_SZ,
                     nullptr, nullptr, &bytes) != ERROR_SUCCESS ||
      bytes < sizeof(wchar_t)) {
    return std::nullopt;
  }
  std::wstring value(bytes / sizeof(wchar_t), L'\0');
  if (::RegGetValueW(HKEY_CURRENT_USER, kRunKey, kValueName, RRF_RT_REG_SZ,
                     nullptr, value.data(), &bytes) != ERROR_SUCCESS) {
    return std::nullopt;
  }
  value.resize(bytes / sizeof(wchar_t));
  while (!value.empty() && value.back() == L'\0') value.pop_back();
  return value;
}

std::optional<bool> ReadStartupApproved() {
  BYTE data[kApprovedSize] = {0};
  DWORD bytes = sizeof(data);
  if (::RegGetValueW(HKEY_CURRENT_USER, kApprovedKey, kValueName,
                     RRF_RT_REG_BINARY, nullptr, data,
                     &bytes) != ERROR_SUCCESS ||
      bytes == 0) {
    return std::nullopt;
  }
  // Even values (2, 6) mean allowed, odd ones (3, 7) disabled.
  return (data[0] & 1) == 0;
}

bool WriteStartupCommand(const std::wstring& command, bool approve) {
  const DWORD bytes =
      static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t));
  if (::RegSetKeyValueW(HKEY_CURRENT_USER, kRunKey, kValueName, REG_SZ,
                        command.c_str(), bytes) != ERROR_SUCCESS) {
    return false;
  }
  if (!approve) return true;
  BYTE data[kApprovedSize] = {0};
  data[0] = kApprovedOn;
  return ::RegSetKeyValueW(HKEY_CURRENT_USER, kApprovedKey, kValueName,
                           REG_BINARY, data, sizeof(data)) == ERROR_SUCCESS;
}

bool RemoveStartupEntry() {
  const LSTATUS run =
      ::RegDeleteKeyValueW(HKEY_CURRENT_USER, kRunKey, kValueName);
  const LSTATUS approved =
      ::RegDeleteKeyValueW(HKEY_CURRENT_USER, kApprovedKey, kValueName);
  const auto gone = [](LSTATUS s) {
    return s == ERROR_SUCCESS || s == ERROR_FILE_NOT_FOUND ||
           s == ERROR_PATH_NOT_FOUND;
  };
  return gone(run) && gone(approved);
}
