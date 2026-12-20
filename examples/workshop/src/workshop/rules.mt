## Workshop crafting rules: inventory, sequential production queue, deterministic ticks.

import std.string as string
import std.vec as vec

import boba.runtime.errors as errors
import boba.runtime.world as world_mod
import workshop.generated_adapter as adapter
import workshop.schema as game_schema


public const RULES_VERSION: str = "workshop-rules-v1"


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


function station_for(world: ref[world_mod.World]) -> Option[world_mod.NodeHandle]:
    return world.find_node("station")


function station_state(world: ref[world_mod.World], node: world_mod.NodeHandle) -> Option[game_schema.Station]:
    match adapter.get_station(world, node):
        Result.success as payload:
            return Option[game_schema.Station].some(value = payload.value)
        Result.failure as failure:
            failure.error.release()
            return Option[game_schema.Station].none()


function inventory_state(world: ref[world_mod.World], node: world_mod.NodeHandle) -> Option[game_schema.Inventory]:
    match adapter.get_inventory(world, node):
        Result.success as payload:
            return Option[game_schema.Inventory].some(value = payload.value)
        Result.failure as failure:
            failure.error.release()
            return Option[game_schema.Inventory].none()


function recipe_state(world: ref[world_mod.World], node: world_mod.NodeHandle) -> Option[game_schema.Recipe]:
    match adapter.get_recipe(world, node):
        Result.success as payload:
            return Option[game_schema.Recipe].some(value = payload.value)
        Result.failure as failure:
            failure.error.release()
            return Option[game_schema.Recipe].none()


function queue_state(world: ref[world_mod.World], node: world_mod.NodeHandle) -> Option[game_schema.ProductionQueue]:
    match adapter.get_production_queue(world, node):
        Result.success as payload:
            return Option[game_schema.ProductionQueue].some(value = payload.value)
        Result.failure as failure:
            failure.error.release()
            return Option[game_schema.ProductionQueue].none()


public function outcome_for(world: ref[world_mod.World]) -> str:
    let node = station_for(world) else:
        return "invalid"
    let station = station_state(world, node) else:
        return "invalid"
    if not station.enabled:
        return "disabled"
    let queue = queue_state(world, node) else:
        return "invalid"
    if queue.active or queue.pending > 0:
        return "crafting"
    return "idle"


public function legal_action_ids(world: ref[world_mod.World]) -> vec.Vec[string.String]:
    var result = vec.Vec[string.String].create()
    let node = station_for(world) else:
        return result
    let station = station_state(world, node) else:
        return result
    result.push(string.String.from_str("AddMaterial"))
    if not station.enabled:
        return result
    let inventory = inventory_state(world, node) else:
        return result
    let recipe = recipe_state(world, node) else:
        return result
    let queue = queue_state(world, node) else:
        return result
    if inventory.wood >= recipe.wood_cost and (not queue.active or queue.pending < 10):
        result.push(string.String.from_str("StartCraft"))
    if queue.active:
        result.push(string.String.from_str("AdvanceTick"))
        result.push(string.String.from_str("CancelCraft"))
    return result


public function validate_world(world: ref[world_mod.World]) -> ValidationReport:
    let node = station_for(world) else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("station node missing"))
    let station = station_state(world, node) else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("Station component missing"))
    let inventory = inventory_state(world, node) else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("Inventory component missing"))
    let recipe = recipe_state(world, node) else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("Recipe component missing"))
    let queue = queue_state(world, node) else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("ProductionQueue component missing"))
    if inventory.wood < 0 or inventory.planks < 0:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("inventory quantities cannot be negative"))
    if recipe.wood_cost <= 0 or recipe.duration_ticks <= 0 or recipe.output_planks <= 0:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("recipe values must be positive"))
    if queue.pending < 0 or queue.remaining_ticks < 0:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("production counters cannot be negative"))
    if queue.active and queue.remaining_ticks <= 0:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("active craft requires positive remaining ticks"))
    if not queue.active and (queue.remaining_ticks != 0 or queue.pending != 0):
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("idle station cannot have pending progress"))
    match adapter.validate_station(station):
        Result.failure as failure:
            var msg = string.String.from_str(failure.error.as_str())
            return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = msg)
        Result.success:
            pass
    match adapter.validate_inventory(inventory):
        Result.failure as failure:
            var msg = string.String.from_str(failure.error.as_str())
            return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = msg)
        Result.success:
            pass
    match adapter.validate_recipe(recipe):
        Result.failure as failure:
            var msg = string.String.from_str(failure.error.as_str())
            return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = msg)
        Result.success:
            pass
    match adapter.validate_production_queue(queue):
        Result.failure as failure:
            var msg = string.String.from_str(failure.error.as_str())
            return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = msg)
        Result.success:
            pass
    return ValidationReport(valid = true, code = string.String.create(), message = string.String.create())


public function apply_action(world: ref[world_mod.World], action_id: str) -> ActionOutcome:
    let node = station_for(world) else:
        return reject("BOBA_MISSING_TARGET", "station node missing")
    let station = station_state(world, node) else:
        return reject("BOBA_MISSING_TARGET", "Station component missing")
    let inventory = inventory_state(world, node) else:
        return reject("BOBA_MISSING_TARGET", "Inventory component missing")
    let recipe = recipe_state(world, node) else:
        return reject("BOBA_MISSING_TARGET", "Recipe component missing")
    let queue = queue_state(world, node) else:
        return reject("BOBA_MISSING_TARGET", "ProductionQueue component missing")
    if action_id.equal("AddMaterial"):
        if inventory.wood >= 99:
            return reject("BOBA_MATERIAL_CAP", "wood storage is full")
        let action_seq = world.record_event("station", node, action_id, -1, "crafting", "action", "", "", "", "")
        let updated_inventory = game_schema.Inventory(wood = inventory.wood + 1, planks = inventory.planks)
        match adapter.set_inventory(world, node, updated_inventory):
            Result.failure as failure:
                failure.error.release()
                return reject("BOBA_INTERNAL", "could not update inventory")
            Result.success:
                pass
        let _ = world.record_event("world", node, action_id, action_seq, "crafting", "outcome", "", "", "", outcome_for(world))
        return accept()
    if action_id.equal("StartCraft"):
        if not station.enabled:
            return reject("BOBA_STATION_DISABLED", "the station is disabled")
        if inventory.wood < recipe.wood_cost:
            return reject("BOBA_INSUFFICIENT_MATERIALS", "not enough wood for this recipe")
        if queue.active and queue.pending >= 10:
            return reject("BOBA_QUEUE_FULL", "the production queue is full")
        let action_seq = world.record_event("station", node, action_id, -1, "crafting", "action", "", "", "", "")
        let updated_inventory = game_schema.Inventory(wood = inventory.wood - recipe.wood_cost, planks = inventory.planks)
        match adapter.set_inventory(world, node, updated_inventory):
            Result.failure as failure:
                failure.error.release()
                return reject("BOBA_INTERNAL", "could not consume recipe materials")
            Result.success:
                pass
        var updated_queue = game_schema.ProductionQueue(
            active = true,
            pending = queue.pending,
            remaining_ticks = recipe.duration_ticks,
        )
        if queue.active:
            updated_queue = game_schema.ProductionQueue(
                active = true,
                pending = queue.pending + 1,
                remaining_ticks = queue.remaining_ticks,
            )
        match adapter.set_production_queue(world, node, updated_queue):
            Result.failure as failure:
                failure.error.release()
                return reject("BOBA_INTERNAL", "could not update production queue")
            Result.success:
                pass
        let _ = world.record_event("world", node, action_id, action_seq, "crafting", "outcome", "", "", "", outcome_for(world))
        return accept()
    if action_id.equal("AdvanceTick"):
        if not station.enabled:
            return reject("BOBA_STATION_DISABLED", "the station is disabled")
        if not queue.active:
            return reject("BOBA_IDLE", "there is no active craft")
        let action_seq = world.record_event("station", node, action_id, -1, "tick", "action", "", "", "", "")
        let next_remaining = queue.remaining_ticks - 1
        var updated_inventory = game_schema.Inventory(wood = inventory.wood, planks = inventory.planks)
        var updated_queue = game_schema.ProductionQueue(active = true, pending = queue.pending, remaining_ticks = next_remaining)
        if next_remaining <= 0:
            if inventory.planks + recipe.output_planks > 99:
                return reject("BOBA_OUTPUT_CAP", "plank storage is full")
            updated_inventory = game_schema.Inventory(wood = inventory.wood, planks = inventory.planks + recipe.output_planks)
            if queue.pending > 0:
                updated_queue = game_schema.ProductionQueue(
                    active = true,
                    pending = queue.pending - 1,
                    remaining_ticks = recipe.duration_ticks,
                )
            else:
                updated_queue = game_schema.ProductionQueue(active = false, pending = 0, remaining_ticks = 0)
        match adapter.set_inventory(world, node, updated_inventory):
            Result.failure as failure:
                failure.error.release()
                return reject("BOBA_INTERNAL", "could not update inventory")
            Result.success:
                pass
        match adapter.set_production_queue(world, node, updated_queue):
            Result.failure as failure:
                failure.error.release()
                return reject("BOBA_INTERNAL", "could not update production queue")
            Result.success:
                pass
        let _ = world.record_event("world", node, action_id, action_seq, "tick", "outcome", "", "", "", outcome_for(world))
        return accept()
    if action_id.equal("CancelCraft"):
        if not station.enabled:
            return reject("BOBA_STATION_DISABLED", "the station is disabled")
        if not queue.active:
            return reject("BOBA_IDLE", "there is no active craft")
        let action_seq = world.record_event("station", node, action_id, -1, "crafting", "action", "", "", "", "")
        let cancelled = game_schema.ProductionQueue(active = false, pending = 0, remaining_ticks = 0)
        match adapter.set_production_queue(world, node, cancelled):
            Result.failure as failure:
                failure.error.release()
                return reject("BOBA_INTERNAL", "could not cancel production")
            Result.success:
                pass
        let _ = world.record_event("world", node, action_id, action_seq, "crafting", "outcome", "", "", "", outcome_for(world))
        return accept()
    return reject("BOBA_UNKNOWN_ACTION", "unknown action")
