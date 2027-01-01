-- Where the user is and which way they face, levelled in the workspace frame, for plugins that place or move content
-- relative to the user's view. Reads the headset and acquires nothing.
local follower = require '@lunette-plugins/session/workspace-frame-follower'

local headView = {}

export type View = {
  read position: vector,
  -- Horizontal unit directions in the workspace frame.
  read forward: vector,
  read right: vector,
}

-- Below this length, the horizontal part of the gaze gives no direction.
local LEVEL = 0.2

-- Answers nil while the head is untracked. A user who looks nearly straight up or down faces the way that the top or the
-- bottom of the head points.
function headView.read(frame: follower.Follower): View?
  local headset = lovr.headset
  if not headset or not headset.isTracked 'head' then
    return nil
  end
  local pose = lovr.math.mat4(headset.getPose 'head')
  local function direction(x: number, y: number, z: number): vector
    local dx, dy, dz = pose:mul(x, y, z, 0)
    return frame:directionToFrame(vector.pack(dx, dy, dz))
  end
  local gaze = direction(0, 0, -1)
  local level = vector.pack(gaze.x, 0, gaze.z)
  if vector.magnitude(level) < LEVEL then
    local crown = direction(0, 1, 0)
    level = vector.pack(crown.x, 0, crown.z) * (if gaze.y > 0 then -1 else 1)
  end
  if vector.magnitude(level) < 1e-6 then
    return nil
  end
  local forward = vector.normalize(level)
  return {
    position = frame:pointToFrame(vector.pack(headset.getPosition 'head')),
    forward = forward,
    right = vector.cross(forward, vector.pack(0, 1, 0)),
  }
end

return headView
