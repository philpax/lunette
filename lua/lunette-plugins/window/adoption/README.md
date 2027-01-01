# Adoption

Connects eligible compositor windows to placement. The [desktop consumer](../adoption-controller/README.md) supplies default tags, filtering, and optional pose memory.

The filter runs before rules; resolved `adopt = false` excludes a window. An excluded window does not consume a launcher workspace handoff. Stopping adoption removes its placements without closing windows.

[Contract](../../../lunette-contracts/adoption.luau) · [Placement precedence](../../../../docs/development/standard-plugins.md#placement)
