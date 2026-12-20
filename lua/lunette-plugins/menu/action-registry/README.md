# Menu actions

Stores actions for the separate [wrist-menu renderer](../wrist-menu/README.md). Plugins register actions through the [menu contract](../../../lunette-contracts/menu.luau). An action can carry an SVG icon for renderers short of space, and a toggle can swap its icon to show its state; the label still names the action. Panel actions are the actions that a panel's context menu offers for the panel it opens on. They keep their own id namespace, and each one decides per surface whether it appears and whether it is disabled.
