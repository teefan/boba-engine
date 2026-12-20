## Orchard example component declarations.

import std.string as string

public attribute[struct] boba_component(id: str, description: str)
public attribute[field] boba_field(id: str, label: str, description: str)
public attribute[field] boba_range(min: int, max: int)

## Grid cell occupied by a moving entity.
@[boba_component(id = "orchard.grid_cell", description = "Integer column and row on the three-cell lane.")]
public struct GridCell:
    @[boba_field(id = "grid.column", label = "Column", description = "Zero-based lane column.")]
    @[boba_range(min = 0, max = 2)]
    column: int
    @[boba_field(id = "grid.row", label = "Row", description = "Zero-based lane row.")]
    @[boba_range(min = 0, max = 0)]
    row: int

## Courier basket state.
@[boba_component(id = "orchard.basket", description = "Basket count and capacity on the courier.")]
public struct Basket:
    @[boba_field(id = "basket.count", label = "Count", description = "Apples currently in the basket.")]
    @[boba_range(min = 0, max = 8)]
    count: int
    @[boba_field(id = "basket.capacity", label = "Capacity", description = "Maximum apples the basket can hold.")]
    @[boba_range(min = 1, max = 8)]
    capacity: int

## Shared immutable orchard definition.
@[boba_component(id = "orchard.rules", description = "Shared quota and deadline definition.")]
public struct OrchardRules:
    @[boba_field(id = "rules.quota", label = "Quota", description = "Apples that must be delivered.")]
    @[boba_range(min = 1, max = 100)]
    quota: int
    @[boba_field(id = "rules.deadline", label = "Deadline", description = "Maximum accepted actions.")]
    @[boba_range(min = 1, max = 100)]
    deadline: int

## Mutable delivery progress local to one World.
@[boba_component(id = "orchard.delivery_progress", description = "Delivered quantity and remaining apples.")]
public struct DeliveryProgress:
    @[boba_field(id = "progress.delivered", label = "Delivered", description = "Apples delivered so far.")]
    @[boba_range(min = 0, max = 100)]
    delivered: int
    @[boba_field(id = "progress.apples_remaining", label = "Apples Remaining", description = "Apples left in cell one.")]
    @[boba_range(min = 0, max = 100)]
    apples_remaining: int

## Optional interactive input behavior and display metadata.
@[boba_component(id = "orchard.courier_input", description = "Optional courier input metadata.")]
public struct CourierInput:
    @[boba_field(id = "input.display_label", label = "Display Label", description = "Display label for the courier.")]
    display_label: string.String
    @[boba_field(id = "input.enabled", label = "Enabled", description = "Whether the courier accepts actions.")]
    enabled: bool
