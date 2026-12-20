"""Check the temporary directory links created by TestLinks."""

from std.os.path import exists, isdir, isfile, islink, lexists
from std.testing import assert_false, assert_true


def main() raises:
    assert_true(isdir("target"))
    assert_false(islink("target"))
    assert_true(lexists("junction"))
    assert_true(isdir("junction"))
    assert_true(isfile("junction/data.txt"))
    assert_false(islink("junction"))
    assert_true(lexists("symlink"))
    assert_true(islink("symlink"))
    assert_true(isdir("symlink"))
    assert_true(exists("symlink/data.txt"))
    print("Passed directory symlink test.")
    print("Passed directory junction test.")
