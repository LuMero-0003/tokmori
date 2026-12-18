#ifndef RUNNER_UNINSTALL_ENTRY_H_
#define RUNNER_UNINSTALL_ENTRY_H_

#include <optional>
#include <string>

// Tokenmori's own per-user "Apps & features" entry, written by its
// installer (installer/tokenmori.iss, fixed AppId):
// HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\{AppId}_is1.
// No other entry is ever read or written. The app keeps DisplayVersion in
// step after a self-update (see main.dart, _syncUninstallEntry).

struct UninstallEntry {
  std::wstring location;  // InstallLocation, may be empty
  std::wstring version;   // DisplayVersion, may be empty
};

// The entry, or nullopt when Tokenmori was not installed by its installer.
std::optional<UninstallEntry> ReadUninstallEntry();

// Sets DisplayVersion of the existing entry; never creates it.
bool WriteUninstallVersion(const std::wstring& version);

#endif  // RUNNER_UNINSTALL_ENTRY_H_
