-- A constraint stage keeps every manipulated target level: each proposed pose keeps its position and yaw and loses its
-- pitch and roll. Poses are in the workspace frame, so level means level with the frame's horizontal plane.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'

export type Config = {}
export type Settings = {}

local function upright(_session: interaction.Session, state: interaction.TargetState): interaction.TargetState
  local pose = state.pose
  if not pose then
    return state
  end
  local x, y, z = pose:getPosition()
  local forwardX, _, forwardZ = pose:mul(0, 0, -1, 0)
  local yaw = math.atan2(-forwardX, -forwardZ)
  return {
    pose = lovr.math.newMat4():translate(x, y, z):rotate(yaw, 0, 1, 0),
    scale = state.scale,
    contentSize = state.contentSize,
    curvature = state.curvature,
  }
end

return plugin.consumer<<Config, Settings>> {
  name = 'upright',
  requires = { interaction.capability },
  init = function(context: plugin.Context, _settings: Settings)
    local service: interaction.Service = context:require(interaction.capability)
    service:addStage(context, { kind = 'constraint', run = upright })
  end,
}
