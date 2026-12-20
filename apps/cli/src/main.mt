## boba — one-shot request protocol CLI and convenience commands.

import std.stdio as io
import std.string as string
import std.vec as vec

import boba.dev.generator as generator
import boba.dev.io_util as io_util
import boba.dev.operations as operations
import boba.dev.project as project_mod
import boba.dev.protocol as protocol
import boba.runtime.errors as errors
import boba.runtime.json as json


const FLAG_READ_ONLY: str = "--read-only"
const FLAG_PROJECT: str = "--project"
const SHORT_PROJECT: str = "-p"


function usage() -> void:
    io.print_line("Usage: boba <command> [options]")
    io.print_line("  boba request [--project DIR] [--read-only]   Read one boba.v1 JSON request from stdin")
    io.print_line("  boba generate [--project DIR]                Generate the typed adapter and manifest")
    io.print_line("  boba summary [--project DIR]                 Print the project summary result")
    io.print_line("  boba describe <type> [--project DIR]         Describe a component type")
    io.print_line("  boba inspect <scene> [--project DIR]         Inspect a scene document")
    io.print_line("  boba scenario <scenario> [--project DIR] [--transaction ID]  Run a scenario")
    io.print_line("  boba play [--project DIR] [--scene SCENE]    Play an encounter in the terminal")
    io.print_line("  boba version                                 Print boba CLI version")
    io.print_line("Protocol operations (from the shared registry):")
    var index: ptr_uint = 0
    while index < protocol.OPERATION_COUNT:
        let op = protocol.OPERATIONS[index]
        var line = string.String.create()
        line.append("  ")
        line.append(op.id)
        line.append(" [")
        line.append(op.capability)
        line.append("] ")
        line.append(op.summary)
        io.print_line(line.as_str())
        line.release()
        index += 1


function parse_project_dir(args: span[str], start: ptr_uint) -> string.String:
    var dir = string.String.create()
    dir.append(".")
    var index = start
    while index < args.len:
        let arg = unsafe: read(args.data + index)
        if arg.equal(FLAG_PROJECT) or arg.equal(SHORT_PROJECT):
            index += 1
            if index < args.len:
                dir.clear()
                dir.append(unsafe: read(args.data + index))
        index += 1
    return dir


function print_outcome(outcome: protocol.ResponseOutcome) -> int:
    var rendered = json.render_json_pretty(outcome.response)
    defer: rendered.release()
    io.print_line(rendered.as_str())
    return outcome.exit_code


function print_diagnostics_only(outcome: protocol.ResponseOutcome) -> int:
    let ok = outcome.response.get_bool("ok") else:
        return 2
    if ok:
        let result_field = outcome.response.get("result")
        if result_field != null:
            let result_ptr = result_field
            var rendered = json.render_json_pretty(unsafe: read(result_ptr))
            defer: rendered.release()
            io.print_line(rendered.as_str())
        return 0
    var rendered = json.render_json_pretty(outcome.response)
    defer: rendered.release()
    io.print_err_line(rendered.as_str())
    return outcome.exit_code


function make_request_object(op: str, request_id: str) -> json.JsonValue:
    var request = json.make_object()
    request.set_string("protocol", "boba.v1")
    request.set_string("id", request_id)
    request.set_string("op", op)
    request.set("args", json.make_object())
    return request


function dispatch_object(project_dir: str, request: json.JsonValue, read_only: bool) -> protocol.ResponseOutcome:
    var rendered = json.render_json(request)
    defer: rendered.release()
    return operations.dispatch_request(project_dir, rendered.as_str(), read_only)


function cmd_request(args: span[str]) -> int:
    var project_dir = parse_project_dir(args, 1)
    defer: project_dir.release()
    var read_only = false
    var index: ptr_uint = 1
    while index < args.len:
        let arg = unsafe: read(args.data + index)
        if arg.equal(FLAG_READ_ONLY):
            read_only = true
        index += 1
    var stdin_text = io_util.read_stdin_all(4z * 1024z * 1024z) else as failure:
        var diag = protocol.diag_basic(failure.code.as_str(), failure.message.as_str())
        var response = json.make_object()
        response.set_string("protocol", "boba.v1")
        response.set_string("id", "")
        response.set_bool("ok", false)
        response.set("diagnostics", protocol.diagnostics_one(diag))
        var rendered = json.render_json_pretty(response)
        defer: rendered.release()
        io.print_line(rendered.as_str())
        response.release()
        failure.release()
        return 2
    defer: stdin_text.release()
    var outcome = operations.dispatch_request(project_dir.as_str(), stdin_text.as_str(), read_only)
    defer: outcome.response.release()
    return print_outcome(outcome)


function cmd_generate(args: span[str]) -> int:
    var project_dir = parse_project_dir(args, 1)
    defer: project_dir.release()
    var project = project_mod.load_project_for_generate(project_dir.as_str()) else as failure:
        var msg = string.String.create()
        defer: msg.release()
        msg.append(failure.code.as_str())
        msg.append(": ")
        msg.append(failure.message.as_str())
        failure.release()
        io.print_err_line(msg.as_str())
        return 1
    defer: project.release()
    var lock = io_util.acquire_writer_lock(project.root.as_str()) else as failure:
        var msg = string.String.create()
        defer: msg.release()
        msg.append(failure.code.as_str())
        msg.append(": ")
        msg.append(failure.message.as_str())
        failure.release()
        io.print_err_line(msg.as_str())
        return 1
    defer: lock.release()
    match generator.generate_project(ref_of(project)):
        Result.failure as failure:
            var msg = string.String.create()
            defer: msg.release()
            msg.append(failure.error.code.as_str())
            msg.append(": ")
            msg.append(failure.error.message.as_str())
            failure.error.release()
            io.print_err_line(msg.as_str())
            return 1
        Result.success:
            pass
    var line = string.String.create()
    defer: line.release()
    line.append("generated ")
    line.append(project.generated_adapter.as_str())
    line.append(" and ")
    line.append(project.adapter_manifest.as_str())
    io.print_line(line.as_str())
    return 0


function cmd_summary(args: span[str]) -> int:
    var project_dir = parse_project_dir(args, 1)
    defer: project_dir.release()
    var request = make_request_object("project.summary", "cli-summary")
    defer: request.release()
    var outcome = dispatch_object(project_dir.as_str(), request, true)
    defer: outcome.response.release()
    return print_diagnostics_only(outcome)


function positional_arg(args: span[str], start: ptr_uint, flag_name: str) -> string.String:
    var result = string.String.create()
    var index = start
    while index < args.len:
        let arg = unsafe: read(args.data + index)
        if arg.equal(flag_name) or arg.equal(FLAG_PROJECT) or arg.equal(SHORT_PROJECT) or arg.equal("--transaction") or arg.equal(FLAG_READ_ONLY):
            if (arg.equal(flag_name) or arg.equal(FLAG_PROJECT) or arg.equal(SHORT_PROJECT) or arg.equal("--transaction")) and index + 1 < args.len:
                index += 1
                if arg.equal(flag_name):
                    result.clear()
                    result.append(unsafe: read(args.data + index))
        else if not arg.starts_with("-") and result.len() == 0:
            result.append(arg)
        index += 1
    return result


function cmd_describe(args: span[str]) -> int:
    var project_dir = parse_project_dir(args, 1)
    defer: project_dir.release()
    var type_name = positional_arg(args, 1, "--type")
    defer: type_name.release()
    if type_name.len() == 0:
        io.print_err_line("describe: component type is required")
        return 2
    var request = make_request_object("schema.describe", "cli-describe")
    defer: request.release()
    let args_opt = request.get_object("args")
    match args_opt:
        Option.some as ap:
            unsafe: read(ap.value).set_string("type", type_name.as_str())
        Option.none:
            return 1
    var outcome = dispatch_object(project_dir.as_str(), request, true)
    defer: outcome.response.release()
    return print_diagnostics_only(outcome)


function cmd_inspect(args: span[str]) -> int:
    var project_dir = parse_project_dir(args, 1)
    defer: project_dir.release()
    var scene_id = positional_arg(args, 1, "--scene")
    defer: scene_id.release()
    var request = make_request_object("scene.inspect", "cli-inspect")
    defer: request.release()
    if scene_id.len() > 0:
        let args_opt = request.get_object("args")
        match args_opt:
            Option.some as ap:
                unsafe: read(ap.value).set_string("scene", scene_id.as_str())
            Option.none:
                return 1
    var outcome = dispatch_object(project_dir.as_str(), request, true)
    defer: outcome.response.release()
    return print_diagnostics_only(outcome)


function cmd_scenario(args: span[str]) -> int:
    var project_dir = parse_project_dir(args, 1)
    defer: project_dir.release()
    var scenario_id = string.String.create()
    defer: scenario_id.release()
    var transaction = string.String.create()
    defer: transaction.release()
    var index: ptr_uint = 1
    while index < args.len:
        let arg = unsafe: read(args.data + index)
        if arg.equal(FLAG_PROJECT) or arg.equal(SHORT_PROJECT) or arg.equal("--transaction"):
            index += 1
            if index < args.len:
                if arg.equal("--transaction"):
                    transaction.clear()
                    transaction.append(unsafe: read(args.data + index))
        else if not arg.starts_with("-") and scenario_id.len() == 0 and not arg.equal("run"):
            scenario_id.append(arg)
        index += 1
    if scenario_id.len() == 0:
        io.print_err_line("scenario: scenario id is required")
        return 2
    var request = make_request_object("scenario.run", "cli-scenario")
    defer: request.release()
    let args_opt = request.get_object("args")
    match args_opt:
        Option.some as ap:
            unsafe: read(ap.value).set_string("scenario", scenario_id.as_str())
        Option.none:
            return 1
    if transaction.len() > 0:
        request.set_string("transaction", transaction.as_str())
    var outcome = dispatch_object(project_dir.as_str(), request, false)
    defer: outcome.response.release()
    return print_diagnostics_only(outcome)


function print_value_inline(value: json.JsonValue) -> void:
    var rendered = json.render_json(value)
    defer: rendered.release()
    io.print(rendered.as_str())


function print_snapshot(snapshot: json.JsonValue) -> void:
    let nodes_opt = snapshot.get_array("nodes")
    match nodes_opt:
        Option.none:
            return
        Option.some as nodes_payload:
            var nodes = nodes_payload.value
            var index: ptr_uint = 0
            while index < unsafe: read(nodes).array_len():
                let node_ptr = unsafe: read(nodes).array_get(index) else:
                    break
                match unsafe: read(node_ptr).get_string("id"):
                    Option.some as idv:
                        io.print(idv.value)
                    Option.none:
                        io.print("?")
                let comps_opt = unsafe: read(node_ptr).get_array("components")
                match comps_opt:
                    Option.some as comps_payload:
                        var comps = comps_payload.value
                        var cindex: ptr_uint = 0
                        while cindex < unsafe: read(comps).array_len():
                            let comp_ptr = unsafe: read(comps).array_get(cindex) else:
                                break
                            io.print(" ")
                            match unsafe: read(comp_ptr).get_string("type"):
                                Option.some as tv:
                                    io.print(tv.value)
                                Option.none:
                                    io.print("?")
                            let fields_opt = unsafe: read(comp_ptr).get_object("fields")
                            match fields_opt:
                                Option.some as fields_payload:
                                    var fields = fields_payload.value
                                    var findex: ptr_uint = 0
                                    while findex < unsafe: read(fields).object_len():
                                        let entry = unsafe: read(fields).object_entries.get(findex) else:
                                            break
                                        io.print(" ")
                                        io.print(unsafe: read(entry).key.as_str())
                                        io.print("=")
                                        print_value_inline(unsafe: read(entry).value)
                                        findex += 1
                                Option.none:
                                    pass
                            cindex += 1
                    Option.none:
                        pass
                io.print("\n")
                index += 1


function next_legal_actions(project_dir: str, scene_id: str, current_snapshot: json.JsonValue) -> json.JsonValue:
    var request = make_request_object("runtime.legal_actions", "cli-play-legal")
    defer: request.release()
    let args_opt = request.get_object("args")
    match args_opt:
        Option.some as ap:
            if scene_id.len > 0:
                unsafe: read(ap.value).set_string("scene", scene_id)
            unsafe: read(ap.value).set("snapshot", current_snapshot.clone())
        Option.none:
            return json.make_array()
    var outcome = dispatch_object(project_dir, request, false)
    defer: outcome.response.release()
    let result_field = outcome.response.get("result")
    if result_field != null:
        let result_ptr = result_field
        var result = unsafe: read(result_ptr)
        match result.get_array("actions"):
            Option.some as actions_payload:
                return unsafe: read(actions_payload.value).clone()
            Option.none:
                pass
    return json.make_array()


function cmd_play(args: span[str]) -> int:
    var project_dir = parse_project_dir(args, 1)
    defer: project_dir.release()
    var scene_id = string.String.create()
    defer: scene_id.release()
    var transaction = string.String.create()
    defer: transaction.release()
    var index: ptr_uint = 1
    while index < args.len:
        let arg = unsafe: read(args.data + index)
        if arg.equal(FLAG_PROJECT) or arg.equal(SHORT_PROJECT) or arg.equal("--scene") or arg.equal("--transaction"):
            index += 1
            if index < args.len:
                let value = unsafe: read(args.data + index)
                if arg.equal("--scene"):
                    scene_id.clear()
                    scene_id.append(value)
                else if arg.equal("--transaction"):
                    transaction.clear()
                    transaction.append(value)
        index += 1
    var inspect_req = make_request_object("runtime.inspect", "cli-play-inspect")
    defer: inspect_req.release()
    let inspect_args_opt = inspect_req.get_object("args")
    match inspect_args_opt:
        Option.some as ap:
            if scene_id.len() > 0:
                unsafe: read(ap.value).set_string("scene", scene_id.as_str())
        Option.none:
            return 1
    if transaction.len() > 0:
        inspect_req.set_string("transaction", transaction.as_str())
    var initial = dispatch_object(project_dir.as_str(), inspect_req, false)
    defer: initial.response.release()
    let initial_ok = initial.response.get_bool("ok") else:
        io.print_err_line("play: runtime.inspect failed")
        return 1
    if not initial_ok:
        var rendered = json.render_json_pretty(initial.response)
        defer: rendered.release()
        io.print_err_line(rendered.as_str())
        return 1
    let initial_result_ptr = initial.response.get("result") else:
        return 1
    let initial_result = unsafe: read(initial_result_ptr)
    let state_field = initial_result.get("final_state")
    if state_field == null:
        io.print_err_line("play: runtime.inspect returned no state")
        return 1
    var current_snapshot = unsafe: read(state_field).clone()
    defer: current_snapshot.release()
    var current_outcome = string.String.from_str("ongoing")
    defer: current_outcome.release()
    match initial_result.get_string("outcome"):
        Option.some as ov:
            current_outcome.clear()
            current_outcome.append(ov.value)
        Option.none:
            pass
    io.print("State:\n")
    print_snapshot(current_snapshot)
    while current_outcome.as_str().equal("ongoing"):
        io.print("command> ")
        let line_opt = io_util.read_stdin_line()
        var command = string.String.create()
        match line_opt:
            Option.some as line:
                command = line.value
                io.print("\n")
            Option.none:
                break
        defer: command.release()
        let command_text = command.as_str().trim_ascii_whitespace()
        if command_text.len == 0:
            continue
        if command_text.equal("quit") or command_text.equal("exit") or command_text.equal("q"):
            break
        if command_text.equal("help") or command_text.equal("?"):
            var legal = next_legal_actions(project_dir.as_str(), scene_id.as_str(), current_snapshot)
            defer: legal.release()
            io.print("Legal actions: ")
            print_value_inline(legal)
            io.print("\n")
            continue
        var step_req = make_request_object("runtime.step", "cli-play-step")
        defer: step_req.release()
        let step_args_opt = step_req.get_object("args")
        match step_args_opt:
            Option.some as ap:
                if scene_id.len() > 0:
                    unsafe: read(ap.value).set_string("scene", scene_id.as_str())
                unsafe: read(ap.value).set("snapshot", current_snapshot.clone())
                unsafe: read(ap.value).set_string("action", command_text)
            Option.none:
                return 1
        var step_outcome = dispatch_object(project_dir.as_str(), step_req, false)
        defer: step_outcome.response.release()
        let step_ok = step_outcome.response.get_bool("ok") else:
            io.print_err_line("play: runtime.step failed")
            return 1
        if not step_ok:
            var rendered = json.render_json(step_outcome.response)
            defer: rendered.release()
            io.print_err_line(rendered.as_str())
            continue
        let step_result_ptr = step_outcome.response.get("result") else:
            return 1
        let step_result = unsafe: read(step_result_ptr)
        match step_result.get_string("outcome"):
            Option.some as ov:
                current_outcome.clear()
                current_outcome.append(ov.value)
            Option.none:
                pass
        let final_state_field = step_result.get("final_state")
        if final_state_field != null:
            let fs_ptr = final_state_field
            current_snapshot.release()
            current_snapshot = unsafe: read(fs_ptr).clone()
        io.print("State:\n")
        print_snapshot(current_snapshot)
        if current_outcome.as_str().equal("ongoing"):
            io.print("Outcome: ongoing\n")
        else:
            io.print("Outcome: ")
            io.print(current_outcome.as_str())
            io.print("\n")
    if current_outcome.as_str().equal("ongoing"):
        io.print("Outcome: ongoing\n")
    return 0


function run_cli(args: span[str]) -> int:
    if args.len < 1:
        usage()
        return 2
    let command = unsafe: read(args.data)
    if command.equal("request"):
        return cmd_request(args)
    if command.equal("generate"):
        return cmd_generate(args)
    if command.equal("summary"):
        return cmd_summary(args)
    if command.equal("describe"):
        return cmd_describe(args)
    if command.equal("inspect"):
        return cmd_inspect(args)
    if command.equal("scenario"):
        return cmd_scenario(args)
    if command.equal("play"):
        return cmd_play(args)
    if command.equal("version") or command.equal("--version") or command.equal("-V"):
        io.print_line("boba 0.1.0")
        return 0
    if command.equal("help") or command.equal("--help") or command.equal("-h"):
        usage()
        return 0
    usage()
    return 2


function main(args: span[str]) -> int:
    if args.len < 2:
        usage()
        return 2
    let cli_args = unsafe: span[str](data = args.data + 1, len = args.len - 1)
    return run_cli(cli_args)
