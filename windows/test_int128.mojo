"""Verify signed division across the Windows x64 runtime ABI."""

from std.testing import assert_equal


@inline(.never)
def check(a: Int128, b: Int128, q: Int128, r: Int128) raises:
    assert_equal(a // b, q)
    assert_equal(a % b, r)


def main() raises:
    var high = Int128(1) << 80
    var low = Int128(1) << 32
    check(7, 2, 3, 1)
    check(-7, 2, -4, 1)
    check(7, -2, -4, -1)
    check(-7, -2, 3, -1)
    check(high * low + 5, high, low, 5)
    check(-high * low - 5, high, -low - 1, high - 5)
    check(high * low + 5, -high, -low - 1, 5 - high)
    check(-high * low, low, -high, 0)
    check(Int128(UInt128(1) << 127), high, -(Int128(1) << 47), 0)
    print("Passed Int128 division and remainder.")
