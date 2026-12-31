-- Where a panel opens that the user calls up for a moment, such as the menu or the launcher: at the mouse cursor, or ahead
-- of the head. The poses are in the workspace frame unless a function says otherwise.
local interaction = require '@lunette-contracts/interaction'

local summoning = {}

type Surface = interaction.Surface

-- The limits of the depth that a panel opens at, in metres from the head, and the depth for a cursor that reports none.
local NEAREST, FARTHEST = 0.6, 8
local DEFAULT_DEPTH = 2
-- Metres ahead of the head at which a panel opens away from the cursor unless the caller names another distance, or nearer
-- where a panel stands before that.
local AHEAD = 1.5
-- The widest angle from the line of sight at which something counts as in view.
local IN_VIEW = math.rad(35)
-- The share of the cursor's depth at which a panel opens, so it stands before panels at that depth.
local BEFORE = 0.9

-- The depth of the top-left corner of each panel that stands where it was called up to.
local standing: { [Surface]: number } = setmetatable({}, { __mode = 'k' }) :: any

-- Notes that a surface stands where it was called up to, with its top-left corner at a depth, or that it no longer does,
-- for nil, once the user has moved it.
function summoning.stands(surface: Surface, depth: number?): ()
  standing[surface] = depth
end

-- The head's line of sight, in the frame of its pose.
function summoning.sight(head: Mat4): vector
  local x, y, z = head:mul(0, 0, -1, 0)
  return vector.normalize(vector.create(x, y, z))
end

-- The pose of a panel ahead of the head, upright and facing it, before a panel at the distance `clear` on the line of
-- sight.
function summoning.ahead(head: Mat4, clear: number?, farthest: number?): Mat4
  local sight = summoning.sight(head)
  local depth = math.clamp((clear or math.huge) * BEFORE, NEAREST, farthest or AHEAD)
  local at = vector.create(head:getPosition()) + sight * depth
  local yaw, pitch = math.atan2(-sight.x, -sight.z), math.asin(math.clamp(sight.y, -1, 1))
  return lovr.math.newMat4():translate(at):rotate(yaw, 0, 1, 0):rotate(pitch, 1, 0, 0)
end

-- Whether a point is near the head's line of sight.
function summoning.inView(head: Mat4, point: vector): boolean
  local toward = point - vector.create(head:getPosition())
  return vector.magnitude(toward) > 1e-6 and vector.angle(toward, summoning.sight(head)) <= IN_VIEW
end

-- The pose of a panel of this size, upright and facing the head, with its top-left corner at the given point. Nearly
-- straight above or below the head, where no upright panel does both, the corner stays at the point.
function summoning.pose(head: vector, corner: vector, width: number, height: number): Mat4
  local offset = corner - head
  local across, down = width / 2, height / 2
  -- The corner is off the centre within the panel's plane, which is at right angles to the line of sight to the centre.
  local distance = math.sqrt(math.max(vector.dot(offset, offset) - across * across - down * down, 1e-6))
  local rise = math.clamp(offset.y / math.sqrt(distance * distance + down * down), -1, 1)
  local pitch = math.clamp(math.asin(rise) - math.atan2(down, distance), -math.pi / 2, math.pi / 2)
  local forward = distance * math.cos(pitch) - down * math.sin(pitch)
  local yaw = math.atan2(-offset.x, -offset.z) - math.atan2(across, forward)
  local x, y, z = lovr.math.newMat4():rotate(yaw, 0, 1, 0):rotate(pitch, 1, 0, 0):mul(across, -down, 0, 0)
  local centre = corner + vector.create(x, y, z)
  return lovr.math.newMat4():translate(centre):rotate(yaw, 0, 1, 0):rotate(pitch, 1, 0, 0)
end

-- Follows the depth at which a panel opens at the cursor. The cursor keeps the depth of what it leaves, so a panel that
-- opened before that depth each time would come nearer with every use. A cursor that was last on a panel that stands
-- where it was called up to opens the next one at the same depth, until the wheel moves it.
export type Depth = {
  -- Takes what is under the cursor this frame, or nil.
  read over: (Surface?) -> (),
  -- Takes a turn of the wheel over empty space.
  read moved: () -> (),
  -- The depth to open at, from the cursor's own.
  read at: (number?) -> number,
}

function summoning.depth(): Depth
  local again: number? = nil
  return table.freeze {
    over = function(surface: Surface?): ()
      if surface then
        again = standing[surface]
      end
    end,
    moved = function(): ()
      again = nil
    end,
    at = function(depth: number?): number
      return again or math.clamp((depth or DEFAULT_DEPTH) * BEFORE, NEAREST, FARTHEST)
    end,
  }
end

return summoning
