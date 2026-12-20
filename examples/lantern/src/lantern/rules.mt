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


function health_for(world: ref[world_mod.World], node: world_mod.NodeHandle) -> Option[game_schema.Health]:
    match adapter.get_health(world, node):
        Result.success as payload:
            return Option[game_schema.Health].some(value = payload.value)
        Result.failure as failure:
            failure.error.release()
            return Option[game_schema.Health].none()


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


public function legal_action_ids(world: ref[world_mod.World]) -> vec.Vec[string.String]:
    var result = vec.Vec[string.String].create()
    if not outcome_for(world).equal("ongoing"):
        return result
    result.push(string.String.from_str("strike"))
    let hero = world.find_node("hero") else:
        return result
    match adapter.get_encounter(world, hero):
        Result.success as payload:
            if payload.value.heavy_strike_available:
                result.push(string.String.from_str("heavy_strike"))
        Result.failure as failure:
            failure.error.release()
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
            return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = message)
        Result.success:
            pass
    match adapter.validate_health(beetle_health):
        Result.failure as failure:
            var message = string.String.from_str(failure.error.as_str())
            return ValidationReport(valid = false, code = string.String.from_str("BOBA_INVARIANT"), message = message)
        Result.success:
            pass
    return ValidationReport(valid = true, code = string.String.create(), message = string.String.create())


public function apply_action(world: ref[world_mod.World], action_id: str) -> ActionOutcome:
    let current_outcome = outcome_for(world)
    if not current_outcome.equal("ongoing"):
        return reject("BOBA_TERMINAL_ACTION", "the encounter is already over")
    let is_strike = action_id.equal("strike")
    let is_heavy = action_id.equal("heavy_strike")
    if not is_strike and not is_heavy:
        return reject("BOBA_UNKNOWN_ACTION", "unknown action")
    let hero = world.find_node("hero") else:
        return reject("BOBA_MISSING_TARGET", "hero node missing")
    let beetle = world.find_node("beetle") else:
        return reject("BOBA_MISSING_TARGET", "beetle node missing")
    if is_heavy:
        match adapter.get_encounter(world, hero):
            Result.success as enc_payload:
                if not enc_payload.value.heavy_strike_available:
                    return reject("BOBA_ACTION_UNAVAILABLE", "Heavy Strike is available once per encounter")
            Result.failure as failure:
                failure.error.release()
                return reject("BOBA_MISSING_TARGET", "encounter state missing")
    let hero_health = health_for(world, hero) else:
        return reject("BOBA_MISSING_TARGET", "hero Health missing")
    let beetle_health = health_for(world, beetle) else:
        return reject("BOBA_MISSING_TARGET", "beetle Health missing")
    var damage = 10
    if is_heavy:
        damage = 15
    var beetle_after = beetle_health.current - damage
    if beetle_after < 0:
        beetle_after = 0
    let action_seq = world.record_event("hero", beetle, action_id, -1, "rules", "action", "", "", "", "")
    let attack_cause = world_mod.MutationCause(actor = "hero", source_action = action_id, system = "attack", parent_sequence = action_seq)
    var attack_seq = action_seq
    match world.mutate_int_field(beetle, "demo.health", "hp.current", long<-beetle_after, attack_cause):
        Result.success as mutation:
            attack_seq = mutation.value.event_sequence
        Result.failure as failure:
            failure.error.release()
            return reject("BOBA_INTERNAL", "could not apply attack damage")
    if is_heavy:
        match adapter.get_encounter(world, hero):
            Result.success as enc_payload:
                let updated = game_schema.Encounter(heavy_strike_available = false)
                match adapter.set_encounter(world, hero, updated):
                    Result.failure as failure:
                        failure.error.release()
                        return reject("BOBA_INTERNAL", "could not update encounter state")
                    Result.success:
                        pass
            Result.failure as failure:
                failure.error.release()
    if beetle_after > 0:
        var hero_after = hero_health.current - 30
        if hero_after < 0:
            hero_after = 0
        let counter_cause = world_mod.MutationCause(
            actor = "beetle",
            source_action = action_id,
            system = "counterattack",
            parent_sequence = attack_seq,
        )
        match world.mutate_int_field(hero, "demo.health", "hp.current", long<-hero_after, counter_cause):
            Result.success as mutation:
                attack_seq = mutation.value.event_sequence
            Result.failure as failure:
                failure.error.release()
                return reject("BOBA_INTERNAL", "could not apply counterattack damage")
    let final_outcome = outcome_for(world)
    let _ = world.record_event("world", hero, action_id, attack_seq, "rules", "outcome", "", "", "", final_outcome)
    return accept()
