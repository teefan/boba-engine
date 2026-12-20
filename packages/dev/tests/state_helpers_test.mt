import boba.dev.state as state

@[test]
function test_recovery_pending_false_for_temp() -> void:
    expect(not state.recovery_pending("/nonexistent/boba-root"))
