-- Gizmo geometry: where a gizmo's handles lie around a target at a constant angular size, which handle a ray or a
-- fingertip meets, and the proposal that a drag of a handle makes, constrained to that handle's degree of freedom.
-- Every pose, position, and direction is in the workspace frame. Lengths in the layout are fractions of the gizmo's
-- size, the length of a translation arrow, which subtends a fixed angle at the head. A placement holds its handles'
-- shapes, which its hit tests and drawing share. The library reads no device, caches nothing between calls, and
-- acquires no resources. docs/development/ui/manipulation.md#gizmo specifies the gizmo.
local layout = require '@self/private/layout'
local hits = require '@self/private/hits'
local drags = require '@self/private/drags'

export type Kind = layout.Kind
export type Handle = layout.Handle
export type Target = layout.Target
export type Options = layout.Options
export type Placement = layout.Placement
export type Shape = layout.Shape
export type Drag = drags.Drag

return table.freeze {
  -- Every handle in a fixed order, which a surface's hit reports by index.
  HANDLES = layout.HANDLES,
  chord = layout.chord,
  place = layout.place,
  shape = layout.shape,
  hit = hits.hit,
  touch = hits.touch,
  distance = hits.distance,
  pointOn = drags.pointOn,
  rayOn = drags.rayOn,
  offTrack = drags.offTrack,
  begin = drags.begin,
  propose = drags.propose,
  constraint = drags.constraint,
}
