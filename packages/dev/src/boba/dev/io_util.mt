## Development-kernel filesystem, process, hashing, and locking helpers.

import std.crypto as crypto
import std.fmt as fmt
import std.env as env_mod
import std.fs as fs
import std.mem.arena as arena
import std.path as path_ops
import std.str as text_ops
import std.string as string
import std.vec as vec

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
    if directory.len == 0:
        return Result[bool, errors.RuntimeError].success(value = true)
    if fs.exists(directory):
        if fs.is_directory(directory):
            return Result[bool, errors.RuntimeError].success(value = true)
        return Result[bool, errors.RuntimeError].failure(
            error = io_detail_error("BOBA_IO", "cannot create directory", directory, "path exists as non-directory"),
        )
    var missing = vec.Vec[string.String].create()
    defer:
        var index: ptr_uint = 0
        while index < missing.len():
            let item = missing.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        missing.release()
    var probe = string.String.from_str(directory)
    defer: probe.release()
    while probe.len > 0 and not fs.exists(probe.as_str()):
        missing.push(string.String.from_str(probe.as_str()))
        let parent = path_ops.dirname(probe.as_str())
        if parent.equal(probe.as_str()) or parent.len == 0:
            break
        probe.clear()
        probe.append(parent)
    match fs.create_directories(directory):
        Result.failure as failure:
            var detail = string.String.from_str(failure.error.message.as_str())
            failure.error.release()
            let err = io_detail_error("BOBA_IO", "cannot create directory", directory, detail.as_str())
            detail.release()
            return Result[bool, errors.RuntimeError].failure(error = err)
        Result.success:
            pass
    if missing.len() > 0:
        let shallow = missing.get(missing.len() - 1z) else:
            return Result[bool, errors.RuntimeError].success(value = true)
        let shallow_path = unsafe: read(shallow).as_str()
        let shallow_parent = path_ops.dirname(shallow_path)
        if shallow_parent.len > 0 and fs.exists(shallow_parent):
            match flush_directory(shallow_parent):
                Result.failure as failure:
                    var detail = string.String.from_str(failure.error.message.as_str())
                    failure.error.release()
                    let err = io_detail_error("BOBA_IO", "cannot sync created directory parent", shallow_parent, detail.as_str())
                    detail.release()
                    return Result[bool, errors.RuntimeError].failure(error = err)
                Result.success:
                    pass
        var index = missing.len()
        while index > 0:
            index -= 1
            let dp = missing.get(index) else:
                break
            let created = unsafe: read(dp).as_str()
            match flush_directory(created):
                Result.failure as failure:
                    var detail = string.String.from_str(failure.error.message.as_str())
                    failure.error.release()
                    let err = io_detail_error("BOBA_IO", "cannot sync created directory", created, detail.as_str())
                    detail.release()
                    return Result[bool, errors.RuntimeError].failure(error = err)
                Result.success:
                    pass
    return Result[bool, errors.RuntimeError].success(value = true)


public function write_text_durable(path: str, content: str) -> Result[bool, errors.RuntimeError]:
    var path_storage = arena.create(path.len + 1)
    defer: path_storage.release()
    let path_cstr = path_storage.to_cstr(path)
    let fd = sys_mod.open(path_cstr, O_WRONLY | O_CREAT | O_TRUNC, MODE_FILE)
    if fd < 0:
        return Result[bool, errors.RuntimeError].failure(
            error = io_detail_error("BOBA_IO", "cannot open file for durable write", path, "open failed"),
        )
    var offset: ptr_uint = 0
    var failed = false
    var failure_detail = "write failed"
    while offset < content.len:
        let remaining = content.len - offset
        let data_base = unsafe: ptr[char]<-content.data
        let chunk_ptr = unsafe: data_base + offset
        let written = sys_mod.write(fd, unsafe: const_ptr[void]<-chunk_ptr, remaining)
        if written <= 0:
            failed = true
            failure_detail = "write returned no progress"
            break
        offset += ptr_uint<-written
    if not failed:
        if sys_mod.fsync(fd) != 0:
            failed = true
            failure_detail = "fsync failed"
    let close_result = sys_mod.close(fd)
    if failed:
        let err = io_detail_error("BOBA_IO", "durable write failed for", path, failure_detail)
        return Result[bool, errors.RuntimeError].failure(error = err)
    if close_result != 0:
        let err = io_detail_error("BOBA_IO", "close failed after durable write for", path, "close failed")
        return Result[bool, errors.RuntimeError].failure(error = err)
    return Result[bool, errors.RuntimeError].success(value = true)


public function flush_directory(directory: str) -> Result[bool, errors.RuntimeError]:
    var path_storage = arena.create(directory.len + 1)
    defer: path_storage.release()
    let fd = sys_mod.open(path_storage.to_cstr(directory), O_RDONLY | O_DIRECTORY, 0)
    if fd < 0:
        return Result[bool, errors.RuntimeError].failure(
            error = io_detail_error("BOBA_IO", "cannot open directory for fsync", directory, "open failed"),
        )
    let sync_result = sys_mod.fsync(fd)
    let close_result = sys_mod.close(fd)
    if sync_result != 0:
        return Result[bool, errors.RuntimeError].failure(
            error = io_detail_error("BOBA_IO", "directory fsync failed for", directory, "fsync failed"),
        )
    if close_result != 0:
        return Result[bool, errors.RuntimeError].failure(
            error = io_detail_error("BOBA_IO", "directory close failed for", directory, "close failed"),
        )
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


function write_text_atomic_impl(
    path: str,
    content: str,
    sync_point: str,
) -> Result[bool, errors.RuntimeError]:
    let directory = path_ops.dirname(path)
    if directory.len > 0:
        match create_directories_durable(directory):
            Result.success:
                pass
            Result.failure as failure:
                var detail = string.String.from_str(failure.error.message.as_str())
                failure.error.release()
                var err = io_detail_error(
                    "BOBA_IO", "cannot create parent directory for atomic write", path, detail.as_str(),
                )
                detail.release()
                return Result[bool, errors.RuntimeError].failure(error = err)
    let stem = path_ops.basename(path)
    var temp_path = next_temp_path(directory, stem)
    defer: temp_path.release()
    match write_text_durable(temp_path.as_str(), content):
        Result.failure as failure:
            let cleanup = fs.remove(temp_path.as_str())
            match cleanup:
                Result.failure as cleanup_failure:
                    cleanup_failure.error.release()
                Result.success:
                    pass
            var detail = string.String.from_str(failure.error.message.as_str())
            failure.error.release()
            let wrapped = io_detail_error("BOBA_IO", "atomic write failed for", path, detail.as_str())
            detail.release()
            return Result[bool, errors.RuntimeError].failure(error = wrapped)
        Result.success:
            pass
    match fs.rename(temp_path.as_str(), path):
        Result.failure as failure:
            var detail = string.String.from_str(failure.error.message.as_str())
            failure.error.release()
            let cleanup = fs.remove(temp_path.as_str())
            match cleanup:
                Result.failure as cleanup_failure:
                    cleanup_failure.error.release()
                Result.success:
                    pass
            let wrapped = io_detail_error("BOBA_IO", "atomic rename into place failed for", path, detail.as_str())
            detail.release()
            return Result[bool, errors.RuntimeError].failure(error = wrapped)
        Result.success:
            pass
    if sync_point.len > 0:
        let injected = fail_if_injected(sync_point, path) else as failure:
            var detail = string.String.from_str(failure.message.as_str())
            failure.release()
            let wrapped = io_detail_error(
                ATOMIC_POST_RENAME_CODE,
                "directory sync failed after atomic rename (target may be replaced)",
                path,
                detail.as_str(),
            )
            detail.release()
            return Result[bool, errors.RuntimeError].failure(error = wrapped)
        let _ = injected
    match flush_directory(directory):
        Result.failure as failure:
            var detail = string.String.from_str(failure.error.message.as_str())
            failure.error.release()
            let wrapped = io_detail_error(
                ATOMIC_POST_RENAME_CODE,
                "directory sync failed after atomic rename (target may be replaced)",
                path,
                detail.as_str(),
            )
            detail.release()
            return Result[bool, errors.RuntimeError].failure(error = wrapped)
        Result.success:
            pass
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
    var boba_dir = string.String.create()
    defer: boba_dir.release()
    boba_dir.append(project_root)
    if boba_dir.len() > 0 and boba_dir.as_str().byte_at(boba_dir.len() - 1) != 47:
        boba_dir.push_byte(47)
    boba_dir.append(".boba")
    match fs.create_directories(boba_dir.as_str()):
        Result.failure as failure:
            failure.error.release()
            return Result[WriterLock, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_IO", "cannot create .boba directory"),
            )
        Result.success:
            pass
    var lock_path = string.String.create()
    defer: lock_path.release()
    lock_path.append(boba_dir.as_str())
    lock_path.push_byte(47)
    lock_path.append("lock")
    var storage = arena.create(lock_path.len() + 1)
    defer: storage.release()
    let fd = sys_mod.open(storage.to_cstr(lock_path.as_str()), O_RDWR | O_CREAT, MODE_FILE)
    if fd < 0:
        return Result[WriterLock, errors.RuntimeError].failure(
            error = errors.make_runtime_error("BOBA_IO", "cannot open project lock file"),
        )
    let locked = sys_mod.flock(fd, LOCK_EX)
    if locked != 0:
        let _ = sys_mod.close(fd)
        return Result[WriterLock, errors.RuntimeError].failure(
            error = errors.make_runtime_error("BOBA_IO", "cannot acquire project lock"),
        )
    return Result[WriterLock, errors.RuntimeError].success(value = WriterLock(fd = fd, locked = true))


extending WriterLock:
    public editable function release() -> void:
        if not this.locked:
            return
        this.locked = false
        let _ = sys_mod.flock(this.fd, LOCK_UN)
        let _ = sys_mod.close(this.fd)


public function process_id() -> int:
    return sys_mod.getpid()


public function acquire_shared_lock(project_root: str) -> Result[WriterLock, errors.RuntimeError]:
    var boba_dir = string.String.create()
    defer: boba_dir.release()
    boba_dir.append(project_root)
    if boba_dir.len() > 0 and boba_dir.as_str().byte_at(boba_dir.len() - 1) != 47:
        boba_dir.push_byte(47)
    boba_dir.append(".boba")
    match fs.create_directories(boba_dir.as_str()):
        Result.failure as failure:
            failure.error.release()
            return Result[WriterLock, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_IO", "cannot create .boba directory"),
            )
        Result.success:
            pass
    var lock_path = string.String.create()
    defer: lock_path.release()
    lock_path.append(boba_dir.as_str())
    lock_path.push_byte(47)
    lock_path.append("lock")
    var storage = arena.create(lock_path.len() + 1)
    defer: storage.release()
    let fd = sys_mod.open(storage.to_cstr(lock_path.as_str()), O_RDWR | O_CREAT, MODE_FILE)
    if fd < 0:
        return Result[WriterLock, errors.RuntimeError].failure(
            error = errors.make_runtime_error("BOBA_IO", "cannot open project lock file"),
        )
    # Test-only deterministic contention probe: attempt the real shared lock
    # non-blocking first and record whether it would block, then continue
    # through the normal blocking lock path below.
    var probe_acquired = false
    match env_mod.get("BOBA_TEST_SHARED_LOCK_PROBE"):
        Option.some as probe_path:
            if probe_path.value.len > 0:
                let probe_result = sys_mod.flock(fd, LOCK_SH | LOCK_NB)
                if probe_result == 0:
                    probe_acquired = true
                    let _written = write_text_durable(probe_path.value, "acquired\n")
                else:
                    let _written_blocked = write_text_durable(probe_path.value, "would_block\n")
        Option.none:
            pass
    if not probe_acquired:
        let locked = sys_mod.flock(fd, LOCK_SH)
        if locked != 0:
            let _ = sys_mod.close(fd)
            return Result[WriterLock, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_IO", "cannot acquire shared project lock"),
            )
    return Result[WriterLock, errors.RuntimeError].success(value = WriterLock(fd = fd, locked = true))
