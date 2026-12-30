# Keyboard focus

The `desktop/keyboard-focus` entry decides where the keyboard goes from what lies under the mouse cursor. [Desktop configuration](../../../../docs/users/desktop-configuration.md#keys-and-chords) states the rule for the user, and [Key routing](../../../../docs/development/ui/manipulation.md#key-routing) its reasons. The entry is a policy over public contracts, so a replacement changes the rule without changes elsewhere. It reads what lies under the cursor from the interaction service, gives focus through the mouse's pointer or a surface's `followFocus`, and claims the keys and the mouse with the bindings service.

- Motion of the mouse gives focus to the content that it reaches. The interaction service reports motion after a held button or a session, and a held key other than a modifier defers it here, so one stroke or drag never parts between two panels.
- A frame gives no focus. The plugin claims the keys for lunette from the motion that reaches the frame until the cursor leaves it, and the focused target keeps its focus, so a window sees no change as the cursor crosses its frame. A frame that something else moves under a still cursor claims nothing.
- A toolkit panel that takes focus by itself, such as the menu, keeps the keys on every frame until the mouse reaches another panel's content or presses something. Its close returns them to the panel that the mouse was last on. A window that closes returns them to nothing, because the user would type on into another application.
- A mirror's content gives the mouse to the host desktop, and a focused mirror gives it the keys. The focus that the mouse gave a mirror ends when the mouse leaves the content, and returns to no other panel. A mirror that a controller or a hand pressed keeps it.

The clear-focus binding ends the focus that the mouse gave. With the `click` rule, motion neither gives focus nor ends it, frames claim as with `follow`, and a mirror that a click focused keeps the typing but claims the chords only while the cursor is on its content.

When a workspace provider is active, a switch checks the content under the current mouse position after workspace visibility changes. If that content takes no keys, focus returns to the new workspace's last focused panel if it is still visible and can take keys. Otherwise focus clears. A focused panel outside workspaces, such as the wrist menu, keeps its keys. Hidden panels lose their keyboard route; a toolkit panel can restore its last focused text field when it gets focus again. The switch rule applies to both `follow` and `click`.

[Options](config.luau) · [Bindings](../../../../docs/users/bindings/desktop/keyboard-focus.md) · [Input protocol](../../../lunette-contracts/docs/input.md#focus-that-follows-the-mouse)
