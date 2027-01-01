# Panel persistence

The `desktop/persistence` entry saves and restores two files. The arrangement holds placement: panel poses relative to the [workspace frame](../../session/workspace-frame/README.md), sizes, content sizes and pixel densities, and tags. Only a window that a resize or a restore put at a density saves its content size and density, and it restores at them rather than scaled: the restore asks its client for the saved content size, and the saved density determines its size in metres, whatever size the client commits. Any other window asks its client for nothing and fits the saved size in metres in its own shape, because a later window of the same application can take the slot with content of another shape. A window that its title identifies is the exception, as [Returning windows](#returning-windows) describes. A monitor mirror restores its width, so a change of the host's resolution or scale between runs keeps its size in metres. The properties store holds each panel's curve, axis, input lock, and transform lock.

Windows match by application id and slot; a live window keeps its slot through provider outages and source reloads. A new window takes the lowest free slot, so slots alone tell an application's windows apart only by the order in which they open. [Returning windows](#returning-windows) describes how titles do better. Monitor panels restore when their monitors appear, and two live mirrors of one monitor take distinct slots. A save keeps the saved entries of absent panels, such as a closed application or a monitor not yet mirrored, so they restore when the panel returns. The properties store does the same, keyed by a `PanelId`: a window application id plus slot, a monitor key plus slot, or a toolkit panel name. Only a top-level world toolkit panel joins the store; titlebars, dialogs, follow panels, and overlays stay out. A creator's explicit property wins over a stored one.

The properties store saves immediately after a committed curve or axis change or either lock toggle. A committed scale of a bent window or mirror changes its curve, so it saves the curve that belongs to the new size. A drop queues an arrangement save. A drop is the commit of a manipulation session that moved a panel, so grabs, keyboard chords, the gizmo, the inspector, the frame handles, undo, and redo all save. The plugin saves once at the end of the update when several drops occur, including the per-panel drops from a group move. Unload flushes a queued arrangement save. A dropped panel that closes before the flush keeps its drop pose. Quit always saves the arrangement, and an explicit arrangement save runs immediately. A window that shows another page, goes to another workspace, or closes does none of these, so every 30 seconds the plugin also saves when such a change is not in the file. A crash therefore loses little that recognises the windows again.

A curve preview, panel removal, or restore does not queue a save. Saves replace each file atomically through `lunette.saveFile`. An arrangement save writes the properties store first. The plugin reports unreadable files and newer formats and leaves them untouched. Save errors do not veto quit.

[Options](config.luau) · [Arrangement contract](../../../lunette-contracts/arrangement.luau) · [Migration contract](../../../lunette-contracts/arrangement-migration.luau) · [Properties contract](../../../lunette-contracts/panel-properties.luau)

## Returning windows

An application that opens its windows again, after a restart of lunette or its own, rarely opens them in the same order. The arrangement therefore also saves a fingerprint of each window's title. A new window whose title matches one takes that window's slot, and with it the pose, size, tags, and properties. The [returning windows contract](../../../lunette-contracts/returning-windows.luau) announces the match, and the workspace provider returns the window to its workspace.

A title counts only when it names the application beside something else, such as a page or a document. A title such as a shell's directory or the application's name alone never matches, because a window that goes to a hidden workspace by mistake looks lost. A window that has such a title when it is saved, such as a browser on a new tab, keeps the fingerprint of the page before. Absent windows with the same title show the same page, so the first window with that title takes the lowest of their slots.

Applications often set a title after the window opens, so a window is compared for the `recognitionTime` after it opens. It stops being compared once the user moves it. Until the application has opened its windows, an unrecognised window only borrows its slot. It stands at the slot's place, over the pose in front of the application's other windows that [adoption](../../window/adoption-controller/README.md) would give it, and fits the saved size in metres. It takes neither the content size nor the tags, and the slot's saved entry stays as it was. A recognised window and the window that it displaces trade places, so the windows that are never recognised share out the places that are left. The title of a page can change between the runs, so once the application opens no more, a window that no title recognised is compared by its content size: a browser opens each window at the size that it had. A size that two of these windows or two of the absent ones share tells neither apart. When one window and one absent window are left, they are taken for the same window.

A window that opens once its application has started opens in front of the application's other windows, and it leaves the slots of absent windows free. The first window that the launcher starts stays where it was launched until its application opens another window.

A window that can be recognised saves its content size and its density, whether or not it was resized, because its entry applies to that window alone. While a client has yet to answer a size request, a save keeps the sizes that were asked for and the pose that belongs to them.

A window that closes together with its application can come back. A window that closes while its application keeps running cannot, and neither can the windows that an application leaves out when it opens others again.

The file holds fingerprints because a title can name a private page or document. A fingerprint is a plain hash, so someone who can read the file can still test a guess against it.

## Workspace migration

The workspace provider uses the migration contract to convert saved tags from arrangement versions 1 to 4 into workspace membership when they match configured workspace names. It assigns untagged legacy mirrors to the first workspace. The migration includes absent panels and uses the same native panel identities as the arrangement and properties store.

Placement saves continue when the workspace provider is absent or cannot write its store. Each entry then keeps its legacy tags separate from current general tags, even when a live panel replaces its saved placement. Legacy tags stay withheld until migration succeeds. New general tags save and restore normally and never take part in migration.

The arrangement saves version 1 and 2 input locks to the properties store before replacing the old arrangement. After the workspace provider commits `workspaces.saved`, the arrangement drops the legacy tags from its entries and restores the legacy tags that did not become membership. An unreadable arrangement, including one with invalid entries, or a newer arrangement blocks migration and saves and remains on disk.

| Arrangement version | Compatibility |
| --- | --- |
| 1 to 4 | The current reader loads placement and withholds legacy tags. Older builds can still write versions they recognise until this file is replaced. |
| 5 | The file keeps placement and general tags. An entry that holds legacy tags still needs migration. Builds capped at version 4 or earlier refuse to read or overwrite it, so they cannot discard the legacy tags. |
| 6 | Window entries can hold a title fingerprint and a workspace. Builds capped at version 5 or earlier refuse to read or overwrite the file. |
| 7 or later | The current build refuses to read or overwrite it. |

If the workspace store saves but the arrangement write fails, keep both files. Correct the reported write error and restart lunette with the current build. The provider reuses the committed workspace data and the original tag names when it retries. Do not downgrade before the retry succeeds. Older builds can still change a version 1 to 4 file if it has not been replaced by a pending or completed save.

The [arrangement format](private/format.luau) defines placement. Poses in versions 1 to 3 use runtime space and migrate unchanged with the default workspace frame. Those versions store size in metres only. Version 4 adds frame-relative poses and the saved content size and pixel density. The [properties store](private/properties.luau) defines its own version 1 file, `panel-properties.saved`.
