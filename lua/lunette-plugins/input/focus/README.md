# Focus

Routes keyboard input to native sinks or local receivers. A virtual source sends strokes with explicit modifiers. The physical source holds each key on the sink that received its press until the key is released, and leads the held modifiers onto a sink before a key or a mouse gesture.

A target takes focus by choice, or because a pointer moved onto it. The second suspends the local receiver that had focus instead of blurring it, as [Focus that follows the mouse](../../../lunette-contracts/docs/input.md#focus-that-follows-the-mouse) states.

When the panels service is available, locked panel sinks refuse native focus. A lock change releases routed input and withdraws every matching native seat authority, including prior routes. Unlock does not restore focus. Panels service detach withdraws native focus before disconnecting; focus also operates without a panels provider.

The [options](config.luau) set the key repeat policy. Focus applies it to every seat through `lunette.setKeyRepeat`, so applications repeat held keys with it, and repeats a virtual source's held key on a local receiver with the same values.

[Contract](../../../lunette-contracts/focus.luau) · [Input protocol](../../../lunette-contracts/docs/input.md)
