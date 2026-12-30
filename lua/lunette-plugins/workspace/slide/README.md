# Workspace slide

The `desktop/workspace-slide` entry provides `lunette/workspace-slide`. The outgoing workspace slides out and fades, and the incoming one slides in from the direction of its cell, as the user sees the grid at that moment. The [cube switcher](../cube/README.md) switches through it. Shortcuts and lists switch instantly. The [contract guarantees](../../../lunette-contracts/policy-services.md#workspace-slide) state what the slide leaves unchanged.

The switch happens first, so the workspace provider, the saved state, and other plugins see an instant switch. The provider then holds the incoming panels hidden and draws both sets displaced through the `drawAt` operations of the panel registry and the UI host. No pose passes through a setter, so nothing that follows poses reacts. Each titlebar slides with its window. Pinned panels and panels outside workspaces stay still. A panel that another plugin hides, such as through Hide panels, does not slide in.

The slide ends at once in the final state when another change of the workspaces arrives, including a second switch, a new name, or a membership change. It does not start under reduced motion, without a cell for both workspaces, or while the head is untracked. The incoming panels count as hidden while it runs, so their applications draw at the rate of hidden windows and a panel can show its last frame.

The whole scene moves around the user, so the distance and the duration are short by default. A distance or a duration of zero turns the animation off.

[Options](config.luau) · [Service contract](../../../lunette-contracts/workspace-slide.luau)
