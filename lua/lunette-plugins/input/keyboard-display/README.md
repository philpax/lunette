# Keyboard display

Shows one shared keyboard for focused local receivers that request one, or after an explicit show action. A toolkit text field requests it when the user works with a controller or a hand, as [UI host](../../../lunette-contracts/panels-and-ui.md#ui-host) describes. Configuration patches use its entry id `desktop/keyboard`, despite the module path `@lunette-plugins/input/keyboard-display`.

Manual show survives the end of field editing; explicit hide clears both manual and automatic visibility without clearing field contents. A field that the mouse only moved away from keeps the keyboard until it takes focus back or blurs. The keyboard stays in place as the head moves and repositions only when shown again. The display saves whether the keyboard was shown by an explicit show action, so such a keyboard shows again when the session starts or reloads; a keyboard shown only for a focused field does not. [Placement memory](../../layout/placement-memory/README.md) returns it to where it was left. A keyboard opened during the session appears in front of the head instead and takes only its saved size.

The keyboard's Close button and its hide keys hide it as explicit hide does. A suppressed keyboard is out of sight and keeps the intent to show it.

[Options](config.luau) · [Contract](../../../lunette-contracts/keyboard-display.luau)
