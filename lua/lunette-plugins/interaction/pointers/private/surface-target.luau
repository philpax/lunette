-- Adapts a posed surface to the manipulation target interface. Its scale is its width in metres, which its owner's
-- `setSize` applies with the surface's aspect ratio.
local contracts = require '@lunette-contracts/interaction'

local surfaceTarget = {}

type Surface = contracts.Surface
type Target = contracts.Target
type TargetState = contracts.TargetState

local function finite(value: unknown): boolean
  return type(value) == 'number' and value == value and math.abs(value) ~= math.huge
end

-- A surface scales while it has a width and a way to set it, which can change during its life.
local function scalable(surface: Surface): boolean
  return surface.setSize ~= nil and surface.width ~= nil
end

-- Answers nil for a surface without a pose or a way to set one. The target holds the surface strongly, so a cache of
-- targets is weak in its values as well as its keys.
function surfaceTarget.new(surface: Surface): Target?
  if not surface.setPose or surface.pose == nil then
    return nil
  end
  local methods = {
    state = function(_self: Target): TargetState
      local pose = surface.pose
      return table.freeze {
        pose = if pose then lovr.math.newMat4(pose) else nil,
        scale = if scalable(surface) then surface.width else nil,
      }
    end,
    limit = function(_self: Target, state: TargetState): TargetState
      if state.contentSize ~= nil or state.curvature ~= nil then
        error('interaction: a surface target has no content size or curvature to set', 0)
      end
      local pose = state.pose
      if pose ~= nil then
        for _, element in { pose:unpack(true) } do
          if not finite(element) then
            error('interaction: a proposed pose has finite elements', 0)
          end
        end
      end
      local scale = state.scale
      if scale ~= nil then
        if not scalable(surface) then
          error('interaction: the surface cannot be scaled', 0)
        end
        if not finite(scale) or scale <= 0 then
          error('interaction: a proposed scale is a positive finite width, not ' .. tostring(scale), 0)
        end
      end
      return state
    end,
    apply = function(_self: Target, state: TargetState): ()
      local scale, setSize = state.scale, surface.setSize
      if scale ~= nil and setSize and scale ~= surface.width then
        setSize(surface, scale)
      end
      local pose, setPose = state.pose, surface.setPose
      if pose ~= nil and setPose and not surface.dead then
        setPose(surface, pose)
      end
    end,
  }
  local view = setmetatable({}, {
    __index = function(_view: unknown, key: unknown): unknown
      if key == 'dead' then
        return surface.dead
      elseif key == 'hidden' then
        return surface.hidden == true
      elseif key == 'transformLocked' then
        return surface.transformLocked == true
      elseif key == 'surface' then
        return surface
      elseif key == 'supports' then
        return table.freeze { pose = surface.setPose ~= nil, scale = scalable(surface) }
      end
      return (methods :: any)[key]
    end,
    __newindex = function(_view: unknown, key: unknown): ()
      error('interaction: a target is read-only, so ' .. tostring(key) .. ' cannot be assigned', 2)
    end,
  })
  return (view :: any) :: Target
end

return surfaceTarget
