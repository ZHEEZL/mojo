#include "Mojo/lib/CompilerRT/Memory.h"
#include <stdint.h>

int main() {
  for (int pass = 0; pass < 2; ++pass) {
    for (int alignment = 0; alignment <= 4096;
         alignment = alignment ? alignment * 2 : 1) {
      auto *p = static_cast<volatile unsigned char *>(
          KGEN_CompilerRT_AlignedAlloc(alignment, 513));
      if (!p || reinterpret_cast<uintptr_t>(p) % (alignment ? alignment : 64))
        return 1;
      p[0] = 17;
      p[512] = 21;
      if (p[0] + p[512] != 38)
        return 2;
      KGEN_CompilerRT_AlignedFree(const_cast<unsigned char *>(p));
    }
    if (KGEN_CompilerRT_AlignedAlloc(3, 1) ||
        KGEN_CompilerRT_AlignedAlloc(64, 0))
      return 3;
    KGEN_CompilerRT_AlignedFree(nullptr);
    KGEN_CompilerRT_SetAsanAllocators();
  }
  return 0;
}
