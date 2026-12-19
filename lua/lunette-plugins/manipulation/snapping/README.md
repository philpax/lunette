# Snapping

The `desktop/snapping` entry registers two constraint stages with the interaction service, and it declares both as assists. Registered stages run after the constraints the session's mechanism attached and before the target's own limits, in registration order. An assist acts only within the subspace that the session's own constraints leave free, so it never pulls a gizmo drag off its axis, and it leaves exact proposals unchanged: typed values, inspector entries, and nudges. [Constraint stages](../../../lunette-contracts/docs/manipulation.md#constraint-stages) states these guarantees.

Alignment snapping applies in every session, coarse sessions included. It snaps a target to the edges and centres of other panels, to the plane of another panel, to equal spacing between panels, and to level and facing orientations in the workspace frame. For curved panels, sharing a plane means sharing the bend axis and radius. The plugin draws a guide for each active snap. During a mouse drag, holding the snap suspension modifier disables alignment snapping until the modifier is released or the session ends. A setting turns alignment snapping off entirely.

Increment snapping applies only while the increment modifier is held, and it replaces alignment snapping while it applies. It quantises translation, rotation, and scale to the configured steps.

The plugin owns the alignment thresholds and the increment steps, and headset trials record their tuned values here. It registers the increment modifier with the bindings service for the mouse and for controllers, and the suspension modifier for the mouse only. Controllers have no suspension modifier, because every spare control on a grabbing controller already has a role; holding the increment modifier is the controller path to placement without alignment. [Snapping](../../../../docs/development/ui/manipulation.md#snapping) records the design.

[Contract guarantees](../../../lunette-contracts/docs/manipulation.md) · [Bindings](../../../../docs/users/bindings/desktop/snapping.md) · [Workflow](../../../../docs/users/desktop-configuration.md#moving-and-shaping-panels)
