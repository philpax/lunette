# Placement

Creates panels and tag memberships from resolved window properties. The `panelOptions` callback extends or replaces the property-to-panel mapping. A launch handoff supplies an initial workspace target before the panel is registered. Placement releases the handoff's hold after registration or on failure. The workspace provider interprets the target and owns membership. Placement does not adopt windows; [adoption](../adoption/README.md) starts that separately.

[Options](config.luau) · [Contract](../../../lunette-contracts/placement.luau) · [Placement precedence](../../../../docs/development/standard-plugins.md#placement)
