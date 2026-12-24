-- Registers a layout that arranges panels on an arc with the entry's tuning.

local plugin = require '@lunette-plugin'
local layouts = require '@lunette-contracts/layouts'
local workspaceFrame = require '@lunette-contracts/workspace-frame'
local follower = require '@lunette-plugins/session/workspace-frame-follower'
local geometry = require '@self/geometry'
local config = require '@self/config'

local arc = {}

export type Tuning = geometry.Tuning

export type Config = config.Config
export type Settings = config.Settings

-- The arc centred on the head in the workspace frame, facing along the frame's forward direction, so it stays level
-- with the frame whichever way the head turns or tilts.
local function headFrame(frame: Mat4): Mat4?
  if not lovr.headset.isTracked 'head' then
    return nil
  end
  local head = workspaceFrame.pointToFrame(frame, vector.pack(lovr.headset.getPosition 'head'))
  -- Centre height uses the default eye height as its reference.
  return lovr.math.newMat4():translate(head.x, head.y - 1.5, head.z)
end

-- Panel poses are in the workspace frame, so a head anchor needs the frame to find the head in it.
function arc.layout(
  tuning: Tuning,
  anchor: ('origin' | 'head')?,
  frame: (() -> Mat4)?
): ({ read [number]: layouts.Panel }) -> ()
  if anchor == 'head' and frame == nil then
    error('arc layout: a head anchor takes the workspace frame', 2)
  end
  return function(panels: { read [number]: layouts.Panel }): ()
    local widths: { number } = {}
    for index = 1, #panels do
      local panel = panels[index]
      widths[index] = panel.width or 0
    end
    local origin = if frame and anchor == 'head' and #panels > 0 then headFrame(frame()) else nil
    for index, pose in ipairs(geometry.poses(widths, tuning)) do
      panels[index]:setPose(if origin then lovr.math.mat4(origin):mul(pose) else pose)
    end
  end
end

arc.definition = plugin.consumer<<Config, Settings>>({
  name = 'layout/arc',
  schema = config.schema,
  requires = { layouts.capability },
  init = function(context: plugin.Context, settings: Settings): ()
    local service: layouts.Service = context:require(layouts.capability)
    local head = settings.anchor == 'head'
      or (settings.anchor == 'auto' and lovr.system and lovr.system.getOS and lovr.system.getOS() == 'Windows')
    local workspace = follower.follow(context, 'layout/arc/workspace-frame')
    service:register(context, {
      name = settings.name,
      apply = arc.layout(settings.tuning, if head then 'head' else 'origin', function(): Mat4
        return workspace:current()
      end),
    })
  end,
}).definition

return table.freeze(arc)
