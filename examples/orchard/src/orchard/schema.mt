## Orchard example component declarations.

import std.string as string

public attribute[struct] boba_component(id: str, description: str, label: str, version: int, custom_validation: bool)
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

## Grid cell occupied by a moving entity.
@[boba_component(id = "orchard.grid_cell", description = "Integer column and row on the three-cell lane.", label = "Grid Cell", version = 1, custom_validation = true)]
public struct GridCell:
    @[boba_field(id = "grid.column", label = "Column", description = "Zero-based lane column.")]
    @[boba_range(min = 0, max = 2)]
    @[boba_editable(enabled = false)]
    @[boba_default_int(value = 0)]
    column: int
    @[boba_field(id = "grid.row", label = "Row", description = "Zero-based lane row.")]
    @[boba_range(min = 0, max = 0)]
    @[boba_editable(enabled = false)]
    @[boba_default_int(value = 0)]
    row: int

## Courier basket state.
@[boba_component(id = "orchard.basket", description = "Basket count and capacity on the courier.", label = "Basket", version = 1, custom_validation = true)]
public struct Basket:
    @[boba_field(id = "basket.count", label = "Count", description = "Apples currently in the basket.")]
    @[boba_range(min = 0, max = 8)]
    @[boba_editable(enabled = false)]
    @[boba_default_int(value = 0)]
    count: int
    @[boba_field(id = "basket.capacity", label = "Capacity", description = "Maximum apples the basket can hold.")]
    @[boba_range(min = 1, max = 8)]
    @[boba_editable(enabled = true)]
    @[boba_default_int(value = 1)]
    capacity: int

## Shared immutable orchard definition.
@[boba_component(id = "orchard.rules", description = "Shared quota and deadline definition.", label = "Orchard Rules", version = 1, custom_validation = true)]
public struct OrchardRules:
    @[boba_field(id = "rules.quota", label = "Quota", description = "Apples that must be delivered.")]
    @[boba_range(min = 1, max = 100)]
    @[boba_editable(enabled = false)]
    @[boba_default_int(value = 2)]
    quota: int
    @[boba_field(id = "rules.deadline", label = "Deadline", description = "Maximum accepted actions.")]
    @[boba_range(min = 1, max = 100)]
    @[boba_editable(enabled = false)]
    @[boba_default_int(value = 4)]
    deadline: int

## Mutable delivery progress local to one World.
@[boba_component(id = "orchard.delivery_progress", description = "Delivered quantity and remaining apples.", label = "Delivery Progress", version = 1, custom_validation = true)]
public struct DeliveryProgress:
    @[boba_field(id = "progress.delivered", label = "Delivered", description = "Apples delivered so far.")]
    @[boba_range(min = 0, max = 100)]
    @[boba_editable(enabled = false)]
    @[boba_default_int(value = 0)]
    delivered: int
    @[boba_field(id = "progress.apples_remaining", label = "Apples Remaining", description = "Apples left in cell one.")]
    @[boba_range(min = 0, max = 100)]
    @[boba_editable(enabled = false)]
    @[boba_default_int(value = 2)]
    apples_remaining: int

## Optional interactive input behavior and display metadata.
@[boba_component(id = "orchard.courier_input", description = "Optional courier input metadata.", label = "Courier Input", version = 1, custom_validation = true)]
public struct CourierInput:
    @[boba_field(id = "input.display_label", label = "Display Label", description = "Display label for the courier.")]
    @[boba_editable(enabled = true)]
    @[boba_default_text(value = "Courier")]
    display_label: string.String
    @[boba_field(id = "input.enabled", label = "Enabled", description = "Whether the courier accepts actions.")]
    @[boba_editable(enabled = true)]
    @[boba_default_bool(value = true)]
    enabled: bool

## Orchard gameplay action declarations.
@[boba_action(id = "move_right", label = "Move Right", description = "Move one lane cell to the right.")]
public function action_move_right() -> void:
    let _ = 0

@[boba_action(id = "move_left", label = "Move Left", description = "Move one lane cell to the left.")]
public function action_move_left() -> void:
    let _ = 0

@[boba_action(id = "collect", label = "Collect", description = "Collect as many apples as the basket can hold.")]
public function action_collect() -> void:
    let _ = 0

@[boba_action(id = "deliver", label = "Deliver", description = "Deliver the basket at the depot.")]
public function action_deliver() -> void:
    let _ = 0
