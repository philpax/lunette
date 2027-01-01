# Window arrangement

Arranges windows without poses using a named layout. Saved poses and windows dropped during this activation stay untouched; a drop does not move neighbouring panels.

Each workspace is arranged separately. Pinned windows are arranged with the active workspace. A window in several workspaces is arranged only once, with the active workspace if it belongs there. Windows with no workspace are left alone.

The `tags` setting limits arrangement to windows in at least one of the listed tags. An empty list adds no restriction. Without a workspace provider, tags form the groups instead. Selected tags take priority, then configuration order; an empty tag list also includes untagged windows.

[Options](config.luau) · [Layout examples](../../../../examples/layout/) · [Placement precedence](../../../../docs/development/standard-plugins.md#placement)
