"""Check HIP driver memory transfers independently of Mojo target support."""

import ctypes as c
import re


def check(status: int) -> None:
    if status:
        raise RuntimeError(f"HIP status {status}")


def main() -> None:
    hip = c.WinDLL("amdhip64_6.dll", winmode=0x800)
    count = c.c_int()
    check(hip.hipGetDeviceCount(c.byref(count)))
    if count.value < 1:
        raise RuntimeError("No HIP device")
    for device in range(count.value):
        check(hip.hipSetDevice(device))
        props = c.create_string_buffer(8192)
        check(hip.hipGetDevicePropertiesR0600(props, device))
        print(device, props.value, re.findall(rb"gfx[0-9a-z]+", props.raw))
        data = bytes(range(256)) * 16
        result = c.create_string_buffer(len(data))
        size = c.c_size_t(len(data))
        ptr = c.c_void_p()
        check(hip.hipMalloc(c.byref(ptr), size))
        try:
            check(hip.hipMemcpy(ptr, data, size, 1))
            check(hip.hipMemcpy(result, ptr, size, 2))
            if result.raw != data:
                raise RuntimeError("HIP copy mismatch")
        finally:
            check(hip.hipFree(ptr))
        print("HIP memory round trip passed")


if __name__ == "__main__":
    main()
