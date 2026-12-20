## Bounded causal trace log and boundary-buffered domain events.

import std.string as string
import std.vec as vec

import boba.runtime.json as json


public const DEFAULT_TRACE_CAPACITY: ptr_uint = 1024z


public struct TraceEvent:
    tick: long
    sequence: long
    actor: string.String
    affected: string.String
    source_action: string.String
    parent_sequence: long
    system: string.String
    code: string.String
    field: string.String
    before: string.String
    after: string.String
    detail: string.String


public struct TraceLog:
    events: vec.Vec[TraceEvent]
    capacity: ptr_uint
    next_sequence: long
    dropped: long


public struct DomainEvent:
    sequence: long
    tick: long
    kind: string.String
    payload: string.String
    cause_sequence: long


public struct DomainEventQueue:
    pending: vec.Vec[DomainEvent]
    next_sequence: long
    max_batch: ptr_uint


extending TraceEvent:
    public editable function release() -> void:
        this.actor.release()
        this.affected.release()
        this.source_action.release()
        this.system.release()
        this.code.release()
        this.field.release()
        this.before.release()
        this.after.release()
        this.detail.release()


extending TraceLog:
    public static function create(capacity: ptr_uint) -> TraceLog:
        var limit = capacity
        if limit == 0:
            limit = DEFAULT_TRACE_CAPACITY
        return TraceLog(
            events = vec.Vec[TraceEvent].create(),
            capacity = limit,
            next_sequence = 1,
            dropped = 0,
        )

    public editable function release() -> void:
        var index: ptr_uint = 0
        while index < this.events.len():
            let item = this.events.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.events.release()

    public editable function record(
        tick: long,
        actor: str,
        affected: str,
        source_action: str,
        parent_sequence: long,
        system: str,
        code: str,
        field: str,
        before: str,
        after: str,
        detail: str,
    ) -> long:
        while this.events.len() >= this.capacity:
            match this.events.remove(0):
                Option.some as oldest:
                    var dropped_entry = oldest.value
                    dropped_entry.release()
                    this.dropped += 1
                Option.none:
                    break
        let sequence = this.next_sequence
        this.next_sequence += 1
        this.events.push(TraceEvent(
            tick = tick,
            sequence = sequence,
            actor = string.String.from_str(actor),
            affected = string.String.from_str(affected),
            source_action = string.String.from_str(source_action),
            parent_sequence = parent_sequence,
            system = string.String.from_str(system),
            code = string.String.from_str(code),
            field = string.String.from_str(field),
            before = string.String.from_str(before),
            after = string.String.from_str(after),
            detail = string.String.from_str(detail),
        ))
        return sequence

    public function len() -> ptr_uint:
        return this.events.len()

    public function oldest_sequence() -> long:
        if this.events.len() == 0:
            return this.next_sequence
        let first = this.events.get(0) else:
            return this.next_sequence
        return unsafe: read(first).sequence


public function trace_event_to_json(entry: TraceEvent) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_int("tick", entry.tick)
    obj.set_int("sequence", entry.sequence)
    obj.set_string("actor", entry.actor.as_str())
    obj.set_string("affected", entry.affected.as_str())
    obj.set_string("source_action", entry.source_action.as_str())
    obj.set_int("parent_sequence", entry.parent_sequence)
    obj.set_string("system", entry.system.as_str())
    obj.set_string("code", entry.code.as_str())
    obj.set_string("field", entry.field.as_str())
    obj.set_string("before", entry.before.as_str())
    obj.set_string("after", entry.after.as_str())
    obj.set_string("detail", entry.detail.as_str())
    return obj


public function trace_log_to_json(trace: TraceLog) -> json.JsonValue:
    var array_value = json.make_array()
    var index: ptr_uint = 0
    while index < trace.events.len():
        let item = trace.events.get(index) else:
            break
        array_value.push(trace_event_to_json(unsafe: read(item)))
        index += 1
    return array_value


extending DomainEvent:
    public editable function release() -> void:
        this.kind.release()
        this.payload.release()


extending DomainEventQueue:
    public static function create(max_batch: ptr_uint) -> DomainEventQueue:
        return DomainEventQueue(
            pending = vec.Vec[DomainEvent].create(),
            next_sequence = 1,
            max_batch = max_batch,
        )

    public editable function release() -> void:
        var index: ptr_uint = 0
        while index < this.pending.len():
            let item = this.pending.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.pending.release()

    public editable function enqueue(tick: long, kind: str, payload: str, cause_sequence: long) -> Result[long, bool]:
        if this.max_batch > 0 and this.pending.len() >= this.max_batch:
            return Result[long, bool].failure(error = true)
        let sequence = this.next_sequence
        this.next_sequence += 1
        this.pending.push(DomainEvent(
            sequence = sequence,
            tick = tick,
            kind = string.String.from_str(kind),
            payload = string.String.from_str(payload),
            cause_sequence = cause_sequence,
        ))
        return Result[long, bool].success(value = sequence)

    public editable function publish() -> vec.Vec[DomainEvent]:
        var batch = this.pending
        this.pending = vec.Vec[DomainEvent].create()
        return batch

    public function pending_count() -> ptr_uint:
        return this.pending.len()


public function release_domain_events(batch: ref[vec.Vec[DomainEvent]]) -> void:
    var index: ptr_uint = 0
    while index < batch.len():
        let item = batch.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    batch.release()
