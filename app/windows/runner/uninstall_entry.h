#ifndef RUNNER_UNINSTALL_ENTRY_H_
#define RUNNER_UNINSTALL_ENTRY_H_

#include <string>
#include <vector>

// The per-user "Apps & features" entries Inno Setup writes
// (HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\<AppId>_is1).
// The app finds its own by InstallLocation and keeps DisplayVersion in step
// after a self-update (see update_controller.dart).

struct UninstallEntry {
  std::wstring key;       // subkey name, e.g. "{GUID}_is1"
  std::wstring location;  // InstallLocation, may be empty
  std::wstring version;   // DisplayVersion, may be empty
};

// Every "*_is1" entry under the per-user Uninstall key.
std::vector<UninstallEntry> ReadUninstallEntries();

// Sets DisplayVersion of the entry [key] (an "*_is1" subkey name).
bool WriteUninstallVersion(const std::wstring& key,
                           const std::wstring& version);

#endif  // RUNNER_UNINSTALL_ENTRY_H_
