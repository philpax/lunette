# Desktop input

Delivers physical keys to the focused target as held presses, and committed text to a focused toolkit field. Physical input arrives through the frame dispatch from host input capture or from the desktop window, and each event carries its source. A window takes both, and a monitor mirror takes captured keys only, because the host desktop already receives the window's. A live session's key routing and then the bindings run first, in the [key routing order](../../../lunette-contracts/docs/input.md#key-routing-order), and while a mirror holds focus this entry tells the bindings service that the keys belong to the host desktop. A bindings-provider outage does not disable typing.

[Physical input protocol](../../../lunette-contracts/docs/input.md)
