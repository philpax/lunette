-- Adapts a posed surface to the manipulation target interface. Its scale is its width in metres, which its owner's
-- `setSize` applies with the surface's aspect ratio, and its content size is the surface's own, which its owner's
-- `setContentSize` requests at the kept size of one content unit. A window panel's state reports the size its client
-- commits, never the size requested of it. Its curvature is the surface's curve and axis, which its owner's
-- `setCurvature` previews while a session applies it and keeps once the session commits.
local contracts = require '@lunette-contracts/interaction'
local vocabulary = require '@lunette-contracts/vocabulary'
local curved = require '@lunette-plugins/graphics/curved-surface'

local surfaceTarget = {}

type Surface = contracts.Surface
type Target = contracts.Target
type TargetState = contracts.TargetState
type ContentSize = contracts.ContentSize
type Curvature = contracts.Curvature
type Anchor = contracts.Anchor

-- A surface scales while it has a width and a way to set it, which can change during its life.
local function scalable(surface: Surface): boolean
  return surface.setSize ~= nil and surface.width ~= nil
end

local function contentOf(surface: Surface): ContentSize?
  local width, height = surface.contentWidth, surface.contentHeight
  if vocabulary.positiveSize(width) and vocabulary.positiveSize(height) then
    return table.freeze { width = width :: number, height = height :: number }
  end
  return nil
end

-- A surface bends while it has a way to set its curve.
local function bendable(surface: Surface): boolean
  return surface.setCurvature ~= nil
end

local function curvatureOf(surface: Surface): Curvature?
  if not bendable(surface) then
    return nil
  end
  return table.freeze { curve = surface.curve or 0, axis = surface.curveAxis or 0 }
end

local function finite(value: number): boolean
  return value == value and math.abs(value) ~= math.huge
end

-- The proposed curvature with its axis wrapped as the surface stores it, so a state compares equal to the state the
-- target then reports.
local function bent(surface: Surface, curvature: Curvature): Curvature
  if not bendable(surface) then
    error('interaction: the surface cannot bend', 0)
  end
  if not finite(curvature.curve) or not finite(curvature.axis) then
    error(`interaction: a proposed curvature is finite, not {curvature.curve} about {curvature.axis}`, 0)
  end
  local axis = curved.normalizeAxis(curvature.axis)
  if axis == curvature.axis then
    return curvature
  end
  return table.freeze { curve = curvature.curve, axis = axis }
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
  if not vocabulary.positiveSize(width) or not vocabulary.positiveSize(height) then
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

-- An anchor that gives a surface the pose at every size, for a pose that belongs to a content size.
local function centred(surface: Surface, pose: Mat4): Anchor
  return table.freeze {
    pose = lovr.math.newMat4(pose),
    width = surface.width or 1,
    height = surface.height or 1,
    curve = surface.curve or 0,
    axis = surface.curveAxis or 0,
    edges = {},
  }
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
        curvature = curvatureOf(surface),
      }
    end,
    limit = function(_self: Target, state: TargetState): TargetState
      local pose = state.pose
      if pose ~= nil then
        for _, element in { pose:unpack(true) } do
          if element ~= element or math.abs(element) == math.huge then
            error('interaction: a proposed pose has finite elements', 0)
          end
        end
      end
      local scale = state.scale
      if scale ~= nil then
        if not scalable(surface) then
          error('interaction: the surface cannot be scaled', 0)
        end
        if not vocabulary.positiveSize(scale) then
          error('interaction: a proposed scale is a positive finite width, not ' .. tostring(scale), 0)
        end
      end
      local curvature = state.curvature
      local wrapped = if curvature then bent(surface, curvature) else nil
      local size = state.contentSize
      local within = if size then limited(surface, size) else nil
      if within == size and wrapped == curvature then
        return state
      end
      return table.freeze { pose = state.pose, scale = state.scale, contentSize = within, curvature = wrapped }
    end,
    -- The content size applies before a scale, so a scale given with it sets the size of one content unit from that size.
    -- The pose applies last, because an anchored scale places the surface at the size and the curve that it took.
    apply = function(_self: Target, state: TargetState, anchor: Anchor?): ()
      local size, scale, pose = state.contentSize, state.scale, state.pose
      local function bend(): ()
        local curvature, setCurvature = state.curvature, surface.setCurvature
        if curvature ~= nil and setCurvature and not surface.dead then
          setCurvature(surface, curvature, false)
        end
      end
      local setContentSize, setSize, setPose = surface.setContentSize, surface.setSize, surface.setPose
      if size ~= nil then
        -- A bend ends the anchor of a request, so it applies before the request.
        bend()
        local current = contentOf(surface)
        local unchanged = current ~= nil and current.width == size.width and current.height == size.height
        if setContentSize and not surface.dead and (not unchanged or scale ~= nil or surface.resizing) then
          -- The pose belongs to the content size, which a client can take its time to commit, so the two arrive together,
          -- or at once where the surface has that size already.
          local placed = anchor or (if pose then centred(surface, pose) else nil)
          if unchanged and pose ~= nil and setPose then
            setPose(surface, pose)
          end
          setContentSize(surface, size.width, size.height, scale, placed)
          pose = nil
        end
      else
        if scale ~= nil and setSize and scale ~= surface.width and not surface.dead then
          setSize(surface, scale)
        end
        bend()
        local width, height = surface.width, surface.height
        if pose == nil and anchor and scale ~= nil and width and height then
          pose = curved.anchored(anchor, width, height, surface.curve or 0)
        end
      end
      if pose ~= nil and setPose and not surface.dead then
        setPose(surface, pose)
      end
    end,
    -- A curve is a property its owner saves, so a committed one is kept as a commit.
    committed = function(_self: Target, state: TargetState): ()
      local curvature, setCurvature = state.curvature, surface.setCurvature
      if curvature ~= nil and setCurvature and not surface.dead then
        setCurvature(surface, curvature, true)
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
        return table.freeze {
          pose = surface.setPose ~= nil,
          scale = scalable(surface),
          contentSize = resizable(surface),
          curvature = bendable(surface),
        }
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
