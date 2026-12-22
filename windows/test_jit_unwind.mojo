"""Verify nested calls, error propagation, catching, and cleanup in JIT and native EXE."""

from std.testing import assert_equal, assert_true


@no_inline
def leaf(x: Int, should_raise: Bool) raises -> Int:
    if should_raise:
        raise Error(t"boom:{x}")
    return x * 3 + 1


@no_inline
def level3(x: Int, should_raise: Bool, mut trace: List[Int]) raises -> Int:
    trace.append(3)
    try:
        return leaf(x, should_raise)
    finally:
        trace.append(-3)


@no_inline
def level2(x: Int, should_raise: Bool, mut trace: List[Int]) raises -> Int:
    trace.append(2)
    try:
        return level3(x + 1, should_raise, trace)
    finally:
        trace.append(-2)


@no_inline
def level1(x: Int, should_raise: Bool, mut trace: List[Int]) raises -> Int:
    trace.append(1)
    try:
        return level2(x + 2, should_raise, trace)
    finally:
        trace.append(-1)


def main() raises:
    var trace = List[Int]()
    var ok_val = level1(4, False, trace)
    assert_equal(ok_val, (4 + 2 + 1) * 3 + 1)
    assert_equal(len(trace), 6)
    assert_equal(trace[0], 1)
    assert_equal(trace[1], 2)
    assert_equal(trace[2], 3)
    assert_equal(trace[3], -3)
    assert_equal(trace[4], -2)
    assert_equal(trace[5], -1)

    trace.clear()
    var caught = False
    var msg = String("")
    try:
        _ = level1(10, True, trace)
    except e:
        caught = True
        msg = String(e)
    assert_true(caught)
    assert_equal(msg, "boom:13")
    assert_equal(len(trace), 6)
    assert_equal(trace[0], 1)
    assert_equal(trace[1], 2)
    assert_equal(trace[2], 3)
    assert_equal(trace[3], -3)
    assert_equal(trace[4], -2)
    assert_equal(trace[5], -1)

    # Repeat across many frames/iterations to catch dangling unwind tables.
    var total = 0
    for i in range(64):
        trace.clear()
        try:
            total += level1(i, (i & 1) == 1, trace)
        except:
            total += 1
        assert_equal(len(trace), 6)
    assert_true(total > 0)
    print("JIT/native nested unwind and exception test passed.")
