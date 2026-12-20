-- Facing and constraint geometry for manipulation mechanisms. Every function takes poses, positions, and directions in
-- one frame, which a mechanism chooses to be the workspace frame, and answers new values that the caller owns. A
-- direction such as `up` or an axis is a unit vector. The library reads no device, caches nothing, and acquires no
-- resources. docs/development/ui/manipulation.md#direct-grab specifies the facing policy.
local facing = {}

-- The half-angle, in radians, of the cone around the up and down axes as seen from the head, within which facing has
-- no defined roll.
facing.CONE = math.rad(10)

-- Below this distance a target is at the head, and has no direction to face.
local NEAR = 1e-6

local function direction(pose: Mat4, x: number, y: number, z: number): vector
  local dx, dy, dz = pose:mul(x, y, z, 0)
  return vector.pack(dx, dy, dz)
end

-- The rotation of a pose, without its position or scale.
function facing.orientation(pose: Mat4): Mat4
  return lovr.math.newMat4():rotate(pose:getOrientation())
end

-- The orientation whose front, its +Z axis, faces `head` from `position`, and whose up lies towards `up`. Within
-- `cone` radians of `up` or of its opposite, as seen from the head, facing has no defined roll, so the roll comes from
-- `last`, the previous orientation. Answers nil for a position at the head, which has no direction to face.
function facing.toward(position: vector, head: vector, up: vector, last: Mat4, cone: number?): Mat4?
  local toward = head - position
  local distance = vector.magnitude(toward)
  if distance < NEAR then
    return nil
  end
  local front = toward / distance
  local reference = up
  if math.abs(vector.dot(front, up)) > math.cos(cone or facing.CONE) then
    -- The last orientation's up keeps the roll it had, and its right takes over where that up is the front itself.
    reference = direction(last, 0, 1, 0)
    if math.abs(vector.dot(front, reference)) > 0.999 then
      reference = vector.cross(front, direction(last, 1, 0, 0))
    end
  end
  -- A target matrix points its -Z at its destination, so the front faces the head when it targets away from it.
  return lovr.math.newMat4():target(vector.zero, -front, reference)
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

-- The proposed pose's turn from the start restricted to its twist about `axis`, at the start's position and scale.
function facing.aboutAxis(start: Mat4, proposed: Mat4, axis: vector): Mat4
  local before = facing.orientation(start)
  local change = facing.orientation(proposed):mul(lovr.math.newMat4(before):invert())
  local angle, ax, ay, az = change:getOrientation()
  local twist = 2 * math.atan2(math.sin(angle / 2) * vector.dot(vector.pack(ax, ay, az), axis), math.cos(angle / 2))
  local turned = lovr.math.newMat4():rotate(twist, vector.unpack(axis)):mul(before)
  return facing.place(facing.position(start), turned, facing.scale(start))
end

return table.freeze(facing)
