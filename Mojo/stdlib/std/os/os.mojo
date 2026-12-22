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
"""Provides functions to access operating-system dependent functionality, including
file system operations.

You can import a method from the `os` package. For example:

```mojo
from std.os import listdir
```
"""

from std._plugin import CurrentPlugin
from std.collections import Array, List
from std.collections.string.string_span import _unsafe_strlen
from std.format.tstring import TString
from std.io import IOError, RawFileDescriptor
from std.ffi import (
    ErrNo,
    _windows_utf8_to_wide,
    _windows_wide_to_utf8,
    c_char,
    c_int,
    external_call,
)
from std.reflection import SourceLocation, call_location
from std._gpu import thread_idx, block_idx
from std.memory import OpaquePointer
from std.sys import CompilationTarget, is_gpu, is_apple_gpu
from std.testing._ffi import CStruct

from .path import isdir, split, exists
from .pathlike import PathLike as stdPathLike


def _windows_last_io_error(
    operation: StaticString, code: UInt32 = 0
) -> IOError:
    var err = code if code != 0 else external_call["GetLastError", UInt32]()
    if err == 2 or err == 3:  # ERROR_FILE_NOT_FOUND / ERROR_PATH_NOT_FOUND
        return IOError(errno=ErrNo.ENOENT, operation=operation)
    if err == 5:  # ERROR_ACCESS_DENIED
        return IOError(errno=ErrNo.EACCES, operation=operation)
    if err == 80 or err == 183:  # ERROR_FILE_EXISTS / ERROR_ALREADY_EXISTS
        return IOError(errno=ErrNo.EEXIST, operation=operation)
    if err == 267:  # ERROR_DIRECTORY
        return IOError(errno=ErrNo.ENOTDIR, operation=operation)
    return IOError(errno=ErrNo(Int(err)), operation=operation)


def _windows_path(
    var path: String, operation: StaticString
) raises IOError -> List[UInt16]:
    if not path or "\0" in path:
        raise IOError(.invalid_input, "invalid path", operation=operation)
    try:
        return _windows_utf8_to_wide(Optional(path.as_c_string_span().ptr()))
    except:
        raise IOError(.invalid_input, "invalid UTF-8 path", operation=operation)

# TODO move this to a more accurate location once nt/posix like modules are in stdlib
comptime sep = "/"
"""The path separator for the current platform."""


# ===----------------------------------------------------------------------=== #
# SEEK Constants
# ===----------------------------------------------------------------------=== #


comptime SEEK_SET: UInt8 = 0
"""Seek from the beginning of the file."""
comptime SEEK_CUR: UInt8 = 1
"""Seek from the current position."""
comptime SEEK_END: UInt8 = 2
"""Seek from the end of the file."""


# ===----------------------------------------------------------------------=== #
# Utilities
# ===----------------------------------------------------------------------=== #


@__annotation(CStruct(rename="dirent"))
struct _DirentLinux(Copyable):
    comptime max_name_size = 256
    var d_ino: UInt64
    """File serial number."""
    var d_off: Int64
    """Seek offset value."""
    var d_reclen: UInt16
    """Length of the record."""
    var d_type: UInt8
    """Type of file."""
    var d_name: Array[c_char, Self.max_name_size]
    """Name of entry."""


@__annotation(CStruct(rename="dirent"))
struct _DirentMacOS(Copyable):
    comptime max_name_size = 1024
    var d_ino: UInt64
    """File serial number."""
    var d_seekoff: UInt64
    """Seek offset value."""
    var d_reclen: UInt16
    """Length of the record."""
    var d_namlen: UInt16
    """Length of the name."""
    var d_type: UInt8
    """Type of file."""
    var d_name: Array[c_char, Self.max_name_size]
    """Name of entry."""


# Intel Macs export two versions of `opendir` and `readdir`. The plain symbols
# read directory entries in an old layout with 32-bit inode numbers. The
# `$INODE64` symbols use the 64-bit-inode layout that `_DirentMacOS` (above)
# declares. Apple Silicon has only the 64-bit-inode layout, under the plain
# names.
comptime _target_is_macos_x86 = (
    CompilationTarget.is_macos() and CompilationTarget.is_x86()
)
comptime _opendir_symbol = (
    "opendir$INODE64" if _target_is_macos_x86 else "opendir"
)
comptime _readdir_symbol = (
    "readdir$INODE64" if _target_is_macos_x86 else "readdir"
)


struct _DirHandle:
    """Handle to an open directory descriptor opened via opendir."""

    var _handle: Optional[OpaquePointer[MutUntrackedOrigin]]
    var _win_handle: Int
    var _win_data: List[UInt16]
    var _win_has_first: Bool

    def __init__(out self, var path: String) raises IOError:
        """Constructs the _DirHandle using the path provided.

        Args:
          path: The path to open.
        """
        comptime if CompilationTarget.is_windows():
            var pattern = path
            if not pattern.endswith("/") and not pattern.endswith("\\"):
                pattern += "\\"
            pattern += "*"
            var wide = _windows_path(pattern^, "listdir")
            # WIN32_FIND_DATAW is 592 bytes (296 UInt16 elements).
            var data = List[UInt16](length=296, fill=0)
            var h = external_call["FindFirstFileW", Int](
                wide.unsafe_ptr(), data.unsafe_ptr()
            )
            if h == -1:
                raise _windows_last_io_error("FindFirstFileW")._with_subject(
                    .path(path)
                )
            self._handle = None
            self._win_handle = h
            self._win_data = data^
            self._win_has_first = True
        else:
            guard case .some(handle) = external_call[
                _opendir_symbol,
                Optional[Pointer[NoneType, UntrackedOrigin[mut=True]]],
            ](path.as_c_string_span()) else:
                raise IOError.last_os_error("opendir")._with_subject(
                    .path(path)
                )
            self._handle = handle
            self._win_handle = -1
            self._win_data = List[UInt16]()
            self._win_has_first = False

    def __deinit__(deinit self):
        """Closes the handle opened via opendir or FindFirstFileW."""
        comptime if CompilationTarget.is_windows():
            if self._win_handle != -1:
                _ = external_call["FindClose", Int32](self._win_handle)
        else:
            _ = external_call["closedir", Int32](self._handle.unsafe_value())

    def list(mut self) -> List[String]:
        """Reads all directory entries excluding `.` and `..`."""
        comptime if CompilationTarget.is_windows():
            return self._list_windows()
        elif CompilationTarget.is_linux():
            return self._list_linux()
        else:
            return self._list_macos()

    def _list_windows(mut self) -> List[String]:
        var res = List[String]()
        var has_entry = self._win_has_first
        self._win_has_first = False
        while has_entry:
            # cFileName[260] starts at byte offset 44 (UInt16 index 22).
            var name_ptr = self._win_data.unsafe_ptr().unsafe_offset(22)
            var length = 0
            while length < 260 and name_ptr.unsafe_offset(length)[] != 0:
                length += 1
            var name = _windows_wide_to_utf8(name_ptr, length)
            if name != "." and name != "..":
                res.append(name^)
            has_entry = (
                external_call["FindNextFileW", Int32](
                    self._win_handle, self._win_data.unsafe_ptr()
                )
                != 0
            )
        return res^

    def _list_linux(self) -> List[String]:
        """Reads all the data from the handle.

        Returns:
            A string containing the output of running the command.
        """
        var res = List[String]()

        while case .some(ep) = external_call[
            "readdir", Optional[Pointer[_DirentLinux, MutUntrackedOrigin]]
        ](self._handle):
            ref name = ep.unsafe_take_pointee().d_name
            var name_ptr = name.ptr().unsafe_bitcast[Byte]()
            var name_str = StringSpan(
                unsafe_from_utf8=Span(
                    unsafe_ptr=name_ptr,
                    length=Int(
                        _unsafe_strlen(name_ptr, _DirentLinux.max_name_size)
                    ),
                )
            )
            if name_str == "." or name_str == "..":
                continue
            res.append(String(name_str))

        return res^

    def _list_macos(self) -> List[String]:
        """Reads all the data from the handle.

        Returns:
            A string containing the output of running the command.
        """
        var res = List[String]()

        while case .some(ep) = external_call[
            _readdir_symbol, Optional[Pointer[_DirentMacOS, MutUntrackedOrigin]]
        ](self._handle):
            ref name = ep.unsafe_take_pointee().d_name
            var name_ptr = name.ptr().unsafe_bitcast[Byte]()
            var name_str = StringSpan(
                unsafe_from_utf8=Span(
                    unsafe_ptr=name_ptr,
                    length=Int(
                        _unsafe_strlen(name_ptr, _DirentMacOS.max_name_size)
                    ),
                )
            )
            if name_str == "." or name_str == "..":
                continue
            res.append(String(name_str))

        return res^


# ===----------------------------------------------------------------------=== #
# getuid
# ===----------------------------------------------------------------------=== #
def getuid() -> Int:
    """Retrieves the user ID of the calling process.

    Returns:
        The user ID of the calling process.

    Constraints:
        This function is constrained to run on Linux or macOS operating systems only.
    """
    return Int(external_call["getuid", UInt32]())


# ===----------------------------------------------------------------------=== #
# listdir
# ===----------------------------------------------------------------------=== #


def listdir[
    PathLike: stdPathLike
](path: PathLike) raises IOError -> List[String]:
    """Gets the list of entries contained in the path provided.

    Parameters:
      PathLike: The a type conforming to the os.PathLike trait.

    Args:
      path: The path to the directory.

    Returns:
      Returns the list of entries in the path provided.

    Raises:
        If the operation fails.
    """
    var dir = _DirHandle(path.__fspath__())
    return dir.list()


# ===----------------------------------------------------------------------=== #
# abort
# ===----------------------------------------------------------------------=== #


@inline(.always)
def _abort_base() -> Never:
    __mlir_op.`llvm.intr.trap`()

    # We need to satisfy the noreturn checker.
    while True:
        pass


@inline(.always)
def abort() -> Never:
    """Terminates execution, using a target dependent trap instruction if
    available.
    """

    # Plugin hook may longjmp
    # if so, the trap below is dead.
    CurrentPlugin.abort_fn()

    # If no hook, if hook fails, or if hook longjmps,
    # fall through to base impl.
    _abort_base()


@inline(.never)
def _abort_report[
    *, prefix: StaticString
](loc: SourceLocation, message: Some[Writable]):
    """Prints an abort message.

    Kept out of line so the wide `print` call below is emitted once per message
    type rather than inlined into every `abort` call site.
    """

    comptime if is_apple_gpu():
        # FIXME: Remove after MOCO-3697 is fixed.
        pass
    elif is_gpu() and not CurrentPlugin.print_emit_fn:
        # A GPU target without a print hook, such as one named only by its
        # triple, has no way to report the message; `abort` still traps.
        pass
    elif is_gpu():
        # On GPU, gate the print to a single thread to avoid flooding the
        # printf buffer with identical messages from thousands of threads.
        if (
            thread_idx.x == 0
            and thread_idx.y == 0
            and thread_idx.z == 0
            and block_idx.x == 0
            and block_idx.y == 0
            and block_idx.z == 0
        ):
            print(
                prefix,
                " ",
                loc,
                ": block: [",
                block_idx.x,
                ",",
                block_idx.y,
                ",",
                block_idx.z,
                "] thread: [",
                thread_idx.x,
                ",",
                thread_idx.y,
                ",",
                thread_idx.z,
                "]: ",
                message,
                sep="",
                flush=True,
            )
    else:
        print(
            prefix,
            StaticString(" "),
            loc,
            StaticString(": "),
            message,
            sep="",
            flush=True,
        )


@inline(.always)
def _abort_impl[
    *, prefix: StaticString
](
    message: Some[Writable],
    *,
    location: Optional[SourceLocation] = {},
) -> Never:
    var loc = location.or_else(call_location[inline_count=2]())

    # Apple GPU has no print path at all (see `_abort_report`), so its body
    # folds to nothing.
    comptime if not is_apple_gpu():
        _abort_report[prefix=prefix](loc, message)
    abort()


@inline(.always)
def abort[
    *, prefix: StaticString = "ABORT:"
](message: String, *, location: Optional[SourceLocation] = {}) -> Never:
    """Calls a target dependent trap instruction if available.

    Parameters:
        prefix: A static string prefix to include before the message.

    Args:
        message: The message to include when aborting.
        location: The optional source location to include.
    """
    _abort_impl[prefix=prefix](message, location=location)


@inline(.always)
def abort[
    *, prefix: StaticString = "ABORT:"
](message: TString, *, location: Optional[SourceLocation] = {}) -> Never:
    """Calls a target dependent trap instruction if available.

    Parameters:
        prefix: A static string prefix to include before the message.

    Args:
        message: The t-string message to include when aborting.
        location: The optional source location to include.
    """
    _abort_impl[prefix=prefix](message, location=location)


# ===----------------------------------------------------------------------=== #
# remove/unlink
# ===----------------------------------------------------------------------=== #
def remove[PathLike: stdPathLike](path: PathLike) raises IOError:
    """Removes the specified file.

    If the path is a directory or it can not be deleted, an error is raised.
    Absolute and relative paths are allowed, relative paths are resolved from cwd.

    Parameters:
      PathLike: The a type conforming to the os.PathLike trait.

    Args:
      path: The path to the file.


    Raises:
        If the operation fails.
    """
    var fspath = path.__fspath__()
    var error: Int32
    comptime if CompilationTarget.is_windows():
        var wide = _windows_path(fspath, "unlink")
        error = external_call["_wunlink", Int32](wide.unsafe_ptr())
        if error != 0:
            # Windows requires RemoveDirectoryW to unlink a directory symlink.
            var attrs = external_call["GetFileAttributesW", UInt32](
                wide.unsafe_ptr()
            )
            if (
                attrs != UInt32.max
                and (attrs & UInt32(0x410)) == UInt32(0x410)
            ):
                if external_call["RemoveDirectoryW", Int32](
                    wide.unsafe_ptr()
                ) != 0:
                    return
                raise _windows_last_io_error("unlink")._with_subject(
                    .path(fspath)
                )
    else:
        error = external_call["unlink", Int32](fspath.as_c_string_span())

    if error != 0:
        raise IOError.last_os_error("unlink")._with_subject(.path(fspath))


def unlink[PathLike: stdPathLike](path: PathLike) raises IOError:
    """Removes the specified file.

    If the path is a directory or it can not be deleted, an error is raised.
    Absolute and relative paths are allowed, relative paths are resolved from cwd.

    Parameters:
      PathLike: The a type conforming to the os.PathLike trait.

    Args:
      path: The path to the file.


    Raises:
        If the operation fails.
    """
    remove(path.__fspath__())


# ===----------------------------------------------------------------------=== #
# symlink
# ===----------------------------------------------------------------------=== #


def symlink[
    TargetType: stdPathLike, LinkType: stdPathLike
](target: TargetType, linkpath: LinkType) raises IOError:
    """Creates a symlink.

    If linkpath already exists it will not be overwritten.
    See `symlink(2)`

    Parameters:
        TargetType: The path type of the link target.
        LinkType: The path type of the link.

    Args:
        target: The target of the symbolic link.
        linkpath: The path of the symbolic link to create.

    Raises:
        If the operation fails.
    """
    var target_fspath = target.__fspath__()
    var linkpath_fspath = linkpath.__fspath__()

    comptime if CompilationTarget.is_windows():
        var target_wide = _windows_path(target_fspath, "symlink")
        var link_wide = _windows_path(linkpath_fspath, "symlink")
        var flags = UInt32(0x2)  # SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE
        var attrs = external_call["GetFileAttributesW", UInt32](
            target_wide.unsafe_ptr()
        )
        if attrs == UInt32.max:
            # Resolve relative targets against the link's parent directory.
            var parent, _ = split(linkpath_fspath)
            if parent:
                var rel_target = parent + "\\" + target_fspath
                if isdir(rel_target):
                    flags |= UInt32(0x1)
        elif (attrs & UInt32(0x10)) != 0:
            flags |= UInt32(0x1)  # SYMBOLIC_LINK_FLAG_DIRECTORY
        var ok = external_call["CreateSymbolicLinkW", UInt8](
            link_wide.unsafe_ptr(), target_wide.unsafe_ptr(), flags
        )
        if ok == 0:
            raise _windows_last_io_error("symlink")._with_subject(
                .path(linkpath_fspath)
            )
    else:
        var error = external_call["symlink", c_int](
            target_fspath.as_c_string_span(),
            linkpath_fspath.as_c_string_span(),
        )

        if error != 0:
            # TODO(MSTDL-3436): Include `target` once `IOError` can carry two
            # paths.
            raise IOError.last_os_error("symlink")._with_subject(
                .path(linkpath_fspath)
            )


# ===----------------------------------------------------------------------=== #
# link
# ===----------------------------------------------------------------------=== #


def link[
    OldType: stdPathLike, NewType: stdPathLike
](oldpath: OldType, newpath: NewType) raises IOError:
    """Creates a new hard-link to an existing file.

    Parameters:
        OldType: The path type of the existing file.
        NewType: The path type of the file to create.

    Args:
        oldpath: The existing file.
        newpath: The new file.

    Raises:
        If the operation fails.
    """
    var oldpath_fspath = oldpath.__fspath__()
    var newpath_fspath = newpath.__fspath__()

    comptime if CompilationTarget.is_windows():
        var old_wide = _windows_path(oldpath_fspath, "link")
        var new_wide = _windows_path(newpath_fspath, "link")
        var ok = external_call["CreateHardLinkW", Int32](
            new_wide.unsafe_ptr(), old_wide.unsafe_ptr(), UInt(0)
        )
        if ok == 0:
            raise _windows_last_io_error("link")._with_subject(
                .path(newpath_fspath)
            )
    else:
        var error = external_call["link", Int32](
            oldpath_fspath.as_c_string_span(),
            newpath_fspath.as_c_string_span(),
        )

        if error != 0:
            # TODO(MSTDL-3436): Include `oldpath` once `IOError` can carry two
            # paths.
            raise IOError.last_os_error("link")._with_subject(
                .path(newpath_fspath)
            )


# ===----------------------------------------------------------------------=== #
# mkdir/rmdir
# ===----------------------------------------------------------------------=== #


def mkdir[
    PathLike: stdPathLike
](path: PathLike, mode: Int = 0o777) raises IOError:
    """Creates a directory at the specified path.

    If the directory can not be created an error is raised.
    Absolute and relative paths are allowed, relative paths are resolved from cwd.

    Parameters:
      PathLike: The a type conforming to the os.PathLike trait.

    Args:
      path: The path to the directory.
      mode: The mode to create the directory with.

    Raises:
        If the operation fails.
    """

    var fspath = path.__fspath__()
    var error: Int32
    comptime if CompilationTarget.is_windows():
        var wide = _windows_path(fspath, "mkdir")
        error = external_call["_wmkdir", Int32](wide.unsafe_ptr())
    else:
        error = external_call["mkdir", Int32](fspath.as_c_string_span(), mode)
    if error != 0:
        raise IOError.last_os_error("mkdir")._with_subject(.path(fspath))


def makedirs[
    PathLike: stdPathLike
](path: PathLike, mode: Int = 0o777, exist_ok: Bool = False) raises IOError:
    """Creates a specified leaf directory along with any necessary intermediate
    directories that don't already exist.

    Parameters:
      PathLike: The a type conforming to the os.PathLike trait.

    Args:
      path: The path to the directory.
      mode: The mode to create the directory with.
      exist_ok: Ignore error if `True` and path exists (default `False`).

    Raises:
        If the operation fails.
    """
    var head, tail = split(path)
    if not tail:
        head, tail = split(head)
    comptime if CompilationTarget.is_windows():
        # A drive or UNC share is a root, not a directory we can create.
        if head and not tail:
            if not isdir(head):
                raise IOError(.not_found, "root not found", operation="mkdir")
            if not exist_ok:
                raise IOError(
                    .already_exists, "root already exists", operation="mkdir"
                )
            return
    if head and tail and not exists(head):
        try:
            makedirs(head, exist_ok=exist_ok)
        except:
            # Defeats race condition when another thread created the path
            pass
        # xxx/newdir/. exists if xxx/newdir exists
        if tail == ".":
            return
    try:
        mkdir(path, mode)
    except e:
        if not exist_ok or not isdir(path):
            raise e


def rmdir[PathLike: stdPathLike](path: PathLike) raises IOError:
    """Removes the specified directory.

    If the path is not a directory or it can not be deleted, an error is raised.
    Absolute and relative paths are allowed, relative paths are resolved from cwd.

    Parameters:
      PathLike: The a type conforming to the os.PathLike trait.

    Args:
      path: The path to the directory.

    Raises:
        If the operation fails.
    """
    var fspath = path.__fspath__()
    var error: Int32
    comptime if CompilationTarget.is_windows():
        var wide = _windows_path(fspath, "rmdir")
        error = external_call["_wrmdir", Int32](wide.unsafe_ptr())
    else:
        error = external_call["rmdir", Int32](fspath.as_c_string_span())
    if error != 0:
        raise IOError.last_os_error("rmdir")._with_subject(.path(fspath))


def removedirs[PathLike: stdPathLike](path: PathLike) raises IOError:
    """Removes a leaf directory and all empty intermediate ones.

    Directories corresponding to rightmost path segments will be pruned away
    until either the whole path is consumed or an error occurs. Errors during
    this latter phase are ignored, which occur when a directory was not empty.

    Parameters:
      PathLike: A type conforming to the os.PathLike trait.

    Args:
      path: The path to the directory.

    Raises:
        If the operation fails.
    """
    rmdir(path)
    var head, tail = split(path)
    if not tail:
        head, tail = split(head)
    while head and tail:
        try:
            rmdir(head)
        except:
            break
        head, tail = split(head)


# ===----------------------------------------------------------------------=== #
# isatty
# ===----------------------------------------------------------------------=== #


def isatty(fd: Int) -> Bool:
    """Checks whether a file descriptor refers to a terminal.

    Returns `True` if the file descriptor `fd` is open and connected to a
    tty(-like) device, otherwise `False`. On GPUs, the function always returns
    `False`.

    Args:
        fd: A file descriptor.

    Returns:
        `True` if `fd` is connected to a terminal, `False` otherwise.

    Examples:
        ```mojo
        from std.os import isatty

        # Check if stdout (fd=1) is a terminal
        if isatty(1):
            print("Running in a terminal")
        else:
            print("Output is redirected")
        ```
    """

    if fd < 0:
        return False
    return RawFileDescriptor(c_int(fd)).isatty()


# ===----------------------------------------------------------------------=== #
# chdir
# ===----------------------------------------------------------------------=== #


def chdir[PathLike: stdPathLike](path: PathLike) raises IOError:
    """Changes the current working directory.

    Parameters:
        PathLike: A type conforming to the os.PathLike trait.

    Args:
        path: The path to the new working directory.

    Raises:
        If the operation fails.
    """
    var fspath = path.__fspath__()
    var error: Int32
    comptime if CompilationTarget.is_windows():
        var wide = _windows_path(fspath, "chdir")
        error = external_call["_wchdir", Int32](wide.unsafe_ptr())
    else:
        error = external_call["chdir", Int32](fspath.as_c_string_span())
    if error != 0:
        raise IOError.last_os_error("chdir")._with_subject(.path(fspath))
