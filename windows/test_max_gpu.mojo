"""Reproducible MAX DeviceContext compute verification on GPU (NVIDIA or AMD)."""

from max.gpu import global_idx
from max.gpu.host import DeviceContext
from std.testing import assert_equal


def add_one_kernel(data: Pointer[Float32, MutAnyOrigin], n: Int32):
    var idx = global_idx.x
    if idx < Int(n):
        data.unsafe_offset(idx)[] = data.unsafe_offset(idx)[] + 1.0


def main() raises:
    with DeviceContext() as ctx:
        print("Device:", ctx.device().get_name())
        comptime total = 64
        comptime active = 61
        var host = ctx.enqueue_create_host_buffer[.float32](total)
        for i in range(total):
            host[i] = Float32(i)
        var dev = ctx.enqueue_create_buffer[.float32](total)
        ctx.enqueue_copy(dev, host)
        ctx.enqueue_function[add_one_kernel](
            dev, Int32(active), grid_dim=1, block_dim=total
        )
        ctx.enqueue_copy(host, dev)
        ctx.synchronize()
        for i in range(total):
            var expected = Float32(i + 1) if i < active else Float32(i)
            assert_equal(host[i], expected)
    print("MAX DeviceContext kernel test passed: 61 increments, 3 unchanged.")
