## Lantern encounter rules: turn loop, damage, counterattack, legal actions.

import std.string as string
import std.vec as vec

import boba.runtime.errors as errors
import boba.runtime.world as world_mod
import lantern.generated_adapter as adapter
import lantern.schema as game_schema


public const RULES_VERSION: str = "lantern-rules-v1"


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
    update_beetle: bool
    beetle_current: int
    update_hero: bool
    hero_current: int
    update_encounter: bool
    encounter: game_schema.Encounter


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
        update_beetle = false,
        beetle_current = 0,
        update_hero = false,
        hero_current = 0,
        update_encounter = false,
        encounter = game_schema.Encounter(heavy_strike_available = false),
    )


function health_for(world: ref[world_mod.World], node: world_mod.NodeHandle) -> Option[game_schema.Health]:
    match adapter.get_health(world, node):
        Result.success as payload:
            return Option[game_schema.Health].some(value = payload.value)
        Result.failure as failure:
            failure.error.release()
            return Option[game_schema.Health].none()


function validate_health_value(
    value: game_schema.Health,
    failure_text: ref[string.String],
) -> bool:
    match adapter.validate_health(value):
        Result.success:
            return true
        Result.failure as failure:
            failure_text.clear()
            failure_text.append(failure.error.as_str())
            failure.error.release()
            return false


function validate_encounter_value(
    value: game_schema.Encounter,
    failure_text: ref[string.String],
) -> bool:
    match adapter.validate_encounter(value):
        Result.success:
            return true
        Result.failure as failure:
            failure_text.clear()
            failure_text.append(failure.error.as_str())
            failure.error.release()
            return false


public function outcome_for(world: ref[world_mod.World]) -> str:
    let hero = world.find_node("hero") else:
        return "invalid"
    let beetle = world.find_node("beetle") else:
        return "invalid"
    let beetle_health = health_for(world, beetle) else:
        return "invalid"
    if beetle_health.current <= 0:
        return "victory"
    let hero_health = health_for(world, hero) else:
        return "invalid"
    if hero_health.current <= 0:
        return "defeat"
    return "ongoing"


function plan_action(world: ref[world_mod.World], action_id: str) -> ActionPlan:
    let current_outcome = outcome_for(world)
    if not current_outcome.equal("ongoing"):
        return reject_plan("BOBA_TERMINAL_ACTION", "the encounter is already over")
    let is_strike = action_id.equal("strike")
    let is_heavy = action_id.equal("heavy_strike")
    if not is_strike and not is_heavy:
        return reject_plan("BOBA_UNKNOWN_ACTION", "unknown action")
    let hero = world.find_node("hero") else:
        return reject_plan("BOBA_MISSING_TARGET", "hero node missing")
    let beetle = world.find_node("beetle") else:
        return reject_plan("BOBA_MISSING_TARGET", "beetle node missing")
    var proposed_encounter = game_schema.Encounter(heavy_strike_available = false)
    if is_heavy:
        match adapter.get_encounter(world, hero):
            Result.success as enc_payload:
                let encounter = enc_payload.value
                if not encounter.heavy_strike_available:
                    return reject_plan("BOBA_ACTION_UNAVAILABLE", "Heavy Strike is available once per encounter")
                proposed_encounter = game_schema.Encounter(heavy_strike_available = false)
            Result.failure as failure:
                failure.error.release()
                return reject_plan("BOBA_MISSING_TARGET", "encounter state missing")
    var hero_health = health_for(world, hero) else:
        return reject_plan("BOBA_MISSING_TARGET", "hero Health missing")
    var beetle_health = health_for(world, beetle) else:
        return reject_plan("BOBA_MISSING_TARGET", "beetle Health missing")
    var damage = 10
    if is_heavy:
        damage = 15
    var beetle_after = beetle_health.current - damage
    if beetle_after < 0:
        beetle_after = 0
    beetle_health.current = beetle_after
    var failure_text = string.String.create()
    defer: failure_text.release()
    if not validate_health_value(beetle_health, ref_of(failure_text)):
        return reject_plan("BOBA_INVARIANT", failure_text.as_str())
    var update_hero = false
    var hero_current = hero_health.current
    if beetle_after > 0:
        var hero_after = hero_health.current - 30
        if hero_after < 0:
            hero_after = 0
        hero_health.current = hero_after
        if not validate_health_value(hero_health, ref_of(failure_text)):
            return reject_plan("BOBA_INVARIANT", failure_text.as_str())
        hero_current = hero_after
        update_hero = true
    if is_heavy and not validate_encounter_value(proposed_encounter, ref_of(failure_text)):
        return reject_plan("BOBA_INVARIANT", failure_text.as_str())
    return ActionPlan(
        accepted = true,
        code = string.String.create(),
        message = string.String.create(),
        update_beetle = true,
        beetle_current = beetle_after,
        update_hero = update_hero,
        hero_current = hero_current,
        update_encounter = is_heavy,
        encounter = proposed_encounter,
    )


public function legal_action_ids(world: ref[world_mod.World]) -> vec.Vec[string.String]:
    var result = vec.Vec[string.String].create()
    let candidates = array[str, 2]("strike", "heavy_strike")
    var index: ptr_uint = 0
    while index < 2:
        var plan = plan_action(world, candidates[index])
        if plan.accepted:
            result.push(string.String.from_str(candidates[index]))
        plan.release()
        index += 1
    return result


public function validate_world(world: ref[world_mod.World]) -> ValidationReport:
    let hero = world.find_node("hero") else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("hero node missing"))
    let beetle = world.find_node("beetle") else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("beetle node missing"))
    let hero_health = health_for(world, hero) else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("hero Health component missing"))
    let beetle_health = health_for(world, beetle) else:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("beetle Health component missing"))
    if hero_health.current > hero_health.maximum or beetle_health.current > beetle_health.maximum:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("current hit points cannot exceed maximum"))
    if hero_health.maximum <= 0 or beetle_health.maximum <= 0:
        return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = string.String.from_str("maximum hit points must be positive"))
    match adapter.validate_health(hero_health):
        Result.failure as failure:
            var message = string.String.from_str(failure.error.as_str())
            failure.error.release()
            return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = message)
        Result.success:
            pass
    match adapter.validate_health(beetle_health):
        Result.failure as failure:
            var message = string.String.from_str(failure.error.as_str())
            failure.error.release()
            return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = message)
        Result.success:
            pass
    return ValidationReport(valid = true, code = string.String.create(), message = string.String.create())


public function apply_action(world: ref[world_mod.World], action_id: str) -> ActionOutcome:
    var plan = plan_action(world, action_id)
    if not plan.accepted:
        var rejected = reject(plan.code.as_str(), plan.message.as_str())
        plan.release()
        return rejected
    let hero = world.find_node("hero") else:
        plan.release()
        return reject("BOBA_MISSING_TARGET", "hero node missing")
    let beetle = world.find_node("beetle") else:
        plan.release()
        return reject("BOBA_MISSING_TARGET", "beetle node missing")
    let action_seq = world.record_event("hero", beetle, action_id, -1, "rules", "action", "", "", "", "")
    let attack_cause = world_mod.MutationCause(actor = "hero", source_action = action_id, system = "attack", parent_sequence = action_seq)
    var attack_seq = action_seq
    match world.mutate_int_field(beetle, "demo.health", "hp.current", long<-plan.beetle_current, attack_cause):
        Result.success as mutation:
            attack_seq = mutation.value.event_sequence
        Result.failure as failure:
            failure.error.release()
            plan.release()
            return reject("BOBA_INTERNAL", "could not apply attack damage")
    if plan.update_encounter:
        match adapter.set_encounter(world, hero, plan.encounter):
            Result.failure as failure:
                failure.error.release()
                plan.release()
                return reject("BOBA_INTERNAL", "could not update encounter state")
            Result.success:
                pass
    if plan.update_hero:
        let counter_cause = world_mod.MutationCause(
            actor = "beetle",
            source_action = action_id,
            system = "counterattack",
            parent_sequence = attack_seq,
        )
        match world.mutate_int_field(hero, "demo.health", "hp.current", long<-plan.hero_current, counter_cause):
            Result.success as mutation:
                attack_seq = mutation.value.event_sequence
            Result.failure as failure:
                failure.error.release()
                plan.release()
                return reject("BOBA_INTERNAL", "could not apply counterattack damage")
    let final_outcome = outcome_for(world)
    let _ = world.record_event("world", hero, action_id, attack_seq, "rules", "outcome", "", "", "", final_outcome)
    plan.release()
    return accept()
