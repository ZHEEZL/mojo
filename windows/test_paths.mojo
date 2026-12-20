"""Exercise Windows path operations from the repository root after Stage."""

from std.io import IOError
from std.os import makedirs, mkdir, remove, rmdir
from std.os.path import basename, dirname, exists, isdir, isfile, split
from std.testing import assert_equal, assert_false, assert_raises, assert_true
from std.time import perf_counter_ns


def _check_split(path: String, parent: String, name: String) raises:
    var head, tail = split(path)
    assert_equal(head, parent)
    assert_equal(tail, name)
    assert_equal(dirname(path), parent)
    assert_equal(basename(path), name)


def _round_trip(root: String) raises:
    var parent = root + "\\папка с пробелами"
    var leaf = parent + "\\数据"
    var path = leaf + "/пример.txt"
    assert_false(exists(root))
    mkdir(root)
    try:
        assert_true(isdir(root))
        assert_false(isfile(root))
        makedirs(leaf)
        assert_true(isdir(parent))
        assert_true(exists(leaf))
        assert_true(isdir(leaf))
        makedirs(leaf, exist_ok=True)
        with assert_raises(
            check=lambda (e: IOError) -> Bool: e.kind() == .already_exists
        ):
            makedirs(leaf)

        assert_false(exists(path))
        var writer = open(path, "w")
        writer.write("Привет, Windows!")
        writer^.close()
        assert_true(exists(path))
        assert_true(isfile(path))
        assert_false(isdir(path))
        var reader = open(path, "r")
        assert_equal(reader.read(), String("Привет, Windows!"))
        reader^.close()

        remove(path)
        assert_false(exists(path))
        assert_false(isfile(path))
        with assert_raises(
            check=lambda (e: IOError) -> Bool: e.kind() == .not_found
        ):
            remove(path)
        rmdir(leaf)
        assert_false(isdir(leaf))
        rmdir(parent)
        # Opening a file for writing should recreate both missing directories.
        var created = open(path, "w")
        created^.close()
        assert_true(isfile(path))
        remove(path)
        rmdir(leaf)
        rmdir(parent)
        rmdir(root)
    finally:
        # On failure only clean up names beneath the directory we created.
        try:
            if exists(path):
                remove(path)
        except:
            pass
        for directory in [leaf, parent, root]:
            try:
                if isdir(directory):
                    rmdir(directory)
            except:
                pass
    assert_false(exists(root))


def main() raises:
    # Pure path operations must not access the network.
    _check_split("", "", "")
    _check_split("\\", "\\", "")
    _check_split("C:", "C:", "")
    _check_split("C:\\", "C:\\", "")
    _check_split("C:\\dir\\", "C:\\dir", "")
    _check_split("C:foo\\bar", "C:foo", "bar")
    _check_split("C:local.txt", "C:", "local.txt")
    _check_split("C:/tmp\\file", "C:/tmp", "file")
    _check_split("данные\\文件", "данные", "文件")
    _check_split("\\\\server\\share", "\\\\server\\share", "")
    _check_split("\\\\server\\share\\", "\\\\server\\share\\", "")
    _check_split("//server/share/a", "//server/share/", "a")
    _check_split("///foo", "///", "foo")
    _check_split("////foo", "////", "foo")
    _check_split("//server", "//", "server")
    _check_split("\\\\?\\UNC\\host\\vol", "\\\\?\\UNC\\host\\vol", "")
    _check_split("\\\\server\\share\\a", "\\\\server\\share\\", "a")
    _check_split("\\\\?\\C:\\a", "\\\\?\\C:\\", "a")
    _check_split("\\\\?\\UNC\\host\\vol\\f", "\\\\?\\UNC\\host\\vol\\", "f")
    var nonce = perf_counter_ns()
    var root = String(t"windows/out/paths Δ {nonce}")
    _round_trip(root)
    _round_trip(root)
    print("Passed Windows path tests.")
