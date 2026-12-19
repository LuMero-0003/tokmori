#ifndef RUNNER_MODULE_PATH_H_
#define RUNNER_MODULE_PATH_H_

#include <windows.h>

#include <string>

// The whole path GetModuleFileNameW-like [get] gives (get(buffer, size)
// returns the length written, or size when the path did not fit); empty
// on failure.
template <typename Get>
std::wstring GrowingPath(Get get) {
  // Long paths reach 32767 characters.
  for (DWORD size = MAX_PATH; size <= 65536; size *= 2) {
    std::wstring buf(size, L'\0');
    const DWORD n = get(buf.data(), size);
    if (n == 0) return std::wstring();
    if (n < size) {
      buf.resize(n);
      return buf;
    }
  }
  return std::wstring();
}

// A path to open: past MAX_PATH it needs the \\?\ prefix.
inline std::wstring OpenablePath(const std::wstring& path) {
  if (path.size() < MAX_PATH || path.rfind(L"\\\\?\\", 0) == 0) {
    return path;
  }
  return L"\\\\?\\" + path;
}

#endif  // RUNNER_MODULE_PATH_H_
