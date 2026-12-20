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


extending ActionOutcome:
    public editable function release() -> void:
        this.code.release()
        this.message.release()


extending ValidationReport:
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


public function legal_action_ids(world: ref[world_mod.World]) -> vec.Vec[string.String]:
    var result = vec.Vec[string.String].create()
    if not outcome_for(world).equal("ongoing"):
        return result
    let courier = world.find_node("courier") else:
        return result
    match adapter.get_courier_input(world, courier):
        Result.success as payload:
            var input = payload.value
            let allowed = input.enabled
            input.display_label.release()
            if not allowed:
                return result
        Result.failure as failure:
            failure.error.release()
    let cell = grid_cell_for(world, courier) else:
        return result
    let basket = basket_for(world, courier) else:
        return result
    let progress = progress_for(world, courier) else:
        return result
    if cell.column < 2:
        result.push(string.String.from_str("move_right"))
    if cell.column > 0:
        result.push(string.String.from_str("move_left"))
    if cell.column == 1 and progress.apples_remaining > 0 and basket.count < basket.capacity:
        result.push(string.String.from_str("collect"))
    if cell.column == 2 and basket.count > 0:
        result.push(string.String.from_str("deliver"))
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
    let courier = world.find_node("courier") else:
        return reject("BOBA_MISSING_TARGET", "courier node missing")
    let rules_node = world.find_node("rules") else:
        return reject("BOBA_MISSING_TARGET", "rules node missing")
    let early_progress = progress_for(world, courier) else:
        return reject("BOBA_MISSING_TARGET", "DeliveryProgress component missing")
    let early_rules = rules_for(world, rules_node) else:
        return reject("BOBA_MISSING_TARGET", "OrchardRules component missing")
    if early_progress.delivered >= early_rules.quota or world.tick > long<-early_rules.deadline:
        return reject("BOBA_TERMINAL_ACTION", "the orchard run is already over")
    var input_enabled = true
    match adapter.get_courier_input(world, courier):
        Result.success as payload:
            var input = payload.value
            input_enabled = input.enabled
            input.display_label.release()
        Result.failure as failure:
            failure.error.release()
            return reject("BOBA_MISSING_TARGET", "CourierInput component missing")
    if not input_enabled:
        return reject("BOBA_DISABLED", "courier input is disabled")
    let cell = grid_cell_for(world, courier) else:
        return reject("BOBA_MISSING_TARGET", "GridCell component missing")
    let basket = basket_for(world, courier) else:
        return reject("BOBA_MISSING_TARGET", "Basket component missing")
    let progress = progress_for(world, courier) else:
        return reject("BOBA_MISSING_TARGET", "DeliveryProgress component missing")
    let _ = rules_for(world, rules_node) else:
        return reject("BOBA_MISSING_TARGET", "OrchardRules component missing")
    if action_id.equal("move_right"):
        if cell.column >= 2:
            return reject("BOBA_ACTION_ILLEGAL", "cannot move right outside the lane")
        let action_seq = world.record_event("courier", courier, action_id, -1, "rules", "action", "", "", "", "")
        let cause = world_mod.MutationCause(actor = "courier", source_action = action_id, system = "movement", parent_sequence = action_seq)
        match world.mutate_int_field(courier, "orchard.grid_cell", "grid.column", long<-cell.column + 1, cause):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
                return reject("BOBA_INTERNAL", "could not move courier")
        let _ = world.record_event("world", courier, action_id, action_seq, "rules", "outcome", "", "", "", outcome_for(world))
        return accept()
    if action_id.equal("move_left"):
        if cell.column <= 0:
            return reject("BOBA_ACTION_ILLEGAL", "cannot move left outside the lane")
        let action_seq = world.record_event("courier", courier, action_id, -1, "rules", "action", "", "", "", "")
        let cause = world_mod.MutationCause(actor = "courier", source_action = action_id, system = "movement", parent_sequence = action_seq)
        match world.mutate_int_field(courier, "orchard.grid_cell", "grid.column", long<-cell.column - 1, cause):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
                return reject("BOBA_INTERNAL", "could not move courier")
        let _ = world.record_event("world", courier, action_id, action_seq, "rules", "outcome", "", "", "", outcome_for(world))
        return accept()
    if action_id.equal("collect"):
        if cell.column != 1:
            return reject("BOBA_ACTION_ILLEGAL", "collect is only legal at cell one")
        if progress.apples_remaining <= 0:
            return reject("BOBA_ACTION_ILLEGAL", "no apples remain at cell one")
        if basket.count >= basket.capacity:
            return reject("BOBA_ACTION_ILLEGAL", "basket is full")
        var take = basket.capacity - basket.count
        if take > progress.apples_remaining:
            take = progress.apples_remaining
        let action_seq = world.record_event("courier", courier, action_id, -1, "rules", "action", "", "", "", "")
        let basket_cause = world_mod.MutationCause(actor = "courier", source_action = action_id, system = "collect", parent_sequence = action_seq)
        var parent_seq = action_seq
        match world.mutate_int_field(courier, "orchard.basket", "basket.count", long<-basket.count + take, basket_cause):
            Result.success as mutation:
                parent_seq = mutation.value.event_sequence
            Result.failure as failure:
                failure.error.release()
                return reject("BOBA_INTERNAL", "could not update basket")
        let progress_cause = world_mod.MutationCause(actor = "courier", source_action = action_id, system = "collect", parent_sequence = parent_seq)
        match world.mutate_int_field(courier, "orchard.delivery_progress", "progress.apples_remaining", long<-progress.apples_remaining - take, progress_cause):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
                return reject("BOBA_INTERNAL", "could not update orchard cell")
        let _ = world.record_event("world", courier, action_id, parent_seq, "rules", "outcome", "", "", "", outcome_for(world))
        return accept()
    if action_id.equal("deliver"):
        if cell.column != 2:
            return reject("BOBA_ACTION_ILLEGAL", "deliver is only legal at the depot")
        if basket.count <= 0:
            return reject("BOBA_ACTION_ILLEGAL", "basket is empty")
        let action_seq = world.record_event("courier", courier, action_id, -1, "rules", "action", "", "", "", "")
        let progress_cause = world_mod.MutationCause(actor = "courier", source_action = action_id, system = "deliver", parent_sequence = action_seq)
        var parent_seq = action_seq
        match world.mutate_int_field(courier, "orchard.delivery_progress", "progress.delivered", long<-progress.delivered + basket.count, progress_cause):
            Result.success as mutation:
                parent_seq = mutation.value.event_sequence
            Result.failure as failure:
                failure.error.release()
                return reject("BOBA_INTERNAL", "could not update delivery progress")
        let basket_cause = world_mod.MutationCause(actor = "courier", source_action = action_id, system = "deliver", parent_sequence = parent_seq)
        match world.mutate_int_field(courier, "orchard.basket", "basket.count", 0, basket_cause):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
                return reject("BOBA_INTERNAL", "could not empty basket")
        let _ = world.record_event("world", courier, action_id, parent_seq, "rules", "outcome", "", "", "", outcome_for(world))
        return accept()
    return reject("BOBA_UNKNOWN_ACTION", "unknown action")
