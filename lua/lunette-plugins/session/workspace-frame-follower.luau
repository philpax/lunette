-- Follows the workspace frame for a plugin that converts poses between frame space and runtime space. The plugin
-- connects to the frame provider optionally, so it keeps running without one. Until it first sees a provider, it holds
-- the frame in the provider's store; afterwards it keeps the last frame it saw, so a provider outage leaves every pose
-- where it was. A provider that starts with a frame other than the one held is a change, and one with the same frame
-- is not.

local plugin = require '@lunette-plugin'
local workspaceFrame = require '@lunette-contracts/workspace-frame'
local store = require '@lunette-plugins/session/workspace-frame-store'

local follower = {}

-- `provider` reports a provider that started with a frame other than the one held.
export type Kind = workspaceFrame.ChangeKind | 'provider'

-- The conversions return temporary values, which last for the frame.
export type Follower = {
  -- Whether a frame provider runs, so its changes reach `changed`.
  read connected: (Follower) -> boolean,
  read current: (Follower) -> Mat4,
  -- The frame itself, which a later change writes to. A caller that converts many values a frame reads it and neither
  -- changes nor keeps it, because every matrix is an object of its own.
  read shared: (Follower) -> Mat4,
  read toFrame: (Follower, Mat4) -> Mat4,
  read toRuntime: (Follower, Mat4) -> Mat4,
  read pointToFrame: (Follower, vector) -> vector,
  read pointToRuntime: (Follower, vector) -> vector,
  read directionToFrame: (Follower, vector) -> vector,
}

-- Frames closer than this in every matrix component are one frame, so a provider that restores the stored frame
-- through single-precision maths is not a change.
local TOLERANCE = 1e-5

local function same(a: Mat4, b: Mat4): boolean
  local first, second = { a:unpack(true) }, { b:unpack(true) }
  for index = 1, 16 do
    if math.abs(first[index] - second[index]) > TOLERANCE then
      return false
    end
  end
  return true
end

-- `changed` runs after the held frame takes its new value: for every change the provider reports, and when a provider
-- starts with another frame. `name` names the child activation that connects to the provider.
function follower.follow(context: plugin.Context, name: string, changed: ((Kind) -> ())?): Follower
  local loaded = store.read()
  local held = if loaded.kind == 'frame' then loaded.frame else lovr.math.newMat4()
  -- Kept beside the frame, because every ray and every head sample converts through it.
  local inverse = lovr.math.newMat4(held):invert()
  local connected = false
  context:child(plugin.consumer<<{}, {}>>({
    name = name,
    requires = { workspaceFrame.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local service: workspaceFrame.Service = child:require(workspaceFrame.capability)
      local function adopt(kind: Kind): ()
        held:set(service:current())
        inverse:set(held):invert()
        if changed then
          changed(kind)
        end
      end
      child:effect(function(): () -> ()
        connected = true
        return function(): ()
          connected = false
        end
      end)
      if not same(held, service:current()) then
        adopt 'provider'
      end
      service:onChange(child, {
        run = function(change: workspaceFrame.Change): ()
          adopt(change.kind)
        end,
      })
    end,
  }).definition)
  local result: Follower = {
    connected = function(_self: Follower): boolean
      return connected
    end,
    current = function(_self: Follower): Mat4
      return lovr.math.mat4(held)
    end,
    shared = function(_self: Follower): Mat4
      return held
    end,
    toFrame = function(_self: Follower, pose: Mat4): Mat4
      return lovr.math.mat4(inverse):mul(pose)
    end,
    toRuntime = function(_self: Follower, pose: Mat4): Mat4
      return workspaceFrame.toRuntime(held, pose)
    end,
    pointToFrame = function(_self: Follower, point: vector): vector
      local x, y, z = inverse:mul(point.x, point.y, point.z, 1)
      return vector.pack(x, y, z)
    end,
    pointToRuntime = function(_self: Follower, point: vector): vector
      local x, y, z = held:mul(point.x, point.y, point.z, 1)
      return vector.pack(x, y, z)
    end,
    directionToFrame = function(_self: Follower, direction: vector): vector
      local x, y, z = inverse:mul(direction.x, direction.y, direction.z, 0)
      return vector.pack(x, y, z)
    end,
  }
  return table.freeze(result)
end

return follower
