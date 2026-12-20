## Workshop crafting rules: inventory, sequential production queue, deterministic ticks.

import std.string as string
import std.vec as vec

import boba.runtime.errors as errors
import boba.runtime.value as value_mod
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


struct ActionPlan:
    accepted: bool
    code: string.String
    message: string.String
    update_inventory: bool
    inventory: game_schema.Inventory
    update_queue: bool
    queue: game_schema.ProductionQueue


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
        update_inventory = false,
        inventory = game_schema.Inventory(wood = 0, planks = 0),
        update_queue = false,
        queue = game_schema.ProductionQueue(active = false, pending = 0, remaining_ticks = 0),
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


function binding_state(world: ref[world_mod.World], node: world_mod.NodeHandle) -> Option[game_schema.RecipeBinding]:
    match adapter.get_recipe_binding(world, node):
        Result.success as payload:
            return Option[game_schema.RecipeBinding].some(value = payload.value)
        Result.failure as failure:
            failure.error.release()
            return Option[game_schema.RecipeBinding].none()


function binding_recipe_int_field(
    world: ref[world_mod.World],
    asset_id: str,
    field_id: str,
    failure_code: ref[string.String],
    failure_message: ref[string.String],
) -> Option[long]:
    match world.get_resource_field_value(asset_id, "workshop.recipe_definition", field_id):
        Result.success as payload:
            var value = payload.value
            if value.kind != value_mod.FieldKind.integer:
                failure_code.clear()
                failure_code.append("BOBA_RESOURCE_WRONG_TYPE")
                failure_message.clear()
                failure_message.append("recipe field does not have integer type")
                value.release()
                return Option[long].none()
            let number = value.int_value
            value.release()
            return Option[long].some(value = number)
        Result.failure as failure:
            failure_code.clear()
            failure_code.append(failure.error.code.as_str())
            failure_message.clear()
            failure_message.append(failure.error.message.as_str())
            failure.error.release()
            return Option[long].none()


function recipe_from_binding(
    world: ref[world_mod.World],
    binding: game_schema.RecipeBinding,
    failure_code: ref[string.String],
    failure_message: ref[string.String],
) -> Option[game_schema.Recipe]:
    if binding.recipe.len == 0:
        failure_code.clear()
        failure_code.append("BOBA_RESOURCE_MISSING_REFERENCE")
        failure_message.clear()
        failure_message.append("recipe binding has an empty asset reference")
        return Option[game_schema.Recipe].none()
    let wood = binding_recipe_int_field(
        world, binding.recipe.as_str(), "recipe.wood_cost", failure_code, failure_message,
    ) else:
        return Option[game_schema.Recipe].none()
    let duration = binding_recipe_int_field(
        world, binding.recipe.as_str(), "recipe.duration_ticks", failure_code, failure_message,
    ) else:
        return Option[game_schema.Recipe].none()
    let output = binding_recipe_int_field(
        world, binding.recipe.as_str(), "recipe.output_planks", failure_code, failure_message,
    ) else:
        return Option[game_schema.Recipe].none()
    return Option[game_schema.Recipe].some(value = game_schema.Recipe(
        wood_cost = int<-wood,
        duration_ticks = int<-duration,
        output_planks = int<-output,
    ))


function resolve_station_recipe(
    world: ref[world_mod.World],
    node: world_mod.NodeHandle,
    failure_code: ref[string.String],
    failure_message: ref[string.String],
) -> Option[game_schema.Recipe]:
    let inline_opt = recipe_state(world, node)
    let binding_opt = binding_state(world, node)
    var has_inline = false
    var inline_recipe: game_schema.Recipe
    match inline_opt:
        Option.some as value:
            has_inline = true
            inline_recipe = value.value
        Option.none:
            pass
    var has_binding = false
    var binding_recipe: game_schema.RecipeBinding
    match binding_opt:
        Option.some as value:
            has_binding = true
            binding_recipe = value.value
        Option.none:
            pass
    if has_inline and has_binding:
        failure_code.clear()
        failure_code.append("BOBA_AMBIGUOUS_RECIPE_SOURCE")
        failure_message.clear()
        failure_message.append("station contains both inline Recipe and RecipeBinding")
        return Option[game_schema.Recipe].none()
    if has_inline:
        return Option[game_schema.Recipe].some(value = inline_recipe)
    if has_binding:
        return recipe_from_binding(world, binding_recipe, failure_code, failure_message)
    failure_code.clear()
    failure_code.append("BOBA_MISSING_RECIPE_BINDING")
    failure_message.clear()
    failure_message.append("station requires either Recipe or RecipeBinding")
    return Option[game_schema.Recipe].none()


function queue_state(world: ref[world_mod.World], node: world_mod.NodeHandle) -> Option[game_schema.ProductionQueue]:
    match adapter.get_production_queue(world, node):
        Result.success as payload:
            return Option[game_schema.ProductionQueue].some(value = payload.value)
        Result.failure as failure:
            failure.error.release()
            return Option[game_schema.ProductionQueue].none()


function validate_inventory_value(
    value: game_schema.Inventory,
    failure_text: ref[string.String],
) -> bool:
    match adapter.validate_inventory(value):
        Result.success:
            return true
        Result.failure as failure:
            failure_text.clear()
            failure_text.append(failure.error.as_str())
            failure.error.release()
            return false


function validate_queue_value(
    value: game_schema.ProductionQueue,
    failure_text: ref[string.String],
) -> bool:
    match adapter.validate_production_queue(value):
        Result.success:
            return true
        Result.failure as failure:
            failure_text.clear()
            failure_text.append(failure.error.as_str())
            failure.error.release()
            return false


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


function plan_action(world: ref[world_mod.World], action_id: str) -> ActionPlan:
    let node = station_for(world) else:
        return reject_plan("BOBA_MISSING_TARGET", "station node missing")
    let station = station_state(world, node) else:
        return reject_plan("BOBA_MISSING_TARGET", "Station component missing")
    let inventory = inventory_state(world, node) else:
        return reject_plan("BOBA_MISSING_TARGET", "Inventory component missing")
    var recipe_code = string.String.create()
    defer: recipe_code.release()
    var recipe_message = string.String.create()
    defer: recipe_message.release()
    let recipe = resolve_station_recipe(
        world, node, ref_of(recipe_code), ref_of(recipe_message),
    ) else:
        return reject_plan(recipe_code.as_str(), recipe_message.as_str())
    let queue = queue_state(world, node) else:
        return reject_plan("BOBA_MISSING_TARGET", "ProductionQueue component missing")
    var failure_text = string.String.create()
    defer: failure_text.release()
    if action_id.equal("AddMaterial"):
        if not station.enabled:
            return reject_plan("BOBA_STATION_DISABLED", "the station is disabled")
        if inventory.wood >= 99:
            return reject_plan("BOBA_MATERIAL_CAP", "wood storage is full")
        let proposed_inventory = game_schema.Inventory(
            wood = inventory.wood + 1,
            planks = inventory.planks,
        )
        if not validate_inventory_value(proposed_inventory, ref_of(failure_text)):
            return reject_plan("BOBA_INVARIANT", failure_text.as_str())
        return ActionPlan(
            accepted = true,
            code = string.String.create(),
            message = string.String.create(),
            update_inventory = true,
            inventory = proposed_inventory,
            update_queue = false,
            queue = queue,
        )
    if action_id.equal("StartCraft"):
        if not station.enabled:
            return reject_plan("BOBA_STATION_DISABLED", "the station is disabled")
        if inventory.wood < recipe.wood_cost:
            return reject_plan("BOBA_INSUFFICIENT_MATERIALS", "not enough wood for this recipe")
        if queue.active and queue.pending >= 10:
            return reject_plan("BOBA_QUEUE_FULL", "the production queue is full")
        let proposed_inventory = game_schema.Inventory(
            wood = inventory.wood - recipe.wood_cost,
            planks = inventory.planks,
        )
        var proposed_queue = game_schema.ProductionQueue(
            active = true,
            pending = 0,
            remaining_ticks = recipe.duration_ticks,
        )
        if queue.active:
            proposed_queue = game_schema.ProductionQueue(
                active = true,
                pending = queue.pending + 1,
                remaining_ticks = queue.remaining_ticks,
            )
        if not validate_inventory_value(proposed_inventory, ref_of(failure_text)):
            return reject_plan("BOBA_INVARIANT", failure_text.as_str())
        if not validate_queue_value(proposed_queue, ref_of(failure_text)):
            return reject_plan("BOBA_INVARIANT", failure_text.as_str())
        return ActionPlan(
            accepted = true,
            code = string.String.create(),
            message = string.String.create(),
            update_inventory = true,
            inventory = proposed_inventory,
            update_queue = true,
            queue = proposed_queue,
        )
    if action_id.equal("AdvanceTick"):
        if not station.enabled:
            return reject_plan("BOBA_STATION_DISABLED", "the station is disabled")
        if not queue.active:
            return reject_plan("BOBA_IDLE", "there is no active craft")
        let next_remaining = queue.remaining_ticks - 1
        var proposed_inventory = game_schema.Inventory(
            wood = inventory.wood,
            planks = inventory.planks,
        )
        var proposed_queue = game_schema.ProductionQueue(
            active = true,
            pending = queue.pending,
            remaining_ticks = next_remaining,
        )
        if next_remaining <= 0:
            if inventory.planks + recipe.output_planks > 99:
                return reject_plan("BOBA_OUTPUT_CAP", "plank storage is full")
            proposed_inventory = game_schema.Inventory(
                wood = inventory.wood,
                planks = inventory.planks + recipe.output_planks,
            )
            if queue.pending > 0:
                proposed_queue = game_schema.ProductionQueue(
                    active = true,
                    pending = queue.pending - 1,
                    remaining_ticks = recipe.duration_ticks,
                )
            else:
                proposed_queue = game_schema.ProductionQueue(
                    active = false,
                    pending = 0,
                    remaining_ticks = 0,
                )
        if not validate_inventory_value(proposed_inventory, ref_of(failure_text)):
            return reject_plan("BOBA_INVARIANT", failure_text.as_str())
        if not validate_queue_value(proposed_queue, ref_of(failure_text)):
            return reject_plan("BOBA_INVARIANT", failure_text.as_str())
        return ActionPlan(
            accepted = true,
            code = string.String.create(),
            message = string.String.create(),
            update_inventory = true,
            inventory = proposed_inventory,
            update_queue = true,
            queue = proposed_queue,
        )
    if action_id.equal("CancelCraft"):
        if not station.enabled:
            return reject_plan("BOBA_STATION_DISABLED", "the station is disabled")
        if not queue.active:
            return reject_plan("BOBA_IDLE", "there is no active craft")
        let proposed_queue = game_schema.ProductionQueue(
            active = false,
            pending = 0,
            remaining_ticks = 0,
        )
        if not validate_queue_value(proposed_queue, ref_of(failure_text)):
            return reject_plan("BOBA_INVARIANT", failure_text.as_str())
        return ActionPlan(
            accepted = true,
            code = string.String.create(),
            message = string.String.create(),
            update_inventory = false,
            inventory = inventory,
            update_queue = true,
            queue = proposed_queue,
        )
    return reject_plan("BOBA_UNKNOWN_ACTION", "unknown action")


public function legal_action_ids(world: ref[world_mod.World]) -> vec.Vec[string.String]:
    var result = vec.Vec[string.String].create()
    let candidates = array[str, 4]("AddMaterial", "StartCraft", "AdvanceTick", "CancelCraft")
    var index: ptr_uint = 0
    while index < 4:
        var plan = plan_action(world, candidates[index])
        if plan.accepted:
            result.push(string.String.from_str(candidates[index]))
        plan.release()
        index += 1
    return result


public function validate_world(world: ref[world_mod.World]) -> ValidationReport:
    let node = station_for(world) else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("station node missing"))
    let station = station_state(world, node) else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("Station component missing"))
    let inventory = inventory_state(world, node) else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("Inventory component missing"))
    var recipe_code = string.String.create()
    defer: recipe_code.release()
    var recipe_message = string.String.create()
    defer: recipe_message.release()
    let recipe = resolve_station_recipe(
        world, node, ref_of(recipe_code), ref_of(recipe_message),
    ) else:
        return ValidationReport(
            valid = false,
            code = string.String.from_str(recipe_code.as_str()),
            message = string.String.from_str(recipe_message.as_str()),
        )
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
            failure.error.release()
            return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = msg)
        Result.success:
            pass
    match adapter.validate_inventory(inventory):
        Result.failure as failure:
            var msg = string.String.from_str(failure.error.as_str())
            failure.error.release()
            return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = msg)
        Result.success:
            pass
    match adapter.validate_recipe(recipe):
        Result.failure as failure:
            var msg = string.String.from_str(failure.error.as_str())
            failure.error.release()
            return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = msg)
        Result.success:
            pass
    match adapter.validate_production_queue(queue):
        Result.failure as failure:
            var msg = string.String.from_str(failure.error.as_str())
            failure.error.release()
            return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = msg)
        Result.success:
            pass
    return ValidationReport(valid = true, code = string.String.create(), message = string.String.create())


public function apply_action(world: ref[world_mod.World], action_id: str) -> ActionOutcome:
    var plan = plan_action(world, action_id)
    if not plan.accepted:
        var rejected = reject(plan.code.as_str(), plan.message.as_str())
        plan.release()
        return rejected
    let node = station_for(world) else:
        plan.release()
        return reject("BOBA_MISSING_TARGET", "station node missing")
    let previous_inventory = inventory_state(world, node) else:
        plan.release()
        return reject("BOBA_MISSING_TARGET", "Inventory component missing")
    let previous_queue = queue_state(world, node) else:
        plan.release()
        return reject("BOBA_MISSING_TARGET", "ProductionQueue component missing")
    if plan.update_inventory:
        match adapter.set_inventory(world, node, plan.inventory):
            Result.failure as failure:
                failure.error.release()
                plan.release()
                return reject("BOBA_INTERNAL", "could not update inventory")
            Result.success:
                pass
    if plan.update_queue:
        match adapter.set_production_queue(world, node, plan.queue):
            Result.failure as failure:
                failure.error.release()
                if plan.update_inventory:
                    match adapter.set_inventory(world, node, previous_inventory):
                        Result.failure as rollback_failure:
                            rollback_failure.error.release()
                        Result.success:
                            pass
                plan.release()
                return reject("BOBA_INTERNAL", "could not update production queue")
            Result.success:
                pass
    let system_text = if action_id.equal("AdvanceTick"): "tick" else: "crafting"
    let action_seq = world.record_event("station", node, action_id, -1, system_text, "action", "", "", "", "")
    let _ = world.record_event("world", node, action_id, action_seq, system_text, "outcome", "", "", "", outcome_for(world))
    plan.release()
    return accept()
