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
"""Provides functions for working with environment variables.

You can import these APIs from the `os` package. For example:

```mojo
from std.os import setenv
```
"""

from std.ffi import (
    _windows_get_last_error,
    _windows_utf8_to_wide,
    _windows_wide_to_utf8,
    c_int,
    external_call,
)
from std.sys import CompilationTarget


def _windows_getenv(name: List[UInt16]) -> Optional[String]:
    # CompilerRT writes to the process environment directly. Reading the
    # CRT's cached copy would miss values such as MOJO_PYTHON_LIBRARY.
    var buffer = List[UInt16](length=256, fill=0)
    while True:
        external_call["SetLastError", NoneType](UInt32(0))
        var n = external_call["GetEnvironmentVariableW", UInt32](
            name.unsafe_ptr(), buffer.unsafe_ptr(), UInt32(len(buffer))
        )
        if n == 0:
            if _windows_get_last_error() == 0:
                return String()
            return None
        if Int(n) < len(buffer):
            return _windows_wide_to_utf8(buffer.unsafe_ptr(), Int(n))
        # The required size includes the terminator. Retry if another
        # thread changes the value between calls.
        buffer = List[UInt16](length=Int(n), fill=0)


def _windows_setenv(
    var name: String, var value: String, overwrite: Bool, remove: Bool
) -> Bool:
    if not name or "=" in name or "\0" in name or "\0" in value:
        return False
    try:
        var key = _windows_utf8_to_wide(Optional(name.as_c_string_span().ptr()))
        if not overwrite and _windows_getenv(key):
            return True
        var text = _windows_utf8_to_wide(Optional(value.as_c_string_span().ptr()))
        # Update both the UCRT (used by embedded CPython) and Win32.
        if external_call["_wputenv_s", c_int](
            key.unsafe_ptr(), text.unsafe_ptr()
        ) != 0:
            return False
        # An empty value exists only in Win32. The CRT may therefore
        # consider deletion complete without updating the process block.
        if remove:
            var deleted = external_call["SetEnvironmentVariableW", c_int](
                key.unsafe_ptr(), Optional[Pointer[UInt16, MutUntrackedOrigin]]()
            )
            # POSIX unsetenv also succeeds when the variable was absent.
            comptime ERROR_ENVVAR_NOT_FOUND = 203
            return deleted != 0 or (
                _windows_get_last_error() == ERROR_ENVVAR_NOT_FOUND
            )
        if not value:
            return external_call["SetEnvironmentVariableW", c_int](
                key.unsafe_ptr(), Optional(text.unsafe_ptr())
            ) != 0
        return True
    except:
        return False


def setenv(var name: String, var value: String, overwrite: Bool = True) -> Bool:
    """Changes or adds an environment variable.

    Args:
      name: The name of the environment variable.
      value: The value of the environment variable.
      overwrite: If an environment variable with the given name already exists,
        its value is not changed unless `overwrite` is True.

    Returns:
      False if the name is empty or contains an `=` character. In any other
      case, True is returned.
    """
    comptime if CompilationTarget.is_windows():
        return _windows_setenv(name, value, overwrite, False)
    var status = external_call["setenv", Int32](
        name.as_c_string_span(),
        value.as_c_string_span(),
        Int32(1 if overwrite else 0),
    )
    return status == 0


def unsetenv(var name: String) -> Bool:
    """Unsets an environment variable.

    Args:
        name: The name of the environment variable.

    Returns:
        True if unsetting the variable succeeded. Otherwise, False is returned.
    """
    comptime if CompilationTarget.is_windows():
        return _windows_setenv(name, "", True, True)
    return external_call["unsetenv", c_int](name.as_c_string_span()) == 0


def getenv(var name: String, default: String = "") -> String:
    """Returns the value of the given environment variable.

    Args:
      name: The name of the environment variable.
      default: The default value to return if the environment variable
        doesn't exist.

    Returns:
      The value of the environment variable.
    """
    comptime if CompilationTarget.is_windows():
        if not name or "=" in name or "\0" in name:
            return default
        try:
            var key = _windows_utf8_to_wide(
                Optional(name.as_c_string_span().ptr())
            )
            return _windows_getenv(key).or_else(default)
        except:
            return default
    guard case .some(ptr) = external_call[
        "getenv", Optional[Pointer[UInt8, ImmUntrackedOrigin]]
    ](name.as_c_string_span()) else:
        return default
    return String(unsafe_from_utf8_ptr=ptr)
