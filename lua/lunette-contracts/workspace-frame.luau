-- The workspace frame defines up, forward, and the origin of the workspace. It is a rigid transform from frame space,
-- in which every panel pose is given, to the runtime's reference space, in which tracked devices are reported.
-- lua/lunette-contracts/docs/manipulation.md#workspace-frame states the guarantees.

local plugin = require '@lunette-plugin'
local inspection = require '@lunette-contracts/inspection'

local workspaceFrame = {}

export type Owner = plugin.Owner

-- A recenter moved the frame, or the runtime origin moved beneath it, such as through the runtime's own recenter.
export type ChangeKind = 'recenter' | 'origin'

export type Change = {
  read kind: ChangeKind,
}

export type ChangeListener = {
  read run: (Change) -> (),
}

export type Service = {
  read inspect: (Service) -> inspection.Snapshot,
  -- A copy of the frame, which the caller may keep and change.
  read current: (Service) -> Mat4,
  -- Whether the next recenter takes the head's full orientation rather than only its yaw.
  read lyingDown: (Service) -> boolean,
  -- Listeners run after the frame holds its new value, in registration order.
  read onChange: (Service, Owner, ChangeListener) -> plugin.Effect,
}

export type Capability = plugin.Capability<Service>

workspaceFrame.capability = plugin.capability<<Service>> { name = 'lunette/workspace-frame', version = 1 }

-- The helpers below take the frame as `current` answers it and return temporary values, which last for the frame.

-- A pose in frame space, given in runtime space.
function workspaceFrame.toFrame(frame: Mat4, pose: Mat4): Mat4
  return lovr.math.mat4(frame):invert():mul(pose)
end

-- A pose in runtime space, given in frame space.
function workspaceFrame.toRuntime(frame: Mat4, pose: Mat4): Mat4
  return lovr.math.mat4(frame):mul(pose)
end

-- A point in frame space, given in runtime space.
function workspaceFrame.pointToFrame(frame: Mat4, point: vector): vector
  local x, y, z = lovr.math.mat4(frame):invert():mul(point.x, point.y, point.z, 1)
  return vector.pack(x, y, z)
end

-- A direction in frame space, given in runtime space. The frame is rigid, so a length is kept.
function workspaceFrame.directionToFrame(frame: Mat4, direction: vector): vector
  local x, y, z = lovr.math.mat4(frame):invert():mul(direction.x, direction.y, direction.z, 0)
  return vector.pack(x, y, z)
end

return workspaceFrame
