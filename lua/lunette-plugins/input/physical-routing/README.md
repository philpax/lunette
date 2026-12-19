# Desktop input

Routes physical keys and committed text to the focused target. Physical input arrives through the frame dispatch from host input capture or from the desktop window, and each event carries its source; routing treats both sources alike. A live session's key routing and then the bindings run first, in the [key routing order](../../../lunette-contracts/docs/input.md#key-routing-order). A bindings-provider outage does not disable typing.

[Physical input protocol](../../../lunette-contracts/docs/input.md)
