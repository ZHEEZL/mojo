"""C ABI exports for honest BF16 narrowing comparison against C++."""

from std.math import min
from std.math.math import _narrow_f32_to_bf16_bits, _narrow_f32_to_bf16_hybrid


@export
def mojo_bf16_raw_hw(
    src: ImmPointer[Float32, ImmUntrackedOrigin],
    dst: MutPointer[BFloat16, MutUntrackedOrigin],
    n: Int,
) abi(.c):
    var i = 0
    while i + 16 <= n:
        var v = src.unsafe_load[width=16](i)
        var res = __mlir_op.`pop.cast`[
            _type=SIMD[DType.bfloat16, 16]._mlir_type,
            fastmathFlags=__mlir_attr.`#pop.fmf<fast>`,
        ](v._mlir_value)
        dst.unsafe_store(i, SIMD[DType.bfloat16, 16](mlir_value=res))
        i += 16


@export
def mojo_bf16_hybrid(
    src: ImmPointer[Float32, ImmUntrackedOrigin],
    dst: MutPointer[BFloat16, MutUntrackedOrigin],
    n: Int,
) abi(.c):
    var i = 0
    while i + 16 <= n:
        var v = src.unsafe_load[width=16](i)
        dst.unsafe_store(i, _narrow_f32_to_bf16_hybrid(v))
        i += 16


@export
def mojo_bf16_cast(
    src: ImmPointer[Float32, ImmUntrackedOrigin],
    dst: MutPointer[BFloat16, MutUntrackedOrigin],
    n: Int,
) abi(.c):
    var i = 0
    while i + 16 <= n:
        var v = src.unsafe_load[width=16](i)
        dst.unsafe_store(i, v.cast[DType.bfloat16]())
        i += 16


@export
def mojo_bf16_hybrid_fast(
    src: ImmPointer[Float32, ImmUntrackedOrigin],
    dst: MutPointer[BFloat16, MutUntrackedOrigin],
    n: Int,
) abi(.c):
    var i = 0
    while i + 16 <= n:
        var v = src.unsafe_load[width=16](i)
        var b = v.to_bits()
        comptime U = SIMD[type_of(b).dtype, 16]
        var abs_b = b & U(0x7FFFFFFF)
        var has_sub = (abs_b - U(1)).lt(U(0x007FFFFF)).reduce_or()
        if has_sub:
            dst.unsafe_store(i, _narrow_f32_to_bf16_bits(v))
        else:
            var res = __mlir_op.`pop.cast`[
                _type=SIMD[DType.bfloat16, 16]._mlir_type,
                fastmathFlags=__mlir_attr.`#pop.fmf<fast>`,
            ](v._mlir_value)
            dst.unsafe_store(i, SIMD[DType.bfloat16, 16](mlir_value=res))
        i += 16


@export
def mojo_bf16_hybrid_v2(
    src: ImmPointer[Float32, ImmUntrackedOrigin],
    dst: MutPointer[BFloat16, MutUntrackedOrigin],
    n: Int,
) abi(.c):
    var i = 0
    while i + 16 <= n:
        var v = src.unsafe_load[width=16](i)
        var b = v.to_bits()
        comptime U = SIMD[type_of(b).dtype, 16]
        var abs_b = b & U(0x7FFFFFFF)
        var has_sub = (abs_b - U(0x8001)).lt(U(0x007F7FFF)).reduce_or()
        if has_sub:
            dst.unsafe_store(i, _narrow_f32_to_bf16_bits(v))
        else:
            var res = __mlir_op.`pop.cast`[
                _type=SIMD[DType.bfloat16, 16]._mlir_type,
                fastmathFlags=__mlir_attr.`#pop.fmf<fast>`,
            ](v._mlir_value)
            dst.unsafe_store(i, SIMD[DType.bfloat16, 16](mlir_value=res))
        i += 16


@export
def mojo_bf16_block_min(
    src: ImmPointer[Float32, ImmUntrackedOrigin],
    dst: MutPointer[BFloat16, MutUntrackedOrigin],
    n: Int,
) abi(.c):
    comptime U = SIMD[DType.uint32, 16]
    var acc = U(0xFFFFFFFF)
    var i = 0
    while i + 16 <= n:
        var v = src.unsafe_load[width=16](i)
        var b = v.to_bits()._refine[DType.uint32]()
        var abs_b = b & U(0x7FFFFFFF)
        acc = min(acc, abs_b - U(0x8001))
        var res = __mlir_op.`pop.cast`[
            _type=SIMD[DType.bfloat16, 16]._mlir_type,
            fastmathFlags=__mlir_attr.`#pop.fmf<fast>`,
        ](v._mlir_value)
        dst.unsafe_store(i, SIMD[DType.bfloat16, 16](mlir_value=res))
        i += 16
    if acc.lt(U(0x007F7FFF)).reduce_or():
        var j = 0
        while j + 16 <= n:
            var v = src.unsafe_load[width=16](j)
            dst.unsafe_store(j, _narrow_f32_to_bf16_bits(v))
            j += 16


@export
def mojo_bf16_block_min_32(
    src: ImmPointer[Float32, ImmUntrackedOrigin],
    dst: MutPointer[BFloat16, MutUntrackedOrigin],
    n: Int,
) abi(.c):
    comptime U = SIMD[DType.uint32, 16]
    comptime BLOCK = 32 * 16
    var base = 0
    while base + BLOCK <= n:
        var acc = U(0xFFFFFFFF)
        var i = base
        var end = base + BLOCK
        while i < end:
            var v = src.unsafe_load[width=16](i)
            var abs_b = v.to_bits()._refine[DType.uint32]() & U(0x7FFFFFFF)
            acc = min(acc, abs_b - U(0x8001))
            var res = __mlir_op.`pop.cast`[
                _type=SIMD[DType.bfloat16, 16]._mlir_type,
                fastmathFlags=__mlir_attr.`#pop.fmf<fast>`,
            ](v._mlir_value)
            dst.unsafe_store(i, SIMD[DType.bfloat16, 16](mlir_value=res))
            i += 16
        if acc.lt(U(0x007F7FFF)).reduce_or():
            var j = base
            while j < end:
                var v = src.unsafe_load[width=16](j)
                dst.unsafe_store(j, _narrow_f32_to_bf16_bits(v))
                j += 16
        base = end


@export
def mojo_bf16_bits(
    src: ImmPointer[Float32, ImmUntrackedOrigin],
    dst: MutPointer[BFloat16, MutUntrackedOrigin],
    n: Int,
) abi(.c):
    var i = 0
    while i + 16 <= n:
        var v = src.unsafe_load[width=16](i)
        dst.unsafe_store(i, _narrow_f32_to_bf16_bits(v))
        i += 16
