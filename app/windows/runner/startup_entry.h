#ifndef RUNNER_STARTUP_ENTRY_H_
#define RUNNER_STARTUP_ENTRY_H_

#include <optional>
#include <string>

// The app's value under HKCU\...\CurrentVersion\Run (sign-in launch) and its
// switch under Explorer\StartupApproved\Run, which Task Manager's
// "Disable" sets. Writing the command never touches that switch, so a
// startup entry the user turned off in Windows stays off.

// The Run command, or nullopt when there is none.
std::optional<std::wstring> ReadStartupCommand();

// Whether Windows allows the entry; nullopt when it never recorded a choice
// (which Windows treats as allowed).
std::optional<bool> ReadStartupApproved();

// Writes the Run command. With [approve], also marks it allowed again (the
// user turned the app's setting on).
bool WriteStartupCommand(const std::wstring& command, bool approve);

// Removes the Run command and its StartupApproved switch.
bool RemoveStartupEntry();

#endif  // RUNNER_STARTUP_ENTRY_H_
