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

from std.sys import CompilationTarget, bit_width_of, simd_width_of, size_of
from std.sys.intrinsics import masked_load, masked_store
from std.bit import count_leading_zeros, count_trailing_zeros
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
    comptime w = simd_width_of[dtype]()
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


@inline(.never)
def _bitonic_sort_u64_17_32_copy[is_signed: Bool](
    dst: MutPointer[UInt64, MutUntrackedOrigin],
    src: ImmPointer[UInt64, ImmUntrackedOrigin],
    n: Int,
):
    comptime lanes = iota[DType.uint8, 8]()
    comptime sign_val = (UInt64(1) << 63) if is_signed else UInt64(0)
    comptime sign_vec = SIMD[DType.uint64, 8](sign_val)
    comptime pad_val = UInt64(0x7FFFFFFFFFFFFFFF) if is_signed else UInt64.max
    comptime pad_vec = SIMD[DType.uint64, 8](pad_val)
    comptime max_vec = SIMD[DType.uint64, 8](UInt64.max)

    var a0 = src.unsafe_load[width=8](0)
    var a1 = src.unsafe_load[width=8](8)
    comptime if is_signed:
        a0 ^= sign_vec
        a1 ^= sign_vec
    if n <= 24:
        var m2 = lanes.lt(UInt8(n - 16))
        var b0 = masked_load[8](src.unsafe_offset(16), m2, pad_vec)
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
        dst.unsafe_store(0, o0)
        dst.unsafe_store(8, o1)
        masked_store(o2, dst.unsafe_offset(16), m2)
    else:
        var m_hi = lanes.lt(UInt8(n - 24))
        var b0 = src.unsafe_load[width=8](16)
        var b1 = masked_load[8](src.unsafe_offset(24), m_hi, pad_vec)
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
        dst.unsafe_store(0, o0)
        dst.unsafe_store(8, o1)
        dst.unsafe_store(16, o2)
        masked_store(o3, dst.unsafe_offset(24), m_hi)


@inline(.always)
def _bitonic_sort_u64_le32_copy[is_signed: Bool](
    dst: MutPointer[UInt64, MutUntrackedOrigin],
    src: ImmPointer[UInt64, ImmUntrackedOrigin],
    n: Int,
):
    comptime lanes = iota[DType.uint8, 8]()
    comptime sign_val = (UInt64(1) << 63) if is_signed else UInt64(0)
    comptime sign_vec = SIMD[DType.uint64, 8](sign_val)
    comptime pad_val = UInt64(0x7FFFFFFFFFFFFFFF) if is_signed else UInt64.max
    comptime pad_vec = SIMD[DType.uint64, 8](pad_val)

    if n <= 8:
        var m = lanes.lt(UInt8(n))
        var v = masked_load[8](src, m, pad_vec)
        comptime if is_signed:
            v ^= sign_vec
        v = _bitonic_sort8_u64(v)
        comptime if is_signed:
            v ^= sign_vec
        masked_store(v, dst, m)
    elif n <= 16:
        var m = lanes.lt(UInt8(n - 8))
        var a = src.unsafe_load[width=8](0)
        var b = masked_load[8](src.unsafe_offset(8), m, pad_vec)
        comptime if is_signed:
            a ^= sign_vec
            b ^= sign_vec
        var r = _bitonic_sort16_u64(a, b)
        var o0 = r[0]
        var o1 = r[1]
        comptime if is_signed:
            o0 ^= sign_vec
            o1 ^= sign_vec
        dst.unsafe_store(0, o0)
        masked_store(o1, dst.unsafe_offset(8), m)
    else:
        _bitonic_sort_u64_17_32_copy[is_signed](dst, src, n)


@inline(.always)
def _bitonic_sort_u64_le32[is_signed: Bool](
    ptr: MutPointer[UInt64, MutUntrackedOrigin], n: Int
):
    _bitonic_sort_u64_le32_copy[is_signed](ptr, ptr.as_imm(), n)


@inline(.always)
def _bitonic_merge16_u32(v_in: SIMD[DType.uint32, 16]) -> SIMD[DType.uint32, 16]:
    comptime m8 = SIMD[DType.bool, 16](
        True, True, True, True, True, True, True, True, False,
        False, False, False, False, False, False, False
    )
    comptime m4 = SIMD[DType.bool, 16](
        True, True, True, True, False, False, False, False, True,
        True, True, True, False, False, False, False
    )
    comptime m2 = SIMD[DType.bool, 16](
        True, True, False, False, True, True, False, False, True,
        True, False, False, True, True, False, False
    )
    comptime m1 = SIMD[DType.bool, 16](
        True, False, True, False, True, False, True, False, True,
        False, True, False, True, False, True, False
    )
    var v = v_in
    var p = v.shuffle[
        8, 9, 10, 11, 12, 13, 14, 15, 0, 1, 2, 3, 4, 5, 6, 7
    ]()
    v = m8.select(min(v, p), max(v, p))
    p = v.shuffle[
        4, 5, 6, 7, 0, 1, 2, 3, 12, 13, 14, 15, 8, 9, 10, 11
    ]()
    v = m4.select(min(v, p), max(v, p))
    p = v.shuffle[
        2, 3, 0, 1, 6, 7, 4, 5, 10, 11, 8, 9, 14, 15, 12, 13
    ]()
    v = m2.select(min(v, p), max(v, p))
    p = v.shuffle[
        1, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14
    ]()
    v = m1.select(min(v, p), max(v, p))
    return v


@inline(.always)
def _bitonic_sort16_u32(v_in: SIMD[DType.uint32, 16]) -> SIMD[DType.uint32, 16]:
    comptime m8 = SIMD[DType.bool, 16](
        True, True, True, True, True, True, True, True, False,
        False, False, False, False, False, False, False
    )
    comptime m4 = SIMD[DType.bool, 16](
        True, True, True, True, False, False, False, False, True,
        True, True, True, False, False, False, False
    )
    comptime m2 = SIMD[DType.bool, 16](
        True, True, False, False, True, True, False, False, True,
        True, False, False, True, True, False, False
    )
    comptime m1 = SIMD[DType.bool, 16](
        True, False, True, False, True, False, True, False, True,
        False, True, False, True, False, True, False
    )
    var v = v_in
    var p = v.shuffle[
        1, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14
    ]()
    v = m1.select(min(v, p), max(v, p))
    p = v.shuffle[
        3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12
    ]()
    v = m2.select(min(v, p), max(v, p))
    p = v.shuffle[
        1, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14
    ]()
    v = m1.select(min(v, p), max(v, p))
    p = v.shuffle[
        7, 6, 5, 4, 3, 2, 1, 0, 15, 14, 13, 12, 11, 10, 9, 8
    ]()
    v = m4.select(min(v, p), max(v, p))
    p = v.shuffle[
        2, 3, 0, 1, 6, 7, 4, 5, 10, 11, 8, 9, 14, 15, 12, 13
    ]()
    v = m2.select(min(v, p), max(v, p))
    p = v.shuffle[
        1, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14
    ]()
    v = m1.select(min(v, p), max(v, p))
    p = v.shuffle[
        15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0
    ]()
    v = m8.select(min(v, p), max(v, p))
    p = v.shuffle[
        4, 5, 6, 7, 0, 1, 2, 3, 12, 13, 14, 15, 8, 9, 10, 11
    ]()
    v = m4.select(min(v, p), max(v, p))
    p = v.shuffle[
        2, 3, 0, 1, 6, 7, 4, 5, 10, 11, 8, 9, 14, 15, 12, 13
    ]()
    v = m2.select(min(v, p), max(v, p))
    p = v.shuffle[
        1, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14
    ]()
    v = m1.select(min(v, p), max(v, p))
    return v


@inline(.always)
def _bitonic_sort32_u32(
    a_in: SIMD[DType.uint32, 16], b_in: SIMD[DType.uint32, 16]
) -> Tuple[SIMD[DType.uint32, 16], SIMD[DType.uint32, 16]]:
    var a = _bitonic_sort16_u32(a_in)
    var b = _bitonic_sort16_u32(b_in).reversed()
    return (_bitonic_merge16_u32(min(a, b)), _bitonic_merge16_u32(max(a, b)))


@inline(.never)
def _bitonic_sort_u32_17_64_copy[is_signed: Bool](
    dst: MutPointer[UInt32, MutUntrackedOrigin],
    src: ImmPointer[UInt32, ImmUntrackedOrigin],
    n: Int,
):
    comptime lanes = iota[DType.uint8, 16]()
    comptime sign_vec = SIMD[DType.uint32, 16](
        UInt32(0x80000000) if is_signed else UInt32(0)
    )
    comptime pad_vec = SIMD[DType.uint32, 16](
        UInt32(0x7FFFFFFF) if is_signed else UInt32.max
    )
    var full = (n - 1) // 16
    var tail = full * 16
    var m = lanes.lt(UInt8(n - tail))
    var last = masked_load[16](src.unsafe_offset(tail), m, pad_vec) ^ sign_vec
    var v0 = src.unsafe_load[width=16](0) ^ sign_vec
    if full == 1:
        var r = _bitonic_sort32_u32(v0, last)
        dst.unsafe_store(0, r[0] ^ sign_vec)
        masked_store(r[1] ^ sign_vec, dst.unsafe_offset(16), m)
        return
    var v1 = src.unsafe_load[width=16](16) ^ sign_vec
    var v2 = last
    var v3 = SIMD[DType.uint32, 16](UInt32.max)
    if full == 3:
        v2 = src.unsafe_load[width=16](32) ^ sign_vec
        v3 = last
    var a = _bitonic_sort32_u32(v0, v1)
    var b = _bitonic_sort32_u32(v2, v3)
    var b0 = b[1].reversed()
    var b1 = b[0].reversed()
    var lo0 = min(a[0], b0)
    var lo1 = min(a[1], b1)
    var hi0 = max(a[0], b0)
    var hi1 = max(a[1], b1)
    dst.unsafe_store(0, _bitonic_merge16_u32(min(lo0, lo1)) ^ sign_vec)
    dst.unsafe_store(16, _bitonic_merge16_u32(max(lo0, lo1)) ^ sign_vec)
    var o2 = _bitonic_merge16_u32(min(hi0, hi1)) ^ sign_vec
    if full == 2:
        masked_store(o2, dst.unsafe_offset(32), m)
    else:
        dst.unsafe_store(32, o2)
        masked_store(
            _bitonic_merge16_u32(max(hi0, hi1)) ^ sign_vec,
            dst.unsafe_offset(48),
            m,
        )


@inline(.always)
def _bitonic_sort_u32_le64_copy[is_signed: Bool](
    dst: MutPointer[UInt32, MutUntrackedOrigin],
    src: ImmPointer[UInt32, ImmUntrackedOrigin],
    n: Int,
):
    if n > 16:
        _bitonic_sort_u32_17_64_copy[is_signed](dst, src, n)
        return
    comptime lanes = iota[DType.uint8, 16]()
    comptime sign_vec = SIMD[DType.uint32, 16](
        UInt32(0x80000000) if is_signed else UInt32(0)
    )
    comptime pad_vec = SIMD[DType.uint32, 16](
        UInt32(0x7FFFFFFF) if is_signed else UInt32.max
    )
    var m = lanes.lt(UInt8(n))
    var v = masked_load[16](src, m, pad_vec) ^ sign_vec
    masked_store(_bitonic_sort16_u32(v) ^ sign_vec, dst, m)


@inline(.always)
def _bitonic_sort_u32_le64[is_signed: Bool](
    ptr: MutPointer[UInt32, MutUntrackedOrigin], n: Int
):
    _bitonic_sort_u32_le64_copy[is_signed](ptr, ptr.as_imm(), n)


@inline(.always)
def _radix_has_bitonic[dtype: DType]() -> Bool:
    return (
        dtype == DType.uint64 or dtype == DType.uint32
    ) and CompilationTarget._has_feature["avx512f"]()


@inline(.always)
def _radix_small_max[dtype: DType]() -> Int:
    """Largest bucket handled by `_radix_small_sort` (four 16-lane vectors for
    32-bit keys with AVX-512, otherwise 32 elements)."""
    return 64 if dtype == DType.uint32 and _radix_has_bitonic[dtype]() else 32


@inline(.always)
def _radix_cswap[dtype: DType, is_signed: Bool](
    mut a: Scalar[dtype], mut b: Scalar[dtype]
):
    var sw = _radix_key[dtype, is_signed](b) < _radix_key[dtype, is_signed](a)
    var lo = b if sw else a
    var hi = a if sw else b
    a = lo
    b = hi


@inline(.always)
def _radix_small_sort_copy[dtype: DType, is_signed: Bool](
    dst: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    src: ImmPointer[Scalar[dtype], ImmUntrackedOrigin],
    n: Int,
):
    """Sorts `n <= _radix_small_max[dtype]()` elements from `src` into `dst`.

    Safe when `dst == src` (all registers are loaded before any store).
    """
    if n <= 1:
        if n == 1:
            dst.unsafe_store(0, src[])
        return
    if n == 2:
        var a = src.unsafe_offset(0)[]
        var b = src.unsafe_offset(1)[]
        _radix_cswap[dtype, is_signed](a, b)
        dst.unsafe_offset(0).unsafe_store(a)
        dst.unsafe_offset(1).unsafe_store(b)
        return
    if n == 3:
        var a = src.unsafe_offset(0)[]
        var b = src.unsafe_offset(1)[]
        var c = src.unsafe_offset(2)[]
        _radix_cswap[dtype, is_signed](a, b)
        _radix_cswap[dtype, is_signed](b, c)
        _radix_cswap[dtype, is_signed](a, b)
        dst.unsafe_offset(0).unsafe_store(a)
        dst.unsafe_offset(1).unsafe_store(b)
        dst.unsafe_offset(2).unsafe_store(c)
        return
    if n == 4:
        var a = src.unsafe_offset(0)[]
        var b = src.unsafe_offset(1)[]
        var c = src.unsafe_offset(2)[]
        var d = src.unsafe_offset(3)[]
        _radix_cswap[dtype, is_signed](a, c)
        _radix_cswap[dtype, is_signed](b, d)
        _radix_cswap[dtype, is_signed](a, b)
        _radix_cswap[dtype, is_signed](c, d)
        _radix_cswap[dtype, is_signed](b, c)
        dst.unsafe_offset(0).unsafe_store(a)
        dst.unsafe_offset(1).unsafe_store(b)
        dst.unsafe_offset(2).unsafe_store(c)
        dst.unsafe_offset(3).unsafe_store(d)
        return
    comptime if _radix_has_bitonic[dtype]():
        comptime if dtype == DType.uint32:
            _bitonic_sort_u32_le64_copy[is_signed](
                dst.unsafe_bitcast[UInt32](),
                src.unsafe_bitcast[UInt32](),
                n,
            )
        else:
            _bitonic_sort_u64_le32_copy[is_signed](
                dst.unsafe_bitcast[UInt64](),
                src.unsafe_bitcast[UInt64](),
                n,
            )
    else:
        _radix_copy[dtype](dst, src, n)
        _radix_insertion_sort[dtype, is_signed](dst, n)


@inline(.always)
def _radix_small_sort[dtype: DType, is_signed: Bool](
    ptr: MutPointer[Scalar[dtype], MutUntrackedOrigin], n: Int
):
    _radix_small_sort_copy[dtype, is_signed](ptr, ptr.as_imm(), n)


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
        if n >= 3:
            var k2 = _radix_key[dtype, is_signed](ptr.unsafe_offset(2)[])
            if k2 < k1:
                if k1 != k0:
                    return False
                check_rev = True
            else:
                i = 2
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
            var prev_k = _radix_key[dtype, is_signed](ptr.unsafe_offset(i)[])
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
def _radix_diff[dtype: DType](
    p: ImmPointer[Scalar[dtype], ImmUntrackedOrigin], n: Int
) -> UInt64:
    comptime w = simd_width_of[dtype]()
    var first = p[]
    var f = SIMD[dtype, w](first)
    var acc = SIMD[dtype, w](0)
    var i = 0
    while i + w <= n:
        acc |= p.unsafe_load[width=w](i) ^ f
        i += w
    var d = acc.reduce_or()
    while i < n:
        d |= p.unsafe_offset(i)[] ^ first
        i += 1
    return d.cast[DType.uint64]()


@inline(.always)
def _radix_need(n: Int, t: Int) -> Int:
    var q = (n - 1) // t
    return 64 - Int(count_leading_zeros(UInt64(q)))


@inline(.always)
def _radix_target_bucket[dtype: DType]() -> Int:
    """Target average sub-bucket size for adaptive MSD bit-width selection."""
    return 40 if dtype == DType.uint32 and _radix_has_bitonic[dtype]() else 16


@inline(.always)
def _radix_splat_refill[dtype: DType, is_signed: Bool, c_orig: ImmOrigin](
    dst: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    base_k: UInt64,
    sh: UInt64,
    counts: ImmPointer[UInt32, c_orig],
    nb: Int,
):
    comptime bit_w = bit_width_of[dtype]()
    comptime sign_xor = (
        UInt64(1) << UInt64(bit_w - 1)
    ) if is_signed else UInt64(0)
    comptime w = simd_width_of[dtype]()
    var out_idx = 0
    for b in range(nb):
        var cnt = Int(counts.unsafe_offset(b)[])
        if cnt == 0:
            continue
        var val = Scalar[dtype]((base_k | (UInt64(b) << sh)) ^ sign_xor)
        var vec = SIMD[dtype, w](val)
        while cnt >= w:
            dst.unsafe_store(out_idx, vec)
            out_idx += w
            cnt -= w
        while cnt > 0:
            dst.unsafe_offset(out_idx).unsafe_store(val)
            out_idx += 1
            cnt -= 1


@inline(.never)
def _radix_hist_4bank[dtype: DType, is_signed: Bool, MAX_BINS: Int](
    p: ImmPointer[Scalar[dtype], ImmUntrackedOrigin],
    n: Int,
    sh: UInt64,
    mask: UInt64,
    nb: Int,
    out_c: MutPointer[UInt32, MutUntrackedOrigin],
):
    """4-banked histogram to eliminate store-to-load stalls on skewed keys."""
    comptime u32w = simd_width_of[DType.uint32]()
    var c0 = Array[UInt32, MAX_BINS](uninitialized=True)
    var c1 = Array[UInt32, MAX_BINS](uninitialized=True)
    var c2 = Array[UInt32, MAX_BINS](uninitialized=True)
    var c3 = Array[UInt32, MAX_BINS](uninitialized=True)
    var p0 = c0.unsafe_ptr()
    var p1 = c1.unsafe_ptr()
    var p2 = c2.unsafe_ptr()
    var p3 = c3.unsafe_ptr()
    var zv = SIMD[DType.uint32, u32w](0)
    var zi = 0
    while zi + u32w <= nb:
        p0.unsafe_store(zi, zv)
        p1.unsafe_store(zi, zv)
        p2.unsafe_store(zi, zv)
        p3.unsafe_store(zi, zv)
        zi += u32w
    while zi < nb:
        p0.unsafe_offset(zi).unsafe_store(0)
        p1.unsafe_offset(zi).unsafe_store(0)
        p2.unsafe_offset(zi).unsafe_store(0)
        p3.unsafe_offset(zi).unsafe_store(0)
        zi += 1

    var i = 0
    while i + 4 <= n:
        var b0 = Int(
            (_radix_key[dtype, is_signed](p.unsafe_offset(i)[]) >> sh) & mask
        )
        var b1 = Int(
            (_radix_key[dtype, is_signed](p.unsafe_offset(i + 1)[]) >> sh)
            & mask
        )
        var b2 = Int(
            (_radix_key[dtype, is_signed](p.unsafe_offset(i + 2)[]) >> sh)
            & mask
        )
        var b3 = Int(
            (_radix_key[dtype, is_signed](p.unsafe_offset(i + 3)[]) >> sh)
            & mask
        )
        p0.unsafe_offset(b0).unsafe_store(p0.unsafe_offset(b0)[] + 1)
        p1.unsafe_offset(b1).unsafe_store(p1.unsafe_offset(b1)[] + 1)
        p2.unsafe_offset(b2).unsafe_store(p2.unsafe_offset(b2)[] + 1)
        p3.unsafe_offset(b3).unsafe_store(p3.unsafe_offset(b3)[] + 1)
        i += 4
    while i < n:
        var b = Int(
            (_radix_key[dtype, is_signed](p.unsafe_offset(i)[]) >> sh) & mask
        )
        p0.unsafe_offset(b).unsafe_store(p0.unsafe_offset(b)[] + 1)
        i += 1

    var k = 0
    while k + u32w <= nb:
        var s = (
            p0.unsafe_load[width=u32w](k)
            + p1.unsafe_load[width=u32w](k)
            + p2.unsafe_load[width=u32w](k)
            + p3.unsafe_load[width=u32w](k)
        )
        out_c.unsafe_store(k, s)
        k += u32w
    while k < nb:
        out_c.unsafe_offset(k).unsafe_store(
            p0.unsafe_offset(k)[]
            + p1.unsafe_offset(k)[]
            + p2.unsafe_offset(k)[]
            + p3.unsafe_offset(k)[]
        )
        k += 1


@inline(.always)
def _radix_hash512[dtype: DType](v: Scalar[dtype], mult: UInt64) -> Int:
    var u = v.cast[DType.uint64]()
    comptime if bit_width_of[dtype]() > 32:
        return Int(((u ^ (u >> 32)) * mult) >> 55)
    else:
        return Int((u * mult) >> 55)


@inline(.never)
def _radix_small_card_finish[dtype: DType, is_signed: Bool](
    ptr: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    n: Int,
    init_keys: ImmPointer[Scalar[dtype], ImmUntrackedOrigin],
    init_cnts: ImmPointer[UInt32, ImmUntrackedOrigin],
    init_unique: Int,
    start_i: Int,
) -> Bool:
    """Zero-alloc 512-slot collision-free 4-banked counter for <= 32 unique keys."""
    comptime w = simd_width_of[dtype]()
    comptime u32w = simd_width_of[DType.uint32]()
    var uk = Array[Scalar[dtype], 32](uninitialized=True)
    var uc = Array[UInt32, 32](uninitialized=True)
    var ukp = uk.unsafe_ptr()
    var ucp = uc.unsafe_ptr()
    var unique = init_unique
    for k in range(unique):
        ukp.unsafe_offset(k).unsafe_store(init_keys.unsafe_offset(k)[])
        ucp.unsafe_offset(k).unsafe_store(init_cnts.unsafe_offset(k)[])

    var kp_arr = Array[Scalar[dtype], 512](uninitialized=True)
    var c0_arr = Array[UInt32, 512](uninitialized=True)
    var c1_arr = Array[UInt32, 512](uninitialized=True)
    var c2_arr = Array[UInt32, 512](uninitialized=True)
    var c3_arr = Array[UInt32, 512](uninitialized=True)
    var kp = kp_arr.unsafe_ptr()
    var c0 = c0_arr.unsafe_ptr()
    var c1 = c1_arr.unsafe_ptr()
    var c2 = c2_arr.unsafe_ptr()
    var c3 = c3_arr.unsafe_ptr()

    var first_key = ukp.unsafe_offset(0)[]
    var mult: UInt64 = 0x9E3779B97F4A7C15
    var i = start_i
    var zv = SIMD[DType.uint32, u32w](0)

    while i < n:
        var perfect = False
        var m_try = mult
        for _ in range(12):
            comptime for z in range(0, 512, u32w):
                c0.unsafe_store(z, zv)
            var ok = True
            for k in range(unique):
                var h = _radix_hash512[dtype](ukp.unsafe_offset(k)[], m_try)
                if c0.unsafe_offset(h)[] != 0:
                    ok = False
                    break
                c0.unsafe_offset(h).unsafe_store(1)
            if ok:
                mult = m_try
                perfect = True
                break
            m_try = (m_try + 0xBF58476D1CE4E5B9) | 1

        if not perfect:
            break

        # Empty slots hold `first_key`, which itself hashes to its own occupied
        # slot; thus `kp[h] == v` is exact membership for all keys.
        var fv = SIMD[dtype, w](first_key)
        comptime for z in range(0, 512, w):
            kp.unsafe_store(z, fv)
        comptime for z in range(0, 512, u32w):
            c0.unsafe_store(z, zv)
            c1.unsafe_store(z, zv)
            c2.unsafe_store(z, zv)
            c3.unsafe_store(z, zv)
        for k in range(unique):
            var kv = ukp.unsafe_offset(k)[]
            var h = _radix_hash512[dtype](kv, mult)
            kp.unsafe_offset(h).unsafe_store(kv)
            c0.unsafe_offset(h).unsafe_store(ucp.unsafe_offset(k)[])

        var hit_new = False
        while i + 4 <= n:
            var v0 = ptr.unsafe_offset(i)[]
            var v1 = ptr.unsafe_offset(i + 1)[]
            var v2 = ptr.unsafe_offset(i + 2)[]
            var v3 = ptr.unsafe_offset(i + 3)[]
            var h0 = _radix_hash512[dtype](v0, mult)
            var h1 = _radix_hash512[dtype](v1, mult)
            var h2 = _radix_hash512[dtype](v2, mult)
            var h3 = _radix_hash512[dtype](v3, mult)
            var diff_all = (
                (kp.unsafe_offset(h0)[] ^ v0)
                | (kp.unsafe_offset(h1)[] ^ v1)
                | (kp.unsafe_offset(h2)[] ^ v2)
                | (kp.unsafe_offset(h3)[] ^ v3)
            )
            if diff_all != 0:
                hit_new = True
                break
            c0.unsafe_offset(h0).unsafe_store(c0.unsafe_offset(h0)[] + 1)
            c1.unsafe_offset(h1).unsafe_store(c1.unsafe_offset(h1)[] + 1)
            c2.unsafe_offset(h2).unsafe_store(c2.unsafe_offset(h2)[] + 1)
            c3.unsafe_offset(h3).unsafe_store(c3.unsafe_offset(h3)[] + 1)
            i += 4

        if not hit_new:
            while i < n:
                var v = ptr.unsafe_offset(i)[]
                var h = _radix_hash512[dtype](v, mult)
                if kp.unsafe_offset(h)[] != v:
                    hit_new = True
                    break
                c0.unsafe_offset(h).unsafe_store(c0.unsafe_offset(h)[] + 1)
                i += 1

        for k in range(unique):
            var h = _radix_hash512[dtype](ukp.unsafe_offset(k)[], mult)
            ucp.unsafe_offset(k).unsafe_store(
                c0.unsafe_offset(h)[]
                + c1.unsafe_offset(h)[]
                + c2.unsafe_offset(h)[]
                + c3.unsafe_offset(h)[]
            )

        if not hit_new:
            break

        var step_end = min(i + 4, n)
        while i < step_end:
            var v = ptr.unsafe_offset(i)[]
            var found = False
            for k in range(unique):
                if ukp.unsafe_offset(k)[] == v:
                    ucp.unsafe_offset(k).unsafe_store(
                        ucp.unsafe_offset(k)[] + 1
                    )
                    found = True
                    break
            if not found:
                if unique == 32:
                    return False
                ukp.unsafe_offset(unique).unsafe_store(v)
                ucp.unsafe_offset(unique).unsafe_store(1)
                unique += 1
            i += 1

    # Fallback linear probe if 12 multipliers could not avoid collisions.
    if i < n:
        comptime for z in range(0, 512, u32w):
            c0.unsafe_store(z, zv)
        for k in range(unique):
            var kv = ukp.unsafe_offset(k)[]
            var h = _radix_hash512[dtype](kv, mult)
            while c0.unsafe_offset(h)[] != 0:
                h = (h + 1) & 511
            kp.unsafe_offset(h).unsafe_store(kv)
            c0.unsafe_offset(h).unsafe_store(ucp.unsafe_offset(k)[])
        while i < n:
            var v = ptr.unsafe_offset(i)[]
            var h = _radix_hash512[dtype](v, mult)
            while True:
                var c = c0.unsafe_offset(h)[]
                if c == 0:
                    if unique == 32:
                        return False
                    unique += 1
                    kp.unsafe_offset(h).unsafe_store(v)
                    c0.unsafe_offset(h).unsafe_store(1)
                    break
                if kp.unsafe_offset(h)[] == v:
                    c0.unsafe_offset(h).unsafe_store(c + 1)
                    break
                h = (h + 1) & 511
            i += 1
        unique = 0
        for s in range(512):
            var c = c0.unsafe_offset(s)[]
            if c != 0:
                ukp.unsafe_offset(unique).unsafe_store(kp.unsafe_offset(s)[])
                ucp.unsafe_offset(unique).unsafe_store(c)
                unique += 1

    # Insertion-sort the <= 32 unique (key, count) pairs.
    for idx in range(1, unique):
        var kv = ukp.unsafe_offset(idx)[]
        var cv = ucp.unsafe_offset(idx)[]
        var rk = _radix_key[dtype, is_signed](kv)
        var j = idx
        while j > 0 and rk < _radix_key[dtype, is_signed](
            ukp.unsafe_offset(j - 1)[]
        ):
            ukp.unsafe_offset(j).unsafe_store(ukp.unsafe_offset(j - 1)[])
            ucp.unsafe_offset(j).unsafe_store(ucp.unsafe_offset(j - 1)[])
            j -= 1
        ukp.unsafe_offset(j).unsafe_store(kv)
        ucp.unsafe_offset(j).unsafe_store(cv)

    var out_idx = 0
    for idx in range(unique):
        var val = ukp.unsafe_offset(idx)[]
        var cnt = Int(ucp.unsafe_offset(idx)[])
        var vec = SIMD[dtype, w](val)
        while cnt >= w:
            ptr.unsafe_store(out_idx, vec)
            out_idx += w
            cnt -= w
        while cnt > 0:
            ptr.unsafe_offset(out_idx).unsafe_store(val)
            out_idx += 1
            cnt -= 1
    return True


@inline(.always)
def _radix_try_small_card[dtype: DType, is_signed: Bool](
    ptr: MutPointer[Scalar[dtype], MutUntrackedOrigin], n: Int
) -> Bool:
    """Fast 64-element probe; delegates to collision-free counter if <= 32 unique."""
    var cnts = Array[UInt32, 64](fill=0)
    var keys = Array[Scalar[dtype], 64](uninitialized=True)
    var cp = cnts.unsafe_ptr()
    var kp = keys.unsafe_ptr()
    var unique = 0
    var probe_n = min(n, 64)
    for i in range(probe_n):
        var v = ptr.unsafe_offset(i)[]
        var u = v.cast[DType.uint64]()
        var h = Int(((u ^ (u >> 32)) * 0x9E3779B97F4A7C15) >> 58)
        while True:
            var c = cp.unsafe_offset(h)[]
            if c == 0:
                if unique == 32:
                    return False
                unique += 1
                kp.unsafe_offset(h).unsafe_store(v)
                cp.unsafe_offset(h).unsafe_store(1)
                break
            if kp.unsafe_offset(h)[] == v:
                cp.unsafe_offset(h).unsafe_store(c + 1)
                break
            h = (h + 1) & 63

    var uk = Array[Scalar[dtype], 32](uninitialized=True)
    var uc = Array[UInt32, 32](uninitialized=True)
    var ukp = uk.unsafe_ptr()
    var ucp = uc.unsafe_ptr()
    var m = 0
    for s in range(64):
        var c = cp.unsafe_offset(s)[]
        if c != 0:
            ukp.unsafe_offset(m).unsafe_store(kp.unsafe_offset(s)[])
            ucp.unsafe_offset(m).unsafe_store(c)
            m += 1
    return _radix_small_card_finish[dtype, is_signed](
        ptr,
        n,
        ukp.as_imm().unsafe_origin_cast[ImmUntrackedOrigin](),
        ucp.as_imm().unsafe_origin_cast[ImmUntrackedOrigin](),
        m,
        probe_n,
    )


@inline(.always)
def _radix_hoare_2way[dtype: DType, is_signed: Bool](
    p: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    n: Int,
    c0: Int,
    b0: Int,
    b1: Int,
    sh: UInt64,
    mask: UInt64,
):
    """SIMD-accelerated 2-way in-place Hoare partition for binary/outlier splits."""
    comptime bit_w = bit_width_of[dtype]()
    comptime w = simd_width_of[dtype]()
    comptime sign_val = Scalar[dtype](
        UInt64(1) << UInt64(bit_w - 1)
    ) if is_signed else Scalar[dtype](0)
    comptime sign_vec = SIMD[dtype, w](sign_val)
    var sh_v = SIMD[dtype, w](Scalar[dtype](sh))
    var mask_v = SIMD[dtype, w](Scalar[dtype](mask))
    var b0_v = SIMD[dtype, w](Scalar[dtype](b0))
    var b1_v = SIMD[dtype, w](Scalar[dtype](b1))

    var lo = 0
    var hi = n - 1
    while True:
        while lo + w <= c0:
            var v = p.unsafe_load[width=w](lo)
            comptime if is_signed:
                v ^= sign_vec
            if ((v >> sh_v) & mask_v).ne(b0_v).reduce_or():
                break
            lo += w
        while (
            lo < c0
            and Int(
                (_radix_key[dtype, is_signed](p.unsafe_offset(lo)[]) >> sh)
                & mask
            )
            == b0
        ):
            lo += 1
        if lo == c0:
            break
        while hi - w + 1 >= c0:
            var v = p.unsafe_load[width=w](hi - w + 1)
            comptime if is_signed:
                v ^= sign_vec
            if ((v >> sh_v) & mask_v).ne(b1_v).reduce_or():
                break
            hi -= w
        while (
            Int(
                (_radix_key[dtype, is_signed](p.unsafe_offset(hi)[]) >> sh)
                & mask
            )
            == b1
        ):
            hi -= 1
        var tv = p.unsafe_offset(lo)[]
        p.unsafe_offset(lo).unsafe_store(p.unsafe_offset(hi)[])
        p.unsafe_offset(hi).unsafe_store(tv)
        lo += 1
        hi -= 1


@inline(.never)
def _radix_msd_pass[dtype: DType, is_signed: Bool, MAXB: Int](
    src: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    dst: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    n: Int,
    dest_is_src: Bool,
    width: Int,
    bits: Int,
):
    """Single adaptive-width out-of-place MSD pass with stack frame sized to `1 << MAXB`."""
    comptime SM = _radix_small_max[dtype]()
    comptime u32w = simd_width_of[DType.uint32]()
    var shift = width - bits
    var sh = UInt64(shift)
    var nb = 1 << bits
    var mask = UInt64(nb - 1)

    var ends = Array[UInt32, 1 << MAXB](uninitialized=True)
    var e = ends.unsafe_ptr()
    comptime if MAXB <= 8:
        if n >= 2048:
            _radix_hist_4bank[dtype, is_signed, 256](
                src.as_imm(),
                n,
                sh,
                mask,
                nb,
                e.unsafe_origin_cast[MutUntrackedOrigin](),
            )
        else:
            var zv = SIMD[DType.uint32, u32w](0)
            var zi = 0
            while zi + u32w <= nb:
                e.unsafe_store(zi, zv)
                zi += u32w
            while zi < nb:
                e.unsafe_offset(zi).unsafe_store(0)
                zi += 1
            for i in range(n):
                var b = Int(
                    (_radix_key[dtype, is_signed](src.unsafe_offset(i)[]) >> sh)
                    & mask
                )
                e.unsafe_offset(b).unsafe_store(e.unsafe_offset(b)[] + 1)
    else:
        if nb <= 512 and n >= 2048:
            _radix_hist_4bank[dtype, is_signed, 512](
                src.as_imm(),
                n,
                sh,
                mask,
                nb,
                e.unsafe_origin_cast[MutUntrackedOrigin](),
            )
        else:
            var zv = SIMD[DType.uint32, u32w](0)
            var zi = 0
            while zi + u32w <= nb:
                e.unsafe_store(zi, zv)
                zi += u32w
            while zi < nb:
                e.unsafe_offset(zi).unsafe_store(0)
                zi += 1
            var i = 0
            while i + 4 <= n:
                var b0 = Int(
                    (_radix_key[dtype, is_signed](src.unsafe_offset(i)[]) >> sh)
                    & mask
                )
                var b1 = Int(
                    (
                        _radix_key[dtype, is_signed](
                            src.unsafe_offset(i + 1)[]
                        )
                        >> sh
                    )
                    & mask
                )
                var b2 = Int(
                    (
                        _radix_key[dtype, is_signed](
                            src.unsafe_offset(i + 2)[]
                        )
                        >> sh
                    )
                    & mask
                )
                var b3 = Int(
                    (
                        _radix_key[dtype, is_signed](
                            src.unsafe_offset(i + 3)[]
                        )
                        >> sh
                    )
                    & mask
                )
                if b0 == b1 and b1 == b2 and b2 == b3:
                    e.unsafe_offset(b0).unsafe_store(e.unsafe_offset(b0)[] + 4)
                else:
                    e.unsafe_offset(b0).unsafe_store(e.unsafe_offset(b0)[] + 1)
                    e.unsafe_offset(b1).unsafe_store(e.unsafe_offset(b1)[] + 1)
                    e.unsafe_offset(b2).unsafe_store(e.unsafe_offset(b2)[] + 1)
                    e.unsafe_offset(b3).unsafe_store(e.unsafe_offset(b3)[] + 1)
                i += 4
            while i < n:
                var b = Int(
                    (_radix_key[dtype, is_signed](src.unsafe_offset(i)[]) >> sh)
                    & mask
                )
                e.unsafe_offset(b).unsafe_store(e.unsafe_offset(b)[] + 1)
                i += 1

    # Single-bucket collapse: skip constant bits via `_radix_diff`.
    var first_b = Int(
        (_radix_key[dtype, is_signed](src.unsafe_offset(0)[]) >> sh) & mask
    )
    if Int(e.unsafe_offset(first_b)[]) == n:
        var d = _radix_diff[dtype](src.as_imm(), n)
        if d == 0:
            if not dest_is_src:
                _radix_copy[dtype](dst, src.as_imm(), n)
            return
        var nw = 64 - Int(count_leading_zeros(d))
        _radix_msd_node[dtype, False](src, dst, n, dest_is_src, nw)
        return

    # Leaf pass (`shift == 0`): all differing bits are represented by the bucket
    # index, so SIMD-splat refill avoids both scatter and copy-back.
    if shift == 0:
        var base_k = _radix_key[dtype, is_signed](src.unsafe_offset(0)[]) & ~mask
        var out_p = src if dest_is_src else dst
        _radix_splat_refill[dtype, is_signed](out_p, base_k, 0, e.as_imm(), nb)
        return

    var sum: UInt32 = 0
    var nonempty = 0
    var b0 = 0
    var b1 = 0
    var half = nb >> 1
    var c_lo: UInt32 = 0
    for b in range(nb):
        var c = e.unsafe_offset(b)[]
        if c != 0:
            if nonempty == 0:
                b0 = b
            elif nonempty == 1:
                b1 = b
            nonempty += 1
        if b < half:
            c_lo += c
        e.unsafe_offset(b).unsafe_store(sum)
        sum += c

    # Fast 2-way in-place Hoare partition (e.g. single outlier / low+MAX).
    if dest_is_src and nonempty == 2:
        var c0 = Int(e.unsafe_offset(b1)[])
        _radix_hoare_2way[dtype, is_signed](src, n, c0, b0, b1, sh, mask)
        var c1 = n - c0
        if c0 > SM:
            _radix_msd_node[dtype, False](src, dst, c0, True, 0)
        elif c0 > 1:
            _radix_small_sort[dtype, False](src, c0)
        if c1 > SM:
            _radix_msd_node[dtype, False](
                src.unsafe_offset(c0), dst.unsafe_offset(c0), c1, True, 0
            )
        elif c1 > 1:
            _radix_small_sort[dtype, False](src.unsafe_offset(c0), c1)
        return

    # Skewed MSB outlier split (e.g. signed low+MAX where low keys span two
    # buckets below the MSB while outlier(s) sit above the MSB).
    var clo = Int(c_lo)
    var chi = n - clo
    if (
        dest_is_src
        and bits >= 2
        and clo > 0
        and chi > 0
        and min(clo, chi) <= (n >> 4)
    ):
        _radix_hoare_2way[dtype, is_signed](
            src, n, clo, 0, 1, UInt64(width - 1), 1
        )
        if clo > SM:
            _radix_msd_node[dtype, False](src, dst, clo, True, 0)
        elif clo > 1:
            _radix_small_sort[dtype, False](src, clo)
        if chi > SM:
            _radix_msd_node[dtype, False](
                src.unsafe_offset(clo), dst.unsafe_offset(clo), chi, True, 0
            )
        elif chi > 1:
            _radix_small_sort[dtype, False](src.unsafe_offset(clo), chi)
        return

    for i in range(n):
        var v = src.unsafe_offset(i)[]
        var b = Int((_radix_key[dtype, is_signed](v) >> sh) & mask)
        var pos = e.unsafe_offset(b)[]
        e.unsafe_offset(b).unsafe_store(pos + 1)
        dst.unsafe_offset(Int(pos)).unsafe_store(v)

    var st = 0
    for b in range(nb):
        var en = Int(e.unsafe_offset(b)[])
        var sz = en - st
        if sz > SM:
            var cw = 0 if (sz * 4 >= n) else shift
            _radix_msd_node[dtype, False](
                dst.unsafe_offset(st),
                src.unsafe_offset(st),
                sz,
                not dest_is_src,
                cw,
            )
        elif sz > 0:
            if dest_is_src:
                _radix_small_sort_copy[dtype, False](
                    src.unsafe_offset(st), dst.as_imm().unsafe_offset(st), sz
                )
            elif sz > 1:
                _radix_small_sort[dtype, False](dst.unsafe_offset(st), sz)
        st = en


@inline(.always)
def _radix_msd_node[dtype: DType, is_signed: Bool](
    src: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    dst: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    n: Int,
    dest_is_src: Bool,
    known_width: Int,
):
    """Out-of-place adaptive MSD radix sort dispatching to 8-bit or 12-bit frame."""
    var width = known_width
    if width == 0:
        var d = _radix_diff[dtype](src.as_imm(), n)
        if d == 0:
            if not dest_is_src:
                _radix_copy[dtype](dst, src.as_imm(), n)
            return
        width = 64 - Int(count_leading_zeros(d))

    comptime T = _radix_target_bucket[dtype]()
    var bits = _radix_need(n, T)
    if bits > 12:
        bits = 8
    bits = min(max(bits, 3), width)
    if bits <= 8:
        _radix_msd_pass[dtype, is_signed, 8](src, dst, n, dest_is_src, width, bits)
    else:
        _radix_msd_pass[dtype, is_signed, 12](
            src, dst, n, dest_is_src, width, bits
        )


@inline(.never)
def _radix_sort_stack_tiny[dtype: DType, is_signed: Bool](
    ptr: MutPointer[Scalar[dtype], MutUntrackedOrigin], n: Int, width: Int
):
    var sbuf = Array[Scalar[dtype], 128](uninitialized=True)
    _radix_msd_node[dtype, is_signed](
        ptr,
        sbuf.unsafe_ptr().unsafe_origin_cast[MutUntrackedOrigin](),
        n,
        True,
        width,
    )


@inline(.never)
def _radix_sort_stack[dtype: DType, is_signed: Bool](
    ptr: MutPointer[Scalar[dtype], MutUntrackedOrigin], n: Int, width: Int
):
    comptime elem_bytes = bit_width_of[dtype]() // 8
    comptime stack_n = 4096 // elem_bytes
    var sbuf = Array[Scalar[dtype], stack_n](uninitialized=True)
    _radix_msd_node[dtype, is_signed](
        ptr,
        sbuf.unsafe_ptr().unsafe_origin_cast[MutUntrackedOrigin](),
        n,
        True,
        width,
    )


@inline(.never)
def _radix_sort_small_span[dtype: DType, is_signed: Bool](
    ptr: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    n: Int,
    lo_bit: Int,
    span_bits: Int,
):
    """Zero-alloc counting sort when all differing bits lie in <= 8 contiguous bits."""
    var sh = UInt64(lo_bit)
    var nb = 1 << span_bits
    var mask = UInt64(nb - 1)
    var counts = Array[UInt32, 256](uninitialized=True)
    var cp = counts.unsafe_ptr()
    if n >= 2048:
        _radix_hist_4bank[dtype, is_signed, 256](
            ptr.as_imm(),
            n,
            sh,
            mask,
            nb,
            cp.unsafe_origin_cast[MutUntrackedOrigin](),
        )
    else:
        comptime u32w = simd_width_of[DType.uint32]()
        var zv = SIMD[DType.uint32, u32w](0)
        var zi = 0
        while zi + u32w <= nb:
            cp.unsafe_store(zi, zv)
            zi += u32w
        while zi < nb:
            cp.unsafe_offset(zi).unsafe_store(0)
            zi += 1
        for i in range(n):
            var b = Int(
                (_radix_key[dtype, is_signed](ptr.unsafe_offset(i)[]) >> sh)
                & mask
            )
            cp.unsafe_offset(b).unsafe_store(cp.unsafe_offset(b)[] + 1)
    var base_k = _radix_key[dtype, is_signed](ptr.unsafe_offset(0)[]) & ~(
        mask << sh
    )
    _radix_splat_refill[dtype, is_signed](ptr, base_k, sh, cp.as_imm(), nb)


@inline(.never)
def _radix_msd_inplace[dtype: DType, is_signed: Bool](
    p: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    n: Int,
    known_width: Int,
):
    """Recursive in-place Ska-style 8-bit MSD partition for arrays > 512 KB.

    Avoids large `O(n)` allocations (and OS page faults / `VirtualFree`),
    allocating at most one reusable L2-resident scratch buffer (<= 512 KB)
    for child buckets while recursing in-place on any skewed giant bucket.
    """
    comptime elem_bytes = bit_width_of[dtype]() // 8
    comptime thresh_n = 524288 // elem_bytes
    comptime SM = _radix_small_max[dtype]()

    var width = known_width
    if width == 0:
        var d = _radix_diff[dtype](p.as_imm(), n)
        if d == 0:
            return
        width = 64 - Int(count_leading_zeros(d))
        var lo_bit = Int(count_trailing_zeros(d))
        if width - lo_bit <= 8:
            _radix_sort_small_span[dtype, is_signed](
                p, n, lo_bit, width - lo_bit
            )
            return

    var bits = min(8, width)
    var shift = width - bits
    var sh = UInt64(shift)
    var nb = 1 << bits
    var mask = UInt64(nb - 1)

    var heads = Array[UInt32, 256](uninitialized=True)
    var tails = Array[UInt32, 256](uninitialized=True)
    var h = heads.unsafe_ptr()
    var t = tails.unsafe_ptr()
    _radix_hist_4bank[dtype, is_signed, 256](
        p.as_imm(),
        n,
        sh,
        mask,
        nb,
        t.unsafe_origin_cast[MutUntrackedOrigin](),
    )

    if shift == 0:
        var base_k = _radix_key[dtype, is_signed](p.unsafe_offset(0)[]) & ~mask
        _radix_splat_refill[dtype, is_signed](p, base_k, 0, t.as_imm(), nb)
        return

    var sum: UInt32 = 0
    var nonempty = 0
    var b0 = 0
    var b1 = 0
    var max_sub_small = 0
    var half = nb >> 1
    var c_lo: UInt32 = 0
    for b in range(nb):
        var c = t.unsafe_offset(b)[]
        if c != 0:
            if nonempty == 0:
                b0 = b
            elif nonempty == 1:
                b1 = b
            nonempty += 1
            var ci = Int(c)
            if ci > SM and ci <= thresh_n:
                max_sub_small = max(max_sub_small, ci)
        if b < half:
            c_lo += c
        h.unsafe_offset(b).unsafe_store(sum)
        sum += c
        t.unsafe_offset(b).unsafe_store(sum)

    if nonempty <= 1:
        _radix_msd_inplace[dtype, False](p, n, 0)
        return

    if nonempty == 2:
        var c0 = Int(h.unsafe_offset(b1)[])
        _radix_hoare_2way[dtype, is_signed](p, n, c0, b0, b1, sh, mask)
        var c1 = n - c0
        if c0 > thresh_n:
            _radix_msd_inplace[dtype, False](p, c0, 0)
        elif c0 > SM:
            var a = alloc(Layout[Scalar[dtype]](length=c0))
            _radix_msd_node[dtype, False](
                p, a.unsafe_ptr().unsafe_origin_cast[MutUntrackedOrigin](), c0, True, 0
            )
            dealloc(a^)
        elif c0 > 1:
            _radix_small_sort[dtype, False](p, c0)
        if c1 > thresh_n:
            _radix_msd_inplace[dtype, False](p.unsafe_offset(c0), c1, 0)
        elif c1 > SM:
            var a = alloc(Layout[Scalar[dtype]](length=c1))
            _radix_msd_node[dtype, False](
                p.unsafe_offset(c0),
                a.unsafe_ptr().unsafe_origin_cast[MutUntrackedOrigin](),
                c1,
                True,
                0,
            )
            dealloc(a^)
        elif c1 > 1:
            _radix_small_sort[dtype, False](p.unsafe_offset(c0), c1)
        return

    # Skewed MSB outlier split: isolate outlier(s) on the minority side of the
    # top bit with a single SIMD Hoare scan before doing full 8-bit Ska swaps.
    var clo = Int(c_lo)
    var chi = n - clo
    if bits >= 2 and clo > 0 and chi > 0 and min(clo, chi) <= (n >> 4):
        _radix_hoare_2way[dtype, is_signed](
            p, n, clo, 0, 1, UInt64(width - 1), 1
        )
        if clo > thresh_n:
            _radix_msd_inplace[dtype, False](p, clo, 0)
        elif clo > SM:
            var a = alloc(Layout[Scalar[dtype]](length=clo))
            _radix_msd_node[dtype, False](
                p, a.unsafe_ptr().unsafe_origin_cast[MutUntrackedOrigin](), clo, True, 0
            )
            dealloc(a^)
        elif clo > 1:
            _radix_small_sort[dtype, False](p, clo)
        if chi > thresh_n:
            _radix_msd_inplace[dtype, False](p.unsafe_offset(clo), chi, 0)
        elif chi > SM:
            var a = alloc(Layout[Scalar[dtype]](length=chi))
            _radix_msd_node[dtype, False](
                p.unsafe_offset(clo),
                a.unsafe_ptr().unsafe_origin_cast[MutUntrackedOrigin](),
                chi,
                True,
                0,
            )
            dealloc(a^)
        elif chi > 1:
            _radix_small_sort[dtype, False](p.unsafe_offset(clo), chi)
        return

    var again = True
    while again:
        again = False
        for b in range(nb):
            var i = Int(h.unsafe_offset(b)[])
            var end = Int(t.unsafe_offset(b)[])
            while i < end:
                var v = p.unsafe_offset(i)[]
                var k = Int((_radix_key[dtype, is_signed](v) >> sh) & mask)
                var pos = Int(h.unsafe_offset(k)[])
                h.unsafe_offset(k).unsafe_store(UInt32(pos + 1))
                if pos != i:
                    var q = p.unsafe_offset(pos)
                    p.unsafe_offset(i).unsafe_store(q[])
                    q.unsafe_store(v)
                i += 1
            if Int(h.unsafe_offset(b)[]) < end:
                again = True

    if max_sub_small > 0:
        var a = alloc(Layout[Scalar[dtype]](length=max_sub_small))
        var tmp = a.unsafe_ptr().unsafe_origin_cast[MutUntrackedOrigin]()
        var st = 0
        for b in range(nb):
            var en = Int(t.unsafe_offset(b)[])
            var sz = en - st
            if sz > thresh_n:
                _radix_msd_inplace[dtype, False](p.unsafe_offset(st), sz, 0)
            elif sz > SM:
                var cw = 0 if (sz * 4 >= n) else shift
                _radix_msd_node[dtype, False](
                    p.unsafe_offset(st), tmp, sz, True, cw
                )
            elif sz > 1:
                _radix_small_sort[dtype, False](p.unsafe_offset(st), sz)
            st = en
        dealloc(a^)
    else:
        var st = 0
        for b in range(nb):
            var en = Int(t.unsafe_offset(b)[])
            var sz = en - st
            if sz > thresh_n:
                _radix_msd_inplace[dtype, False](p.unsafe_offset(st), sz, 0)
            elif sz > 1:
                _radix_small_sort[dtype, False](p.unsafe_offset(st), sz)
            st = en


def _radix_sort_uint[dtype: DType, is_signed: Bool](
    ptr: MutPointer[Scalar[dtype], MutUntrackedOrigin], n: Int
):
    comptime bit_w = bit_width_of[dtype]()
    comptime elem_bytes = bit_w // 8
    comptime SM = _radix_small_max[dtype]()

    comptime if bit_w == 8:
        if _radix_try_sorted_or_rev[dtype, is_signed](ptr, n):
            return
        _radix_sort_small_span[dtype, is_signed](ptr, n, 0, 8)
        return

    if n >= 16 and _radix_try_sorted_or_rev[dtype, is_signed](ptr, n):
        return

    if n <= SM:
        _radix_small_sort[dtype, is_signed](ptr, n)
        return

    if n >= 128 and _radix_try_small_card[dtype, is_signed](ptr, n):
        return

    var d = _radix_diff[dtype](ptr.as_imm(), n)
    if d == 0:
        return
    var width = 64 - Int(count_leading_zeros(d))
    var lo_bit = Int(count_trailing_zeros(d))
    if width - lo_bit <= 8:
        _radix_sort_small_span[dtype, is_signed](ptr, n, lo_bit, width - lo_bit)
        return

    # If the sign bit never differs across the array, unsigned ordering matches
    # signed ordering identically, eliminating sign-XOR on every pass.
    comptime if is_signed:
        if width < bit_w:
            _radix_sort_uint_dispatch[dtype, False](ptr, n, width)
            return

    _radix_sort_uint_dispatch[dtype, is_signed](ptr, n, width)


@inline(.always)
def _radix_sort_uint_dispatch[dtype: DType, is_signed: Bool](
    ptr: MutPointer[Scalar[dtype], MutUntrackedOrigin], n: Int, width: Int
):
    comptime elem_bytes = bit_width_of[dtype]() // 8
    comptime stack_n = 4096 // elem_bytes
    if n <= 128:
        _radix_sort_stack_tiny[dtype, is_signed](ptr, n, width)
        return

    if n <= stack_n:
        _radix_sort_stack[dtype, is_signed](ptr, n, width)
        return

    if n * elem_bytes <= 524288:
        var tmp_alloc = alloc(Layout[Scalar[dtype]](length=n))
        _radix_msd_node[dtype, is_signed](
            ptr,
            tmp_alloc.unsafe_ptr().unsafe_origin_cast[MutUntrackedOrigin](),
            n,
            True,
            width,
        )
        dealloc(tmp_alloc^)
        return

    _radix_msd_inplace[dtype, is_signed](ptr, n, width)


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
        comptime min_n = 7 if (
            CompilationTarget._has_feature["avx512f"]()
            and (
                T == UInt64
                or T == Int64
                or T == UInt32
                or T == Int32
                or T == UInt
                or T == Int
            )
        ) else 64
        if len(span) >= min_n and len(span) <= Int(UInt32.max):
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
