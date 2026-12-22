-- The types and panel geometry that the alignment parts share: a panel's centre, axes, angles, edge midpoints, outline,
-- and bend, in the workspace frame, where up is +Y.
local curved = require '@lunette-plugins/graphics/curved-surface'
local facing = require '@lunette-plugins/manipulation/facing'

local shape = {}

-- A panel's pose, whose position is the panel's centre and whose +Z faces the viewer, its size in metres, and its
-- signed curve, the inverse of the bend radius, with the bend axis's angle from the panel's vertical.
export type Panel = {
  read pose: Mat4,
  read width: number,
  read height: number,
  read curve: number,
  read curveAxis: number,
}

-- What a session leaves free: orthonormal bases of the directions the position can move along and of the axes the
-- orientation can turn about, with three for a free part, as the interaction contract's subspace gives them.
export type Subspace = {
  read translation: { read [number]: vector },
  read rotation: { read [number]: vector },
}

-- How far snaps reach. `distance` is the furthest in metres that an alignment pulls a panel's position from, and `angle`
-- the furthest in radians that it pulls an orientation from. Within the `hold` fraction of that reach the panel holds
-- the alignment exactly, and from there the pull eases to nothing at the reach, so a panel that moves slowly through an
-- alignment never jumps. A `hold` of one holds everywhere within reach. Only panels within `near` metres of the target
-- are aligned with, and their reach shrinks over the outer half of that distance.
export type Tuning = {
  read distance: number,
  read angle: number,
  read hold: number,
  read near: number,
}

-- The head's position, which facing turns towards, or nil when the head is not tracked.
export type View = {
  read head: vector?,
}

-- A guide is a segment that shows one alignment that holds.
export type GuideKind = 'edge' | 'centre' | 'plane' | 'spacing' | 'level' | 'facing'
export type Guide = {
  read kind: GuideKind,
  read from: vector,
  read to: vector,
}

-- A panel's geometry: its centre, axes, and angles, its edge midpoints, sample points on its outline and their lowest
-- and highest along the frame's up, and for a curved panel its bend axis's direction, a point on that axis, and the
-- radius.
export type Shape = {
  centre: vector,
  right: vector,
  up: vector,
  front: vector,
  yaw: number,
  pitch: number,
  roll: number,
  width: number,
  height: number,
  left: vector,
  rightEdge: vector,
  top: vector,
  bottom: vector,
  read points: { vector },
  lowest: number,
  highest: number,
  curve: number,
  bend: vector?,
  bendPoint: vector?,
  radius: number?,
}

shape.UP = vector.pack(0, 1, 0)
-- Directions within this angle, in radians, are parallel. A position alignment within this many metres holds, and an
-- orientation alignment within this many radians.
shape.PARALLEL = 1e-3
shape.HOLDS = 1e-5
shape.HOLDS_ANGLE = 1e-5

-- Bend radii within this fraction of each other are the same radius.
local SAME_RADIUS = 1e-3

local UP = shape.UP

local function axis(orientation: Mat4, x: number, y: number, z: number): vector
  local dx, dy, dz = orientation:mul(x, y, z, 0)
  return vector.normalize(vector.pack(dx, dy, dz))
end

-- The lowest and the highest of the points along a unit direction.
local function span(points: { vector }, direction: vector): (number, number)
  local low, high = math.huge, -math.huge
  for _, point in points do
    local along = vector.dot(point, direction)
    low, high = math.min(low, along), math.max(high, along)
  end
  return low, high
end

function shape.of(panel: Panel, pose: Mat4): Shape
  local width, height = panel.width, panel.height
  local surface = curved.surface(width, height, panel.curve, panel.curveAxis)
  local centre = facing.position(pose)
  local orientation = facing.orientation(pose)
  local right, up, front = axis(orientation, 1, 0, 0), axis(orientation, 0, 1, 0), axis(orientation, 0, 0, 1)
  local function at(u: number, v: number): vector
    local x, y, z = curved.point(surface, u, v)
    return centre + right * x + up * y + front * z
  end
  local yaw, pitch, roll = facing.angles(orientation)
  local left, rightEdge, top, bottom = at(0, height / 2), at(width, height / 2), at(width / 2, 0), at(width / 2, height)
  local points = { left, rightEdge, top, bottom, at(0, 0), at(width, 0), at(0, height), at(width, height) }
  local lowest, highest = span(points, UP)
  local result: Shape = {
    centre = centre,
    right = right,
    up = up,
    front = front,
    yaw = yaw,
    pitch = pitch,
    roll = roll,
    width = width,
    height = height,
    left = left,
    rightEdge = rightEdge,
    top = top,
    bottom = bottom,
    points = points,
    lowest = lowest,
    highest = highest,
    curve = surface.curve,
  }
  if surface.curve ~= 0 then
    local turn = panel.curveAxis
    result.bend = vector.normalize(right * -math.sin(turn) + up * math.cos(turn))
    result.bendPoint = centre + front / surface.curve
    result.radius = math.abs(1 / surface.curve)
  end
  return result
end

-- Moves a shape in place, which costs no new shape for each alignment that a snap applies.
function shape.move(given: Shape, by: vector): ()
  given.centre += by
  given.left += by
  given.rightEdge += by
  given.top += by
  given.bottom += by
  local points = given.points
  for index = 1, #points do
    points[index] += by
  end
  local rise = vector.dot(by, UP)
  given.lowest += rise
  given.highest += rise
  local bendPoint = given.bendPoint
  if bendPoint then
    given.bendPoint = bendPoint + by
  end
end

-- The half of a flat rectangle's extent along a unit direction.
local function half(given: Shape, direction: vector): number
  return (
    math.abs(vector.dot(given.right, direction)) * given.width
    + math.abs(vector.dot(given.up, direction)) * given.height
  ) / 2
end

-- The gap between two flat rectangles along a unit direction, or zero where they overlap along it.
local function gapAlong(first: Shape, second: Shape, direction: vector): number
  local between = math.abs(vector.dot(second.centre - first.centre, direction))
  return math.max(between - half(first, direction) - half(second, direction), 0)
end

-- The gap in metres between two panels, measured along the second one's axes, or zero where they overlap. A curved
-- panel counts as flat.
function shape.apart(first: Shape, second: Shape): number
  local across, along = gapAlong(first, second, second.right), gapAlong(first, second, second.up)
  return vector.magnitude(vector.create(across, along, gapAlong(first, second, second.front)))
end

-- The fraction of the full reach at which another panel's alignments pull the target: whole up to half the near
-- distance, and shrinking to nothing at it, so a panel that comes near never starts to pull at once.
function shape.nearness(target: Shape, other: Shape, near: number): number
  return math.clamp(2 * (1 - shape.apart(target, other) / near), 0, 1)
end

-- The part of the offset to an alignment that the target moves: all of it within the hold fraction of the reach, and
-- from there a part that eases to nothing at the reach.
function shape.pull(offset: number, reach: number, hold: number): number
  local size = math.abs(offset)
  if size > reach then
    return 0
  end
  local held = reach * hold
  if size <= held then
    return offset
  end
  return math.sign(offset) * (size - (size - held) / (1 - hold))
end

-- The reach of an alignment whose neighbour on the other side of the target lies `spacing` away with its own reach.
-- Two alignments that would overlap share the space between them, so the target crosses from one to the other without
-- a jump.
function shape.shared(reach: number, neighbour: number, spacing: number): number
  local both = reach + neighbour
  return if both > spacing then reach * spacing / both else reach
end

-- The pose at a centre with an orientation, without scale.
function shape.posed(centre: vector, orientation: Mat4): Mat4
  return lovr.math.newMat4():translate(centre):rotate(orientation:getOrientation())
end

-- The lowest, the middle, and the highest of a shape along a unit direction. Every two panels compare their extents
-- along the frame's up, so a shape keeps those.
function shape.extent(given: Shape, direction: vector): (number, number, number)
  if direction == UP then
    return given.lowest, vector.dot(given.centre, direction), given.highest
  end
  local low, high = span(given.points, direction)
  return low, vector.dot(given.centre, direction), high
end

function shape.sameRadius(first: Shape, second: Shape): boolean
  local a, b = first.radius, second.radius
  return a ~= nil and b ~= nil and math.abs(a - b) <= SAME_RADIUS * math.max(a, b)
end

-- The direction without its part along the frame's up.
function shape.flat(direction: vector): vector
  return direction - UP * vector.dot(direction, UP)
end

function shape.parallel(a: vector, b: vector): boolean
  return vector.magnitude(vector.cross(a, b)) < math.sin(shape.PARALLEL)
end

-- The angle wrapped into [-pi, pi).
function shape.wrap(angle: number): number
  return (angle + math.pi) % (2 * math.pi) - math.pi
end

return table.freeze(shape)
