## Differential JSON probe: parses one file with the linked runtime JSON
## implementation and prints deterministic parse/render results.  Built once
## with the released compatibility backend and once with the shared backend.

import std.fmt as fmt
import std.fs as fs
import std.stdio as io
import std.string as string

import boba.runtime.json as json


function print_number_line(label: str, value: ptr_uint) -> void:
    var line = string.String.with_capacity(32)
    defer: line.release()
    line.append(label)
    fmt.append_ptr_uint(ref_of(line), value)
    io.print_line(line.as_str())


function print_error(code: str, line: ptr_uint, column: ptr_uint) -> void:
    io.print_line("err")
    io.print_line(code)
    print_number_line("line=", line)
    print_number_line("column=", column)


public function main(args: span[str]) -> int:
    if args.len < 2:
        io.print_line("usage: boba_json_shared_probe FILE")
        return 2
    let path = unsafe: read(args.data + 1)
    var content = fs.read_text(path) else as failure:
        failure.release()
        io.print_line("read-error")
        return 2
    defer: content.release()
    match json.parse_json(content.as_str()):
        Result.failure as failure:
            print_error(
                failure.error.code.as_str(),
                failure.error.line,
                failure.error.column,
            )
            failure.error.release()
            return 0
        Result.success as payload:
            var value = payload.value
            defer: value.release()
            match json.render_json_checked(value):
                Result.failure as failure:
                    print_error(
                        failure.error.code.as_str(),
                        failure.error.line,
                        failure.error.column,
                    )
                    failure.error.release()
                    return 0
                Result.success as compact:
                    var compact_text = compact.value
                    defer: compact_text.release()
                    match json.render_json_pretty_checked(value):
                        Result.failure as failure:
                            print_error(
                                failure.error.code.as_str(),
                                failure.error.line,
                                failure.error.column,
                            )
                            failure.error.release()
                            return 0
                        Result.success as pretty:
                            var pretty_text = pretty.value
                            defer: pretty_text.release()
                            io.print_line("ok")
                            io.print(compact_text.as_str())
                            io.print("\n")
                            io.print(pretty_text.as_str())
                            io.print("\n")
                            return 0
    return 1
