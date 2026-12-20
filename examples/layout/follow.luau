-- The continuous layout applies every frame and turns the arc after the head exceeds `threshold` radians. Each registration keeps an independent heading.
-- Panel poses are in the workspace frame, so the head is read in the frame too.

local plugin = require '@lunette-plugin'
local layouts = require '@lunette-contracts/layouts'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local geometry = require '@lunette-plugins/layout/arc/geometry'

local schema = require '@lunette-plugin/schema'

local descriptor = schema.object {
  distance = schema.default(schema.number())(1.4),
  threshold = schema.default(schema.number())(0.6),
  speed = schema.default(schema.number())(4),
}
export type Config = schema.Input<typeof(descriptor)>
export type Settings = schema.Output<typeof(descriptor)>

-- Rotation stops within this angular tolerance.
local SETTLED = 0.02

local function turn(from: number, to: number): number
  return (to - from + math.pi) % (2 * math.pi) - math.pi
end

local function follow(options: Settings, frame: workspaceFrame.Follower): ({ read [number]: layouts.Panel }) -> ()
  -- Each registration keeps an independent heading and turn state.
  local heading: number? = nil
  local turning = false
  return function(panels: { read [number]: layouts.Panel }): ()
    local head = frame:pointToFrame(vector.pack(lovr.headset.getPosition 'head'))
    local direction = frame:directionToFrame(vector.pack(lovr.headset.getDirection 'head'))
    local x, y, z = head.x, head.y, head.z
    local facing = math.atan2(-direction.x, -direction.z)
    local current = heading or facing
    local away = turn(current, facing)
    if math.abs(away) > options.threshold then
      turning = true
    end
    if turning then
      local step = math.min(1, options.speed * lovr.headset.getDeltaTime())
      current += away * step
      if math.abs(turn(current, facing)) < SETTLED then
        turning = false
      end
    end
    heading = current
    local widths: { number } = {}
    for index = 1, #panels do
      local panel = panels[index]
      widths[index] = panel.width or 0
    end
    local angles = geometry.angles(widths, {
      radius = options.distance,
      step = 0.3,
      span = math.pi,
      gap = 0.05,
      center = vector.pack(x, y, z),
    })
    for index, angle in ipairs(angles) do
      local around = current + angle
      local pose = lovr.math
        .newMat4()
        :translate(x - math.sin(around) * options.distance, y, z - math.cos(around) * options.distance)
        :rotate(around, 0, 1, 0)
      panels[index]:setPose(pose)
    end
  end
end

return plugin.consumer<<Config, Settings>> {
  name = 'follow-layout',
  requires = { layouts.capability },
  schema = descriptor,
  init = function(context: plugin.Context, settings: Settings)
    local service: layouts.Service = context:require(layouts.capability)
    -- The frame connects optionally, so the layout keeps working while no frame provider runs.
    local frame = workspaceFrame.follow(context, 'follow-layout/workspace-frame')
    service:register(context, { name = 'follow', apply = follow(settings, frame), continuous = true })
  end,
}
