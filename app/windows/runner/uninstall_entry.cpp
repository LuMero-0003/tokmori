#include "uninstall_entry.h"

#include <windows.h>

#include <iterator>

namespace {

constexpr wchar_t kUninstallKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall";

bool EndsWithIs1(const std::wstring& name) {
  return name.size() > 4 &&
         _wcsicmp(name.c_str() + name.size() - 4, L"_is1") == 0;
}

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

std::vector<UninstallEntry> ReadUninstallEntries() {
  std::vector<UninstallEntry> out;
  HKEY root = nullptr;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, kUninstallKey, 0,
                      KEY_READ, &root) != ERROR_SUCCESS) {
    return out;
  }
  wchar_t name[256];
  for (DWORD i = 0;; ++i) {
    DWORD len = static_cast<DWORD>(std::size(name));
    const LSTATUS s = ::RegEnumKeyExW(root, i, name, &len, nullptr, nullptr,
                                      nullptr, nullptr);
    if (s == ERROR_NO_MORE_ITEMS) break;
    if (s != ERROR_SUCCESS || !EndsWithIs1(name)) continue;
    HKEY sub = nullptr;
    if (::RegOpenKeyExW(root, name, 0, KEY_READ, &sub) != ERROR_SUCCESS) {
      continue;
    }
    out.push_back({name, ReadString(sub, L"InstallLocation"),
                   ReadString(sub, L"DisplayVersion")});
    ::RegCloseKey(sub);
  }
  ::RegCloseKey(root);
  return out;
}

bool WriteUninstallVersion(const std::wstring& key,
                           const std::wstring& version) {
  if (!EndsWithIs1(key) || key.find(L'\\') != std::wstring::npos) {
    return false;
  }
  const std::wstring path = std::wstring(kUninstallKey) + L"\\" + key;
  HKEY sub = nullptr;
  // Only an existing entry is changed, never created.
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, path.c_str(), 0, KEY_SET_VALUE,
                      &sub) != ERROR_SUCCESS) {
    return false;
  }
  const DWORD bytes =
      static_cast<DWORD>((version.size() + 1) * sizeof(wchar_t));
  const LSTATUS s =
      ::RegSetValueExW(sub, L"DisplayVersion", 0, REG_SZ,
                       reinterpret_cast<const BYTE*>(version.c_str()), bytes);
  ::RegCloseKey(sub);
  return s == ERROR_SUCCESS;
}
