// Compare the same resident, valid UTF-8 bytes through un-inlined C ABI calls.
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <immintrin.h>
#include <random>
#include <vector>
#define NOMINMAX
#include <windows.h>

using Byte = unsigned char;
using Fn = int64_t (*)(const Byte *, int64_t);

__declspec(noinline) int64_t lines(const Byte *p, int64_t n) {
  return std::count(p, p + n, '\n');
}

__declspec(noinline) int64_t digits(const Byte *p, int64_t n) {
  return n && std::all_of(p, p + n, [](Byte b) { return b >= '0' && b <= '9'; });
}

// Also report hand-written SIMD to separate library and language effects.
__declspec(noinline) int64_t simdLines(const Byte *p, int64_t n) {
  int64_t total = 0;
  for (; n >= 64; n -= 64, p += 64)
    total += __popcnt64(_mm512_cmpeq_epi8_mask(_mm512_loadu_si512(p),
                                               _mm512_set1_epi8('\n')));
  return total + std::count(p, p + n, '\n');
}

__declspec(noinline) int64_t simdDigits(const Byte *p, int64_t n) {
  if (!n)
    return 0;
  for (; n >= 64; n -= 64, p += 64) {
    auto v = _mm512_sub_epi8(_mm512_loadu_si512(p), _mm512_set1_epi8('0'));
    if (_mm512_cmpgt_epu8_mask(v, _mm512_set1_epi8(9)))
      return 0;
  }
  return !n || digits(p, n);
}

struct Impl {
  const char *name;
  Fn count, valid;
};

Impl load(const char *file) {
  auto lib = LoadLibraryA(file);
  auto count = reinterpret_cast<Fn>(GetProcAddress(lib, "count_lines"));
  auto valid = reinterpret_cast<Fn>(GetProcAddress(lib, "all_digits"));
  if (!count || !valid) {
    std::fprintf(stderr, "Cannot load %s (%lu)\n", file, GetLastError());
    std::exit(1);
  }
  return {file, count, valid};
}

__declspec(noinline) double measure(Fn fn, const Byte *p, int64_t n,
                                    int reps, int64_t expected) {
  int64_t sum = 0;
  auto start = std::chrono::steady_clock::now();
  for (int i = 0; i < reps; ++i)
    sum += fn(p, n);
  auto elapsed = std::chrono::steady_clock::now() - start;
  if (sum != expected * reps)
    std::abort();
  return std::chrono::duration<double, std::nano>(elapsed).count() / reps;
}

int main(int argc, char **argv) {
  std::vector<Impl> impls{{"MSVC-STL", lines, digits},
                          {"MSVC-SIMD", simdLines, simdDigits}, load("mojo.dll")};
  if (argc > 1)
    impls.push_back(load(argv[1]));
  std::mt19937 rng(42);
  SYSTEM_INFO system{};
  GetSystemInfo(&system);
  const auto page = system.dwPageSize;
  auto base = static_cast<Byte *>(VirtualAlloc(nullptr, 3 * page, MEM_RESERVE,
                                               PAGE_NOACCESS));
  if (!base || !VirtualAlloc(base + page, page, MEM_COMMIT, PAGE_READWRITE))
    return 2;
  // Both ends of the committed page have an inaccessible neighbor.
  for (int n = 1; n <= 1025; ++n) {
    for (auto p : {base + page, base + 2 * page - n}) {
      std::fill_n(p, n, '0');
      for (auto impl : impls)
        if (impl.count(p, n) || !impl.valid(p, n))
          return 3;
      std::fill_n(p, n, '\n');
      for (auto impl : impls)
        if (impl.count(p, n) != n || impl.valid(p, n))
          return 4;
    }
  }
  VirtualFree(base, 0, MEM_RELEASE);
  std::vector<Byte> data((1 << 20) + 128, '7');
  for (int n = 0; n <= 769; ++n) {
    auto p = data.data() + n % 64;
    for (int j = 0; j <= n; ++j) {
      p[j] = '\n';
      for (auto impl : impls)
        if (impl.count(p, n) != (j < n) || impl.valid(p, n) != (n && j == n))
          return 1;
      p[j] = '7';
    }
  }
  std::puts("case,bytes,implementation,median_ns");
  for (int n : {4096, 65536, 1048576}) {
    auto p = data.data() + 3;
    for (int mode = 0; mode < 5; ++mode) {
      const char *names[] = {"count-1-in-80", "count-none", "digits",
                             "digits-last-invalid", "digits-first-invalid"};
      for (int i = 0; i < n; ++i)
        p[i] = mode == 0 && rng() % 80 == 0 ? '\n' : '0' + rng() % 10;
      if (mode == 3)
        p[n - 1] = 'x';
      if (mode == 4)
        p[0] = 'x';
      const auto expected = (mode < 2 ? lines : digits)(p, n);
      std::vector<std::vector<double>> times(impls.size());
      std::vector<int> order;
      for (int k = 0; k < int(impls.size()); ++k)
        order.push_back(k);
      for (int round = 0; round < 12; ++round) {
        std::shuffle(order.begin(), order.end(), rng);
        for (int k : order) {
          auto fn = mode < 2 ? impls[k].count : impls[k].valid;
          int reps = mode == 4 ? 1000000 : (16 << 20) / n;
          auto t = measure(fn, p, n, reps, expected);
          if (round)
            times[k].push_back(t);
        }
      }
      for (int k : order) {
        std::sort(times[k].begin(), times[k].end());
        std::printf("%s,%d,%s,%.2f\n", names[mode], n, impls[k].name, times[k][5]);
      }
    }
  }
}
