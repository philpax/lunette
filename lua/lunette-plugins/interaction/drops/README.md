# Drops

Publishes a notification when a manipulation session that moved a surface commits, which is the session's drop phase. An undo or a redo of a manipulation runs as a session, so each publishes a drop. The moved surface remains available to listeners during the notification. A cancelled session publishes no drop. Layout membership on drop belongs to [#71](https://github.com/philpax/lunette/issues/71); manipulation mechanisms do not decide it.

[Contract](../../../lunette-contracts/drops.luau) · [Sessions](../../../../docs/development/ui/manipulation.md#sessions)
