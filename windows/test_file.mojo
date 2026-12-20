"""Exercise the native Windows file APIs from the repository root."""

from std.io import IOErrorKind
from std.os import SEEK_END
from std.testing import assert_equal, assert_true


def main() raises:
    var path = "windows/out/io test/данные\\пример.txt"
    var payload = String("Привет\n\r\n\x1a끝")
    var writer = open(path, "w")
    writer.write(payload)
    writer^.close()

    var appender = open(path, "a")
    appender.write("end")
    appender^.close()

    var file = open(path, "rw")
    assert_equal(file.read(), payload + "end")
    var offset = file.seek(-3, SEEK_END)
    assert_equal(offset, UInt64(payload.byte_length()))
    file.write("END")
    _ = file.seek(0)
    assert_equal(file.read(2), String("П"))
    assert_equal(file.read(), String("ривет\n\r\n\x1a끝END"))
    # Moving the cursor alone should not extend the file.
    assert_equal(file.seek(4_294_967_297), UInt64(4_294_967_297))
    assert_equal(file.seek(0, SEEK_END), offset + 3)
    file^.close()

    var truncated = open(path, "w")
    truncated.write("ok\n")
    truncated^.close()
    var reader = open(path, "r")
    assert_equal(reader.read(), String("ok\n"))
    assert_equal(reader.read(), String())
    reader^.close()

    var missing = False
    try:
        _ = open("windows/out/io test/missing.txt", "r")
    except e:
        assert_equal(e.kind(), IOErrorKind.not_found)
        missing = True
    assert_true(missing)
    var invalid = False
    try:
        _ = open(String(path) + "\0ignored", "r")
    except e:
        assert_equal(e.kind(), IOErrorKind.invalid_input)
        invalid = True
    assert_true(invalid)
    print("Passed Windows file I/O tests.")
