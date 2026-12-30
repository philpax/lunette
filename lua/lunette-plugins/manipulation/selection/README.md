# Selection

The `selection` entry provides `lunette/selection`, which the [selection contract](../../../lunette-contracts/selection.luau) declares. The provider holds the selected members and exposes a `toolTarget`. With one member, the tool target is that member. With several members, it is a group target for translation, rotation, and uniform scale. The [gizmo](../gizmo/README.md), [keyboard chords](../chords/README.md), and [direct grab](../grab/README.md) use the tool target. The [inspector](../inspector/README.md) still edits the individual panel of its Settings popup.

The provider contributes Adjust to the panel context menu through the [menu contract](../../../lunette-contracts/menu.luau). Adjust replaces the selection with the menu's panel and opens its Settings popup through the [UI components service](../../../lunette-contracts/ui-components.luau). Other selection changes leave popup state unchanged.

The mouse selection gestures replace, toggle, or clear the selection. They use the same click disposition as direct grab, so a press that crosses the grab dead zone does not change selection on release. Titlebars and toolkit panel headers offer a membership toggle. The wrist menu offers Select all, Select none, and Select panels. Select all replaces the selection with the visible windows, monitor mirrors, and movable toolkit panels that accept selection and are not transform-locked. Empty-space manipulation with no selection uses the same set without selecting it.

In Select panels mode, a trigger press, pinch, or mouse click on panel content toggles membership. That content receives no pointing or keyboard input. Exempt surfaces such as menu controls stay interactive, and the grip still grabs. Exiting the mode keeps the selection.

Closed or hidden targets leave the selection. A transform-locked target cannot join a group and leaves a group if locked after joining. The Done action in the gizmo and in the Transform section clears the selection. Escape does not clear it. Selection takes no keyboard focus and starts no session. The provider holds the selection binding context while the selection is nonempty. It holds a separate context while Select panels mode is on.

[Contract guarantees](../../../lunette-contracts/docs/manipulation.md) · [Bindings](../../../../docs/users/bindings/selection.md) · [Workflow](../../../../docs/users/desktop-configuration.md#moving-and-shaping-panels)
