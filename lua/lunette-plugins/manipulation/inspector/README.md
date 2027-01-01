# Inspector

The `desktop/inspector` entry contributes the Transform section to the panel Settings popup through the popup's outlet, which the [standard kinds](../../ui/standard/README.md) provide. The section shows and edits the state of the popup's own panel, and it is available whenever the popup is open, whether or not the panel is selected:

- Position as Cartesian coordinates in metres in the workspace frame.
- Orientation as yaw, pitch, and roll in degrees, as intrinsic angles: yaw about the workspace frame's up, then pitch about the panel's rotated horizontal axis, then roll about the panel's normal. Pitch on a yawed panel therefore tilts it rather than rolling it. An entered pitch is held within a quarter turn, and yaw and roll wrap to a half turn either way.
- Scale as a width in metres and a scale factor. The factor is relative to the width that the panel had when the popup opened, because a target reports no natural size to measure from.
- Content size in logical pixels or layout units, and the density in those units per metre, where the target has content. [Scale and resize](../../../../docs/development/ui/manipulation.md#scale-and-resize) defines both. A density entry keeps the width and sets the content size that gives it, within the target's limits and at the panel's proportions.

Every field has a numeric entry, which a `TextField` takes from the physical or the virtual keyboard. Each angle also has a dial that snaps to 5 degrees, and the scale factor has a slider from half to double the opening width. The density has a relative slider, which multiplies the density by up to two either way and returns to its centre on release, because a density has no range that a slider could span. Curvature is edited through the popup's existing curvature controls, which sit beside the Transform section; the section does not duplicate them.

The section follows the popup's editing pattern: dragging a dial or the slider previews the change, a release or a valid entry commits it, and closing the popup reverts an uncommitted change once the section unmounts. Each committed edit is one session and enters the undo history, and a drag previews within the session that its release commits. Every proposal is exact, so snapping assists leave it unchanged. The section offers undo and redo through the [history service](../../session/history/README.md) while one runs. A field that the target does not support, such as content size on a monitor mirror, and every field of a transform-locked panel are disabled with the reason.

The section places the Transform section's outlet, which the [transform contract](../../../lunette-contracts/transform.luau) declares. The [gizmo](../gizmo/README.md) contributes its hide and frame-axes toggles there. The Done action appears while the popup's panel is selected and clears the selection. The inspector edits only that panel, even when it belongs to a group. The [selection provider](../selection/README.md) handles opening Settings from the panel context menu's Adjust action.

[Inspector](../../../../docs/development/ui/manipulation.md#inspector) records why the section uses workspace-frame coordinates and yaw, pitch, and roll, and the limitation at a pitch of 90 degrees. An inspector with other coordinates, such as spherical coordinates around the user, is a separate plugin or section.

[Contract guarantees](../../../lunette-contracts/docs/manipulation.md) · [Bindings](../../../../docs/users/bindings/README.md) · [Workflow](../../../../docs/users/desktop-configuration.md#moving-and-shaping-panels)
