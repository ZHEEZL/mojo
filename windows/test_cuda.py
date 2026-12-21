"""Run the Mojo add_one PTX fixture with the installed NVIDIA driver."""

import ctypes as c
from contextlib import ExitStack
from pathlib import Path
import re
import sys


def main(path: Path) -> None:
    ptx = path.read_bytes()
    entries = re.findall(rb"\.visible\s+\.entry\s+([\w$]+)", ptx)
    if len(entries) != 1 or b"add_one_kernel" not in entries[0]:
        raise RuntimeError(f"Expected one add_one kernel, found {entries!r}")

    driver = c.WinDLL("nvcuda.dll", winmode=0x800)  # LOAD_LIBRARY_SEARCH_SYSTEM32

    def call(name, *args):
        result = getattr(driver, name)(*args)
        if result:
            message = c.c_char_p()
            driver.cuGetErrorString(result, c.byref(message))
            raise RuntimeError(f"{name} returned {result}: {message.value!r}")

    call("cuInit", 0)
    device = c.c_int()
    call("cuDeviceGet", c.byref(device), 0)
    name = c.create_string_buffer(256)
    call("cuDeviceGetName", name, len(name), device)
    print(name.value.decode(), entries[0].decode())

    with ExitStack() as cleanup:
        context = c.c_void_p()
        call("cuDevicePrimaryCtxRetain", c.byref(context), device)
        cleanup.callback(call, "cuDevicePrimaryCtxRelease_v2", device)
        call("cuCtxSetCurrent", context)
        cleanup.callback(call, "cuCtxSetCurrent", None)
        module = c.c_void_p()
        call("cuModuleLoadDataEx", c.byref(module), ptx, 0, None, None)
        cleanup.callback(call, "cuModuleUnload", module)
        function = c.c_void_p()
        call("cuModuleGetFunction", c.byref(function), module, entries[0])

        # Use a partial block so the index guard must preserve the tail.
        data = (c.c_float * 64)(*range(64))
        size = c.c_size_t(c.sizeof(data))
        buffer = c.c_uint64()
        call("cuMemAlloc_v2", c.byref(buffer), size)
        cleanup.callback(call, "cuMemFree_v2", buffer)
        call("cuMemcpyHtoD_v2", buffer, data, size)
        count = c.c_int32(61)
        params = (c.c_void_p * 2)(c.addressof(buffer), c.addressof(count))
        call("cuLaunchKernel", function, 1, 1, 1, len(data), 1, 1, 0, None, params, None)
        call("cuCtxSynchronize")
        call("cuMemcpyDtoH_v2", data, buffer, size)
        for i, value in enumerate(data):
            expected = i + int(i < count.value)
            if value != expected:
                raise RuntimeError(f"Element {i}: expected {expected}, got {value}")
    print("Mojo PTX passed: 61 increments, 3 unchanged elements.")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
