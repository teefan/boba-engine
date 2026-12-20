## Orchard delivery rules: lane movement, apple collection, delivery, deadlines.

import std.string as string
import std.vec as vec

import boba.runtime.errors as errors
import boba.runtime.world as world_mod
import orchard.generated_adapter as adapter
import orchard.schema as game_schema


public const RULES_VERSION: str = "orchard-rules-v1"


public struct ActionOutcome:
    accepted: bool
    code: string.String
    message: string.String


public struct ValidationReport:
    valid: bool
    code: string.String
    message: string.String


struct ActionPlan:
    accepted: bool
    code: string.String
    message: string.String
    update_cell: bool
    cell: game_schema.GridCell
    update_basket: bool
    basket: game_schema.Basket
    update_progress: bool
    progress: game_schema.DeliveryProgress


extending ActionOutcome:
    public editable function release() -> void:
        this.code.release()
        this.message.release()


extending ValidationReport:
    public editable function release() -> void:
        this.code.release()
        this.message.release()


extending ActionPlan:
    public editable function release() -> void:
        this.code.release()
        this.message.release()


public function rules_version() -> str:
    return RULES_VERSION


function reject(code: str, message: str) -> ActionOutcome:
    return ActionOutcome(
        accepted = false,
        code = string.String.from_str(code),
        message = string.String.from_str(message),
    )


function accept() -> ActionOutcome:
    return ActionOutcome(
        accepted = true,
        code = string.String.create(),
        message = string.String.create(),
    )


function reject_plan(code: str, message: str) -> ActionPlan:
    return ActionPlan(
        accepted = false,
        code = string.String.from_str(code),
        message = string.String.from_str(message),
        update_cell = false,
        cell = game_schema.GridCell(column = 0, row = 0),
        update_basket = false,
        basket = game_schema.Basket(count = 0, capacity = 0),
        update_progress = false,
        progress = game_schema.DeliveryProgress(delivered = 0, apples_remaining = 0),
    )


function grid_cell_for(world: ref[world_mod.World], node: world_mod.NodeHandle) -> Option[game_schema.GridCell]:
    match adapter.get_grid_cell(world, node):
        Result.success as payload:
            return Option[game_schema.GridCell].some(value = payload.value)
        Result.failure as failure:
            failure.error.release()
            return Option[game_schema.GridCell].none()


function basket_for(world: ref[world_mod.World], node: world_mod.NodeHandle) -> Option[game_schema.Basket]:
    match adapter.get_basket(world, node):
        Result.success as payload:
            return Option[game_schema.Basket].some(value = payload.value)
        Result.failure as failure:
            failure.error.release()
            return Option[game_schema.Basket].none()


function progress_for(world: ref[world_mod.World], node: world_mod.NodeHandle) -> Option[game_schema.DeliveryProgress]:
    match adapter.get_delivery_progress(world, node):
        Result.success as payload:
            return Option[game_schema.DeliveryProgress].some(value = payload.value)
        Result.failure as failure:
            failure.error.release()
            return Option[game_schema.DeliveryProgress].none()


function rules_for(world: ref[world_mod.World], node: world_mod.NodeHandle) -> Option[game_schema.OrchardRules]:
    match adapter.get_orchard_rules(world, node):
        Result.success as payload:
            return Option[game_schema.OrchardRules].some(value = payload.value)
        Result.failure as failure:
            failure.error.release()
            return Option[game_schema.OrchardRules].none()


function validate_cell_value(
    value: game_schema.GridCell,
    failure_text: ref[string.String],
) -> bool:
    match adapter.validate_grid_cell(value):
        Result.success:
            return true
        Result.failure as failure:
            failure_text.clear()
            failure_text.append(failure.error.as_str())
            failure.error.release()
            return false


function validate_basket_value(
    value: game_schema.Basket,
    failure_text: ref[string.String],
) -> bool:
    match adapter.validate_basket(value):
        Result.success:
            return true
        Result.failure as failure:
            failure_text.clear()
            failure_text.append(failure.error.as_str())
            failure.error.release()
            return false


function validate_progress_value(
    value: game_schema.DeliveryProgress,
    failure_text: ref[string.String],
) -> bool:
    match adapter.validate_delivery_progress(value):
        Result.success:
            return true
        Result.failure as failure:
            failure_text.clear()
            failure_text.append(failure.error.as_str())
            failure.error.release()
            return false


public function outcome_for(world: ref[world_mod.World]) -> str:
    let courier = world.find_node("courier") else:
        return "invalid"
    let rules_node = world.find_node("rules") else:
        return "invalid"
    let progress = progress_for(world, courier) else:
        return "invalid"
    let rules = rules_for(world, rules_node) else:
        return "invalid"
    if progress.delivered >= rules.quota:
        return "victory"
    if world.tick >= long<-rules.deadline:
        return "defeat"
    return "ongoing"


function plan_action(world: ref[world_mod.World], action_id: str, action_tick: long) -> ActionPlan:
    let courier = world.find_node("courier") else:
        return reject_plan("BOBA_MISSING_TARGET", "courier node missing")
    let rules_node = world.find_node("rules") else:
        return reject_plan("BOBA_MISSING_TARGET", "rules node missing")
    let early_progress = progress_for(world, courier) else:
        return reject_plan("BOBA_MISSING_TARGET", "DeliveryProgress component missing")
    let early_rules = rules_for(world, rules_node) else:
        return reject_plan("BOBA_MISSING_TARGET", "OrchardRules component missing")
    if early_progress.delivered >= early_rules.quota or action_tick > long<-early_rules.deadline:
        return reject_plan("BOBA_TERMINAL_ACTION", "the orchard run is already over")
    var input_enabled = true
    match adapter.get_courier_input(world, courier):
        Result.success as payload:
            var input = payload.value
            input_enabled = input.enabled
            input.display_label.release()
        Result.failure as failure:
            failure.error.release()
            return reject_plan("BOBA_MISSING_TARGET", "CourierInput component missing")
    if not input_enabled:
        return reject_plan("BOBA_DISABLED", "courier input is disabled")
    let cell = grid_cell_for(world, courier) else:
        return reject_plan("BOBA_MISSING_TARGET", "GridCell component missing")
    let basket = basket_for(world, courier) else:
        return reject_plan("BOBA_MISSING_TARGET", "Basket component missing")
    let progress = progress_for(world, courier) else:
        return reject_plan("BOBA_MISSING_TARGET", "DeliveryProgress component missing")
    let rules = rules_for(world, rules_node) else:
        return reject_plan("BOBA_MISSING_TARGET", "OrchardRules component missing")
    var failure_text = string.String.create()
    defer: failure_text.release()
    if action_id.equal("move_right"):
        if cell.column >= 2:
            return reject_plan("BOBA_ACTION_ILLEGAL", "cannot move right outside the lane")
        let proposed_cell = game_schema.GridCell(column = cell.column + 1, row = cell.row)
        if not validate_cell_value(proposed_cell, ref_of(failure_text)):
            return reject_plan("BOBA_INVARIANT", failure_text.as_str())
        return ActionPlan(
            accepted = true,
            code = string.String.create(),
            message = string.String.create(),
            update_cell = true,
            cell = proposed_cell,
            update_basket = false,
            basket = basket,
            update_progress = false,
            progress = progress,
        )
    if action_id.equal("move_left"):
        if cell.column <= 0:
            return reject_plan("BOBA_ACTION_ILLEGAL", "cannot move left outside the lane")
        let proposed_cell = game_schema.GridCell(column = cell.column - 1, row = cell.row)
        if not validate_cell_value(proposed_cell, ref_of(failure_text)):
            return reject_plan("BOBA_INVARIANT", failure_text.as_str())
        return ActionPlan(
            accepted = true,
            code = string.String.create(),
            message = string.String.create(),
            update_cell = true,
            cell = proposed_cell,
            update_basket = false,
            basket = basket,
            update_progress = false,
            progress = progress,
        )
    if action_id.equal("collect"):
        if cell.column != 1:
            return reject_plan("BOBA_ACTION_ILLEGAL", "collect is only legal at cell one")
        if progress.apples_remaining <= 0:
            return reject_plan("BOBA_ACTION_ILLEGAL", "no apples remain at cell one")
        if basket.count >= basket.capacity:
            return reject_plan("BOBA_ACTION_ILLEGAL", "basket is full")
        var take = basket.capacity - basket.count
        if take > progress.apples_remaining:
            take = progress.apples_remaining
        let proposed_basket = game_schema.Basket(
            count = basket.count + take,
            capacity = basket.capacity,
        )
        let proposed_progress = game_schema.DeliveryProgress(
            delivered = progress.delivered,
            apples_remaining = progress.apples_remaining - take,
        )
        if not validate_basket_value(proposed_basket, ref_of(failure_text)):
            return reject_plan("BOBA_INVARIANT", failure_text.as_str())
        if not validate_progress_value(proposed_progress, ref_of(failure_text)):
            return reject_plan("BOBA_INVARIANT", failure_text.as_str())
        return ActionPlan(
            accepted = true,
            code = string.String.create(),
            message = string.String.create(),
            update_cell = false,
            cell = cell,
            update_basket = true,
            basket = proposed_basket,
            update_progress = true,
            progress = proposed_progress,
        )
    if action_id.equal("deliver"):
        if cell.column != 2:
            return reject_plan("BOBA_ACTION_ILLEGAL", "deliver is only legal at the depot")
        if basket.count <= 0:
            return reject_plan("BOBA_ACTION_ILLEGAL", "basket is empty")
        let proposed_progress = game_schema.DeliveryProgress(
            delivered = progress.delivered + basket.count,
            apples_remaining = progress.apples_remaining,
        )
        let proposed_basket = game_schema.Basket(
            count = 0,
            capacity = basket.capacity,
        )
        if not validate_progress_value(proposed_progress, ref_of(failure_text)):
            return reject_plan("BOBA_INVARIANT", failure_text.as_str())
        if not validate_basket_value(proposed_basket, ref_of(failure_text)):
            return reject_plan("BOBA_INVARIANT", failure_text.as_str())
        if rules.quota <= 0 or rules.deadline <= 0:
            return reject_plan("BOBA_INVARIANT", "quota and deadline must be positive")
        return ActionPlan(
            accepted = true,
            code = string.String.create(),
            message = string.String.create(),
            update_cell = false,
            cell = cell,
            update_basket = true,
            basket = proposed_basket,
            update_progress = true,
            progress = proposed_progress,
        )
    return reject_plan("BOBA_UNKNOWN_ACTION", "unknown action")


public function legal_action_ids(world: ref[world_mod.World]) -> vec.Vec[string.String]:
    var result = vec.Vec[string.String].create()
    let candidates = array[str, 4]("move_right", "move_left", "collect", "deliver")
    var index: ptr_uint = 0
    while index < 4:
        var plan = plan_action(world, candidates[index], world.tick + 1)
        if plan.accepted:
            result.push(string.String.from_str(candidates[index]))
        plan.release()
        index += 1
    return result


public function validate_world(world: ref[world_mod.World]) -> ValidationReport:
    let courier = world.find_node("courier") else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("courier node missing"))
    let rules_node = world.find_node("rules") else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("rules node missing"))
    let cell = grid_cell_for(world, courier) else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("GridCell component missing"))
    let basket = basket_for(world, courier) else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("Basket component missing"))
    let progress = progress_for(world, courier) else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("DeliveryProgress component missing"))
    let rules = rules_for(world, rules_node) else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("OrchardRules component missing"))
    var input_ok = true
    match adapter.get_courier_input(world, courier):
        Result.success as payload:
            var input = payload.value
            input.display_label.release()
        Result.failure as failure:
            failure.error.release()
            input_ok = false
    if not input_ok:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("CourierInput component missing"))
    if cell.column < 0 or cell.column > 2 or cell.row != 0:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("courier is outside the three-cell lane"))
    if basket.capacity <= 0 or basket.count < 0 or basket.count > basket.capacity:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("basket count must stay between zero and capacity"))
    if rules.quota <= 0 or rules.deadline <= 0:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("quota and deadline must be positive"))
    if progress.delivered < 0 or progress.apples_remaining < 0:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("delivery progress must not be negative"))
    return ValidationReport(valid = true, code = string.String.create(), message = string.String.create())


public function apply_action(world: ref[world_mod.World], action_id: str) -> ActionOutcome:
    var plan = plan_action(world, action_id, world.tick)
    if not plan.accepted:
        var rejected = reject(plan.code.as_str(), plan.message.as_str())
        plan.release()
        return rejected
    let courier = world.find_node("courier") else:
        plan.release()
        return reject("BOBA_MISSING_TARGET", "courier node missing")
    if action_id.equal("move_right") or action_id.equal("move_left"):
        let action_seq = world.record_event("courier", courier, action_id, -1, "rules", "action", "", "", "", "")
        let cause = world_mod.MutationCause(actor = "courier", source_action = action_id, system = "movement", parent_sequence = action_seq)
        match world.mutate_int_field(courier, "orchard.grid_cell", "grid.column", long<-plan.cell.column, cause):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
                plan.release()
                return reject("BOBA_INTERNAL", "could not move courier")
        let _ = world.record_event("world", courier, action_id, action_seq, "rules", "outcome", "", "", "", outcome_for(world))
        plan.release()
        return accept()
    if action_id.equal("collect"):
        let action_seq = world.record_event("courier", courier, action_id, -1, "rules", "action", "", "", "", "")
        let basket_cause = world_mod.MutationCause(actor = "courier", source_action = action_id, system = "collect", parent_sequence = action_seq)
        var parent_seq = action_seq
        match world.mutate_int_field(courier, "orchard.basket", "basket.count", long<-plan.basket.count, basket_cause):
            Result.success as mutation:
                parent_seq = mutation.value.event_sequence
            Result.failure as failure:
                failure.error.release()
                plan.release()
                return reject("BOBA_INTERNAL", "could not update basket")
        let progress_cause = world_mod.MutationCause(actor = "courier", source_action = action_id, system = "collect", parent_sequence = parent_seq)
        match world.mutate_int_field(courier, "orchard.delivery_progress", "progress.apples_remaining", long<-plan.progress.apples_remaining, progress_cause):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
                plan.release()
                return reject("BOBA_INTERNAL", "could not update orchard cell")
        let _ = world.record_event("world", courier, action_id, parent_seq, "rules", "outcome", "", "", "", outcome_for(world))
        plan.release()
        return accept()
    if action_id.equal("deliver"):
        let action_seq = world.record_event("courier", courier, action_id, -1, "rules", "action", "", "", "", "")
        let progress_cause = world_mod.MutationCause(actor = "courier", source_action = action_id, system = "deliver", parent_sequence = action_seq)
        var parent_seq = action_seq
        match world.mutate_int_field(courier, "orchard.delivery_progress", "progress.delivered", long<-plan.progress.delivered, progress_cause):
            Result.success as mutation:
                parent_seq = mutation.value.event_sequence
            Result.failure as failure:
                failure.error.release()
                plan.release()
                return reject("BOBA_INTERNAL", "could not update delivery progress")
        let basket_cause = world_mod.MutationCause(actor = "courier", source_action = action_id, system = "deliver", parent_sequence = parent_seq)
        match world.mutate_int_field(courier, "orchard.basket", "basket.count", 0, basket_cause):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
                plan.release()
                return reject("BOBA_INTERNAL", "could not empty basket")
        let _ = world.record_event("world", courier, action_id, parent_seq, "rules", "outcome", "", "", "", outcome_for(world))
        plan.release()
        return accept()
    plan.release()
    return reject("BOBA_UNKNOWN_ACTION", "unknown action")
