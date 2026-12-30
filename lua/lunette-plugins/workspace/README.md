# Workspace

[Workspaces](service/README.md) owns workspace identity, membership, and visibility. [Tags](tags/README.md) stores named groups independently of workspaces. The `desktop/workspace-menu` entry adds the searchable Workspaces submenu and the workspace editor. It saves only the display order, by workspace ID. New workspaces appear after the saved entries, and absent workspaces are removed from the order. The provider owns workspace identity, names, and activation independently of the switcher.

[Policy guarantees](../../lunette-contracts/policy-services.md#workspaces) · [Workspace workflow](../../../docs/users/desktop-configuration.md#windows-monitors-and-workspaces)
