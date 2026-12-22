# ===----------------------------------------------------------------------=== #
# Copyright (c) 2026, Modular Inc. All rights reserved.
#
# Licensed under the Apache License v2.0 with LLVM Exceptions:
# https://llvm.org/LICENSE.txt
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
# ===----------------------------------------------------------------------=== #
"""Regression tests for float32 -> bfloat16 narrowing.

On a target with AVX512-BF16 (or AVX10, or AVX-NE-CONVERT) LLVM lowers a
float32-to-bfloat16 cast to VCVTNEPS2BF16, which treats every float32
subnormal input as zero. `_narrow_f32_to_bf16` keeps the hardware path for
normal vectors and falls back to bitwise round-to-nearest-even when a
subnormal is present. These tests pin the bits of that path against an
independent integer reference, for scalar and SIMD widths, and check every
bfloat16 representation through a bfloat16 -> float32 -> bfloat16 round trip.
"""

from std.math.math import (
    _narrow_f32_to_bf16,
    _narrow_f32_to_bf16_bits,
    _narrow_f32_to_bf16_hybrid,
)
from std.testing import TestSuite, assert_equal, assert_true


def _ref_narrow(bits: UInt32) -> UInt16:
    """Independent integer reference: round-to-nearest, ties-to-even.

    NaN stays a quiet NaN with the payload's top bits; everything else is
    rounded on the 16-bit boundary.
    """
    var exp = (bits >> 23) & 0xFF
    var mant = bits & 0x7FFFFF
    if exp == 0xFF and mant != 0:
        return UInt16(((bits >> 16) | 0x40) & 0xFFFF)
    var lsb = (bits >> 16) & 1
    var rounded = (bits + 0x7FFF + lsb) >> 16
    return UInt16(rounded & 0xFFFF)


def _narrow_bits(bits: UInt32) -> UInt16:
    # Runtime input: the value comes from a list, so the compiler cannot fold
    # the conversion at compile time.
    var xs = List[Float32]()
    xs.append(Float32(from_bits=bits))
    var x = xs[0]
    return UInt16(_narrow_f32_to_bf16(SIMD[DType.float32, 1](x)).to_bits()[0])


def _narrow_bits_hybrid(bits: UInt32) -> UInt16:
    var xs = List[Float32]()
    xs.append(Float32(from_bits=bits))
    var x = xs[0]
    return UInt16(_narrow_f32_to_bf16_hybrid(SIMD[DType.float32, 1](x)).to_bits()[0])


def test_narrow_matches_reference() raises:
    # Subnormals, the subnormal/normal boundary, ties, and normals.
    var patterns = List[UInt32]()
    for i in range(1, 256):
        patterns.append(UInt32(i << 16))
        patterns.append(UInt32((i << 16) | 0x80000000))
    # Tie cases: low 16 bits exactly 0x8000, with even and odd upper lsb.
    patterns.append(UInt32(0x3F808000))
    patterns.append(UInt32(0x3F818000))
    patterns.append(UInt32(0x3F828000))
    patterns.append(UInt32(0xBF808000))
    patterns.append(UInt32(0xBF818000))
    # Just below and above a tie.
    patterns.append(UInt32(0x3F807FFF))
    patterns.append(UInt32(0x3F808001))
    # Subnormal-to-normal carry, negative rounding-to-zero, and max-finite overflow.
    patterns.append(UInt32(0x007F7FFF))
    patterns.append(UInt32(0x007F8000))
    patterns.append(UInt32(0x007F8001))
    patterns.append(UInt32(0x807F8000))
    patterns.append(UInt32(0x80007FFF))
    patterns.append(UInt32(0x80008000))
    patterns.append(UInt32(0x80008001))
    patterns.append(UInt32(0x7F7F8000))
    patterns.append(UInt32(0xFF7F8000))
    # Zero, signed zero, infinities, max finite.
    patterns.append(UInt32(0))
    patterns.append(UInt32(0x80000000))
    patterns.append(UInt32(0x7F800000))
    patterns.append(UInt32(0xFF800000))
    patterns.append(UInt32(0x7F7FFFFF))
    patterns.append(UInt32(0xFF7FFFFF))

    for i in range(len(patterns)):
        var bits = patterns[i]
        var want = _ref_narrow(bits)
        assert_equal(_narrow_bits(bits), want)
        assert_equal(_narrow_bits_hybrid(bits), want)
        var xs = List[Float32]()
        xs.append(Float32(from_bits=bits))
        var cast_got = UInt16(xs[0].cast[DType.bfloat16]().to_bits())
        assert_equal(cast_got, want)


def test_narrow_subnormals_preserved() raises:
    # The minimum bfloat16 subnormal is float32 0x00010000.
    assert_equal(_narrow_bits(UInt32(0x00010000)), UInt16(1))
    assert_equal(_narrow_bits(UInt32(0x00020000)), UInt16(2))
    assert_equal(_narrow_bits(UInt32(0x007F0000)), UInt16(0x7F))
    assert_equal(_narrow_bits(UInt32(0x00800000)), UInt16(0x80))
    assert_equal(_narrow_bits(UInt32(0x80010000)), UInt16(0x8001))
    # A float32 subnormal that rounds to zero stays zero (both signs).
    assert_equal(_narrow_bits(UInt32(0x00008000)), UInt16(0))
    assert_equal(_narrow_bits(UInt32(0x00008001)), UInt16(1))
    assert_equal(_narrow_bits(UInt32(0x80008000)), UInt16(0x8000))
    assert_equal(_narrow_bits(UInt32(0x80008001)), UInt16(0x8001))
    # Subnormal-to-normal carry at tie (0x7F is odd -> rounds up to 0x80).
    assert_equal(_narrow_bits(UInt32(0x007F7FFF)), UInt16(0x007F))
    assert_equal(_narrow_bits(UInt32(0x007F8000)), UInt16(0x0080))
    assert_equal(_narrow_bits(UInt32(0x807F8000)), UInt16(0x8080))
    assert_equal(_narrow_bits(UInt32(0x007FFFFF)), UInt16(0x0080))
    assert_equal(_narrow_bits(UInt32(0x807FFFFF)), UInt16(0x8080))
    # Overflow to signed infinity at tie.
    assert_equal(_narrow_bits(UInt32(0x7F7F8000)), UInt16(0x7F80))
    assert_equal(_narrow_bits(UInt32(0xFF7F8000)), UInt16(0xFF80))


def test_narrow_nan_stays_nan() raises:
    # NaN must not round into an infinity, and sign, top payload bits, and
    # quiet bit must all match the exact integer reference.
    var nans = List[UInt32]()
    nans.append(UInt32(0x7F800001))  # signaling NaN, low payload
    nans.append(UInt32(0x7FC00000))  # quiet NaN
    nans.append(UInt32(0x7FFFFFFF))
    nans.append(UInt32(0xFF800001))
    nans.append(UInt32(0xFFC00000))
    nans.append(UInt32(0xFFFFFFFF))
    for i in range(len(nans)):
        var bits = nans[i]
        var want = _ref_narrow(bits)
        assert_equal(_narrow_bits(bits), want)
        assert_equal(_narrow_bits_hybrid(bits), want)
        var xs = List[Float32]()
        xs.append(Float32(from_bits=bits))
        assert_equal(UInt16(xs[0].cast[DType.bfloat16]().to_bits()), want)


def test_narrow_simd_widths() raises:
    # A vector with a subnormal in one lane must keep it while the normal
    # lanes still convert.
    comptime for W in [1, 2, 4, 8, 16, 32]:
        var xs = List[Float32]()
        for i in range(W):
            if i == W // 2:
                xs.append(Float32(from_bits=UInt32(0x00010000)))
            else:
                xs.append(Float32(1.0))
        var v = SIMD[DType.float32, W]()
        for i in range(W):
            v[i] = xs[i]
        var got = _narrow_f32_to_bf16(v)
        var got_cast = v.cast[DType.bfloat16]()
        for i in range(W):
            var expected = UInt16(1) if i == W // 2 else UInt16(0x3F80)
            assert_equal(UInt16(got[i].to_bits()), expected)
            assert_equal(UInt16(got_cast[i].to_bits()), expected)

    # A vector with no subnormal takes the hardware path and must still be
    # bit-exact for ties.
    var normal = SIMD[DType.float32, 4](1.0, 1.5, -2.25, 0.0)
    var got_normal = _narrow_f32_to_bf16(normal)
    assert_equal(
        got_normal.to_bits().cast[DType.uint16](),
        SIMD[DType.uint16, 4](0x3F80, 0x3FC0, 0xC010, 0),
    )

    # Isolate every lower/upper threshold as the single non-1.0 lane so no
    # neighboring subnormal can mask a boundary mistake.
    var isolated = List[UInt32]()
    isolated.append(UInt32(0x00008000))
    isolated.append(UInt32(0x00008001))
    isolated.append(UInt32(0x80008000))
    isolated.append(UInt32(0x80008001))
    isolated.append(UInt32(0x007F7FFF))
    isolated.append(UInt32(0x007F8000))
    isolated.append(UInt32(0x007FFFFF))
    isolated.append(UInt32(0x807FFFFF))
    isolated.append(UInt32(0x00800000))
    isolated.append(UInt32(0x80800000))
    for k in range(len(isolated)):
        var bits = isolated[k]
        var want = _ref_narrow(bits)
        var xs = List[Float32]()
        xs.append(Float32(from_bits=bits))
        var v = SIMD[DType.float32, 16](1.0)
        v[7] = xs[0]
        var got_h = _narrow_f32_to_bf16_hybrid(v)
        var got_c = v.cast[DType.bfloat16]()
        for j in range(16):
            var exp_bits = want if j == 7 else UInt16(0x3F80)
            assert_equal(UInt16(got_h[j].to_bits()), exp_bits)
            assert_equal(UInt16(got_c[j].to_bits()), exp_bits)

    # Mix NaNs (quiet & signaling, both signs) with a subnormal in the same
    # vector so NaNs enter the bitwise fallback path and stay quiet NaNs.
    var mix_bits = List[UInt32]()
    mix_bits.append(UInt32(0x00008001))  # forces fallback
    mix_bits.append(UInt32(0x7F800001))  # +sNaN
    mix_bits.append(UInt32(0x7FC00000))  # +qNaN
    mix_bits.append(UInt32(0x7FFFFFFF))  # +NaN max payload
    mix_bits.append(UInt32(0xFF800001))  # -sNaN
    mix_bits.append(UInt32(0xFFC00000))  # -qNaN
    mix_bits.append(UInt32(0x80008001))  # -subnormal
    mix_bits.append(UInt32(0x7F7FFFFF))  # max finite
    var mix = SIMD[DType.float32, 8]()
    for i in range(8):
        var tmp = List[Float32]()
        tmp.append(Float32(from_bits=mix_bits[i]))
        mix[i] = tmp[0]
    var got_mix_h = _narrow_f32_to_bf16_hybrid(mix)
    var got_mix_c = mix.cast[DType.bfloat16]()
    for i in range(8):
        var b = mix_bits[i]
        var want = _ref_narrow(b)
        assert_equal(UInt16(got_mix_h[i].to_bits()), want)
        assert_equal(UInt16(got_mix_c[i].to_bits()), want)
        if i in (1, 2, 3, 4, 5):
            assert_equal((UInt16(got_mix_h[i].to_bits()) >> 7) & 0xFF, UInt16(0xFF))
            assert_true((UInt16(got_mix_h[i].to_bits()) & 0x40) != 0)


def test_roundtrip_all_bfloat16() raises:
    # Every bfloat16 representation widened to float32 and narrowed back must
    # return the same bits, except a signaling NaN, which becomes quiet.
    for i in range(65536):
        var bits = UInt16(i)
        var f32 = SIMD[DType.bfloat16, 1](from_bits=bits).cast[DType.float32]()
        var back = UInt16(_narrow_f32_to_bf16(f32).to_bits()[0])
        var exp = (bits >> 7) & 0x7F
        var mant = bits & 0x7F
        if exp == 0x7F and mant != 0:
            # NaN: the payload's top bits are kept. A signaling NaN may stay
            # signaling (hardware path) or become quiet (bitwise path).
            assert_true(back == bits or back == (bits | 0x40))
        else:
            assert_equal(back, bits)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
