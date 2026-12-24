-- Facing and constraint geometry for manipulation mechanisms: the facing orientation, projections onto the axis, plane,
-- or rotation axis that a constraint keeps, yaw, pitch, and roll, moves within a free subspace, and where a ray falls
-- on the line, plane, or turn that a drag follows. Every function takes poses, positions, and directions in one frame,
-- which a mechanism chooses to be the workspace frame, and answers new values that the caller owns. A direction such as
-- `up` or an axis is a unit vector. The library reads no device, caches nothing, and acquires no resources.
-- docs/development/ui/manipulation.md#direct-grab specifies the facing policy.
local facing = {}

-- The half-angle, in radians, of the cone around the up and down axes as seen from the head, within which facing has
-- no defined roll.
facing.CONE = math.rad(10)

-- Below this distance a target is at the head, and has no direction to face.
local NEAR = 1e-6

-- A span that reaches along a direction by less than this fraction of a move reaches nowhere along it.
local REACH = 1e-3

-- A front whose vertical component is within this of one points straight up or down, which is a front within about
-- 1.4 milliradians of the axis. A matrix holds single-precision components, which step by 6e-8 near one, and a pose
-- that went through a chain of single-precision products drifts by several of those steps. A front that drifted off
-- the axis has a horizontal part made of rounding error, from which yaw and roll are arbitrary, so the threshold sits
-- well above that drift and well below any tilt a user sets.
local POLE = 1e-6

local function direction(pose: Mat4, x: number, y: number, z: number): vector
  local dx, dy, dz = pose:mul(x, y, z, 0)
  return vector.pack(dx, dy, dz)
end

-- The rotation of a pose, without its position or scale.
function facing.orientation(pose: Mat4): Mat4
  return lovr.math.newMat4():rotate(pose:getOrientation())
end

-- The unit direction from the position to the head, or nil at the head.
local function sight(position: vector, head: vector): vector?
  local toward = head - position
  local distance = vector.magnitude(toward)
  return if distance < NEAR then nil else toward / distance
end

-- Whether the position lies within `cone` radians of `up` or of its opposite as seen from the head, where facing has
-- no defined roll.
function facing.overhead(position: vector, head: vector, up: vector, cone: number?): boolean
  local front = sight(position, head)
  return front ~= nil and math.abs(vector.dot(front, up)) > math.cos(cone or facing.CONE)
end

-- The orientation whose front faces `head` from `position`, and whose roll comes from `last`, the previous
-- orientation. Answers nil for a position at the head, which has no direction to face.
function facing.carried(position: vector, head: vector, last: Mat4): Mat4?
  local front = sight(position, head)
  if not front then
    return nil
  end
  -- The last orientation's up keeps the roll it had, and its right takes over where that up is the front itself.
  local reference = direction(last, 0, 1, 0)
  if math.abs(vector.dot(front, reference)) > 0.999 then
    reference = vector.cross(front, direction(last, 1, 0, 0))
  end
  return lovr.math.newMat4():target(vector.zero, -front, reference)
end

-- The orientation whose front, its +Z axis, faces `head` from `position`, and whose up lies towards `up`. Within
-- `cone` radians of `up` or of its opposite, as seen from the head, facing has no defined roll, so the roll comes from
-- `last`, the previous orientation. Answers nil for a position at the head, which has no direction to face.
function facing.toward(position: vector, head: vector, up: vector, last: Mat4, cone: number?): Mat4?
  if facing.overhead(position, head, up, cone) then
    return facing.carried(position, head, last)
  end
  local front = sight(position, head)
  if not front then
    return nil
  end
  -- A target matrix points its -Z at its destination, so the front faces the head when it targets away from it.
  return lovr.math.newMat4():target(vector.zero, -front, up)
end

-- The offset that turns a facing orientation into the target's orientation, so `facing:mul(offset)` gives it back.
function facing.offset(toward: Mat4, orientation: Mat4): Mat4
  return lovr.math.newMat4(toward):invert():mul(orientation)
end

-- The pose at a position with an orientation and a scale.
function facing.place(position: vector, orientation: Mat4, scale: vector): Mat4
  return lovr.math.newMat4():translate(position):rotate(orientation:getOrientation()):scale(scale)
end

-- The pose's position and scale, the parts that facing keeps.
function facing.position(pose: Mat4): vector
  return vector.pack(pose:getPosition())
end

function facing.scale(pose: Mat4): vector
  return vector.pack(pose:getScale())
end

-- Moves a distance towards a wanted one within the limits, never past them, and never from outside them towards a
-- limit it lies beyond, so a step never jumps a target that already lies outside them.
function facing.reach(distance: number, wanted: number, minimum: number, maximum: number): number
  if wanted > distance then
    return math.max(distance, math.min(wanted, maximum))
  end
  return math.min(distance, math.max(wanted, minimum))
end

-- Turns a pose by an angle in radians about an axis through its position.
function facing.turn(pose: Mat4, axis: vector, angle: number): Mat4
  local turned = lovr.math.newMat4():rotate(angle, vector.unpack(axis)):mul(facing.orientation(pose))
  return facing.place(facing.position(pose), turned, facing.scale(pose))
end

-- The proposed pose's position restricted to the line along `axis` through the start's position, with the start's
-- orientation and scale.
function facing.onAxis(start: Mat4, proposed: Mat4, axis: vector): Mat4
  local origin = facing.position(start)
  local along = vector.dot(facing.position(proposed) - origin, axis)
  return facing.place(origin + axis * along, facing.orientation(start), facing.scale(start))
end

-- The proposed pose's position restricted to the plane through the start's position with the normal, with the
-- start's orientation and scale.
function facing.onPlane(start: Mat4, proposed: Mat4, normal: vector): Mat4
  local origin = facing.position(start)
  local offset = facing.position(proposed) - origin
  local flat = offset - normal * vector.dot(offset, normal)
  return facing.place(origin + flat, facing.orientation(start), facing.scale(start))
end

-- The angle in radians by which `to` is turned from `from` about the unit axis, counting only the twist about it.
function facing.twist(from: Mat4, to: Mat4, axis: vector): number
  local before = facing.orientation(from):invert()
  local angle, ax, ay, az = facing.orientation(to):mul(before):getOrientation()
  return 2 * math.atan2(math.sin(angle / 2) * vector.dot(vector.pack(ax, ay, az), axis), math.cos(angle / 2))
end

-- The proposed pose's turn from the start restricted to its twist about `axis`, at the start's position and scale.
function facing.aboutAxis(start: Mat4, proposed: Mat4, axis: vector): Mat4
  local twist = facing.twist(start, proposed, axis)
  local turned = lovr.math.newMat4():rotate(twist, vector.unpack(axis)):mul(facing.orientation(start))
  return facing.place(facing.position(start), turned, facing.scale(start))
end

-- The yaw about the workspace frame's up, +Y, the pitch about the turned right, and the roll about the front, in
-- radians, applied in that order. An upright orientation has zero pitch and roll, and a positive pitch tilts the front
-- down. An orientation whose front points straight up or down, to within the drift of single-precision matrices, has
-- no defined roll, so its turn is all yaw.
function facing.angles(orientation: Mat4): (number, number, number)
  local front = vector.normalize(direction(orientation, 0, 0, 1))
  local right = vector.normalize(direction(orientation, 1, 0, 0))
  -- An arc tangent keeps its precision near a quarter turn, where an arc sine of a single-precision component does not.
  local pitch = math.atan2(-front.y, vector.magnitude(vector.pack(front.x, 0, front.z)))
  if math.abs(front.y) > 1 - POLE then
    return math.atan2(-right.z, right.x), pitch, 0
  end
  local up = vector.normalize(direction(orientation, 0, 1, 0))
  return math.atan2(front.x, front.z), pitch, math.atan2(right.y, up.y)
end

-- The orientation with the yaw, pitch, and roll that `angles` answers.
function facing.fromAngles(yaw: number, pitch: number, roll: number): Mat4
  return lovr.math.newMat4():rotate(yaw, 0, 1, 0):rotate(pitch, 1, 0, 0):rotate(roll, 0, 0, 1)
end

-- The shortest move within the span of an orthonormal basis whose component along the unit normal is the offset, or
-- nil when the span barely reaches along the normal, where a move would be large and unstable.
function facing.within(basis: { read [number]: vector }, normal: vector, offset: number): vector?
  local projected = vector.zero
  for _, unit in basis do
    projected += unit * vector.dot(unit, normal)
  end
  local reach = vector.dot(projected, normal)
  if reach < REACH then
    return nil
  end
  return projected * (offset / reach)
end

-- An orthonormal basis of the part of a basis's span that moves nothing along the unit normal, so a later move keeps
-- what an earlier one met.
function facing.without(basis: { read [number]: vector }, normal: vector): { vector }
  local projected = vector.zero
  for _, unit in basis do
    projected += unit * vector.dot(unit, normal)
  end
  local length = vector.magnitude(projected)
  if length < 1e-9 then
    return table.clone(basis) :: { vector }
  end
  local removed = projected / length
  local result: { vector } = {}
  for _, unit in basis do
    local rest = unit - removed * vector.dot(unit, removed)
    for _, kept in result do
      rest -= kept * vector.dot(rest, kept)
    end
    local restLength = vector.magnitude(rest)
    if restLength > 1e-6 then
      result[#result + 1] = rest / restLength
    end
  end
  return result
end

-- Tracks: where a ray falls on the line, plane, or turn that a drag follows, as the ray's origin, the eye, sees it.
-- The mouse cursor's ray starts at the head, so the eye lies on every track that points at the viewer, such as the
-- normal of a panel straight ahead or the horizontal plane through it, where an intersection degenerates. A track
-- measures each ray against the view at the drag's start instead, and maps the ray's travel across the view where the
-- eye sees the track end on or edge on.

-- A line within this angle of the view direction is seen end on, and a plane within it of edge on is seen as a line.
facing.ALIGNED = math.rad(15)

-- A ray's point on a track lies no farther from the pivot than this many times the eye's distance from it, so a ray
-- that runs nearly along a track does not throw the target kilometres away.
local FAR = 4
-- Travel across the view plane moves a track seen end on or edge on in depth at this gain. Travel on the view plane
-- grows with the eye's distance for the same turn of the ray, so the depth gain is proportional to the distance.
local DEPTH = 2
local UP = vector.pack(0, 1, 0)

-- The view of a drag from its eye at the start. The view plane passes through `pivot` and faces the eye along the
-- unit `normal`, `up` is the workspace frame's up as the eye sees it, `right` completes them, and `distance` is the
-- eye's distance from the pivot.
export type View = {
  read pivot: vector,
  read normal: vector,
  read up: vector,
  read right: vector,
  read distance: number,
}

-- The view of the pivot from the eye, or nil for an eye at the pivot.
function facing.view(pivot: vector, eye: vector): View?
  local toward = eye - pivot
  local distance = vector.magnitude(toward)
  if distance < NEAR then
    return nil
  end
  local normal = toward / distance
  local up = UP - normal * vector.dot(UP, normal)
  if vector.magnitude(up) < 1e-3 then
    -- An eye straight above or below the pivot sees the frame's up end on, so the frame's x gives the view a roll.
    up = vector.cross(normal, vector.pack(1, 0, 0))
  end
  up = vector.normalize(up)
  return table.freeze {
    pivot = pivot,
    normal = normal,
    up = up,
    right = vector.cross(up, normal),
    distance = distance,
  }
end

-- Where a ray meets the plane through `through` with the unit normal, or the plane's point that the ray heads towards
-- far off where it runs along the plane or away from it, in either case no farther from `through` than `reach`.
local function meet(origin: vector, direction: vector, through: vector, normal: vector, reach: number): vector
  local height = vector.dot(origin - through, normal)
  local rate = vector.dot(direction, normal)
  local along = 2 * (reach + vector.magnitude(origin - through))
  if height == 0 then
    along = 0
  elseif height * rate < 0 then
    along = math.min(-height / rate, along)
  end
  local offset = origin + direction * along - through
  offset -= normal * vector.dot(offset, normal)
  local length = vector.magnitude(offset)
  if length > reach then
    offset *= reach / length
  end
  return through + offset
end

-- The point of the view plane that a ray falls on.
function facing.rayOnView(view: View, origin: vector, direction: vector): vector
  return meet(origin, direction, view.pivot, view.normal, FAR * view.distance)
end

-- The angle about the pivot of a point of the view plane, anticlockwise as the eye sees it, or nil at the pivot.
function facing.viewAngle(view: View, point: vector): number?
  local offset = point - view.pivot
  local x, y = vector.dot(offset, view.right), vector.dot(offset, view.up)
  if math.abs(x) < 1e-9 and math.abs(y) < 1e-9 then
    return nil
  end
  return math.atan2(y, x)
end

-- The sign that turns an angle swept anticlockwise as the eye sees it into a turn about the unit axis, as in Blender:
-- positive for an axis that points towards the eye or lies across the view, and negative for one that points away.
function facing.sweep(view: View, axis: vector): number
  return if vector.dot(axis, view.normal) >= 0 then 1 else -1
end

-- The point of the line through the pivot along the unit `along` that a ray falls on: the line's point nearest the
-- ray. A line seen end on instead moves away from the eye by the ray's upward travel on the view plane.
function facing.rayOnLine(view: View, along: vector, origin: vector, direction: vector): vector
  local pivot = view.pivot
  local reach = FAR * view.distance
  local towards = vector.dot(along, view.normal)
  if math.abs(towards) > math.cos(facing.ALIGNED) then
    local rise = vector.dot(facing.rayOnView(view, origin, direction) - pivot, view.up)
    return pivot + (if towards > 0 then -along else along) * (rise * DEPTH)
  end
  local b = vector.dot(direction, along)
  local denominator = 1 - b * b
  local offset = origin - pivot
  local t = if denominator < 1e-9
    then (if b > 0 then reach else -reach)
    else (vector.dot(along, offset) - b * vector.dot(direction, offset)) / denominator
  return pivot + along * math.clamp(t, -reach, reach)
end

-- The point of the plane through the pivot with the unit `normal` that a ray falls on: where the ray meets it. A
-- plane seen edge on instead follows the ray's travel along the line it makes on the view plane, and moves away from
-- the eye by the ray's upward travel across that line, or by its rightward travel where the line stands upright.
function facing.rayOnPlane(view: View, normal: vector, origin: vector, direction: vector): vector
  local pivot = view.pivot
  if math.abs(vector.dot(normal, view.normal)) < math.sin(facing.ALIGNED) then
    local offset = facing.rayOnView(view, origin, direction) - pivot
    local lateral = vector.normalize(vector.cross(normal, view.normal))
    local across = vector.cross(view.normal, lateral)
    local rising = vector.dot(across, view.up)
    if rising < -1e-6 or (rising <= 1e-6 and vector.dot(across, view.right) < 0) then
      across = -across
    end
    local away = vector.cross(lateral, normal)
    if vector.dot(away, view.normal) > 0 then
      away = -away
    end
    return pivot + lateral * vector.dot(offset, lateral) + away * (vector.dot(offset, across) * DEPTH)
  end
  return meet(origin, direction, pivot, normal, FAR * view.distance)
end

return table.freeze(facing)
