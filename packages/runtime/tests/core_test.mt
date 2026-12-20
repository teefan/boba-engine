import std.math as math
import std.string as string
import std.vec as vec
import boba.runtime.events as events
import boba.runtime.rng as rng
import boba.runtime.schedule as schedule
import boba.runtime.transform as transform

@[test]
function test_rng_replay_state() -> void:
    var first = rng.rng_from_seed(42ul)
    let a = first.next_uint()
    let b = first.next_uint()
    let state = first.state()
    let increment = first.increment()
    let c = first.next_uint()
    var second = rng.rng_from_seed(42ul)
    expect_eq(second.next_uint(), a)
    expect_eq(second.next_uint(), b)
    second.restore(state, increment)
    expect_eq(second.next_uint(), c)
    expect_eq(first.algorithm_version(), "pcg32-v1")

@[test]
function test_transform_compose_and_keep_world_math() -> void:
    let parent = transform.Transform2D(x = 10.0, y = 5.0, rotation = 0.0, scale_x = 2.0, scale_y = 2.0)
    let child = transform.Transform2D(x = 3.0, y = 4.0, rotation = 0.0, scale_x = 1.0, scale_y = 1.0)
    let world = transform.affine_compose(transform.transform_to_affine(parent), transform.transform_to_affine(child))
    let point = transform.affine_transform_point(world, 0.0, 0.0)
    expect(math.abs(point[0] - 16.0) < 0.0001)
    expect(math.abs(point[1] - 13.0) < 0.0001)
    let waited = transform.affine_inverse(world) else:
        expect(false, "world should invert")
        return
    let local = transform.affine_decompose(waited) else:
        expect(false, "inverse should decompose")
        return
    let back = transform.affine_compose(world, transform.transform_to_affine(local))
    let origin = transform.affine_transform_point(back, 0.0, 0.0)
    expect(math.abs(origin[0]) < 0.0001)
    expect(math.abs(origin[1]) < 0.0001)
    let shear = transform.Affine2D(a = 1.0, b = 0.0, c = 1.0, d = 1.0, tx = 0.0, ty = 0.0)
    match transform.affine_decompose(shear):
        Option.some:
            expect(false, "shear must not decompose")
        Option.none:
            pass

function order_names(order: vec.Vec[string.String]) -> string.String:
    var joined = string.String.create()
    var index: ptr_uint = 0
    while index < order.len():
        let item = order.get(index) else:
            break
        if index > 0:
            joined.append(",")
        joined.append(unsafe: read(item).as_str())
        index += 1
    return joined


@[test]
function test_schedule_order_and_cycle() -> void:
    var sched = schedule.Schedule.create()
    defer: sched.release()
    let after_a = array[str, 0]()
    let after_b = array[str, 1]("a")
    let after_c = array[str, 1]("a")
    let ok_a = sched.add_system("a", after_a.as_span())
    match ok_a:
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "a registration failed")
    let ok_b = sched.add_system("b", after_b.as_span())
    match ok_b:
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "b registration failed")
    let ok_c = sched.add_system("c", after_c.as_span())
    match ok_c:
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "c registration failed")
    let order_result = sched.build_order()
    match order_result:
        Result.success as payload:
            var order = payload.value
            defer:
                var oi: ptr_uint = 0
                while oi < order.len():
                    let orow = order.get(oi) else:
                        break
                    unsafe: read(orow).release()
                    oi += 1
                order.release()
            var joined = order_names(order)
            defer: joined.release()
            expect_eq(joined.as_str(), "a,b,c")
        Result.failure as failure:
            failure.error.release()
            expect(false, "order failed")
    var cyclic = schedule.Schedule.create()
    defer: cyclic.release()
    let ca = array[str, 1]("b")
    let cb = array[str, 1]("a")
    match cyclic.add_system("a", ca.as_span()):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "register a")
    match cyclic.add_system("b", cb.as_span()):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "register b")
    match cyclic.build_order():
        Result.success as payload:
            var order = payload.value
            order.release()
            expect(false, "cycle accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_SCHEDULE_CYCLE")
            failure.error.release()

@[test]
function test_trace_log_and_domain_queue() -> void:
    var log = events.TraceLog.create(2)
    defer: log.release()
    let first = log.record(1, "hero", "beetle", "strike", -1, "combat", "damage", "hp.current", "30", "20", "")
    let second = log.record(1, "beetle", "hero", "strike", first, "combat", "counterattack", "hp.current", "50", "20", "")
    let third = log.record(2, "hero", "beetle", "strike", -1, "combat", "damage", "hp.current", "20", "10", "")
    expect_eq(first, 1)
    expect_eq(second, 2)
    expect_eq(third, 3)
    expect_eq(log.len(), 2)
    expect_eq(log.dropped, 1)
    expect_eq(log.oldest_sequence(), 2)
    var queue = events.DomainEventQueue.create(4)
    defer: queue.release()
    match queue.enqueue(1, "damage", "5", 1):
        Result.success as seq:
            expect_eq(seq.value, 1)
        Result.failure:
            expect(false, "enqueue failed")
    match queue.enqueue(1, "counter", "3", 1):
        Result.success:
            pass
        Result.failure:
            expect(false, "enqueue failed")
    var batch = queue.publish()
    defer: events.release_domain_events(ref_of(batch))
    expect_eq(batch.len(), 2)
    expect_eq(queue.pending_count(), 0)
    match queue.enqueue(2, "next-boundary", "", 1):
        Result.success:
            pass
        Result.failure:
            expect(false, "second enqueue failed")
    expect_eq(queue.pending_count(), 1)
