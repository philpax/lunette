# Standard kinds

Registers the standard kinds and their visuals in the default lunette theme, registers the bundled IBM Plex Sans and Iosevka faces, and publishes the constructors through `lunette/ui-components`. [Theming](../../../../docs/development/ui/theming.md#the-default-theme) describes the theme, and the [widget gallery](../../../../dev/plugins/ui-gallery/README.md) shows every kind.

Lengths that take a spacing token, such as `gap = 'md'`, also take metres. Text takes a type role (`body`, `label`, `caption`, `section`, `heading`, `title`, `value`, `mono`) and a colour role. Choice and collection kinds take options or items with string ids, which they key with `uiHost.keyOf`, so ids may contain any characters. A control with `disabled = true` or `disabledReason` takes no input and is skipped by controller traversal. `disabledReason` also shows the reason. `Outlet` places one of the host's outlets, whose contributions other plugins render; it registers no kind of its own.

A choice among named states shows every state it can take. `Segmented` and `RadioGroup` show them all at once, and suit a few short options. `Dropdown` lists them when opened, and suits longer lists or a crowded header. `Toggle` and `Checkbox` show an on or off state. In a header band, where a raised field reads as out of place, a choice uses the `band` variant: a `band` `Dropdown`, a `band` `Button` with `active` for an on or off state, or one `band` `Button` for each option with `active` on the chosen one. A button whose label names the current state, and whose press moves to the next one, hides the other states and makes reaching one take several presses; a choice does not use one. A button's label names the action it performs.

A `Button` takes an `icon` and an `active` state. The icon draws in the button's ink in place of the label, and the label stays the accessible name. Active keeps the variant's fill, tints the ink with the accent, lifts the control, and reports `selected` semantics. A `Slider` with `showHeading = false` omits its label row and detent names for a heading held beside a numeric entry; the label remains the accessible name. An `Angle` is a signed angle in degrees on a 0 to 180 dial. Its `snap` is the granularity the magnitude always rounds to, a drag pulses as it reaches each snap angle, and a centre button flips the sign unless `negatable = false`; `showHeading = false` omits its label row the same way.

The fonts are under the SIL Open Font License; [CREDITS.md](../../../../CREDITS.md) records their sources.

## Menu control

A titled `Panel` shows a menu control in its header band. The control opens the panel's context menu, which holds the actions that plugins contribute through the [menu contract](../../../lunette-contracts/menu.luau), such as face, adjust, undo, and redo. A toolkit panel therefore reaches those actions by controller, as a window panel reaches them through its titlebar. [Menu contributions](../../../lunette-contracts/docs/manipulation.md#menu-contributions) states the contributors.

## Settings popup

The standard kinds implement the panel Settings control and its popup. A titled `Panel` shows the control left of close and after any caller `HeaderActions`: a gear, and while a lock is active, a quick unlock icon for it. The input lock's quick icon pairs a pointer with a lock, and the transform lock's pairs a move gizmo with a lock. While both locks are off, no quick icon shows, so the popup is the way to enable a lock. `propertiesControl = false` omits the control.

The popup holds the bend and axis, each with a numeric entry and an angle dial that snaps to 22.5 degrees, and both lock toggles. The bend is the surface turn from the centre line to the edge, so 180 is a half turn each side. The popup also places an outlet for sections that other plugins contribute, and it can open at a contributed section, as selecting a panel opens it at the Transform section. The [inspector](../../manipulation/inspector/README.md) contributes the Transform section through the outlet and owns its fields; the section edits the popup's own panel whenever the popup is open.

The control reads and writes one controller. A native titlebar supplies a controller that offers the signed bend and full axis; without one, the control writes the panel that holds the header. A preview applies while a control is held, and a release or a valid entry commits, so only a committed value reaches the properties store. Closing the popup reverts an uncommitted change. The popup is parented to the panel: it moves and turns with it, but a bend in the panel's surface does not turn it, so a drag keeps its control.

The transform lock refuses bend and axis edits as it refuses every other session on the panel, and the [lock guarantees](../../../lunette-contracts/panels-and-ui.md#locks) state what each lock refuses. [Desktop configuration](../../../../docs/users/desktop-configuration.md#moving-and-shaping-panels) describes the locks and the popup as a user workflow.

[Contract](../../../lunette-contracts/ui-components.luau)
