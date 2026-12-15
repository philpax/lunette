# Virtual keyboards

Creates keyboards as [UI host](../../ui/host/README.md) panels. Each key is a raised node that travels when it is pressed, so a keyboard takes rays, fingertips, press pulses, the theme, curvature, grabs, and two-handed resizing as any toolkit panel does. The owner of a keyboard places it and decides when it shows; a hide key and the Close button only ask the owner.

The default board is a 65% arrangement. Escape takes the place of the grave key, the arrows are at the bottom right, and a column at the right holds Delete, Page Up, Page Down, and End. The Fn key switches to a layer and back. The Fn layer has F1 to F12 on the number row, grave on Escape, Insert on Delete, and Home, End, Page Up, and Page Down on the arrows.

Modifier keys latch for the next key or toggle as locks. A change of focus, hiding, and destruction all release modifiers, so they do not carry into another receiver. Legends come from the focused receiver's keymap unless a key has a label.

[Options](config.luau) set the rows, layers, key and legend sizes, and modifier keys. Configured layers add to the default board's Fn layer. Configured rows replace the default board, Fn layer included. Every layer shares the extent of the largest, so switching layers does not resize the panel.

## Customisation

The keys are the host kind `keyboard/key`, and their legends are `keyboard/legend`. [kinds.luau](private/kinds.luau) states the props that each receives. A plugin restyles the keys by registering a visual over `keyboard/key`, and handles `custom` actions by overriding the kind's `event`. Such a plugin requires the keyboard capability, so that it starts after the built-in kinds are registered. [`examples/keyboard/split.luau`](../../../../examples/keyboard/split.luau) has a layout and a visual.

[Contract](../../../lunette-contracts/keyboard.luau) · [Input limits](../../../lunette-contracts/docs/input.md)
