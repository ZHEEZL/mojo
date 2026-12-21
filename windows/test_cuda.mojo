"""Launch the compiler's add_one PTX from a native x64 Mojo executable."""

from std.ffi import OwnedDLHandle
from std.os import getenv
from std.sys import argv
from std.testing import assert_equal


def check(status: Int32) raises:
    if status != 0:
        raise Error(t"CUDA driver error {status}")


def main() raises:
    var args = argv()
    if len(args) != 3:
        raise Error("Expected PTX path and kernel name")
    var path = String(args[1])
    var name = String(args[2])
    var driver = OwnedDLHandle(getenv("SystemRoot") + "/System32/nvcuda.dll")
    check(driver.get_function[Int32]("cuInit")(UInt32(0)))
    var device = Int32(0)
    check(driver.get_function[Int32]("cuDeviceGet")(Pointer(to=device), Int32(0)))
    var context = UInt64(0)
    check(driver.get_function[Int32]("cuDevicePrimaryCtxRetain")(
        Pointer(to=context), device
    ))
    try:
        check(driver.get_function[Int32]("cuCtxSetCurrent")(context))
        var module = UInt64(0)
        check(driver.get_function[Int32]("cuModuleLoad")(
            Pointer(to=module), path.as_c_string_span().ptr()
        ))
        try:
            var kernel = UInt64(0)
            check(driver.get_function[Int32]("cuModuleGetFunction")(
                Pointer(to=kernel), module, name.as_c_string_span().ptr()
            ))
            var data = List[Float32](length=64, fill=0)
            for i in range(len(data)):
                data[i] = Float32(i)
            var size = len(data) * 4
            var buffer = UInt64(0)
            check(driver.get_function[Int32]("cuMemAlloc_v2")(
                Pointer(to=buffer), size
            ))
            try:
                check(driver.get_function[Int32]("cuMemcpyHtoD_v2")(
                    buffer, data.unsafe_ptr(), size
                ))
                var count = Int32(61)
                var params: List[Int] = [Int(Pointer(to=buffer)), Int(Pointer(to=count))]
                check(driver.get_function[Int32]("cuLaunchKernel")(
                    kernel, UInt32(1), UInt32(1), UInt32(1),
                    UInt32(64), UInt32(1), UInt32(1), UInt32(0),
                    UInt64(0), params.unsafe_ptr(), UInt64(0)
                ))
                check(driver.get_function[Int32]("cuCtxSynchronize")())
                check(driver.get_function[Int32]("cuMemcpyDtoH_v2")(
                    data.unsafe_ptr(), buffer, size
                ))
                for i in range(len(data)):
                    assert_equal(data[i], Float32(i + Int(i < Int(count))))
            finally:
                check(driver.get_function[Int32]("cuMemFree_v2")(buffer))
        finally:
            check(driver.get_function[Int32]("cuModuleUnload")(module))
    finally:
        check(driver.get_function[Int32]("cuCtxSetCurrent")(UInt64(0)))
        check(driver.get_function[Int32]("cuDevicePrimaryCtxRelease_v2")(device))
    print("Native Mojo CUDA launch passed: 61 increments, 3 unchanged.")
