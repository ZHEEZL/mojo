// Honest comparison of f32 -> bf16 narrowing: Mojo (raw HW / hybrid / cast / bits)
// vs C++ (AVX-512BF16 intrinsic + bitwise RNE + hybrid). Same arrays, warmup,
// shuffled rounds, median ns/vector, exact bit verification.
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <immintrin.h>
#include <random>
#include <vector>
#define NOMINMAX
#include <windows.h>

using Fn = void (*)(const float *, uint16_t *, int64_t);

static uint16_t ref_narrow(uint32_t bits) {
  uint32_t exp = (bits >> 23) & 0xFFu;
  uint32_t mant = bits & 0x7FFFFFu;
  if (exp == 0xFFu && mant != 0u)
    return static_cast<uint16_t>(((bits >> 16) | 0x40u) & 0xFFFFu);
  uint32_t lsb = (bits >> 16) & 1u;
  return static_cast<uint16_t>(((bits + 0x7FFFu + lsb) >> 16) & 0xFFFFu);
}

__declspec(noinline) void cpp_bits(const float *src, uint16_t *dst, int64_t n) {
  for (int64_t i = 0; i < n; ++i) {
    uint32_t bits = 0;
    std::memcpy(&bits, &src[i], sizeof(bits));
    dst[i] = ref_narrow(bits);
  }
}

static __forceinline void cpp_bits_simd_16_hoisted(
    const float *src, uint16_t *dst, const __m512i bias, const __m512i one,
    const __m256i qnan16) {
  __m512 v = _mm512_loadu_ps(src);
  __m512i b = _mm512_castps_si512(v);
  __mmask16 is_nan = _mm512_cmp_ps_mask(v, v, _CMP_UNORD_Q);
  __m512i hi = _mm512_srli_epi32(b, 16);
  __m512i lsb = _mm512_and_si512(hi, one);
  __m512i rounded = _mm512_srli_epi32(
      _mm512_add_epi32(_mm512_add_epi32(b, bias), lsb), 16);
  __m256i out = _mm512_cvtepi32_epi16(rounded);
  __m256i nan16 = _mm256_or_si256(_mm512_cvtepi32_epi16(hi), qnan16);
  out = _mm256_mask_mov_epi16(out, is_nan, nan16);
  _mm256_storeu_si256(reinterpret_cast<__m256i *>(dst), out);
}

__declspec(noinline) void cpp_bits_simd(const float *src, uint16_t *dst, int64_t n) {
  const __m512i bias = _mm512_set1_epi32(0x7FFF);
  const __m512i one = _mm512_set1_epi32(1);
  const __m256i qnan16 = _mm256_set1_epi16(0x0040);
  for (int64_t i = 0; i + 16 <= n; i += 16)
    cpp_bits_simd_16_hoisted(src + i, dst + i, bias, one, qnan16);
}

#if defined(__AVX512BF16__) || defined(_MSC_VER)
__declspec(noinline) void cpp_hw_bf16(const float *src, uint16_t *dst, int64_t n) {
  for (int64_t i = 0; i + 16 <= n; i += 16) {
    __m512 v = _mm512_loadu_ps(src + i);
    __m256bh r = _mm512_cvtneps_pbh(v);
    _mm256_storeu_si256(reinterpret_cast<__m256i *>(dst + i),
                        reinterpret_cast<const __m256i &>(r));
  }
}

__declspec(noinline) void cpp_hybrid_bf16(const float *src, uint16_t *dst, int64_t n) {
  const __m512i abs_mask = _mm512_set1_epi32(0x7FFFFFFF);
  const __m512i lo = _mm512_set1_epi32(0x8001);
  const __m512i range = _mm512_set1_epi32(0x007F7FFF);
  const __m512i bias = _mm512_set1_epi32(0x7FFF);
  const __m512i one = _mm512_set1_epi32(1);
  const __m256i qnan16 = _mm256_set1_epi16(0x0040);
  for (int64_t i = 0; i + 16 <= n; i += 16) {
    __m512i b = _mm512_loadu_si512(src + i);
    __m512i abs_b = _mm512_and_si512(b, abs_mask);
    __mmask16 has_sub = _mm512_cmplt_epu32_mask(_mm512_sub_epi32(abs_b, lo), range);
    if (has_sub) {
      cpp_bits_simd_16_hoisted(src + i, dst + i, bias, one, qnan16);
    } else {
      __m512 v = _mm512_castsi512_ps(b);
      __m256bh r = _mm512_cvtneps_pbh(v);
      _mm256_storeu_si256(reinterpret_cast<__m256i *>(dst + i),
                          reinterpret_cast<const __m256i &>(r));
    }
  }
}

__declspec(noinline) void cpp_block_min_bf16(const float *src, uint16_t *dst, int64_t n) {
  const __m512i abs_mask = _mm512_set1_epi32(0x7FFFFFFF);
  const __m512i lo = _mm512_set1_epi32(0x8001);
  const __m512i range = _mm512_set1_epi32(0x007F7FFF);
  const __m512i bias = _mm512_set1_epi32(0x7FFF);
  const __m512i one = _mm512_set1_epi32(1);
  const __m256i qnan16 = _mm256_set1_epi16(0x0040);
  __m512i acc = _mm512_set1_epi32(static_cast<int>(0xFFFFFFFFu));
  for (int64_t i = 0; i + 16 <= n; i += 16) {
    __m512i b = _mm512_loadu_si512(src + i);
    __m512i abs_b = _mm512_and_si512(b, abs_mask);
    acc = _mm512_min_epu32(acc, _mm512_sub_epi32(abs_b, lo));
    __m512 v = _mm512_castsi512_ps(b);
    __m256bh r = _mm512_cvtneps_pbh(v);
    _mm256_storeu_si256(reinterpret_cast<__m256i *>(dst + i),
                        reinterpret_cast<const __m256i &>(r));
  }
  if (_mm512_cmplt_epu32_mask(acc, range)) {
    for (int64_t i = 0; i + 16 <= n; i += 16)
      cpp_bits_simd_16_hoisted(src + i, dst + i, bias, one, qnan16);
  }
}
#endif

__declspec(noinline) void cpp_block_min_32_bf16(const float *src, uint16_t *dst, int64_t n) {
  const __m512i abs_mask = _mm512_set1_epi32(0x7FFFFFFF);
  const __m512i lo = _mm512_set1_epi32(0x8001);
  const __m512i range = _mm512_set1_epi32(0x007F7FFF);
  const __m512i bias = _mm512_set1_epi32(0x7FFF);
  const __m512i one = _mm512_set1_epi32(1);
  const __m256i qnan16 = _mm256_set1_epi16(0x0040);
  constexpr int64_t BLOCK = 32 * 16;
  for (int64_t base = 0; base + BLOCK <= n; base += BLOCK) {
    __m512i acc = _mm512_set1_epi32(static_cast<int>(0xFFFFFFFFu));
    for (int64_t i = base; i < base + BLOCK; i += 16) {
      __m512i b = _mm512_loadu_si512(src + i);
      __m512i abs_b = _mm512_and_si512(b, abs_mask);
      acc = _mm512_min_epu32(acc, _mm512_sub_epi32(abs_b, lo));
      __m512 v = _mm512_castsi512_ps(b);
      __m256bh r = _mm512_cvtneps_pbh(v);
      _mm256_storeu_si256(reinterpret_cast<__m256i *>(dst + i),
                          reinterpret_cast<const __m256i &>(r));
    }
    if (_mm512_cmplt_epu32_mask(acc, range)) {
      for (int64_t j = base; j < base + BLOCK; j += 16)
        cpp_bits_simd_16_hoisted(src + j, dst + j, bias, one, qnan16);
    }
  }
}

struct Impl {
  const char *name;
  Fn fn;
  bool preserves_subnormals;
};

static Fn load_fn(HMODULE lib, const char *name) {
  auto fn = reinterpret_cast<Fn>(GetProcAddress(lib, name));
  if (!fn) {
    std::fprintf(stderr, "Missing export %s (%lu)\n", name, GetLastError());
    std::exit(1);
  }
  return fn;
}

__declspec(noinline) double measure(Fn fn, const float *src, uint16_t *dst,
                                    int64_t n, int reps) {
  auto t0 = std::chrono::steady_clock::now();
  for (int r = 0; r < reps; ++r)
    fn(src, dst, n);
  auto t1 = std::chrono::steady_clock::now();
  return std::chrono::duration<double, std::nano>(t1 - t0).count() /
         (static_cast<double>(reps) * (n / 16));
}

int main() {
  SetThreadAffinityMask(GetCurrentThread(), 1ull << 2);
  HMODULE lib = LoadLibraryA("mojo_bf16.dll");
  if (!lib) {
    std::fprintf(stderr, "Cannot load mojo_bf16.dll (%lu)\n", GetLastError());
    return 1;
  }
  std::vector<Impl> impls{
      {"mojo-raw-hw", load_fn(lib, "mojo_bf16_raw_hw"), false},
      {"mojo-hybrid", load_fn(lib, "mojo_bf16_hybrid"), true},
      {"mojo-hybrid-fast", load_fn(lib, "mojo_bf16_hybrid_fast"), true},
      {"mojo-hybrid-v2", load_fn(lib, "mojo_bf16_hybrid_v2"), true},
      {"mojo-block-min", load_fn(lib, "mojo_bf16_block_min"), true},
      {"mojo-block-min-32", load_fn(lib, "mojo_bf16_block_min_32"), true},
      {"mojo-cast", load_fn(lib, "mojo_bf16_cast"), true},
      {"mojo-bits", load_fn(lib, "mojo_bf16_bits"), true},
      {"cpp-bits-simd", cpp_bits_simd, true},
#if defined(__AVX512BF16__) || defined(_MSC_VER)
      {"cpp-raw-hw", cpp_hw_bf16, false},
      {"cpp-hybrid", cpp_hybrid_bf16, true},
      {"cpp-block-min", cpp_block_min_bf16, true},
      {"cpp-block-min-32", cpp_block_min_32_bf16, true},
#endif
  };

  constexpr int64_t N = 1 << 14; // 16384 floats = 1024 x 16-lane vectors
  std::vector<float> normal(N, 1.5f);
  std::vector<float> tiny_zero(N, 0.0f);
  std::vector<float> one_sub(N, 1.5f);
  std::vector<float> all_sub(N, 0.0f);
  for (int64_t i = 0; i < N; ++i) {
    // Subnormals in 0x00000001..0x00008000 all round to +-0 in bf16.
    uint32_t bits = static_cast<uint32_t>(((i % 0x8000) + 1) | ((i & 1) ? 0x80000000u : 0u));
    std::memcpy(&tiny_zero[i], &bits, sizeof(float));
  }
  uint32_t min_sub = 0x00010000u;
  std::memcpy(&one_sub[N / 2 + 3], &min_sub, sizeof(float));
  for (int64_t i = 0; i < N; ++i) {
    uint32_t bits = static_cast<uint32_t>(((i % 127) + 1) << 16);
    std::memcpy(&all_sub[i], &bits, sizeof(float));
  }
  std::vector<uint16_t> out(N, 0);

  // Correctness check first across all elements and datasets.
  auto check_all = [&](const std::vector<float> &src, const char *label) {
    std::vector<uint16_t> expected(N);
    cpp_bits(src.data(), expected.data(), N);
    for (const auto &impl : impls) {
      std::fill(out.begin(), out.end(), uint16_t(0xDEAD));
      impl.fn(src.data(), out.data(), N);
      if (impl.preserves_subnormals) {
        for (int64_t i = 0; i < N; ++i) {
          if (out[i] != expected[i]) {
            std::fprintf(stderr, "FAIL %s [%s] idx=%lld got=%#x want=%#x\n",
                         impl.name, label, static_cast<long long>(i), out[i],
                         expected[i]);
            std::exit(2);
          }
        }
      } else if (std::strcmp(label, "one-subnormal") == 0 && out[N / 2 + 3] != 0) {
        std::fprintf(stderr, "NOTE %s unexpectedly kept subnormal: %#x\n",
                     impl.name, out[N / 2 + 3]);
      }
    }
  };
  check_all(normal, "normal");
  check_all(tiny_zero, "tiny-to-zero");
  check_all(one_sub, "one-subnormal");
  check_all(all_sub, "all-subnormal");

  std::mt19937 rng(42);
  std::puts("dataset,impl,median_ns_per_16lanes");
  struct Case {
    const char *name;
    const float *data;
  } cases[] = {
      {"normal", normal.data()},
      {"tiny-to-zero", tiny_zero.data()},
      {"one-subnormal", one_sub.data()},
      {"all-subnormal", all_sub.data()},
  };
  for (const auto &c : cases) {
    std::vector<std::vector<double>> times(impls.size());
    std::vector<int> order(impls.size());
    for (int i = 0; i < int(impls.size()); ++i)
      order[i] = i;
    for (int round = 0; round < 12; ++round) {
      std::shuffle(order.begin(), order.end(), rng);
      for (int k : order) {
        double ns = measure(impls[k].fn, c.data, out.data(), N, 400);
        if (round > 0)
          times[k].push_back(ns);
      }
    }
    for (size_t k = 0; k < impls.size(); ++k) {
      std::sort(times[k].begin(), times[k].end());
      std::printf("%s,%s,%.3f\n", c.name, impls[k].name, times[k][5]);
    }
  }
  return 0;
}
