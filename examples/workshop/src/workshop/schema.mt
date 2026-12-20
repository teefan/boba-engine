import std.string as string

## Workshop component declarations and authoring attributes.

public attribute[struct] boba_component(id: str, description: str, label: str, version: int, custom_validation: bool)
public attribute[struct] boba_resource(id: str, description: str, label: str, version: int)
public attribute[field] boba_resource_ref(type_id: str)
public attribute[field] boba_field(id: str, label: str, description: str, units: str)
public attribute[field] boba_range(min: int, max: int)
public attribute[field] boba_editable(enabled: bool)
public attribute[field] boba_default_int(value: int)
public attribute[field] boba_default_bool(value: bool)
public attribute[field] boba_default_text(value: str)
public attribute[field] boba_persistent(enabled: bool)
public attribute[field] boba_transient(enabled: bool)
public attribute[field] boba_sensitive(enabled: bool)
public attribute[function] boba_action(id: str, label: str, description: str)

## Station enabled state.
@[boba_component(id = "workshop.station", description = "Crafting station enabled state.", label = "Station", version = 1, custom_validation = true)]
public struct Station:
    @[boba_field(id = "station.enabled", label = "Enabled", description = "Whether the station accepts production actions.")]
    @[boba_editable(enabled = true)]
    @[boba_default_bool(value = true)]
    enabled: bool

## Station material and output quantities.
@[boba_component(id = "workshop.inventory", description = "Material and output quantities.", label = "Inventory", version = 1, custom_validation = true)]
public struct Inventory:
    @[boba_field(id = "inventory.wood", label = "Wood", description = "Available wood units.")]
    @[boba_range(min = 0, max = 99)]
    @[boba_editable(enabled = true)]
    @[boba_default_int(value = 0)]
    wood: int
    @[boba_field(id = "inventory.planks", label = "Planks", description = "Produced plank units.")]
    @[boba_range(min = 0, max = 99)]
    @[boba_editable(enabled = false)]
    @[boba_default_int(value = 0)]
    planks: int

## Crafting recipe definition.
@[boba_component(id = "workshop.recipe", description = "Recipe cost, duration, and output.", label = "Recipe", version = 1, custom_validation = true)]
public struct Recipe:
    @[boba_field(id = "recipe.wood_cost", label = "Wood Cost", description = "Wood consumed by one craft.")]
    @[boba_range(min = 1, max = 10)]
    @[boba_editable(enabled = false)]
    @[boba_default_int(value = 2)]
    wood_cost: int
    @[boba_field(id = "recipe.duration_ticks", label = "Duration Ticks", description = "Ticks required to finish one craft.")]
    @[boba_range(min = 1, max = 10)]
    @[boba_editable(enabled = false)]
    @[boba_default_int(value = 2)]
    duration_ticks: int
    @[boba_field(id = "recipe.output_planks", label = "Output Planks", description = "Planks produced when a craft completes.")]
    @[boba_range(min = 1, max = 10)]
    @[boba_editable(enabled = false)]
    @[boba_default_int(value = 1)]
    output_planks: int



## Reusable recipe definition resource.
@[boba_resource(id = "workshop.recipe_definition", description = "Reusable crafting recipe values.", label = "Recipe Definition", version = 1)]
public struct RecipeDefinition:
    @[boba_field(id = "recipe.wood_cost", label = "Wood Cost", description = "Wood consumed by one craft.")]
    @[boba_range(min = 1, max = 10)]
    @[boba_editable(enabled = true)]
    @[boba_default_int(value = 2)]
    wood_cost: int
    @[boba_field(id = "recipe.duration_ticks", label = "Duration Ticks", description = "Ticks required to finish one craft.")]
    @[boba_range(min = 1, max = 10)]
    @[boba_editable(enabled = true)]
    @[boba_default_int(value = 2)]
    duration_ticks: int
    @[boba_field(id = "recipe.output_planks", label = "Output Planks", description = "Planks produced when a craft completes.")]
    @[boba_range(min = 1, max = 10)]
    @[boba_editable(enabled = true)]
    @[boba_default_int(value = 1)]
    output_planks: int

## Reusable catalog entry resource referencing another resource.
@[boba_resource(id = "workshop.catalog_entry", description = "Catalog entry pointing to a recipe definition.", label = "Catalog Entry", version = 1)]
public struct CatalogEntryDefinition:
    @[boba_field(id = "catalog.recipe", label = "Recipe", description = "Referenced recipe definition asset.")]
    @[boba_resource_ref(type_id = "workshop.recipe_definition")]
    @[boba_editable(enabled = true)]
    recipe: string.String

## Resource-backed station recipe binding.
@[boba_component(id = "workshop.recipe_binding", description = "Reference to a reusable recipe definition resource.", label = "Recipe Binding", version = 1, custom_validation = true)]
public struct RecipeBinding:
    @[boba_field(id = "binding.recipe", label = "Recipe", description = "Recipe definition asset reference.")]
    @[boba_resource_ref(type_id = "workshop.recipe_definition")]
    @[boba_editable(enabled = true)]
    recipe: string.String

## Production queue and active craft progress.
@[boba_component(id = "workshop.production_queue", description = "Ordered production queue and active craft progress.", label = "Production Queue", version = 1, custom_validation = true)]
public struct ProductionQueue:
    @[boba_field(id = "queue.active", label = "Active", description = "Whether a craft is currently in progress.")]
    @[boba_editable(enabled = false)]
    @[boba_default_bool(value = false)]
    active: bool
    @[boba_field(id = "queue.pending", label = "Pending", description = "Number of crafts waiting behind the active craft.")]
    @[boba_range(min = 0, max = 10)]
    @[boba_editable(enabled = false)]
    @[boba_default_int(value = 0)]
    pending: int
    @[boba_field(id = "queue.remaining_ticks", label = "Remaining Ticks", description = "Ticks remaining for the active craft.")]
    @[boba_range(min = 0, max = 10)]
    @[boba_editable(enabled = false)]
    @[boba_default_int(value = 0)]
    remaining_ticks: int

## Workshop gameplay action declarations.
@[boba_action(id = "AddMaterial", label = "Add Material", description = "Add one wood unit to the station inventory.")]
public function action_add_material() -> void:
    let _ = 0

@[boba_action(id = "StartCraft", label = "Start Craft", description = "Consume recipe materials and start or queue a craft.")]
public function action_start_craft() -> void:
    let _ = 0

@[boba_action(id = "AdvanceTick", label = "Advance Tick", description = "Advance active production by one simulation tick.")]
public function action_advance_tick() -> void:
    let _ = 0

@[boba_action(id = "CancelCraft", label = "Cancel Craft", description = "Cancel the active craft and clear queued production.")]
public function action_cancel_craft() -> void:
    let _ = 0
