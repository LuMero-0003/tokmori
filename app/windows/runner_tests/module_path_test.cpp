// Tests of runner/module_path.h: the exe path at any length.
#include <cstdio>
#include <cstring>
#include <string>

#include "module_path.h"

int ModulePathTests() {
  int failures = 0;
  auto check = [&](bool ok, const char* what) {
    if (!ok) {
      std::printf("FAIL module_path: %s\n", what);
      ++failures;
    }
  };
  // Like GetModuleFileNameW: truncates and returns the size when short.
  auto fake = [](const std::wstring& real) {
    return [real](wchar_t* buf, DWORD size) -> DWORD {
      if (real.size() + 1 > size) {
        std::wmemcpy(buf, real.c_str(), size - 1);
        buf[size - 1] = 0;
        return size;
      }
      std::wmemcpy(buf, real.c_str(), real.size() + 1);
      return static_cast<DWORD>(real.size());
    };
  };
  const std::wstring shortPath = L"C:\\a\\tokmori.exe";
  check(GrowingPath(fake(shortPath)) == shortPath, "short path");
  std::wstring longPath = L"C:\\";
  while (longPath.size() < 700) longPath += L"deep\\";
  longPath += L"tokmori.exe";
  check(GrowingPath(fake(longPath)) == longPath, "path past MAX_PATH");
  check(GrowingPath([](wchar_t*, DWORD) -> DWORD { return 0; }).empty(),
        "failure: empty");
  check(OpenablePath(shortPath) == shortPath, "short: as is");
  check(OpenablePath(longPath) == L"\\\\?\\" + longPath, "long: \\\\?\\");
  return failures;
}
