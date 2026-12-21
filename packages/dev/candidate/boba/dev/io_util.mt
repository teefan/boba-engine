## Development-kernel filesystem, process, hashing, and locking helpers.

import std.crypto as crypto
import std.fmt as fmt
import std.env as env_mod
import std.fs as fs
import std.fs.durable as durable
import std.str as text_ops
import std.string as string

import boba.dev.sys as sys_mod
import boba.runtime.errors as errors

const O_RDONLY: int = 0
const O_WRONLY: int = 1
const O_RDWR: int = 2
const O_CREAT: int = 64
const O_TRUNC: int = 512
const O_DIRECTORY: int = 65536
const MODE_FILE: int = 420
const LOCK_SH: int = 1
const LOCK_EX: int = 2
const LOCK_NB: int = 4
const LOCK_UN: int = 8
const READ_CHUNK: ptr_uint = 4096z

public const ATOMIC_POST_RENAME_CODE: str = "BOBA_IO_POST_RENAME"

var temp_counter: ulong = 0ul


function io_detail_error(code: str, operation: str, path: str, detail: str) -> errors.RuntimeError:
    var message = string.String.create()
    message.append(operation)
    message.append(" '")
    message.append(path)
    message.append("': ")
    message.append(detail)
    var result = errors.RuntimeError(
        code = string.String.from_str(code),
        message = message,
    )
    return result


function map_durable_error(operation: str, path: str, raw_error: durable.Error) -> errors.RuntimeError:
    var detail = string.String.from_str(raw_error.message.as_str())
    var owned_error = raw_error
    owned_error.release()
    var mapped = io_detail_error("BOBA_IO", operation, path, detail.as_str())
    detail.release()
    return mapped


function lock_file_path(project_root: str) -> string.String:
    var result = string.String.create()
    result.append(project_root)
    if result.len > 0 and result.as_str().byte_at(result.len - 1) != 47:
        result.push_byte(47)
    result.append(".boba")
    result.push_byte(47)
    result.append("lock")
    return result


public function fail_if_injected(point: str, context: str) -> Result[bool, errors.RuntimeError]:
    match env_mod.get("BOBA_TEST_IO_FAIL_POINT"):
        Option.some as configured:
            if configured.value.equal(point):
                var message = string.String.create()
                message.append("injected test I/O failure at ")
                message.append(point)
                message.append(" (")
                message.append(context)
                message.append(")")
                return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_IO"), message = message,
                ))
        Option.none:
            pass
    return Result[bool, errors.RuntimeError].success(value = true)


public struct WriterLock:
    fd: int
    locked: bool


public function sha256_text(content: str) -> string.String:
    return crypto.sha256_to_str(text_ops.as_byte_span(content))


public function sha256_file(path: str) -> Result[string.String, errors.RuntimeError]:
    match fs.read_text(path):
        Result.success as payload:
            var content = payload.value
            defer: content.release()
            return Result[string.String, errors.RuntimeError].success(value = sha256_text(content.as_str()))
        Result.failure as failure:
            var msg = string.String.create()
            msg.append("cannot read file for hashing: ")
            msg.append(failure.error.message.as_str())
            failure.error.release()
            return Result[string.String, errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_IO"),
                message = msg,
            ))


public function read_stdin_all(limit_bytes: ptr_uint) -> Result[string.String, errors.RuntimeError]:
    var output = string.String.create()
    var buffer = zero[array[ubyte, 4096]]
    while true:
        let read_count = sys_mod.read(0, unsafe: ptr[void]<-ptr_of(buffer[0]), READ_CHUNK)
        if read_count < 0:
            output.release()
            return Result[string.String, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_IO", "failed to read stdin"),
            )
        if read_count == 0:
            break
        let count = ptr_uint<-read_count
        if output.len() + count > limit_bytes:
            output.release()
            return Result[string.String, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_QUOTA", "request exceeds maximum size"),
            )
        var index: ptr_uint = 0
        while index < count:
            output.push_byte(buffer[index])
            index += 1
    return Result[string.String, errors.RuntimeError].success(value = output)


public function read_stdin_line() -> Option[string.String]:
    var output = string.String.create()
    var got_any = false
    var buffer = zero[array[ubyte, 1]]
    while true:
        let read_count = sys_mod.read(0, unsafe: ptr[void]<-ptr_of(buffer[0]), 1z)
        if read_count < 0:
            output.release()
            return Option[string.String].none()
        if read_count == 0:
            break
        got_any = true
        let ch = buffer[0]
        if ch == 10:
            break
        if ch != 13:
            output.push_byte(ch)
        if output.len() >= 4096z:
            break
    if not got_any and output.len() == 0:
        output.release()
        return Option[string.String].none()
    return Option[string.String].some(value = output)


public function create_directories_durable(directory: str) -> Result[bool, errors.RuntimeError]:
    match durable.create_directories_durable(directory):
        Result.failure as failure:
            return Result[bool, errors.RuntimeError].failure(
                error = map_durable_error("cannot create directory", directory, failure.error),
            )
        Result.success:
            return Result[bool, errors.RuntimeError].success(value = true)


public function write_text_durable(path: str, content: str) -> Result[bool, errors.RuntimeError]:
    match durable.write_text_durable(path, content):
        Result.failure as failure:
            return Result[bool, errors.RuntimeError].failure(
                error = map_durable_error("durable write failed for", path, failure.error),
            )
        Result.success:
            return Result[bool, errors.RuntimeError].success(value = true)


public function flush_directory(directory: str) -> Result[bool, errors.RuntimeError]:
    match durable.sync_directory(directory):
        Result.failure as failure:
            return Result[bool, errors.RuntimeError].failure(
                error = map_durable_error("directory fsync failed for", directory, failure.error),
            )
        Result.success:
            return Result[bool, errors.RuntimeError].success(value = true)


public function next_temp_path(parent_dir: str, stem: str) -> string.String:
    temp_counter += 1ul
    var result = string.String.create()
    result.append(parent_dir)
    if result.len() > 0 and result.as_str().byte_at(result.len() - 1) != 47:
        result.push_byte(47)
    result.append(stem)
    result.append(".tmp.")
    fmt.append_ulong(ref_of(result), ulong<-sys_mod.getpid())
    result.push_byte(46)
    fmt.append_ulong(ref_of(result), temp_counter)
    return result


function boba_atomic_stage_hook(stage: durable.Stage, path: str, context: str) -> bool:
    if stage == durable.Stage.before_parent_sync and context.len > 0:
        match fail_if_injected(context, path):
            Result.failure as failure:
                var injected = failure.error
                injected.release()
                return false
            Result.success:
                return true
    return true


function write_text_atomic_impl(
    path: str,
    content: str,
    sync_point: str,
) -> Result[bool, errors.RuntimeError]:
    if path.len == 0:
        return Result[bool, errors.RuntimeError].failure(
            error = io_detail_error("BOBA_IO", "atomic write failed for", path, "path cannot be empty"),
        )
    match durable.write_text_atomic_with(
        path,
        content,
        durable.WriteOptions(create_parents = true, mode = MODE_FILE, hook_context = sync_point),
        boba_atomic_stage_hook,
    ):
        Result.failure as failure:
            return Result[bool, errors.RuntimeError].failure(
                error = map_durable_error("atomic write failed for", path, failure.error),
            )
        Result.success as payload:
            var outcome = payload.value
            if outcome.is_uncertain():
                var detail = string.String.from_str(outcome.detail.as_str())
                outcome.release()
                let mapped = io_detail_error(
                    ATOMIC_POST_RENAME_CODE,
                    "directory sync failed after atomic rename (target may be replaced)",
                    path,
                    detail.as_str(),
                )
                detail.release()
                return Result[bool, errors.RuntimeError].failure(error = mapped)
            outcome.release()
            return Result[bool, errors.RuntimeError].success(value = true)


public function write_text_atomic(path: str, content: str) -> Result[bool, errors.RuntimeError]:
    match write_text_atomic_impl(path, content, ""):
        Result.success as payload:
            return Result[bool, errors.RuntimeError].success(value = payload.value)
        Result.failure as failure:
            if failure.error.code.as_str().equal(ATOMIC_POST_RENAME_CODE):
                var message = string.String.from_str(failure.error.message.as_str())
                failure.error.release()
                return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_IO"), message = message,
                ))
            return Result[bool, errors.RuntimeError].failure(error = failure.error)


public function write_text_atomic_with_sync_point(
    path: str,
    content: str,
    sync_point: str,
) -> Result[bool, errors.RuntimeError]:
    return write_text_atomic_impl(path, content, sync_point)


public function acquire_writer_lock(project_root: str) -> Result[WriterLock, errors.RuntimeError]:
    var lock_path = lock_file_path(project_root)
    defer: lock_path.release()
    match durable.acquire_exclusive(lock_path.as_str()):
        Result.failure as failure:
            return Result[WriterLock, errors.RuntimeError].failure(
                error = map_durable_error("cannot acquire project lock", lock_path.as_str(), failure.error),
            )
        Result.success as payload:
            var acquired = payload.value
            return Result[WriterLock, errors.RuntimeError].success(
                value = WriterLock(fd = acquired.descriptor, locked = acquired.held),
            )


extending WriterLock:
    public editable function release() -> void:
        if not this.locked:
            return
        this.locked = false
        let descriptor = this.fd
        this.fd = -1
        var handle = durable.FileLock(
            descriptor = descriptor,
            kind = durable.LockKind.exclusive,
            held = true,
        )
        match handle.release():
            Result.failure as failure:
                var err = failure.error
                err.release()
            Result.success:
                pass


public function process_id() -> int:
    return sys_mod.getpid()


public function acquire_shared_lock(project_root: str) -> Result[WriterLock, errors.RuntimeError]:
    var lock_path = lock_file_path(project_root)
    defer: lock_path.release()
    match durable.try_acquire_shared(lock_path.as_str()):
        Result.failure as failure:
            return Result[WriterLock, errors.RuntimeError].failure(
                error = map_durable_error("cannot acquire shared project lock", lock_path.as_str(), failure.error),
            )
        Result.success as payload:
            match payload.value:
                Option.some as lock_value:
                    var acquired = lock_value.value
                    match env_mod.get("BOBA_TEST_SHARED_LOCK_PROBE"):
                        Option.some as probe_path:
                            if probe_path.value.len > 0:
                                match write_text_durable(probe_path.value, "acquired\n"):
                                    Result.failure as probe_failure:
                                        var ignored = probe_failure.error
                                        ignored.release()
                                    Result.success:
                                        pass
                        Option.none:
                            pass
                    return Result[WriterLock, errors.RuntimeError].success(
                        value = WriterLock(fd = acquired.descriptor, locked = acquired.held),
                    )
                Option.none:
                    match env_mod.get("BOBA_TEST_SHARED_LOCK_PROBE"):
                        Option.some as probe_path:
                            if probe_path.value.len > 0:
                                match write_text_durable(probe_path.value, "would_block\n"):
                                    Result.failure as probe_failure:
                                        var ignored = probe_failure.error
                                        ignored.release()
                                    Result.success:
                                        pass
                        Option.none:
                            pass
    match durable.acquire_shared(lock_path.as_str()):
        Result.failure as failure:
            return Result[WriterLock, errors.RuntimeError].failure(
                error = map_durable_error("cannot acquire shared project lock", lock_path.as_str(), failure.error),
            )
        Result.success as payload2:
            var acquired2 = payload2.value
            return Result[WriterLock, errors.RuntimeError].success(
                value = WriterLock(fd = acquired2.descriptor, locked = acquired2.held),
            )
