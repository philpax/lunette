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

-- The largest distance in metres that a position snap moves a panel, and the largest angle in radians that an
-- orientation snap turns it.
export type Tuning = {
  read distance: number,
  read angle: number,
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
  points: { vector },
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
