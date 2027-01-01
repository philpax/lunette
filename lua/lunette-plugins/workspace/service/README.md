# Workspaces

The desktop assigns each participating panel to one workspace, pins it across all workspaces, or leaves it unassigned and hidden. A switch changes only the workspace owner's hide effects. Unpinning or explicitly reopening a toolkit panel moves it to the active workspace. Reopening does not record an undo entry. A creator can exclude a panel from workspaces independently of the Hide panels action.

Creation selects an unnamed workspace. An inactive unnamed workspace disappears when its last member or hold ends. Pinned panels do not count as members. Deletion transfers members to the workspace active afterwards. Deleting the active workspace selects the most recently active survivor. If no other workspace has been active, the provider selects the earliest remaining workspace from the initial configuration. Assignment and pin changes enter history. A group operation records one entry. A send to a new workspace leaves the active workspace unchanged. Undo can restore an automatically removed workspace with the same id. Explicit deletion does not enter history.

Panels that a grab holds follow the user through a switch. The workspace that they leave stays until the grab ends, even when it is unnamed and empty, so a cancelled grab can return them.

## Persistence

The versioned `workspaces.saved` file holds workspace ids, names, activation history, pins, and returning panel membership. Native panels use the arrangement's application or monitor identity and slot. The toolkit host scopes each persistence key to its creator entry. A native window property carries current membership and pinning across source reloads. A fresh window restores only its saved pin, apart from the first opening that uses migrated membership. A window that the arrangement [recognises](../../layout/persistence/README.md#returning-windows) returns to its workspace or its pin, unless the user moved it since it opened. If its unnamed workspace disappeared meanwhile, the workspace comes back under the same id and takes a new place in the list and the grid. An explicitly deleted workspace does not come back. A returning toolkit panel or mirror restores membership as well as pinning. Saved returning memberships keep their workspaces alive until the panels appear.

Version 1 is the first workspace store. Version 2 adds the unnamed workspaces that disappeared, up to a limit, so that windows can bring them back. When the file is absent, configuration supplies the initial set. An older build ignores the workspace store and never writes it. The provider reports unreadable and newer stores and leaves their bytes unchanged. The provider writes a valid store atomically. [Panel persistence](../../layout/persistence/README.md#workspace-migration) owns compatibility for the arrangement file.

If several saved tags match workspace names, the first configured name supplies membership. Matching saved tags stop being tags. A saved untagged mirror joins the first configured workspace. Other tags remain general groups.

[Options](config.luau) · [Service contract](../../../lunette-contracts/workspaces.luau) · [Workspace workflow](../../../../docs/users/desktop-configuration.md#windows-monitors-and-workspaces)
