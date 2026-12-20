## Small owned error record shared by runtime and development layers.

import std.string as string

public struct RuntimeError:
    code: string.String
    message: string.String


public function make_runtime_error(code: str, message: str) -> RuntimeError:
    return RuntimeError(
        code = string.String.from_str(code),
        message = string.String.from_str(message),
    )


extending RuntimeError:
    public editable function release() -> void:
        this.code.release()
        this.message.release()
