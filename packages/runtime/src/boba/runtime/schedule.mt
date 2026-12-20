## Ordered system schedule with explicit before/after edges, deterministic
## registration-order tie breaking, and cycle diagnostics.

import std.string as string
import std.vec as vec

import boba.runtime.errors as errors


public struct SystemSpec:
    name: string.String
    after: vec.Vec[string.String]


public struct Schedule:
    systems: vec.Vec[SystemSpec]


extending SystemSpec:
    public editable function release() -> void:
        this.name.release()
        var index: ptr_uint = 0
        while index < this.after.len():
            let item = this.after.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.after.release()


extending Schedule:
    public static function create() -> Schedule:
        return Schedule(systems = vec.Vec[SystemSpec].create())

    public editable function release() -> void:
        var index: ptr_uint = 0
        while index < this.systems.len():
            let item = this.systems.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.systems.release()

    public function find_system(name: str) -> Option[ptr_uint]:
        var index: ptr_uint = 0
        while index < this.systems.len():
            let item = this.systems.get(index) else:
                break
            if unsafe: read(item).name.as_str().equal(name):
                return Option[ptr_uint].some(value = index)
            index += 1
        return Option[ptr_uint].none()

    public editable function add_system(name: str, after: span[str]) -> Result[bool, errors.RuntimeError]:
        match this.find_system(name):
            Option.some:
                return Result[bool, errors.RuntimeError].failure(
                    error = errors.make_runtime_error("BOBA_SCHEDULE_DUPLICATE", "duplicate system registration"),
                )
            Option.none:
                pass
        var spec = SystemSpec(name = string.String.from_str(name), after = vec.Vec[string.String].create())
        var index: ptr_uint = 0
        while index < after.len:
            spec.after.push(string.String.from_str(unsafe: read(after.data + index)))
            index += 1
        this.systems.push(spec)
        return Result[bool, errors.RuntimeError].success(value = true)

    public function build_order() -> Result[vec.Vec[string.String], errors.RuntimeError]:
        let count = this.systems.len()
        var indegree = vec.Vec[ptr_uint].with_capacity(count)
        var processed = vec.Vec[bool].with_capacity(count)
        var index: ptr_uint = 0
        while index < count:
            indegree.push(0)
            processed.push(false)
            index += 1
        var sindex: ptr_uint = 0
        while sindex < count:
            let spec_ptr = this.systems.get(sindex) else:
                break
            let after_list = unsafe: read(spec_ptr).after
            var aindex: ptr_uint = 0
            while aindex < after_list.len():
                let dep_ptr = after_list.get(aindex) else:
                    break
                let dep_name = unsafe: read(dep_ptr).as_str()
                let dep = this.find_system(dep_name) else:
                    var message = string.String.create()
                    message.append("system '")
                    message.append(unsafe: read(spec_ptr).name.as_str())
                    message.append("' depends on unknown system '")
                    message.append(dep_name)
                    message.append("'")
                    indegree.release()
                    processed.release()
                    return Result[vec.Vec[string.String], errors.RuntimeError].failure(
                        error = errors.RuntimeError(
                            code = string.String.from_str("BOBA_SCHEDULE_MISSING"),
                            message = message,
                        ),
                    )
                let degree = indegree.get(sindex) else:
                    break
                unsafe: read(degree) += 1
                aindex += 1
            sindex += 1
        var order = vec.Vec[string.String].create()
        var emitted: ptr_uint = 0
        while emitted < count:
            var chosen: ptr_uint = count
            var candidate: ptr_uint = 0
            while candidate < count:
                let done_ptr = processed.get(candidate) else:
                    break
                if not unsafe: read(done_ptr):
                    let deg_ptr = indegree.get(candidate) else:
                        break
                    if unsafe: read(deg_ptr) == 0:
                        chosen = candidate
                        break
                candidate += 1
            if chosen == count:
                var names = vec.Vec[string.String].create()
                var remaining: ptr_uint = 0
                while remaining < count:
                    let done_ptr = processed.get(remaining) else:
                        break
                    if not unsafe: read(done_ptr):
                        let spec_ptr = this.systems.get(remaining) else:
                            break
                        names.push(string.String.from_str(unsafe: read(spec_ptr).name.as_str()))
                    remaining += 1
                var message = string.String.create()
                message.append("system schedule cycle: ")
                var nindex: ptr_uint = 0
                while nindex < names.len():
                    if nindex > 0:
                        message.append(", ")
                    let nptr = names.get(nindex) else:
                        break
                    message.append(unsafe: read(nptr).as_str())
                    unsafe: read(nptr).release()
                    nindex += 1
                names.release()
                indegree.release()
                processed.release()
                order.release()
                return Result[vec.Vec[string.String], errors.RuntimeError].failure(
                    error = errors.RuntimeError(
                        code = string.String.from_str("BOBA_SCHEDULE_CYCLE"),
                        message = message,
                    ),
                )
            let chosen_done = processed.get(chosen) else:
                break
            unsafe: read(chosen_done) = true
            let spec_ptr = this.systems.get(chosen) else:
                break
            order.push(string.String.from_str(unsafe: read(spec_ptr).name.as_str()))
            emitted += 1
            var unlock_target: ptr_uint = 0
            while unlock_target < count:
                let target_done = processed.get(unlock_target) else:
                    break
                if not unsafe: read(target_done):
                    let target_spec = this.systems.get(unlock_target) else:
                        break
                    let after_list = unsafe: read(target_spec).after
                    var aidx: ptr_uint = 0
                    var matches = false
                    while aidx < after_list.len():
                        let dep_ptr = after_list.get(aidx) else:
                            break
                        if unsafe: read(dep_ptr).as_str().equal(unsafe: read(spec_ptr).name.as_str()):
                            matches = true
                            break
                        aidx += 1
                    if matches:
                        let deg_ptr = indegree.get(unlock_target) else:
                            break
                        if unsafe: read(deg_ptr) > 0:
                            unsafe: read(deg_ptr) -= 1
                unlock_target += 1
        indegree.release()
        processed.release()
        return Result[vec.Vec[string.String], errors.RuntimeError].success(value = order)
