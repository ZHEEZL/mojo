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

from std.math import frexp, ldexp
from std.ffi import external_call
from std.sys.info import CompilationTarget

from std.testing import TestSuite
from std.testing import assert_almost_equal, assert_equal


def test_ldexp() raises:
    assert_equal(ldexp(Float32(1.5), 4), 24)
    assert_equal(ldexp(Float64(1.5), Int32(4)), 24)


def test_ldexp_vector() raises:
    assert_equal(
        ldexp(SIMD[.float32, 4](1.5), SIMD[.int32, 4](4)),
        SIMD[.float32, 4](24),
    )
    assert_equal(
        ldexp(SIMD[.float64, 4](1.5), SIMD[.int32, 4](4)),
        SIMD[.float64, 4](24),
    )
    assert_equal(
        ldexp(SIMD[.float32, 32](1.5), SIMD[.int32, 32](4)),
        SIMD[.float32, 32](24),
    )
    assert_equal(
        ldexp(SIMD[.float64, 32](1.5), SIMD[.int32, 32](4)),
        SIMD[.float64, 32](24),
    )


def ldexp_libm[
    dtype: DType, simd_width: SIMDLength
](arg: SIMD[dtype, simd_width], e: SIMD[.int32, simd_width]) -> SIMD[
    dtype, simd_width
]:
    var res = SIMD[dtype, simd_width]()

    for i in range(simd_width):
        comptime if CompilationTarget.is_windows():
            # UCRT exports ldexp. MSVC supplies ldexpf as an inline wrapper.
            res[i] = external_call["ldexp", Float64](
                Float64(arg[i]), e[i]
            ).cast[dtype]()
        else:
            res[i] = external_call["ldexpf", Scalar[dtype]](arg[i], e[i])
    return res


def test_ldexp_extensive_float32() raises:
    var i = -1e3
    while i < 1e3:
        var out = frexp(i.cast[.float32]())
        var frac = out[0]
        var exp = out[1].cast[.int32]()
        assert_almost_equal(
            ldexp(frac, exp),
            ldexp_libm(frac, exp),
            msg=String(
                "unmatched results for frac=",
                frac,
                " and exp=",
                exp,
                " at index ",
                i,
            ),
        )
        i += 1007


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
