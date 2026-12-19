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

#include "Support/BinaryID.h"

#include "llvm/ADT/StringExtras.h"
#include "llvm/Support/ErrorHandling.h"
#include "llvm/Support/Format.h"
#include "llvm/Support/Process.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm/Support/xxhash.h"
#include <array>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <string>
#include <system_error>
#include <utility>

#ifdef _WIN32
#include "llvm/Support/MemoryBuffer.h"
#include <windows.h>
#elif defined(__APPLE__)
#include <dlfcn.h>
#include <mach-o/loader.h>
#include <stdint.h>
#else
#include <elf.h>
#include <link.h>

// NOLINTNEXTLINE(bugprone-reserved-identifier), external symbol
extern const ElfW(Ehdr) __ehdr_start __attribute__((visibility("hidden")));
#endif // __APPLE__

using namespace M;

// https://github.com/llvm/llvm-project/blob/d1d5fc381f0930cf1190367dd6b2e0736c341071/compiler-rt/lib/sanitizer_common/sanitizer_common.h#L469-L472
inline size_t RoundUpTo(size_t size, size_t boundary) {
  return (size + boundary - 1) & ~(boundary - 1);
}

std::string M::getBinaryID() {
  std::string postfix = "";
  // This env var is used to override the CUDA toolchain location.
  // Compiler-generated binaries depend on the toolchain,
  // so the binary version who impacts the whole cache is toolchain-dependent.
  if (auto path = llvm::sys::Process::GetEnv("MODULAR_NVPTX_COMPILER_PATH")) {
    llvm::XXH128_hash_t digest =
        llvm::xxh3_128bits(llvm::arrayRefFromStringRef<uint8_t>(path.value()));
    std::array<uint8_t, 16> bytes;
    memcpy(&bytes[0], &digest.low64, 8);
    memcpy(&bytes[8], &digest.high64, 8);
    postfix = "-" + llvm::toHex(bytes, /*LowerCase=*/true);
  }
  return getBinaryBuildID() + postfix;
}

std::string M::getBinaryBuildID() {
  std::string str;
  llvm::raw_string_ostream os(str);

#ifdef _WIN32
  // Release PE images need not contain a CodeView record. Cache the on-disk
  // image digest once per module so stripped builds have stable IDs too.
  static const std::string id = [] {
    auto buffer = llvm::MemoryBuffer::getFile(getBinaryPath());
    if (!buffer)
      llvm::report_fatal_error("cannot read the current Windows module");
    auto digest = llvm::xxh3_128bits(
        llvm::arrayRefFromStringRef<uint8_t>((*buffer)->getBuffer()));
    std::array<uint8_t, 16> bytes;
    memcpy(bytes.data(), &digest.low64, 8);
    memcpy(bytes.data() + 8, &digest.high64, 8);
    return llvm::toHex(bytes, /*LowerCase=*/true);
  }();
  return id;
#elif defined(__APPLE__)
  // note: This code can run in a dylib or executable, we need to fetch the
  // address of whichever one it comes from
  Dl_info info;
  if (dladdr((void *)&getBinaryBuildID, &info) == 0)
    llvm_unreachable("dladdr failed");

  auto *execHeader = (const struct mach_header_64 *)info.dli_fbase;

  // Get the header of the current binary or shared library, and find the UUID
  // load command
  uintptr_t command = (uintptr_t)execHeader + sizeof(struct mach_header_64);
  for (uint32_t idx = 0; idx < execHeader->ncmds; ++idx) {
    if (((const struct load_command *)command)->cmd == LC_UUID) {
      const struct uuid_command *cmd = (const struct uuid_command *)command;
      for (unsigned char i : cmd->uuid)
        os << llvm::format("%02x", i);
      return str;
    } else {
      command += ((const struct load_command *)command)->cmdsize;
    }
  }
#else
  // Based off various compiler-rt sources
  // https://github.com/llvm/llvm-project/blob/d1d5fc381f0930cf1190367dd6b2e0736c341071/compiler-rt/lib/profile/InstrProfilingPlatformLinux.c#L195
  // https://github.com/llvm/llvm-project/blob/d1d5fc381f0930cf1190367dd6b2e0736c341071/compiler-rt/lib/profile/InstrProfilingPlatformLinux.c#L182
  const ElfW(Ehdr) *elfHeader = &__ehdr_start;
  const ElfW(Phdr) *programHeader =
      (const ElfW(Phdr) *)((uintptr_t)elfHeader + elfHeader->e_phoff);

  uintptr_t base = 0;
  for (uint32_t i = 0; i < elfHeader->e_phnum; ++i)
    if (programHeader[i].p_type == PT_PHDR)
      base = (uintptr_t)programHeader - programHeader[i].p_vaddr;

  for (ElfW(Half) i = 0; i < elfHeader->e_phnum; ++i) {
    if (programHeader[i].p_type != PT_NOTE)
      continue;

    // There can be multiple notes, iterate until we find the build-id
    const ElfW(Nhdr) *note =
        (const ElfW(Nhdr) *)(base + programHeader[i].p_vaddr);
    const ElfW(Nhdr) *notesEnd =
        (const ElfW(Nhdr) *)((const char *)(note) + programHeader[i].p_memsz);

    while (note < notesEnd) {
      size_t payload = sizeof(ElfW(Nhdr)) + RoundUpTo(note->n_namesz, 4);

      if (note->n_type == NT_GNU_BUILD_ID) {
        const char *s = (const char *)(note) + payload;
        for (ElfW(Word) i = 0; i < note->n_descsz; ++s, ++i)
          os << llvm::format("%02hhx", *s);
        return str;
      }

      size_t noteEndOffset = RoundUpTo(note->n_descsz, 4);
      note =
          (const ElfW(Nhdr) *)((const char *)(note) + payload + noteEndOffset);
    }
  }
#endif // __APPLE__

  llvm_unreachable("No build id note found");
}

std::string M::getBinaryPath() {
#ifdef _WIN32
  HMODULE module = nullptr;
  if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                              GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                          reinterpret_cast<LPCWSTR>(&getBinaryPath), &module))
    return {};
  std::wstring file(32768, L'\0');
  DWORD length = GetModuleFileNameW(module, file.data(), static_cast<DWORD>(file.size()));
  if (!length || length >= file.size())
    return {};
  file.resize(length);
  std::error_code ec;
  auto canonical = std::filesystem::canonical(file, ec);
  if (ec)
    return {};
  auto bytes = canonical.u8string();
  return {reinterpret_cast<const char *>(bytes.data()), bytes.size()};
#else
  std::string path;
#if defined(__APPLE__)
  Dl_info info;
  if (dladdr((void *)&getBinaryPath, &info) != 0 && info.dli_fname)
    path = info.dli_fname;
#else
  // dladdr reports the main executable as argv[0], which may be relative or
  // bare. Find the object holding this code, and read the executable's path
  // from /proc.
  struct Search {
    uintptr_t addr;
    std::string path;
  } search{(uintptr_t)&__ehdr_start, ""};
  dl_iterate_phdr(
      [](struct dl_phdr_info *info, size_t, void *data) -> int {
        auto *search = static_cast<Search *>(data);
        for (ElfW(Half) i = 0; i < info->dlpi_phnum; ++i) {
          const ElfW(Phdr) &phdr = info->dlpi_phdr[i];
          uintptr_t start = info->dlpi_addr + phdr.p_vaddr;
          if (phdr.p_type != PT_LOAD || search->addr < start ||
              search->addr >= start + phdr.p_memsz)
            continue;
          bool isExecutable = !info->dlpi_name || !info->dlpi_name[0];
          search->path = isExecutable ? "/proc/self/exe" : info->dlpi_name;
          return 1;
        }
        return 0;
      },
      &search);
  path = std::move(search.path);
#endif // __APPLE__

  if (path.empty())
    return "";
  std::error_code ec;
  std::filesystem::path canonical = std::filesystem::canonical(path, ec);
  if (ec)
    return "";
  return canonical.string();
#endif
}
