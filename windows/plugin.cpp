#include "Mojo/Support/WindowsPlugin.h"

int main() {
  using namespace M::KGEN;
  if (loadWindowsPlugin("windows/out/no-such-plugin.dll"))
    return 1;
  HMODULE module = loadWindowsPlugin("windows/out/\xCE\x94 test/MojoMemory.dll");
  if (!module)
    return 2;
  auto *alloc = reinterpret_cast<void *(*)(ptrdiff_t, ptrdiff_t)>(
      GetProcAddress(module, "KGEN_CompilerRT_AlignedAlloc"));
  auto *release = reinterpret_cast<void (*)(void *)>(
      GetProcAddress(module, "KGEN_CompilerRT_AlignedFree"));
  if (!alloc || !release || GetProcAddress(module, "no_such_function"))
    return 3;
  void *p = alloc(64, 32);
  if (!p)
    return 4;
  release(p);
  return FreeLibrary(module) ? 0 : 5;
}
