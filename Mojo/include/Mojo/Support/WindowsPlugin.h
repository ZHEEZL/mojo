#ifndef MOJO_SUPPORT_WINDOWSPLUGIN_H
#define MOJO_SUPPORT_WINDOWSPLUGIN_H

#include <filesystem>
#include <string>
#include <windows.h>

namespace M::KGEN {

/// Resolve UTF-8 paths without searching the working directory for dependencies.
inline HMODULE loadWindowsPlugin(const std::string &path) {
  auto file = std::filesystem::path(std::u8string(path.begin(), path.end()));
  DWORD flags = LOAD_LIBRARY_SEARCH_DEFAULT_DIRS;
  if (file.has_parent_path()) {
    std::error_code ec;
    file = std::filesystem::absolute(file, ec);
    if (ec)
      return nullptr;
    flags |= LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR;
  }
  return LoadLibraryExW(file.c_str(), nullptr, flags);
}

} // namespace M::KGEN

#endif // MOJO_SUPPORT_WINDOWSPLUGIN_H
