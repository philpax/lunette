-- The layout of a gizmo: the handles, where a gizmo stands on a target at a constant angular size, and the geometry of
-- each handle there. Lengths are fractions of the gizmo's size, the length of a translation arrow.
local curved = require '@lunette-plugins/graphics/curved-surface'
local facing = require '@lunette-plugins/manipulation/facing'

local layout = {}

-- A translation arrow moves along its axis, a plane handle within the plane normal to its axis, a rotation ring turns
-- about its axis, the scale handle scales uniformly, and the done handle clears the selection. `axis` is 1, 2, or 3
-- for the target's or the frame's x, y, or z, and 0 for the scale and done handles.
export type Kind = 'move' | 'plane' | 'turn' | 'scale' | 'done'
export type Handle = { read kind: Kind, read axis: number }

-- A target's pose and, for placement in front of a surface, its size in metres and bend.
export type Target = {
  read pose: Mat4,
  read width: number?,
  read height: number?,
  read curve: number?,
  read curveAxis: number?,
}

-- `head` is the head's position, or nil without a tracked head, where the size is measured at one metre. `angle` is
-- the angle in radians that an arrow subtends at the head. `frameAxes` aligns the handles with the workspace frame's
-- axes rather than the target's. `scaleHandle = false` omits the scale handle.
export type Options = {
  read head: vector?,
  read angle: number,
  read frameAxes: boolean,
  read scaleHandle: boolean?,
}

-- `pivot` is the target's centre, which a turn and a scale keep. `centre` is where the handles stand, at the pivot or
-- in front of a surface. `axes` are the three unit axes of the handles, right-handed. `view` is the unit direction from
-- the centre to the head, or nil without a tracked head. `shapes` uses the order of `HANDLES` for drawing and hit tests.
export type Placement = {
  read pivot: vector,
  read centre: vector,
  read axes: { read [number]: vector },
  read size: number,
  read view: vector?,
  read shapes: { read [number]: Shape },
  read scaleHandle: boolean,
}

-- The geometry of one handle in metres, which hit tests and drawing share. An arrow runs from `from` to `tip`, with
-- its head from `neck`. A square is centred on `centre` and spans `half` along `u` and `v`. A ring of `radius` lies
-- about `centre` in the plane of `u` and `v`. A ball is a sphere at `centre`. `reach` is how far from the drawn
-- handle a hit still lands.
export type Shape =
  {
    read kind: 'arrow',
    read from: vector,
    read neck: vector,
    read tip: vector,
    read radius: number,
    read head: number,
    read reach: number,
  }
  | { read kind: 'square', read centre: vector, read u: vector, read v: vector, read half: number, read reach: number }
  | {
    read kind: 'ring',
    read centre: vector,
    read u: vector,
    read v: vector,
    read radius: number,
    read thickness: number,
    read reach: number,
  }
  | { read kind: 'ball', read centre: vector, read radius: number, read reach: number }

local function handle(kind: Kind, axis: number): Handle
  return table.freeze { kind = kind, axis = axis }
end

-- Every handle in a fixed order, which a surface's hit reports by index.
layout.HANDLES = table.freeze {
  handle('move', 1),
  handle('move', 2),
  handle('move', 3),
  handle('plane', 1),
  handle('plane', 2),
  handle('plane', 3),
  handle('turn', 1),
  handle('turn', 2),
  handle('turn', 3),
  handle('scale', 0),
  handle('done', 0),
} :: { read [number]: Handle }

local INDEX: { [Handle]: number } = {}
for index, which in layout.HANDLES do
  INDEX[which] = index
end

-- How far in front of the target's surface the handles stand.
local LIFT = 0.2
-- An arrow's start, the start of its head, and its tip along its axis; its shaft's radius, its head's radius, and how
-- far from its axis a hit lands.
local ARROW_START, ARROW_NECK, ARROW_TIP = 0.2, 0.78, 1
local SHAFT, HEAD, ARROW_REACH = 0.025, 0.07, 0.09
-- A plane handle's centre along each of the two axes it spans, and its half-width.
local PLANE_OFFSET, PLANE_HALF = 0.34, 0.09
-- A ring's radius, its drawn thickness, and how far from its circle a hit lands.
local RING_RADIUS, RING_THICKNESS, RING_REACH = 1.25, 0.02, 0.07
-- A drag reads a ring's radius, and below the scale handle's distance from the centre.
layout.RING_RADIUS = RING_RADIUS
-- The scale and done handles' distance from the centre along their diagonals, and their radius.
local BALL_DISTANCE, BALL_RADIUS = 1.55, 0.1
layout.BALL_DISTANCE = BALL_DISTANCE
-- The nearest the head is measured from, so a gizmo at the head keeps a size.
local NEAREST = 0.1

local function unit(value: vector): vector
  return vector.normalize(value)
end

local function column(pose: Mat4, x: number, y: number, z: number): vector
  local dx, dy, dz = pose:mul(x, y, z, 0)
  return unit(vector.create(dx, dy, dz))
end

-- The two axes that span the plane normal to an axis, in right-handed order, so a turn by a positive angle about the
-- axis turns the first towards the second.
function layout.across(axes: { read [number]: vector }, axis: number): (vector, vector)
  local first = axis % 3 + 1
  return axes[first], axes[first % 3 + 1]
end

-- The depth along the panel's normal, positive in front, of the chord through the edges of a panel bent by `curve`
-- about an axis turned by `curveAxis` from its vertical: zero for a flat panel, in front of the centre for a panel
-- that bends towards the viewer, and behind it for one that bends away.
function layout.chord(width: number, height: number, curve: number, curveAxis: number): number
  local surface = curved.surface(width, height, curve, curveAxis)
  local bend = surface.curve
  if bend == 0 then
    return 0
  end
  -- The distance from the centre to the edge along the direction the panel bends.
  local c, s = math.abs(math.cos(curveAxis)), math.abs(math.sin(curveAxis))
  local half = math.min(if c > 1e-9 then width / 2 / c else math.huge, if s > 1e-9 then height / 2 / s else math.huge)
  return (1 - math.cos(math.min(math.abs(bend) * half, math.pi))) / bend
end

-- The geometry of a handle about a centre with the axes and the size.
local function shapeAt(centre: vector, axes: { read [number]: vector }, size: number, which: Handle): Shape
  local kind = which.kind
  if kind == 'move' then
    local axis = axes[which.axis]
    return {
      kind = 'arrow',
      from = centre + axis * (ARROW_START * size),
      neck = centre + axis * (ARROW_NECK * size),
      tip = centre + axis * (ARROW_TIP * size),
      radius = SHAFT * size,
      head = HEAD * size,
      reach = ARROW_REACH * size,
    }
  elseif kind == 'plane' then
    local u, v = layout.across(axes, which.axis)
    return {
      kind = 'square',
      centre = centre + (u + v) * (PLANE_OFFSET * size),
      u = u,
      v = v,
      half = PLANE_HALF * size,
      reach = PLANE_HALF * size,
    }
  elseif kind == 'turn' then
    local u, v = layout.across(axes, which.axis)
    return {
      kind = 'ring',
      centre = centre,
      u = u,
      v = v,
      radius = RING_RADIUS * size,
      thickness = RING_THICKNESS * size,
      reach = RING_REACH * size,
    }
  end
  -- The scale handle sits beyond the lower right of the handles' first two axes, and the done handle beyond the upper
  -- left.
  local diagonal = if kind == 'scale' then axes[1] - axes[2] else axes[2] - axes[1]
  return {
    kind = 'ball',
    centre = centre + unit(diagonal) * (BALL_DISTANCE * size),
    radius = BALL_RADIUS * size,
    reach = BALL_RADIUS * size,
  }
end

-- Places a gizmo at the target's centre, or in front of its surface or curved panel chord when it has dimensions.
function layout.place(target: Target, options: Options): Placement
  local pose = target.pose
  local pivot = facing.position(pose)
  local normal = column(pose, 0, 0, 1)
  local width, height = target.width, target.height
  local chord = if width and height then layout.chord(width, height, target.curve or 0, target.curveAxis or 0) else 0
  local base = pivot + normal * math.max(chord, 0)
  local head = options.head
  local distance = if head then math.max(vector.magnitude(head - base), NEAREST) else 1
  local size = math.tan(options.angle) * distance
  local axes = table.freeze(
    if options.frameAxes
      then { vector.create(1, 0, 0), vector.create(0, 1, 0), vector.create(0, 0, 1) }
      else { column(pose, 1, 0, 0), column(pose, 0, 1, 0), normal }
  )
  local centre = if width and height then base + normal * (size * LIFT) else pivot
  local toward = if head then head - centre else nil
  local shapes: { Shape } = {}
  for index, which in layout.HANDLES do
    shapes[index] = table.freeze(shapeAt(centre, axes, size, which))
  end
  return table.freeze {
    pivot = pivot,
    centre = centre,
    axes = axes,
    size = size,
    view = if toward and vector.magnitude(toward) > 1e-9 then vector.normalize(toward) else nil,
    shapes = table.freeze(shapes),
    scaleHandle = options.scaleHandle ~= false,
  }
end

-- The geometry of a handle on a placement.
function layout.shape(placement: Placement, which: Handle): Shape
  local index = INDEX[which]
  assert(index, 'gizmo: a handle is one of the listed handles')
  return placement.shapes[index]
end

function layout.visible(placement: Placement, which: Handle): boolean
  return which.kind ~= 'scale' or placement.scaleHandle
end

-- Whether the head sees a handle too nearly edge on to follow a ray on it: a plane handle whose plane lies within
-- `facing.ALIGNED` of the direction to the head, which the head sees as a line. Such a handle draws muted and takes
-- no hit or touch. An arrow seen end on and a ring seen edge on still follow a ray, as the drags state.
function layout.muted(placement: Placement, which: Handle): boolean
  local view = placement.view
  return which.kind == 'plane'
    and view ~= nil
    and math.abs(vector.dot(placement.axes[which.axis], view)) < math.sin(facing.ALIGNED)
end

return table.freeze(layout)
