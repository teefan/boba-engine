## Lantern example component declarations and authoring attributes.

public attribute[struct] boba_component(id: str, description: str, label: str, version: int, custom_validation: bool)
public attribute[field] boba_field(id: str, label: str, description: str, units: str)
public attribute[field] boba_range(min: int, max: int)
public attribute[field] boba_editable(enabled: bool)
public attribute[field] boba_default_int(value: int)
public attribute[field] boba_default_bool(value: bool)
public attribute[field] boba_persistent(enabled: bool)
public attribute[field] boba_transient(enabled: bool)
public attribute[field] boba_sensitive(enabled: bool)
public attribute[function] boba_action(id: str, label: str, description: str)

## Health component used by the encounter.
@[boba_component(id = "demo.health", description = "Hit points for an encounter actor.", label = "Health", version = 1, custom_validation = true)]
public struct Health:
    ## Current hit points.
    @[boba_field(id = "hp.current", label = "Current HP", description = "Current hit points.", units = "hp")]
    @[boba_range(min = 0, max = 100)]
    @[boba_editable(enabled = true)]
    @[boba_default_int(value = 50)]
    current: int
    ## Maximum hit points.
    @[boba_field(id = "hp.maximum", label = "Maximum HP", description = "Maximum hit points.", units = "hp")]
    @[boba_range(min = 0, max = 100)]
    @[boba_editable(enabled = true)]
    @[boba_default_int(value = 100)]
    maximum: int

## Encounter-wide state owned by the example game.
@[boba_component(id = "demo.encounter", description = "Once-per-encounter action state.", label = "Encounter", version = 1, custom_validation = false)]
public struct Encounter:
    ## Whether Heavy Strike is still available.
    @[boba_field(id = "encounter.heavy_strike_available", label = "Heavy Strike Available", description = "Whether Heavy Strike may still be used.")]
    @[boba_editable(enabled = false)]
    @[boba_default_bool(value = true)]
    heavy_strike_available: bool

## Lantern gameplay action declarations.
@[boba_action(id = "strike", label = "Strike", description = "Deal 10 damage to the cave beetle.")]
public function action_strike() -> void:
    let _ = 0

@[boba_action(id = "heavy_strike", label = "Heavy Strike", description = "Deal 15 damage once per encounter.")]
public function action_heavy_strike() -> void:
    let _ = 0
