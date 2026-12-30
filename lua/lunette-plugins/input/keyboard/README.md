# Virtual keyboards

Creates keyboards as [UI host](../../ui/host/README.md) panels. Each key is a raised node that travels when it is pressed, so a keyboard takes rays, fingertips, press pulses, the theme, curvature, and [manipulation](../../manipulation/README.md) as any toolkit panel does. The owner of a keyboard places it and decides when it shows; a hide key and the Close button only ask the owner.

A keyboard shows one of several arrangements, which the dropdown in its header lists and chooses between. The choice applies to every keyboard, and the keyboard saves it, with the layer shown, as [saved settings](../../storage/README.md#saved-settings), so both last across reloads and restarts. Switching arrangement releases held keys and modifiers and shows the arrangement's base layer. A keyboard with one arrangement has no dropdown.

The first default arrangement is a 65% board. Escape takes the place of the grave key, the arrows are at the bottom right, and a column at the right holds Delete, Page Up, Page Down, and End. The Fn key switches to a layer and back. The Fn layer has F1 to F12 on the number row, grave on Escape, Insert on Delete, and Home, End, Page Up, and Page Down on the arrows. The full-size board adds the function row, Print Screen, Scroll Lock, and Pause, a navigation cluster, and a number pad, whose keys type digits while Num Lock is on. The symbols pad types its symbols as text, so they do not follow the keymap, and its digits send keypad keys with Num Lock, so they type digits in every keymap.

A key is held from its press to its release, so the receiver repeats it as the [focus](../focus/README.md) repeat policy sets. A press that is cancelled, such as one whose ray loses tracking, releases its key. A modifier key held down applies to the keys pressed while it is held; one tapped alone latches for the next key or toggles as a lock. A change of focus, hiding, and destruction all release held keys and modifiers, so they do not carry into another receiver. Legends come from the focused receiver's keymap unless a key has a label.

A keyboard configured with keymaps sets the session keymap from the chosen one through `lunette.setKeymap`, so every seat not given its own layout follows it: applications, the physical keyboard, and the legends, which come from the receiving seat's keymap. A second dropdown in the header lists the keymaps when there is more than one, and the choice is saved with the arrangement. Choosing releases held keys and modifiers first. A keymap that does not compile is reported, and the session keymap stays as it was. When the keyboard stops, the session returns to the desktop keymap. Without configured keymaps, the keyboard leaves the session keymap alone. A dead key, which starts an accent, shows the accent's mark.

[Options](config.luau) set the arrangements, keymaps, key and legend sizes, and modifier keys. Each arrangement has a name, rows, and optional layers. Configured arrangements replace the defaults. Every layer of an arrangement shares the extent of the largest, so switching layers does not resize the panel; switching arrangement does.

## Customisation

The keys are the host kind `keyboard/key`, and their legends are `keyboard/legend`. [kinds.luau](private/kinds.luau) states the props that each receives. A plugin restyles the keys by registering a visual over `keyboard/key`, and handles `custom` actions by overriding the kind's `event`. Such a plugin requires the keyboard capability, so that it starts after the built-in kinds are registered. [`examples/keyboard/split.luau`](../../../../examples/keyboard/split.luau) has a layout and a visual.

[Contract](../../../lunette-contracts/keyboard.luau) · [Input limits](../../../lunette-contracts/docs/input.md)
