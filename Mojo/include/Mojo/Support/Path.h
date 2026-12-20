//===----------------------------------------------------------------------===//
// Copyright (c) 2026, Modular Inc. All rights reserved.
//
// Licensed under the Apache License v2.0 with LLVM Exceptions:
// https://llvm.org/LICENSE.txt
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//===----------------------------------------------------------------------===//

#ifndef MOJO_SUPPORT_PATH_H
#define MOJO_SUPPORT_PATH_H

#include "llvm/ADT/StringRef.h"
#include <filesystem>
#include <string>

namespace M {
/// Convert LLVM's UTF-8 paths without using the Windows ANSI code page.
inline std::filesystem::path pathFromUTF8(llvm::StringRef path) {
#ifdef _WIN32
  return std::filesystem::path(std::u8string(path.begin(), path.end()));
#else
  return std::filesystem::path(path.str());
#endif
}

/// Return the native path in LLVM's UTF-8 representation.
inline std::string pathToUTF8(const std::filesystem::path &path) {
#ifdef _WIN32
  auto bytes = path.u8string();
  return {bytes.begin(), bytes.end()};
#else
  return path.native();
#endif
}
} // namespace M

#endif // MOJO_SUPPORT_PATH_H
