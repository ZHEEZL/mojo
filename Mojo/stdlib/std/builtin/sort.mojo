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
"""Implements the built-in `sort` function.

These are Mojo built-ins, so you don't need to import them.
"""

from std.math import ceil, iota

from std.sys import CompilationTarget, bit_width_of, size_of
from std.sys.intrinsics import masked_load, masked_store
from std.bit import count_leading_zeros
from std.collections import Span
from std.memory.alloc import alloc, dealloc, Layout

# ===-----------------------------------------------------------------------===#
# sort
# ===-----------------------------------------------------------------------===#

comptime insertion_sort_threshold = 32
"""Threshold below which insertion sort is used instead of quicksort."""


@inline(.always)
def _insertion_sort[
    T: Copyable,
    origin: MutOrigin,
    //,
](span: Span[T, origin], cmp_fn: Some[def(T, T) -> Bool]):
    """Sorts the array[start:end] slice"""
    var array = span.unsafe_ptr().as_unsafe_any_origin()
    var size = len(span)

    for i in range(1, size):
        var value = array.unsafe_offset(i).unsafe_take_pointee()
        var j = i

        # Find the placement of the value in the array, shifting as we try to
        # find the position. Throughout, we assume array[start:i] has already
        # been sorted.
        while j > 0 and cmp_fn(value, array.unsafe_offset(j - 1)[]):
            array.unsafe_offset(j).unsafe_write_move_from(
                array.unsafe_offset(j - 1)
            )
            j -= 1

        array.unsafe_offset(j).unsafe_write(value^)


# put everything that's "<" to the left of pivot
@inline(.always)
def _quicksort_partition_right[
    T: Copyable,
    origin: MutOrigin,
    //,
](span: Span[T, origin], cmp_fn: Some[def(T, T) -> Bool]) -> Int:
    var size = len(span)

    var left = 1
    var right = size - 1
    ref pivot_value = span.unsafe_get(0)

    while True:
        # no need for left < right since quick sort pick median of 3 as pivot
        while cmp_fn(span.unsafe_get(left), pivot_value):
            left += 1
        while left < right and not cmp_fn(span.unsafe_get(right), pivot_value):
            right -= 1
        if left >= right:
            var pivot_pos = left - 1
            span.unsafe_swap_elements(pivot_pos, 0)
            return pivot_pos
        span.unsafe_swap_elements(left, right)
        left += 1
        right -= 1


# put everything that's "<=" to the left of pivot
@inline(.always)
def _quicksort_partition_left[
    T: Copyable,
    origin: MutOrigin,
    //,
](span: Span[T, origin], cmp_fn: Some[def(T, T) -> Bool]) -> Int:
    var size = len(span)

    var left = 1
    var right = size - 1
    ref pivot_value = span.unsafe_get(0)

    while True:
        while left < right and not cmp_fn(pivot_value, span.unsafe_get(left)):
            left += 1
        while cmp_fn(pivot_value, span.unsafe_get(right)):
            right -= 1
        if left >= right:
            var pivot_pos = left - 1
            span.unsafe_swap_elements(pivot_pos, 0)
            return pivot_pos
        span.unsafe_swap_elements(left, right)
        left += 1
        right -= 1


def _heap_sort_fix_down[
    T: Copyable,
    origin: MutOrigin,
    //,
](span: Span[T, origin], idx: Int, cmp_fn: Some[def(T, T) -> Bool]):
    var size = len(span)
    var i = idx
    var j = i * 2 + 1
    while j < size:  # has left child
        # if right child exist and has higher value, swap with right
        if i * 2 + 2 < size and cmp_fn(
            span.unsafe_get(j), span.unsafe_get(i * 2 + 2)
        ):
            j = i * 2 + 2
        if not cmp_fn(span.unsafe_get(i), span.unsafe_get(j)):
            return
        span.unsafe_swap_elements(j, i)
        i = j
        j = i * 2 + 1


@inline(.always)
def _heap_sort[
    T: Copyable,
    origin: MutOrigin,
    //,
](span: Span[T, origin], cmp_fn: Some[def(T, T) -> Bool]):
    var size = len(span)
    # heapify
    for i in range(size // 2 - 1, -1, -1):
        _heap_sort_fix_down(span, i, cmp_fn)
    # sort
    while size > 1:
        size -= 1
        span.unsafe_swap_elements(0, size)
        _heap_sort_fix_down(span, 0, cmp_fn)


@inline(.always)
def _estimate_initial_height(size: Int) -> Int:
    # Compute the log2 of the size rounded upward.
    var log2: Int = (bit_width_of[DType.int]() - 1) ^ count_leading_zeros(
        size | 1
    )
    # The number 1.3 was chosen by experimenting the max stack size for random
    # input. This also depends on insertion_sort_threshold
    return max(2, Int(ceil(1.3 * Float64(log2))))


@inline(.always)
def _delegate_small_sort[
    T: Copyable,
    origin: MutOrigin,
    //,
](span: Span[T, origin], cmp_fn: Some[def(T, T) -> Bool]):
    var size = len(span)
    if size == 2:
        _small_sort[2](span, cmp_fn)

        return
    if size == 3:
        _small_sort[3](span, cmp_fn)
        return

    if size == 4:
        _small_sort[4](span, cmp_fn)
        return

    if size == 5:
        _small_sort[5](span, cmp_fn)
        return


# FIXME (MSTDL-808): Using _Pair over Span results in 1-3% improvement
# struct _Pair[T: AnyType]:
#     var ptr: Pointer[T]
#     var len: Int


@inline(.always)
def _quicksort[
    T: Copyable,
    origin: MutOrigin,
    //,
    *,
    do_smallsort: Bool = False,
](span: Span[T, origin], cmp_fn: Some[def(T, T) -> Bool]):
    var size = len(span)
    if size == 0:
        return

    var stack = List[Span[T, origin]](capacity=_estimate_initial_height(size))
    stack.append(span)
    while len(stack) > 0:
        var interval = stack.pop()
        var len = len(interval)

        comptime if do_smallsort:
            if len <= 5:
                _delegate_small_sort(interval, cmp_fn)
                continue

        if len < insertion_sort_threshold:
            _insertion_sort(interval, cmp_fn)
            continue

        # pick median of 3 as pivot
        _sort3(interval, len >> 1, 0, len - 1, cmp_fn)

        # if ptr[-1] == pivot_value, then everything in between will
        # be the same, so no need to recurse that interval
        # already have array[-1] <= array[0]
        var interval_ptr = interval.unsafe_ptr()
        if interval_ptr > span.unsafe_ptr() and not cmp_fn(
            interval_ptr.unsafe_offset(-1)[], interval_ptr.unsafe_offset(0)[]
        ):
            var pivot = _quicksort_partition_left(interval, cmp_fn)
            if len > pivot + 2:
                stack.append(
                    interval.unsafe_subspan(
                        offset=pivot + 1, length=len - pivot - 1
                    )
                )
            continue

        var pivot = _quicksort_partition_right(interval, cmp_fn)

        if len > pivot + 2:
            stack.append(
                interval.unsafe_subspan(
                    offset=pivot + 1, length=len - pivot - 1
                )
            )

        if pivot > 1:
            stack.append(interval.unsafe_subspan(offset=0, length=pivot))


# ===-----------------------------------------------------------------------===#
# radix sort (integral ascending, unstable)
# ===-----------------------------------------------------------------------===#


@inline(.always)
def _radix_key[dtype: DType, is_signed: Bool](v: Scalar[dtype]) -> UInt64:
    comptime bit_w = bit_width_of[dtype]()
    comptime sign_xor = (UInt64(1) << UInt64(bit_w - 1)) if is_signed else UInt64(0)
    return v.cast[DType.uint64]() ^ sign_xor


@inline(.always)
def _radix_copy[dtype: DType](
    dst: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    src: ImmPointer[Scalar[dtype], ImmUntrackedOrigin],
    n: Int,
):
    comptime w = 64 // (bit_width_of[dtype]() // 8)
    var i = 0
    while i + w <= n:
        dst.unsafe_store(i, src.unsafe_load[width=w](i))
        i += w
    while i < n:
        dst.unsafe_offset(i).unsafe_store(src.unsafe_offset(i)[])
        i += 1


@inline(.always)
def _radix_insertion_sort[dtype: DType, is_signed: Bool](
    ptr: MutPointer[Scalar[dtype], MutUntrackedOrigin], n: Int
):
    for i in range(1, n):
        var v = ptr.unsafe_offset(i)[]
        var kv = _radix_key[dtype, is_signed](v)
        var j = i
        while j > 0 and kv < _radix_key[dtype, is_signed](
            ptr.unsafe_offset(j - 1)[]
        ):
            ptr.unsafe_offset(j).unsafe_store(ptr.unsafe_offset(j - 1)[])
            j -= 1
        ptr.unsafe_offset(j).unsafe_store(v)


@inline(.always)
def _bitonic_merge8_u64(v_in: SIMD[DType.uint64, 8]) -> SIMD[DType.uint64, 8]:
    comptime m4 = SIMD[DType.bool, 8](
        True, True, True, True, False, False, False, False
    )
    comptime m2 = SIMD[DType.bool, 8](
        True, True, False, False, True, True, False, False
    )
    comptime m1 = SIMD[DType.bool, 8](
        True, False, True, False, True, False, True, False
    )
    var v = v_in
    var p = v.shuffle[4, 5, 6, 7, 0, 1, 2, 3]()
    v = m4.select(min(v, p), max(v, p))
    p = v.shuffle[2, 3, 0, 1, 6, 7, 4, 5]()
    v = m2.select(min(v, p), max(v, p))
    p = v.shuffle[1, 0, 3, 2, 5, 4, 7, 6]()
    v = m1.select(min(v, p), max(v, p))
    return v


@inline(.always)
def _bitonic_sort8_u64(v_in: SIMD[DType.uint64, 8]) -> SIMD[DType.uint64, 8]:
    comptime m4 = SIMD[DType.bool, 8](
        True, True, True, True, False, False, False, False
    )
    comptime m2 = SIMD[DType.bool, 8](
        True, True, False, False, True, True, False, False
    )
    comptime m1 = SIMD[DType.bool, 8](
        True, False, True, False, True, False, True, False
    )
    var v = v_in
    var p = v.shuffle[1, 0, 3, 2, 5, 4, 7, 6]()
    v = m1.select(min(v, p), max(v, p))
    p = v.shuffle[3, 2, 1, 0, 7, 6, 5, 4]()
    v = m2.select(min(v, p), max(v, p))
    p = v.shuffle[1, 0, 3, 2, 5, 4, 7, 6]()
    v = m1.select(min(v, p), max(v, p))
    p = v.shuffle[7, 6, 5, 4, 3, 2, 1, 0]()
    v = m4.select(min(v, p), max(v, p))
    p = v.shuffle[2, 3, 0, 1, 6, 7, 4, 5]()
    v = m2.select(min(v, p), max(v, p))
    p = v.shuffle[1, 0, 3, 2, 5, 4, 7, 6]()
    v = m1.select(min(v, p), max(v, p))
    return v


@inline(.always)
def _bitonic_merge16_u64(
    a: SIMD[DType.uint64, 8], b: SIMD[DType.uint64, 8]
) -> Tuple[SIMD[DType.uint64, 8], SIMD[DType.uint64, 8]]:
    return (_bitonic_merge8_u64(min(a, b)), _bitonic_merge8_u64(max(a, b)))


@inline(.always)
def _bitonic_sort16_u64(
    a_in: SIMD[DType.uint64, 8], b_in: SIMD[DType.uint64, 8]
) -> Tuple[SIMD[DType.uint64, 8], SIMD[DType.uint64, 8]]:
    var a = _bitonic_sort8_u64(a_in)
    var b = _bitonic_sort8_u64(b_in)
    return _bitonic_merge16_u64(a, b.reversed())


@inline(.always)
def _bitonic_sort32_u64(
    a0: SIMD[DType.uint64, 8],
    a1: SIMD[DType.uint64, 8],
    b0: SIMD[DType.uint64, 8],
    b1: SIMD[DType.uint64, 8],
) -> Tuple[
    SIMD[DType.uint64, 8],
    SIMD[DType.uint64, 8],
    SIMD[DType.uint64, 8],
    SIMD[DType.uint64, 8],
]:
    var sa = _bitonic_sort16_u64(a0, a1)
    var sb = _bitonic_sort16_u64(b0, b1)
    var br0 = sb[1].reversed()
    var br1 = sb[0].reversed()
    var rlo = _bitonic_merge16_u64(min(sa[0], br0), min(sa[1], br1))
    var rhi = _bitonic_merge16_u64(max(sa[0], br0), max(sa[1], br1))
    return (rlo[0], rlo[1], rhi[0], rhi[1])


def _bitonic_sort_u64_17_32[is_signed: Bool](
    ptr: MutPointer[UInt64, MutUntrackedOrigin], n: Int
):
    comptime lanes = iota[DType.uint8, 8]()
    comptime sign_val = (UInt64(1) << 63) if is_signed else UInt64(0)
    comptime sign_vec = SIMD[DType.uint64, 8](sign_val)
    comptime pad_val = UInt64(0x7FFFFFFFFFFFFFFF) if is_signed else UInt64.max
    comptime pad_vec = SIMD[DType.uint64, 8](pad_val)
    comptime max_vec = SIMD[DType.uint64, 8](UInt64.max)

    var a0 = ptr.unsafe_load[width=8](0)
    var a1 = ptr.unsafe_load[width=8](8)
    comptime if is_signed:
        a0 ^= sign_vec
        a1 ^= sign_vec
    if n <= 24:
        var m2 = lanes.lt(UInt8(n - 16))
        var b0 = masked_load[8](ptr.as_imm().unsafe_offset(16), m2, pad_vec)
        comptime if is_signed:
            b0 ^= sign_vec
        var r = _bitonic_sort32_u64(a0, a1, b0, max_vec)
        var o0 = r[0]
        var o1 = r[1]
        var o2 = r[2]
        comptime if is_signed:
            o0 ^= sign_vec
            o1 ^= sign_vec
            o2 ^= sign_vec
        ptr.unsafe_store(0, o0)
        ptr.unsafe_store(8, o1)
        masked_store(o2, ptr.unsafe_offset(16), m2)
    else:
        var m_hi = lanes.lt(UInt8(n - 24))
        var b0 = ptr.unsafe_load[width=8](16)
        var b1 = masked_load[8](ptr.as_imm().unsafe_offset(24), m_hi, pad_vec)
        comptime if is_signed:
            b0 ^= sign_vec
            b1 ^= sign_vec
        var r = _bitonic_sort32_u64(a0, a1, b0, b1)
        var o0 = r[0]
        var o1 = r[1]
        var o2 = r[2]
        var o3 = r[3]
        comptime if is_signed:
            o0 ^= sign_vec
            o1 ^= sign_vec
            o2 ^= sign_vec
            o3 ^= sign_vec
        ptr.unsafe_store(0, o0)
        ptr.unsafe_store(8, o1)
        ptr.unsafe_store(16, o2)
        masked_store(o3, ptr.unsafe_offset(24), m_hi)


@inline(.always)
def _bitonic_sort_u64_le32[is_signed: Bool](
    ptr: MutPointer[UInt64, MutUntrackedOrigin], n: Int
):
    comptime lanes = iota[DType.uint8, 8]()
    comptime sign_val = (UInt64(1) << 63) if is_signed else UInt64(0)
    comptime sign_vec = SIMD[DType.uint64, 8](sign_val)
    comptime pad_val = UInt64(0x7FFFFFFFFFFFFFFF) if is_signed else UInt64.max
    comptime pad_vec = SIMD[DType.uint64, 8](pad_val)

    if n <= 8:
        var m = lanes.lt(UInt8(n))
        var v = masked_load[8](ptr.as_imm(), m, pad_vec)
        comptime if is_signed:
            v ^= sign_vec
        v = _bitonic_sort8_u64(v)
        comptime if is_signed:
            v ^= sign_vec
        masked_store(v, ptr, m)
    elif n <= 16:
        var m = lanes.lt(UInt8(n - 8))
        var a = ptr.unsafe_load[width=8](0)
        var b = masked_load[8](ptr.as_imm().unsafe_offset(8), m, pad_vec)
        comptime if is_signed:
            a ^= sign_vec
            b ^= sign_vec
        var r = _bitonic_sort16_u64(a, b)
        var o0 = r[0]
        var o1 = r[1]
        comptime if is_signed:
            o0 ^= sign_vec
            o1 ^= sign_vec
        ptr.unsafe_store(0, o0)
        masked_store(o1, ptr.unsafe_offset(8), m)
    else:
        _bitonic_sort_u64_17_32[is_signed](ptr, n)


@inline(.always)
def _msd_l3_4bit_local[is_signed: Bool, l_orig: MutOrigin](
    ptr: MutPointer[UInt64, MutUntrackedOrigin],
    scratch_fallback: MutPointer[UInt64, MutUntrackedOrigin],
    n: Int,
    eff_shift: Int,
    local_buf: MutPointer[UInt64, l_orig],
):
    """4-bit (16-bucket) L1d-resident MSD pass for 32 < n <= 512."""
    var counts = Array[UInt32, 16](fill=0)
    var offsets = Array[UInt32, 16](uninitialized=True)
    var cp = counts.unsafe_ptr()
    var op = offsets.unsafe_ptr()
    var sh = UInt64(eff_shift)
    for i in range(n):
        var k = Int(
            (_radix_key[DType.uint64, is_signed](ptr.unsafe_offset(i)[]) >> sh)
            & 0xF
        )
        cp.unsafe_offset(k).unsafe_store(cp.unsafe_offset(k)[] + 1)
    var s: UInt32 = 0
    for k in range(16):
        op.unsafe_offset(k).unsafe_store(s)
        s += cp.unsafe_offset(k)[]
    for i in range(n):
        var v = ptr.unsafe_offset(i)[]
        var k = Int((_radix_key[DType.uint64, is_signed](v) >> sh) & 0xF)
        var pos = Int(op.unsafe_offset(k)[])
        op.unsafe_offset(k).unsafe_store(UInt32(pos + 1))
        local_buf.unsafe_offset(pos).unsafe_store(v)
    var ci = 0
    while ci + 8 <= n:
        ptr.unsafe_store(ci, local_buf.unsafe_load[width=8](ci))
        ci += 8
    while ci < n:
        ptr.unsafe_offset(ci).unsafe_store(local_buf.unsafe_offset(ci)[])
        ci += 1
    var off = 0
    for k in range(16):
        var ksz = Int(cp.unsafe_offset(k)[])
        if ksz == 2:
            var p = ptr.unsafe_offset(off)
            var a = p.unsafe_offset(0)[]
            var c = p.unsafe_offset(1)[]
            if _radix_key[DType.uint64, is_signed](c) < _radix_key[
                DType.uint64, is_signed
            ](a):
                p.unsafe_offset(0).unsafe_store(c)
                p.unsafe_offset(1).unsafe_store(a)
        elif ksz > 2:
            if ksz <= 32:
                _bitonic_sort_u64_le32[is_signed](ptr.unsafe_offset(off), ksz)
            else:
                _msd_radix_rec[DType.uint64, is_signed](
                    ptr.unsafe_offset(off),
                    scratch_fallback.unsafe_offset(off),
                    ksz,
                    (eff_shift - 1) & ~7,
                    True,
                    allow_4bit=False,
                )
        off += ksz


@inline(.always)
def _radix_small_sort[dtype: DType, is_signed: Bool](
    ptr: MutPointer[Scalar[dtype], MutUntrackedOrigin], n: Int
):
    comptime if (
        dtype == DType.uint64 and CompilationTarget._has_feature["avx512f"]()
    ):
        if n <= 6:
            _radix_insertion_sort[dtype, is_signed](ptr, n)
        else:
            _bitonic_sort_u64_le32[is_signed](ptr.unsafe_bitcast[UInt64](), n)
    else:
        _radix_insertion_sort[dtype, is_signed](ptr, n)


@inline(.always)
def _radix_try_sorted_or_rev[dtype: DType, is_signed: Bool](
    ptr: MutPointer[Scalar[dtype], MutUntrackedOrigin], n: Int
) -> Bool:
    if n < 2:
        return True
    comptime bit_w = bit_width_of[dtype]()
    comptime w = 64 // (bit_w // 8)
    comptime sign_val = Scalar[dtype](
        UInt64(1) << UInt64(bit_w - 1)
    ) if is_signed else Scalar[dtype](0)
    comptime sign_vec = SIMD[dtype, w](sign_val)
    var k0 = _radix_key[dtype, is_signed](ptr.unsafe_offset(0)[])
    var k1 = _radix_key[dtype, is_signed](ptr.unsafe_offset(1)[])
    var check_rev = False
    if k1 < k0:
        check_rev = True
    else:
        var i = 1
        var prev_k = k1
        if n >= 3:
            var k2 = _radix_key[dtype, is_signed](ptr.unsafe_offset(2)[])
            if k2 < k1:
                if k1 != k0:
                    return False
                check_rev = True
            else:
                i = 2
                prev_k = k2
        if not check_rev:
            while i + w + 1 <= n:
                var v0 = ptr.unsafe_load[width=w](i)
                var v1 = ptr.unsafe_load[width=w](i + 1)
                comptime if is_signed:
                    v0 ^= sign_vec
                    v1 ^= sign_vec
                if v0.gt(v1).reduce_or():
                    break
                i += w
            prev_k = _radix_key[dtype, is_signed](ptr.unsafe_offset(i)[])
            i += 1
            while i < n:
                var k = _radix_key[dtype, is_signed](ptr.unsafe_offset(i)[])
                if k < prev_k:
                    break
                prev_k = k
                i += 1
            if i == n:
                return True
            if prev_k != k0:
                return False
            check_rev = True
    if check_rev:
        var j = 1
        if n >= 3:
            var k2 = _radix_key[dtype, is_signed](ptr.unsafe_offset(2)[])
            if k2 > k1:
                return False
            j = 2
        while j + w + 1 <= n:
            var v0 = ptr.unsafe_load[width=w](j)
            var v1 = ptr.unsafe_load[width=w](j + 1)
            comptime if is_signed:
                v0 ^= sign_vec
                v1 ^= sign_vec
            if v0.lt(v1).reduce_or():
                break
            j += w
        var p = _radix_key[dtype, is_signed](ptr.unsafe_offset(j)[])
        j += 1
        while j < n:
            var k = _radix_key[dtype, is_signed](ptr.unsafe_offset(j)[])
            if k > p:
                break
            p = k
            j += 1
        if j == n:
            var l = 0
            var r = n
            while r - l >= 2 * w:
                var left_v = ptr.unsafe_load[width=w](l)
                var right_v = ptr.unsafe_load[width=w](r - w)
                ptr.unsafe_store(l, right_v.reversed())
                ptr.unsafe_store(r - w, left_v.reversed())
                l += w
                r -= w
            r -= 1
            while l < r:
                var t = ptr.unsafe_offset(l)[]
                ptr.unsafe_offset(l).unsafe_store(ptr.unsafe_offset(r)[])
                ptr.unsafe_offset(r).unsafe_store(t)
                l += 1
                r -= 1
            return True
    return False


@inline(.always)
def _radix_next_diff_shift[dtype: DType, is_signed: Bool](
    ptr: ImmPointer[Scalar[dtype], ImmUntrackedOrigin], n: Int, shift: Int
) -> Int:
    """Returns highest differing byte shift strictly below `shift`, or -1 if all equal."""
    if shift == 0:
        return -1
    var k0 = _radix_key[dtype, is_signed](ptr.unsafe_offset(0)[])
    var diff: UInt64 = 0
    for i in range(1, n):
        diff |= _radix_key[dtype, is_signed](ptr.unsafe_offset(i)[]) ^ k0
    if diff == 0:
        return -1
    var msb = 63 - Int(count_leading_zeros(diff))
    var next_shift = msb & ~7
    if next_shift >= shift:
        return shift - 8
    return next_shift


def _msd_radix_rec[dtype: DType, is_signed: Bool](
    src: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    dst: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    n: Int,
    shift: Int,
    dest_is_src: Bool,
    allow_4bit: Bool = True,
):
    """Out-of-place 8-bit MSD radix sort.

    Reads from `src`, uses `dst` as scratch, and leaves the sorted elements in
    `src` when `dest_is_src` is True, or in `dst` otherwise.
    """
    if n <= 32:
        if dest_is_src:
            _radix_small_sort[dtype, is_signed](src, n)
        else:
            _radix_copy[dtype](dst, src.as_imm(), n)
            _radix_small_sort[dtype, is_signed](dst, n)
        return
    if shift < 0:
        if not dest_is_src:
            _radix_copy[dtype](dst, src.as_imm(), n)
        return
    comptime if (
        dtype == DType.uint64 and CompilationTarget._has_feature["avx512f"]()
    ):
        if allow_4bit and shift >= 8 and n <= 224:
            var l3_buf = Array[UInt64, 512](uninitialized=True)
            var l3p = l3_buf.unsafe_ptr()
            if dest_is_src:
                _msd_l3_4bit_local[is_signed](
                    src.unsafe_bitcast[UInt64](),
                    dst.unsafe_bitcast[UInt64](),
                    n,
                    shift + 4,
                    l3p,
                )
            else:
                _radix_copy[dtype](dst, src.as_imm(), n)
                _msd_l3_4bit_local[is_signed](
                    dst.unsafe_bitcast[UInt64](),
                    src.unsafe_bitcast[UInt64](),
                    n,
                    shift + 4,
                    l3p,
                )
            return

    var sh = UInt64(shift)
    var counts = Array[UInt32, 256](fill=0)
    var cptr = counts.unsafe_ptr()
    for i in range(n):
        var b = Int((_radix_key[dtype, is_signed](src.unsafe_offset(i)[]) >> sh) & 0xFF)
        cptr.unsafe_offset(b).unsafe_store(cptr.unsafe_offset(b)[] + 1)

    var first_b = Int((_radix_key[dtype, is_signed](src.unsafe_offset(0)[]) >> sh) & 0xFF)
    if Int(cptr.unsafe_offset(first_b)[]) == n:
        var next_shift = _radix_next_diff_shift[dtype, is_signed](
            src.as_imm(), n, shift
        )
        if next_shift < 0:
            if not dest_is_src:
                _radix_copy[dtype](dst, src.as_imm(), n)
            return
        _msd_radix_rec[dtype, is_signed](src, dst, n, next_shift, dest_is_src)
        return

    var offsets = Array[UInt32, 256](uninitialized=True)
    var optr = offsets.unsafe_ptr()
    var sum: UInt32 = 0
    for b in range(256):
        optr.unsafe_offset(b).unsafe_store(sum)
        sum += cptr.unsafe_offset(b)[]

    for i in range(n):
        var v = src.unsafe_offset(i)[]
        var b = Int((_radix_key[dtype, is_signed](v) >> sh) & 0xFF)
        var pos = Int(optr.unsafe_offset(b)[])
        optr.unsafe_offset(b).unsafe_store(UInt32(pos + 1))
        dst.unsafe_offset(pos).unsafe_store(v)

    if shift == 0:
        if dest_is_src:
            _radix_copy[dtype](src, dst.as_imm(), n)
        return

    var next_shift = shift - 8
    var start = 0
    for b in range(256):
        var sz = Int(cptr.unsafe_offset(b)[])
        if sz == 0:
            continue
        if sz == 1:
            if dest_is_src:
                src.unsafe_offset(start).unsafe_store(dst.unsafe_offset(start)[])
        elif sz == 2:
            var a = dst.unsafe_offset(start)[]
            var c = dst.unsafe_offset(start + 1)[]
            var swap = _radix_key[dtype, is_signed](c) < _radix_key[dtype, is_signed](a)
            var lo = c if swap else a
            var hi = a if swap else c
            var out = src.unsafe_offset(start) if dest_is_src else dst.unsafe_offset(start)
            out.unsafe_store(lo)
            out.unsafe_offset(1).unsafe_store(hi)
        elif sz <= 32:
            if dest_is_src:
                _radix_copy[dtype](
                    src.unsafe_offset(start), dst.as_imm().unsafe_offset(start), sz
                )
                _radix_small_sort[dtype, is_signed](src.unsafe_offset(start), sz)
            else:
                _radix_small_sort[dtype, is_signed](dst.unsafe_offset(start), sz)
        else:
            _msd_radix_rec[dtype, is_signed](
                dst.unsafe_offset(start),
                src.unsafe_offset(start),
                sz,
                next_shift,
                not dest_is_src,
            )
        start += sz


def _radix_sort_uint[dtype: DType, is_signed: Bool](
    ptr: MutPointer[Scalar[dtype], MutUntrackedOrigin], n: Int
):
    comptime bit_w = bit_width_of[dtype]()
    comptime top_shift = bit_w - 8

    comptime if top_shift == 0:
        # 1-byte counting sort with zero heap allocation.
        var counts = Array[UInt32, 256](fill=0)
        var cptr = counts.unsafe_ptr()
        for i in range(n):
            var b = Int(_radix_key[dtype, is_signed](ptr.unsafe_offset(i)[]))
            cptr.unsafe_offset(b).unsafe_store(cptr.unsafe_offset(b)[] + 1)
        var out_idx = 0
        comptime sign_xor = UInt64(0x80) if is_signed else UInt64(0)
        for b in range(256):
            var cnt = Int(cptr.unsafe_offset(b)[])
            if cnt == 0:
                continue
            var val = Scalar[dtype](UInt64(b) ^ sign_xor)
            for _ in range(cnt):
                ptr.unsafe_offset(out_idx).unsafe_store(val)
                out_idx += 1
    else:
        if _radix_try_sorted_or_rev[dtype, is_signed](ptr, n):
            return

        # Single-byte fast path (e.g. dupes16 = 0..15): if all differing bits
        # lie in one aligned byte, fuse the OR-mask scan with a 256-bin
        # histogram and refill in-place with zero allocation and zero scatter.
        var k0 = _radix_key[dtype, is_signed](ptr.unsafe_offset(0)[])
        var k1 = _radix_key[dtype, is_signed](ptr.unsafe_offset(1)[])
        var diff = k0 ^ k1
        var eq_run = diff == 0
        var one_byte = True
        var sh: UInt64 = 0
        var i_scan = 2
        if eq_run:
            while i_scan < n:
                var d = _radix_key[dtype, is_signed](ptr.unsafe_offset(i_scan)[]) ^ k0
                if d != 0:
                    diff = d
                    sh = UInt64((63 - Int(count_leading_zeros(d))) & ~7)
                    if (d & ~(UInt64(0xFF) << sh)) != 0:
                        one_byte = False
                    break
                i_scan += 1
            if i_scan == n:
                return
        else:
            sh = UInt64((63 - Int(count_leading_zeros(diff))) & ~7)
            if (diff & ~(UInt64(0xFF) << sh)) != 0:
                one_byte = False

        if one_byte:
            var byte_mask = UInt64(0xFF) << sh
            var inv_mask = ~byte_mask
            var c1 = Array[UInt32, 256](fill=0)
            var c1p = c1.unsafe_ptr()
            var b0 = Int((k0 >> sh) & 0xFF)
            if eq_run:
                var b_new = Int(
                    (_radix_key[dtype, is_signed](ptr.unsafe_offset(i_scan)[]) >> sh)
                    & 0xFF
                )
                c1p.unsafe_offset(b0).unsafe_store(UInt32(i_scan))
                c1p.unsafe_offset(b_new).unsafe_store(1)
                i_scan += 1
            else:
                var b1 = Int((k1 >> sh) & 0xFF)
                c1p.unsafe_offset(b0).unsafe_store(1)
                c1p.unsafe_offset(b1).unsafe_store(c1p.unsafe_offset(b1)[] + 1)
                i_scan = 2
            while i_scan < n:
                var k = _radix_key[dtype, is_signed](ptr.unsafe_offset(i_scan)[])
                diff |= k ^ k0
                if (diff & inv_mask) != 0:
                    one_byte = False
                    break
                var bk = Int((k >> sh) & 0xFF)
                c1p.unsafe_offset(bk).unsafe_store(c1p.unsafe_offset(bk)[] + 1)
                i_scan += 1
            if one_byte:
                var base_k = k0 & inv_mask
                comptime sign_xor = (
                    UInt64(1) << UInt64(bit_w - 1)
                ) if is_signed else UInt64(0)
                comptime w = 64 // (bit_w // 8)
                var out_idx = 0
                for b in range(256):
                    var cnt = Int(c1p.unsafe_offset(b)[])
                    if cnt == 0:
                        continue
                    var val = Scalar[dtype]((base_k | (UInt64(b) << sh)) ^ sign_xor)
                    var vec = SIMD[dtype, w](val)
                    while cnt >= w:
                        ptr.unsafe_store(out_idx, vec)
                        out_idx += w
                        cnt -= w
                    while cnt > 0:
                        ptr.unsafe_offset(out_idx).unsafe_store(val)
                        out_idx += 1
                        cnt -= 1
                return

        var tmp_alloc = alloc(Layout[Scalar[dtype]](length=n))
        var tmp = tmp_alloc.unsafe_ptr().unsafe_origin_cast[MutUntrackedOrigin]()

        # Pass 1: top byte scatter ptr -> tmp.
        comptime top_sh = UInt64(top_shift)
        var counts = Array[UInt32, 256](fill=0)
        var cptr = counts.unsafe_ptr()
        for i in range(n):
            var b = Int((_radix_key[dtype, is_signed](ptr.unsafe_offset(i)[]) >> top_sh) & 0xFF)
            cptr.unsafe_offset(b).unsafe_store(cptr.unsafe_offset(b)[] + 1)

        var first_b = Int((_radix_key[dtype, is_signed](ptr.unsafe_offset(0)[]) >> top_sh) & 0xFF)
        if Int(cptr.unsafe_offset(first_b)[]) == n:
            var next_shift = _radix_next_diff_shift[dtype, is_signed](
                ptr.as_imm(), n, top_shift
            )
            if next_shift >= 0:
                _msd_radix_rec[dtype, is_signed](ptr, tmp, n, next_shift, True)
            dealloc(tmp_alloc^)
            return

        var offsets = Array[UInt32, 256](uninitialized=True)
        var optr = offsets.unsafe_ptr()
        var sum: UInt32 = 0
        for b in range(256):
            optr.unsafe_offset(b).unsafe_store(sum)
            sum += cptr.unsafe_offset(b)[]
        for j in range(n):
            var v = ptr.unsafe_offset(j)[]
            var b = Int((_radix_key[dtype, is_signed](v) >> top_sh) & 0xFF)
            var pos = Int(optr.unsafe_offset(b)[])
            optr.unsafe_offset(b).unsafe_store(UInt32(pos + 1))
            tmp.unsafe_offset(pos).unsafe_store(v)

        # Pass 2: each bucket in tmp scatters directly back into ptr (L1d friendly).
        comptime l2_shift = top_shift - 8
        comptime l2_sh = UInt64(l2_shift)
        var c2 = Array[UInt32, 256](uninitialized=True)
        var o2 = Array[UInt32, 256](uninitialized=True)
        var c2p = c2.unsafe_ptr()
        var o2p = o2.unsafe_ptr()
        var l3_buf = Array[UInt64, 512](uninitialized=True)
        var l3p = l3_buf.unsafe_ptr()
        var zero_vec = SIMD[DType.uint32, 16](0)
        var start = 0
        for b in range(256):
            var sz = Int(cptr.unsafe_offset(b)[])
            if sz <= 32:
                if sz > 0:
                    _radix_copy[dtype](
                        ptr.unsafe_offset(start), tmp.as_imm().unsafe_offset(start), sz
                    )
                    if sz > 1:
                        _radix_small_sort[dtype, is_signed](
                            ptr.unsafe_offset(start), sz
                        )
                start += sz
                continue
            var bsrc = tmp.unsafe_offset(start)
            var bdst = ptr.unsafe_offset(start)
            comptime for k in range(0, 256, 16):
                c2p.unsafe_store(k, zero_vec)
            for i in range(sz):
                var sub = Int((_radix_key[dtype, is_signed](bsrc.unsafe_offset(i)[]) >> l2_sh) & 0xFF)
                c2p.unsafe_offset(sub).unsafe_store(c2p.unsafe_offset(sub)[] + 1)
            var first_sb = Int((_radix_key[dtype, is_signed](bsrc.unsafe_offset(0)[]) >> l2_sh) & 0xFF)
            if Int(c2p.unsafe_offset(first_sb)[]) == sz:
                var next_shift = _radix_next_diff_shift[dtype, is_signed](
                    bsrc.as_imm(), sz, l2_shift
                )
                if next_shift < 0:
                    _radix_copy[dtype](bdst, bsrc.as_imm(), sz)
                else:
                    _msd_radix_rec[dtype, is_signed](bsrc, bdst, sz, next_shift, False)
                start += sz
                continue
            var s2: UInt32 = 0
            for sb in range(256):
                o2p.unsafe_offset(sb).unsafe_store(s2)
                s2 += c2p.unsafe_offset(sb)[]
            for i in range(sz):
                var v = bsrc.unsafe_offset(i)[]
                var sub = Int((_radix_key[dtype, is_signed](v) >> l2_sh) & 0xFF)
                var pos = Int(o2p.unsafe_offset(sub)[])
                o2p.unsafe_offset(sub).unsafe_store(UInt32(pos + 1))
                bdst.unsafe_offset(pos).unsafe_store(v)
            comptime if l2_shift > 0:
                var ss = 0
                for sb in range(256):
                    var ssz = Int(c2p.unsafe_offset(sb)[])
                    if ssz == 2:
                        var p = bdst.unsafe_offset(ss)
                        var a = p.unsafe_offset(0)[]
                        var c = p.unsafe_offset(1)[]
                        if _radix_key[dtype, is_signed](c) < _radix_key[dtype, is_signed](a):
                            p.unsafe_offset(0).unsafe_store(c)
                            p.unsafe_offset(1).unsafe_store(a)
                    elif ssz > 2:
                        if ssz <= 32:
                            _radix_small_sort[dtype, is_signed](
                                bdst.unsafe_offset(ss), ssz
                            )
                        else:
                            comptime if (
                                dtype == DType.uint64
                                and l2_shift >= 8
                                and CompilationTarget._has_feature["avx512f"]()
                            ):
                                if ssz <= 512:
                                    _msd_l3_4bit_local[is_signed](
                                        bdst.unsafe_offset(ss).unsafe_bitcast[UInt64](),
                                        bsrc.unsafe_offset(ss).unsafe_bitcast[UInt64](),
                                        ssz,
                                        l2_shift - 4,
                                        l3p,
                                    )
                                else:
                                    _msd_radix_rec[dtype, is_signed](
                                        bdst.unsafe_offset(ss),
                                        bsrc.unsafe_offset(ss),
                                        ssz,
                                        l2_shift - 8,
                                        True,
                                    )
                            else:
                                _msd_radix_rec[dtype, is_signed](
                                    bdst.unsafe_offset(ss),
                                    bsrc.unsafe_offset(ss),
                                    ssz,
                                    l2_shift - 8,
                                    True,
                                )
                    ss += ssz
            start += sz
        dealloc(tmp_alloc^)


@inline(.always)
def _radix_sort_integral[T: Copyable & Comparable](span: MutSpan[T, _]):
    var n = len(span)
    comptime if T == UInt8:
        _radix_sort_uint[DType.uint8, False](
            span.unsafe_ptr().unsafe_bitcast[UInt8]().unsafe_origin_cast[MutUntrackedOrigin](), n
        )
    elif T == Int8:
        _radix_sort_uint[DType.uint8, True](
            span.unsafe_ptr().unsafe_bitcast[UInt8]().unsafe_origin_cast[MutUntrackedOrigin](), n
        )
    elif T == UInt16:
        _radix_sort_uint[DType.uint16, False](
            span.unsafe_ptr().unsafe_bitcast[UInt16]().unsafe_origin_cast[MutUntrackedOrigin](), n
        )
    elif T == Int16:
        _radix_sort_uint[DType.uint16, True](
            span.unsafe_ptr().unsafe_bitcast[UInt16]().unsafe_origin_cast[MutUntrackedOrigin](), n
        )
    elif T == UInt32:
        _radix_sort_uint[DType.uint32, False](
            span.unsafe_ptr().unsafe_bitcast[UInt32]().unsafe_origin_cast[MutUntrackedOrigin](), n
        )
    elif T == Int32:
        _radix_sort_uint[DType.uint32, True](
            span.unsafe_ptr().unsafe_bitcast[UInt32]().unsafe_origin_cast[MutUntrackedOrigin](), n
        )
    elif T == UInt64:
        _radix_sort_uint[DType.uint64, False](
            span.unsafe_ptr().unsafe_bitcast[UInt64]().unsafe_origin_cast[MutUntrackedOrigin](), n
        )
    elif T == Int64:
        _radix_sort_uint[DType.uint64, True](
            span.unsafe_ptr().unsafe_bitcast[UInt64]().unsafe_origin_cast[MutUntrackedOrigin](), n
        )
    elif T == UInt:
        comptime if size_of[UInt]() == 8:
            _radix_sort_uint[DType.uint64, False](
                span.unsafe_ptr().unsafe_bitcast[UInt64]().unsafe_origin_cast[MutUntrackedOrigin](), n
            )
        else:
            _radix_sort_uint[DType.uint32, False](
                span.unsafe_ptr().unsafe_bitcast[UInt32]().unsafe_origin_cast[MutUntrackedOrigin](), n
            )
    elif T == Int:
        comptime if size_of[Int]() == 8:
            _radix_sort_uint[DType.uint64, True](
                span.unsafe_ptr().unsafe_bitcast[UInt64]().unsafe_origin_cast[MutUntrackedOrigin](), n
            )
        else:
            _radix_sort_uint[DType.uint32, True](
                span.unsafe_ptr().unsafe_bitcast[UInt32]().unsafe_origin_cast[MutUntrackedOrigin](), n
            )


# ===-----------------------------------------------------------------------===#
# stable sort
# ===-----------------------------------------------------------------------===#


# This is being passed mutable origins that are taken from the same memory
# object, so of course they alias.  The caller guarantees they don't overlap.
def _merge[
    T: Copyable,
    //,
](
    span1: Span[T, MutUntrackedOrigin],
    span2: Span[T, MutUntrackedOrigin],
    result: MutSpan[T, _],
    cmp_fn: Some[def(T, T) -> Bool],
):
    """Merges span1 and span2 into result using the given cmp_fn. The function
    will crash if result is not large enough to hold both span1 and span2.

    Note that if result contains data previously, its destructor will not be called.

    Parameters:
        T: Type of the spans.

    Args:
        span1: The first span to be merged.
        span2: The second span to be merged.
        result: The output span.
        cmp_fn: The comparison function.
    """
    var span1_size = len(span1)
    var span2_size = len(span2)
    var span1_ptr = span1.unsafe_ptr()
    var span2_ptr = span2.unsafe_ptr()
    var res_ptr = result.unsafe_ptr()

    assert span1_size + span2_size <= len(
        result
    ), "The merge result does not fit in the span provided"
    var i = 0
    var j = 0
    var k = 0
    while i < span1_size:
        if j == span2_size:
            while i < span1_size:
                res_ptr.unsafe_offset(k).unsafe_write_move_from(
                    span1_ptr.unsafe_offset(i)
                )
                k += 1
                i += 1
            return
        if cmp_fn(span2.unsafe_get(j), span1.unsafe_get(i)):
            res_ptr.unsafe_offset(k).unsafe_write_move_from(
                span2_ptr.unsafe_offset(j)
            )
            j += 1
        else:
            res_ptr.unsafe_offset(k).unsafe_write_move_from(
                span1_ptr.unsafe_offset(i)
            )
            i += 1
        k += 1

    while j < span2_size:
        res_ptr.unsafe_offset(k).unsafe_write_move_from(
            span2_ptr.unsafe_offset(j)
        )
        k += 1
        j += 1


def _stable_sort_impl[
    T: Copyable
](
    in_span: MutSpan[T, _],
    temp_buff: MutSpan[T, _],
    cmp_fn: Some[def(T, T) -> Bool],
):
    # Remove the origin from the span so code below this can form multiple
    # slices into the same mutable span without exclusivity violations. We know
    # that the aliases formed are non-overlapping.
    var span = in_span.unsafe_origin_cast[MutUntrackedOrigin]()

    var size = len(span)
    if size <= 1:
        return
    var i = 0
    while i < size:
        _insertion_sort(
            span.unsafe_subspan(
                offset=i, length=min(insertion_sort_threshold, size - i)
            ),
            cmp_fn,
        )
        i += insertion_sort_threshold
    var merge_size = insertion_sort_threshold
    while merge_size < size:
        var j = 0
        while j + merge_size < size:
            var span1 = span.unsafe_subspan(offset=j, length=merge_size)
            var span2 = span.unsafe_subspan(
                offset=j + merge_size,
                length=min(merge_size, max(size - (j + merge_size), 0)),
            )
            _merge(span1, span2, temp_buff, cmp_fn)
            for i in range(merge_size + len(span2)):
                Pointer(to=span.unsafe_get(j + i)).unsafe_write_move_from(
                    Pointer(to=temp_buff.unsafe_get(i))
                )
            j += 2 * merge_size
        merge_size *= 2


def _stable_sort[
    T: Copyable
](span: MutSpan[T, _], cmp_fn: Some[def(T, T) -> Bool]):
    var layout = Layout[T](length=len(span))
    var temp_buff = alloc(layout)
    var temp_buff_span = temp_buff.unsafe_span()
    _stable_sort_impl(span, temp_buff_span, cmp_fn)
    dealloc(temp_buff^)


# ===-----------------------------------------------------------------------===#
# partition
# ===-----------------------------------------------------------------------===#


@inline(.always)
def _partition[
    T: Copyable,
    //,
](span: MutSpan[T, _], cmp_fn: Some[def(T, T) -> Bool]) -> Int:
    var size = len(span)
    if size <= 1:
        return 0

    var pivot = size // 2

    var left = 0
    var right = size - 2

    var pivot_index = size - 1
    span.unsafe_swap_elements(pivot, pivot_index)

    while left < right:
        if cmp_fn(span.unsafe_get(left), span.unsafe_get(pivot_index)):
            left += 1
        elif not cmp_fn(span.unsafe_get(right), span.unsafe_get(pivot_index)):
            right -= 1
        else:
            span.unsafe_swap_elements(left, right)

    if cmp_fn(span.unsafe_get(right), span.unsafe_get(pivot_index)):
        right += 1
    span.unsafe_swap_elements(pivot_index, right)
    return right


def _partition[
    T: Copyable,
    //,
](var span: MutSpan[T, _], var k: Int, cmp_fn: Some[def(T, T) -> Bool]):
    while True:
        var pivot = _partition(span, cmp_fn)
        if pivot == k:
            return
        elif k < pivot:
            span = span.unsafe_subspan(offset=0, length=pivot)
        else:
            span._data = span._data.unsafe_offset(pivot + 1)
            span._len -= pivot + 1
            k -= pivot + 1


def partition[
    T: Copyable,
    //,
](span: MutSpan[T, _], k: Int, cmp_fn: Some[def(T, T) -> Bool]):
    """Partitions the input buffer inplace such that first k elements are the
    largest (or smallest if cmp_fn is < operator) elements.
    The ordering of the first k elements is undefined.

    Parameters:
        T: Type of the underlying data.

    Args:
        span: Input buffer.
        k: Index of the partition element.
        cmp_fn: The comparison function.
    """

    _partition(span, k, cmp_fn)


# ===-----------------------------------------------------------------------===#
# sort
# ===-----------------------------------------------------------------------===#


# Junction from public to private API
def _sort[
    T: Copyable,
    origin: MutOrigin,
    //,
    *,
    stable: Bool = False,
    do_smallsort: Bool = False,
](span: Span[T, origin], cmp_fn: Some[def(T, T) -> Bool]):
    comptime if do_smallsort:
        if len(span) <= 5:
            _delegate_small_sort(span, cmp_fn)
            return

    if len(span) < insertion_sort_threshold:
        _insertion_sort(span, cmp_fn)
        return

    comptime if stable:
        _stable_sort(span, cmp_fn)
    else:
        _quicksort[do_smallsort=do_smallsort](span, cmp_fn)


def sort[
    T: Copyable,
    //,
    *,
    stable: Bool = False,
](span: MutSpan[T, _], cmp_fn: Some[def(T, T) -> Bool]):
    """Sorts a span in place using a custom comparison function.

    The comparison function defines the sort order. It receives two elements,
    `a` and `b`, and returns `True` if `a` should come before `b` in the sorted
    result, otherwise it returns `False`.

    Parameters:
        T: The element type of the span.
        stable: Whether to preserve the relative order of equal elements
            (defaults to `False`, elements that compare as equal can end
            up in a different relative order than they started in).

    Args:
        span: The span to sort. You can directly pass a `List` or `Array`,
            because they implicitly convert to a `Span`.
        cmp_fn: The comparison function. The function receives two elements,
            `a` and `b`, and must return `True` if `a` should come before `b` in
            the sorted result, otherwise it must return `False`. It must return
            `False` even when the two elements are equal, so it behaves like a
            strict "less than" comparison.

    For example, this sorts integers in descending order:

    ```mojo
    var numbers = [3, 1, 4, 1, 5]

    def descending(a: Int, b: Int) -> Bool:
        return a > b

    sort(numbers, descending)
    print(numbers)  # [5, 4, 3, 1, 1]
    ```
    """

    _sort[stable=stable](span, cmp_fn)


def sort[
    T: Copyable & Comparable,
    //,
    *,
    stable: Bool = False,
](span: MutSpan[T, _]):
    """Sorts a span of comparable elements in place in ascending order.

    Elements are ordered using the `<` operator, so the smallest element ends
    up first. For example, integers sort from lowest to highest and strings
    sort in lexicographic order. To sort in a different order, use the
    overload that takes a comparison function, `sort(span, cmp_fn)`.

    Parameters:
        T: The element type of the span. Must conform to `Copyable` and
            `Comparable`.
        stable: Whether to preserve the relative order of equal elements
            (defaults to `False`, elements that compare as equal can end
            up in a different relative order than they started in).

    Args:
        span: The span to sort. You can directly pass a `List` or `Array`,
          because they implicitly convert to a `Span`.

    For example:

    ```mojo
    var numbers = [3, 1, 4, 1, 5]
    sort(numbers)
    print(numbers)  # [1, 1, 3, 4, 5]
    ```
    """

    def _cmp_fn(a: T, b: T) -> Bool:
        return a < b

    comptime if not stable and (
        T == UInt64
        or T == Int64
        or T == UInt32
        or T == Int32
        or T == UInt16
        or T == Int16
        or T == UInt8
        or T == Int8
        or T == UInt
        or T == Int
    ):
        if len(span) >= 256 and len(span) <= Int(UInt32.max):
            _radix_sort_integral[T](span)
            return
        sort[stable=False](span, _cmp_fn)
    else:
        sort[stable=stable](span, _cmp_fn)


# ===-----------------------------------------------------------------------===#
# sort networks
# ===-----------------------------------------------------------------------===#


@inline(.always)
def _sort2[
    T: Copyable,
    origin: MutOrigin,
    //,
](
    span: Span[T, origin],
    offset0: Int,
    offset1: Int,
    cmp_fn: Some[def(T, T) -> Bool],
):
    if not cmp_fn(span.unsafe_get(offset0), span.unsafe_get(offset1)):
        span.unsafe_swap_elements(offset0, offset1)


@inline(.always)
def _sort3[
    T: Copyable,
    origin: MutOrigin,
    //,
](
    span: Span[T, origin],
    offset0: Int,
    offset1: Int,
    offset2: Int,
    cmp_fn: Some[def(T, T) -> Bool],
):
    _sort2(span, offset0, offset1, cmp_fn)
    _sort2(span, offset1, offset2, cmp_fn)
    _sort2(span, offset0, offset1, cmp_fn)


@inline(.always)
def _sort_partial_3[
    T: Copyable,
    origin: MutOrigin,
    //,
](
    span: Span[T, origin],
    offset0: Int,
    offset1: Int,
    offset2: Int,
    cmp_fn: Some[def(T, T) -> Bool],
):
    """Sorts [a, b, c] assuming [b, c] is already sorted."""
    if cmp_fn(span.unsafe_get(offset0), span.unsafe_get(offset1)):
        return

    span.unsafe_swap_elements(offset0, offset1)
    if not cmp_fn(span.unsafe_get(offset1), span.unsafe_get(offset2)):
        span.unsafe_swap_elements(offset1, offset2)


@inline(.always)
def _small_sort[
    T: Copyable,
    origin: MutOrigin,
    //,
    n: Int,
](span: Span[T, origin], cmp_fn: Some[def(T, T) -> Bool]):
    comptime if n == 2:
        _sort2(span, 0, 1, cmp_fn)
        return

    comptime if n == 3:
        _sort2(span, 1, 2, cmp_fn)
        _sort_partial_3(span, 0, 1, 2, cmp_fn)
        return

    comptime if n == 4:
        _sort2(span, 0, 2, cmp_fn)
        _sort2(span, 1, 3, cmp_fn)
        _sort2(span, 0, 1, cmp_fn)
        _sort2(span, 2, 3, cmp_fn)
        _sort2(span, 1, 2, cmp_fn)
        return

    comptime if n == 5:
        _sort2(span, 0, 1, cmp_fn)
        _sort2(span, 3, 4, cmp_fn)
        _sort_partial_3(span, 2, 3, 4, cmp_fn)
        _sort2(span, 1, 4, cmp_fn)
        _sort_partial_3(span, 0, 2, 3, cmp_fn)
        _sort_partial_3(span, 1, 2, 3, cmp_fn)
        return
