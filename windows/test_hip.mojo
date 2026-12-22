"""Launch a Mojo-compiled AMDGPU kernel from a native x64 Mojo executable.

The kernel is loaded from an hsaco code object (or from assembly assembled by
the ROCm toolchain) through the HIP driver API, so this test does not depend
on the Mojo compiler's own HIP backend being wired into DeviceContext yet.
"""

from std.ffi import OwnedDLHandle
from std.os import getenv
from std.sys import argv
from std.testing import assert_equal


def check(status: Int32) raises:
    if status != 0:
        raise Error(t"HIP driver error {status}")


def main() raises:
    var args = argv()
    if len(args) != 3:
        raise Error("Expected code object path and kernel name")
    var path = String(args[1])
    var name = String(args[2])

    var driver = OwnedDLHandle(getenv("SystemRoot") + "/System32/amdhip64_6.dll")
    check(driver.get_function[Int32]("hipInit")(UInt32(0)))
    var count = Int32(0)
    check(driver.get_function[Int32]("hipGetDeviceCount")(Pointer(to=count)))
    if count < 1:
        raise Error("No HIP device")
    check(driver.get_function[Int32]("hipSetDevice")(Int32(0)))

    var module = UInt64(0)
    check(driver.get_function[Int32]("hipModuleLoad")(
        Pointer(to=module), path.as_c_string_span().ptr()
    ))
    try:
        var kernel = UInt64(0)
        check(driver.get_function[Int32]("hipModuleGetFunction")(
            Pointer(to=kernel), module, name.as_c_string_span().ptr()
        ))
        var data = List[Float32](length=64, fill=0)
        for i in range(len(data)):
            data[i] = Float32(i)
        var size = len(data) * 4
        var buffer = UInt64(0)
        check(driver.get_function[Int32]("hipMalloc")(
            Pointer(to=buffer), size
        ))
        try:
            check(driver.get_function[Int32]("hipMemcpyHtoD")(
                buffer, data.unsafe_ptr(), size
            ))
            var n = Int32(61)
            var params: List[Int] = [Int(Pointer(to=buffer)), Int(Pointer(to=n))]
            check(driver.get_function[Int32]("hipModuleLaunchKernel")(
                kernel, UInt32(1), UInt32(1), UInt32(1),
                UInt32(64), UInt32(1), UInt32(1), UInt32(0),
                UInt64(0), params.unsafe_ptr(), UInt64(0)
            ))
            check(driver.get_function[Int32]("hipDeviceSynchronize")())
            check(driver.get_function[Int32]("hipMemcpyDtoH")(
                data.unsafe_ptr(), buffer, size
            ))
            for i in range(len(data)):
                assert_equal(data[i], Float32(i + Int(i < Int(n))))
        finally:
            check(driver.get_function[Int32]("hipFree")(buffer))
    finally:
        check(driver.get_function[Int32]("hipModuleUnload")(module))
    print("Native Mojo HIP launch passed: 61 increments, 3 unchanged.")
