## Lantern example component declarations and authoring attributes.

public attribute[struct] boba_component(id: str, description: str)
public attribute[field] boba_field(id: str, label: str, description: str)
public attribute[field] boba_range(min: int, max: int)

## Health component used by the encounter.
@[boba_component(id = "demo.health", description = "Hit points for an encounter actor.")]
public struct Health:
    ## Current hit points.
    @[boba_field(id = "hp.current", label = "Current HP", description = "Current hit points.")]
    @[boba_range(min = 0, max = 100)]
    current: int
    ## Maximum hit points.
    @[boba_field(id = "hp.maximum", label = "Maximum HP", description = "Maximum hit points.")]
    @[boba_range(min = 0, max = 100)]
    maximum: int

## Encounter-wide state owned by the example game.
@[boba_component(id = "demo.encounter", description = "Once-per-encounter action state.")]
public struct Encounter:
    ## Whether Heavy Strike is still available.
    @[boba_field(id = "encounter.heavy_strike_available", label = "Heavy Strike Available", description = "Whether Heavy Strike may still be used.")]
    heavy_strike_available: bool
