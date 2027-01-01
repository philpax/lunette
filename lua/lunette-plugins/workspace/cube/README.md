# Cube switcher

The `desktop/workspace-cube` entry shows workspaces as miniatures in a three-dimensional grid of tiles. The cursor starts on the active workspace, and choosing a tile switches to its workspace or creates one in a free tile. The [grid](../grid/README.md) owns the cells, and the [slide](../slide/README.md) animates the switch while it runs. [Desktop configuration](../../../../docs/users/desktop-configuration.md#the-workspace-cube) describes the workflow, and the [bindings reference](../../../../docs/users/bindings/desktop/workspace-cube.md) lists the keys.

## Sending panels

The send binding and the panel context menu open the switcher for the panel, or for the whole selection when the panel is in it. A choice then moves those panels and leaves the active workspace, and nothing slides. The line below the volume names the panels and the destination. A panel that closes while the switcher is open drops out of the choice.

## Input

The open switcher holds key routing through a session of the interaction service, as a mouse drag of a panel does, so no key reaches an application or another binding. One surface takes every ray in front of the scene, so no hover or press reaches a panel. Fingertips are withheld from other panels, except from the wrist menu, other essential panels, and the recovery panel. The session, the surface, and the withholding end together when the switcher closes, when a step of it raises, and when the plugin stops. Escape, the end of host input capture, and a change of the workspace frame end the session, which closes the switcher.

A press takes the cursor to the pressed tile, and the drag moves it from there, one tile for each tile's width that the ray moves in the plane facing the user. Letting go chooses, so a click chooses the pressed tile. Each pointer drags through a session, so the precision modifier and the tracking grace period apply as they do to a panel grab. A pointer or a fingertip that loses tracking for longer leaves the switcher open and chooses nothing. The wheel steps by notches, and the thumbstick steps once for a push and repeats while it is held. A bare hand has neither, so a pinching hand moves the cursor in depth by moving towards or away from the user. A fingertip presses a tile by entering it and lets go by drawing back.

A ray meets what a tile draws. A workspace takes it anywhere in its tile. A free tile takes it at its sign, so a workspace seen through free tiles can be pressed. A ray that meets neither takes the nearest free tile, first in the layer of the cursor. A thinned tile lets the ray through.

A press on a tile is a press of a visible control, so the switcher registers no binding for it.

## Appearance

- The 3x3x3 volume around the cursor shows in full. Tiles beyond it fade within two tiles, and tiles close to the eye fade too.
- A workspace stands on a plate with its name in front. Its panels and the pinned panels keep their relative poses and sizes, as a switch to the workspace shows them. A pinned panel that is hidden is left out. One turn about the vertical makes the arrangement face the user, because the panels otherwise show their edges when they stand to one side of the workspace frame.
- A free tile is the outline of a plate with a plus sign.
- A thick bracket surrounds the tile at the cursor, and a line below the volume says what a choice does. The active workspace carries a label that says Active.
- Tiles between the eye and the cursor thin by the `thinning` option, and what stands on them fades faster than their plates. The tile at the cursor has an opaque backing, so the tile behind it does not show through.
- The scene darkens by the `dim` option. The switcher draws over it whatever its depth, because a panel at arm's length would otherwise stand inside the volume.

The defaults were chosen from offscreen renders and kept after a trial in a headset.

## Cost

The volume and its fade bound the tiles to 5 on each side. A free tile takes one draw. A workspace takes a plate, a name, and its panels, and only tiles in or entering the inner volume draw names and panels. The `panels` option bounds the panels drawn in one frame across all tiles, and the tiles nearest the cursor take them first. A miniature holds at most 12 panels, and its label counts the ones left out. Each miniature draws the pinned panels again, so they take only what the workspaces' own panels leave of both bounds. A native panel takes one draw for its content, one for a border, and one for each child surface, and a toolkit panel takes one for its boxes, one for each image, and one for each glyph page. The panels are drawn from their live textures, so no miniature is rendered to a texture of its own. The arrangement of the miniatures is computed when a workspace, a cell, or a panel changes, and otherwise four times a second. A closed switcher draws and computes nothing.

## Limits

- A monitor mirror pauses its capture while hidden, so its miniature shows the last frame. A panel without a frame shows its title.
- Windows that draw through composition layers, which the panel service's `rendering` option selects, cover the switcher, because layers are composited over the scene.
- Names use LÖVR's default font, which lacks many scripts.
- A miniature leaves out titlebars.

[Options](config.luau)
