-- Adapts a posed surface to the manipulation target interface. Its scale is its width in metres, which its owner's
-- `setSize` applies with the surface's aspect ratio, and its content size is the surface's own, which its owner's
-- `setContentSize` requests at the kept size of one content unit. A window panel's state reports the size its client
-- commits, never the size requested of it.
local contracts = require '@lunette-contracts/interaction'

local surfaceTarget = {}

type Surface = contracts.Surface
type Target = contracts.Target
type TargetState = contracts.TargetState
type ContentSize = contracts.ContentSize

local function finite(value: unknown): boolean
  return type(value) == 'number' and value == value and math.abs(value) ~= math.huge
end

-- A surface scales while it has a width and a way to set it, which can change during its life.
local function scalable(surface: Surface): boolean
  return surface.setSize ~= nil and surface.width ~= nil
end

local function contentOf(surface: Surface): ContentSize?
  local width, height = surface.contentWidth, surface.contentHeight
  if finite(width) and finite(height) and (width :: number) > 0 and (height :: number) > 0 then
    return table.freeze { width = width :: number, height = height :: number }
  end
  return nil
end

-- A surface resizes while it has content and a way to request a content size. A monitor mirror has content and no
-- way to request it, so it only scales.
local function resizable(surface: Surface): boolean
  return surface.setContentSize ~= nil and contentOf(surface) ~= nil
end

-- The proposed content size within the surface's limits, rounded where its content counts whole units.
local function limited(surface: Surface, size: ContentSize): ContentSize
  if not resizable(surface) then
    error('interaction: the surface cannot be resized, because its content size is fixed', 0)
  end
  local width, height = size.width, size.height
  if not finite(width) or not finite(height) or width <= 0 or height <= 0 then
    error(`interaction: a proposed content size is positive and finite, not {width}x{height}`, 0)
  end
  local limits = surface.contentLimits
  if limits == nil then
    return size
  end
  local bounds = limits(surface)
  if bounds.whole then
    width, height = math.round(width), math.round(height)
  end
  width = math.clamp(width, bounds.minWidth, math.max(bounds.minWidth, bounds.maxWidth))
  height = math.clamp(height, bounds.minHeight, math.max(bounds.minHeight, bounds.maxHeight))
  if width == size.width and height == size.height then
    return size
  end
  return table.freeze { width = width, height = height }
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
        contentSize = contentOf(surface),
      }
    end,
    limit = function(_self: Target, state: TargetState): TargetState
      if state.curvature ~= nil then
        error('interaction: a surface target has no curvature to set', 0)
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
      local size = state.contentSize
      if size == nil then
        return state
      end
      local within = limited(surface, size)
      if within == size then
        return state
      end
      return table.freeze { pose = state.pose, scale = state.scale, contentSize = within }
    end,
    -- The content size applies first, so a scale given with it sets the size of one content unit from that size.
    apply = function(_self: Target, state: TargetState): ()
      local size, scale = state.contentSize, state.scale
      local setContentSize = surface.setContentSize
      if size ~= nil and setContentSize and not surface.dead then
        local current = contentOf(surface)
        local unchanged = current ~= nil and current.width == size.width and current.height == size.height
        if not unchanged or scale ~= nil or surface.resizing then
          setContentSize(surface, size.width, size.height, scale)
        end
      end
      local setSize = surface.setSize
      if scale ~= nil and setSize and size == nil and scale ~= surface.width and not surface.dead then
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
      elseif key == 'resizing' then
        return surface.resizing == true
      elseif key == 'surface' then
        return surface
      elseif key == 'supports' then
        return table.freeze { pose = surface.setPose ~= nil, scale = scalable(surface), contentSize = resizable(surface) }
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
