import boba.dev.io_util as io_util

@[test]
function test_sha256_text() -> void:
    var digest = io_util.sha256_text("abc")
    defer: digest.release()
    expect_eq(digest.as_str(), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
