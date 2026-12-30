-- Places the keyboard level in front of the head only when it becomes visible. The pose is in the workspace frame, so
-- the keyboard is level with the frame's horizontal plane and drops along the frame's up.
local uiHost = require '@lunette-contracts/ui-host'
local workspaceFrame = require '@lunette-contracts/workspace-frame'
local config = require '../config'

return function(target: uiHost.Panel, placement: config.Placement, frame: Mat4): ()
  local head = workspaceFrame.pointToFrame(frame, vector.pack(lovr.headset.getPosition 'head'))
  local forward = workspaceFrame.directionToFrame(frame, vector.pack(lovr.headset.getDirection 'head'))
  local flat = vector.pack(forward.x, 0, forward.z)
  if flat:length() < 0.001 then
    flat = vector.pack(0, 0, -1)
  end
  flat = flat:normalize()
  local position = head + flat * placement.distance - vector.pack(0, placement.drop, 0)
  target:setPose(
    lovr.math
      .newMat4()
      :translate(position)
      :rotate(math.atan2(-flat.x, -flat.z), 0, 1, 0)
      :rotate(-placement.tilt, 1, 0, 0)
  )
end
