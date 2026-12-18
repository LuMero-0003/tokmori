#include "uninstall_entry.h"

#include <windows.h>

namespace {

// AppId of installer/tokenmori.iss; never changes.
constexpr wchar_t kEntryKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\"
    L"{BDF8380C-2011-4B26-A0FA-0E6231EDC200}_is1";

std::wstring ReadString(HKEY key, const wchar_t* value) {
  DWORD bytes = 0;
  if (::RegGetValueW(key, nullptr, value, RRF_RT_REG_SZ, nullptr, nullptr,
                     &bytes) != ERROR_SUCCESS ||
      bytes < sizeof(wchar_t)) {
    return L"";
  }
  std::wstring s(bytes / sizeof(wchar_t), L'\0');
  if (::RegGetValueW(key, nullptr, value, RRF_RT_REG_SZ, nullptr, s.data(),
                     &bytes) != ERROR_SUCCESS) {
    return L"";
  }
  s.resize(bytes / sizeof(wchar_t));
  while (!s.empty() && s.back() == L'\0') s.pop_back();
  return s;
}

}  // namespace

std::optional<UninstallEntry> ReadUninstallEntry() {
  HKEY key = nullptr;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, kEntryKey, 0, KEY_READ, &key) !=
      ERROR_SUCCESS) {
    return std::nullopt;
  }
  UninstallEntry entry{ReadString(key, L"InstallLocation"),
                       ReadString(key, L"DisplayVersion")};
  ::RegCloseKey(key);
  return entry;
}

bool WriteUninstallVersion(const std::wstring& version) {
  HKEY key = nullptr;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, kEntryKey, 0, KEY_SET_VALUE,
                      &key) != ERROR_SUCCESS) {
    return false;
  }
  const DWORD bytes =
      static_cast<DWORD>((version.size() + 1) * sizeof(wchar_t));
  const LSTATUS s =
      ::RegSetValueExW(key, L"DisplayVersion", 0, REG_SZ,
                       reinterpret_cast<const BYTE*>(version.c_str()), bytes);
  ::RegCloseKey(key);
  return s == ERROR_SUCCESS;
}
