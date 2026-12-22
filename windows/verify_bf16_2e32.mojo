"""Exhaustive 2^32 isolated splat-vector check of f32 -> bf16 narrowing.

Every single IEEE 754 float32 bit pattern is splatted across all 16 lanes so
no neighboring lane can trigger the software fallback on its behalf.
Note: run on a quiet CPU after rebuilding std.mojoc.
"""

from std.math.math import _narrow_f32_to_bf16_hybrid


def main() raises:
    comptime U32 = SIMD[DType.uint32, 16]
    comptime F32 = SIMD[DType.float32, 16]
    var v_val = UInt32(0)
    while True:
        var b = U32(v_val)
        var f = F32(from_bits=b)
        var got_h = _narrow_f32_to_bf16_hybrid(f).to_bits().cast[DType.uint16]()[0]
        var got_c = f.cast[DType.bfloat16]().to_bits().cast[DType.uint16]()[0]
        var exp = (v_val >> 23) & 0xFF
        var mant = v_val & 0x7FFFFF
        var want: UInt16
        if exp == 0xFF and mant != 0:
            want = UInt16(((v_val >> 16) | 0x40) & 0xFFFF)
        else:
            var lsb = (v_val >> 16) & 1
            want = UInt16(((v_val + 0x7FFF + lsb) >> 16) & 0xFFFF)
        if got_h != want or got_c != want:
            raise Error(
                t"Mismatch at bits={v_val} hybrid={got_h} cast={got_c} want={want}"
            )
        if v_val == 0xFFFFFFFF:
            break
        v_val += 1
    print("Exhaustive 2^32 isolated splat f32 -> bf16 check PASSED (0 mismatches).")
