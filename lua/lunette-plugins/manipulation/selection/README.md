# Selection

The `selection` entry provides `lunette/selection`, which the [selection contract](../../../lunette-contracts/selection.luau) declares: the set of targets that the precise tools act on. The set holds at most one target; [#98](https://github.com/philpax/lunette/issues/98) raises that limit without changing the service.

The plugin contributes the adjust action to the panel context menu through the [menu contract](../../../lunette-contracts/menu.luau). The adjust action selects that panel, and the adjust binding selects the panel under the mouse cursor. Selecting a panel shows the gizmo, and the inspector opens the panel's Settings popup at the Transform section. The done action in the gizmo and in the Transform section, selecting another target, the adjust action or the adjust binding on the selected target, and closing or hiding the target each clear the selection. The escape key does not clear the selection, because the selected panel's content keeps keyboard focus and receives it. Selection never takes keyboard focus, so the selected panel's content keeps receiving pointer and keyboard input. Coarse manipulation needs no selection.

The [gizmo](../gizmo/README.md), the [inspector](../inspector/README.md), and the nudge bindings of the [keyboard chords](../chords/README.md) read the selection through this service. [Selection](../../../../docs/development/ui/manipulation.md#selection) records the design.

[Contract guarantees](../../../lunette-contracts/docs/manipulation.md) · [Bindings](../../../../docs/users/bindings/selection.md) · [Workflow](../../../../docs/users/desktop-configuration.md#moving-and-shaping-panels)
