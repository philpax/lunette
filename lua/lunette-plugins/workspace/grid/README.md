# Workspace grid

The `desktop/workspace-grid` entry provides `lunette/workspace-grid`, which gives each workspace a cell in a three-dimensional grid. The first workspace has the origin. The [contract guarantees](../../../lunette-contracts/policy-services.md#workspace-grid) state how a workspace takes a cell and gives it up. Equal distances resolve to the active workspace's own depth and height first, then to the right, up, and towards the user.

The versioned `workspace-grid.saved` file holds each workspace id with its cell. It is separate from the workspace store, which holds no positions, and from the display order of the list switcher. The provider writes it atomically after each change. It reports an unreadable file or one from a newer version, leaves its bytes unchanged, and keeps the cells of that session in memory. A build without the grid ignores the file.

[Options](config.luau) · [Service contract](../../../lunette-contracts/workspace-grid.luau)
