# Inspector

The `desktop/inspector` entry contributes the Transform section to the panel Settings popup through the popup's outlet, which the [standard kinds](../../ui/standard/README.md) provide. The section shows and edits the state of the popup's own panel, and it is available whenever the popup is open, whether or not the panel is selected:

- Position as Cartesian coordinates in metres in the workspace frame.
- Orientation as yaw, pitch, and roll in degrees, as intrinsic angles: yaw about the workspace frame's up, then pitch about the panel's rotated horizontal axis, then roll about the panel's normal. Pitch on a yawed panel therefore tilts it rather than rolling it.
- Scale as a size in metres and a scale factor.
- Content size in logical pixels or layout units, and the pixel density per logical pixel, where the target has content. [Scale and resize](../../../../docs/development/ui/manipulation.md#scale-and-resize) defines both.

Curvature is edited through the popup's existing curvature controls, which sit beside the Transform section; the section does not duplicate them. The section follows the popup's editing pattern: editing a field previews the change, a release or a valid entry commits it, and closing the popup reverts an uncommitted change. Each committed edit is a session and enters the undo history, and the section offers undo and redo through the [history service](../../session/history/README.md). An entered value is an exact proposal, so snapping assists leave it unchanged. The section places the Transform section's outlet, which the [transform contract](../../../lunette-contracts/transform.luau) declares, and the [gizmo](../gizmo/README.md) contributes its hide and frame-axes toggles there. While the panel is selected, the section shows the done action, which clears the selection. A field the target does not support, such as content size on a monitor mirror, is not editable.

[Inspector](../../../../docs/development/ui/manipulation.md#inspector) records why the section uses workspace-frame coordinates and yaw, pitch, and roll, and the limitation at a pitch of 90 degrees. An inspector with other coordinates, such as spherical coordinates around the user, is a separate plugin or section.

[Contract guarantees](../../../lunette-contracts/docs/manipulation.md) · [Bindings](../../../../docs/users/bindings/README.md) · [Workflow](../../../../docs/users/desktop-configuration.md#moving-and-shaping-panels)
