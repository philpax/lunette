-- Copies, compares, and checks the target states that sessions propose, apply, and restore.
local contracts = require '@lunette-contracts/interaction'

local targetState = {}

type Component = contracts.Component
type TargetState = contracts.TargetState

targetState.COMPONENTS = table.freeze { 'pose', 'scale', 'contentSize', 'curvature' } :: { Component }

local all: { [Component]: boolean } = { pose = true, scale = true, contentSize = true, curvature = true }
targetState.ALL = table.freeze(all)

local function isMat4(value: unknown): boolean
  if type(value) ~= 'userdata' then
    return false
  end
  local metatable: unknown = getmetatable(value)
  local kind = if type(metatable) == 'table' then (metatable :: { [string]: unknown }).type else nil
  return type(kind) == 'function' and (kind :: (unknown) -> unknown)(value) == 'Mat4'
end

local function number(value: unknown): boolean
  return value == nil or type(value) == 'number'
end

-- Answers the value as a state, or raises naming what answered something else and the field that is wrong.
function targetState.checked(value: unknown, what: string): TargetState
  local function fail(problem: string): never
    error('interaction: ' .. what .. ' answers a target state ' .. problem, 0)
  end
  if type(value) ~= 'table' then
    fail('as a table, not a ' .. type(value))
  end
  local fields = value :: { [unknown]: unknown }
  for key in fields do
    if type(key) ~= 'string' or not all[key :: Component] then
      fail('without the unknown field ' .. tostring(key))
    end
  end
  if fields.pose ~= nil and not isMat4(fields.pose) then
    fail('whose pose is a Mat4, not a ' .. typeof(fields.pose))
  end
  if not number(fields.scale) then
    fail('whose scale is a number, not a ' .. type(fields.scale))
  end
  local curvature = fields.curvature
  if curvature ~= nil then
    local bend = if type(curvature) == 'table' then curvature :: { [string]: unknown } else nil
    if not bend or type(bend.curve) ~= 'number' or type(bend.axis) ~= 'number' then
      fail 'whose curvature has a numeric curve and axis'
    end
  end
  local size = fields.contentSize
  if size ~= nil then
    local dimensions = if type(size) == 'table' then size :: { [string]: unknown } else nil
    if not dimensions or type(dimensions.width) ~= 'number' or type(dimensions.height) ~= 'number' then
      fail 'whose content size has a numeric width and height'
    end
  end
  return value :: TargetState
end

function targetState.same(component: Component, first: TargetState, second: TargetState): boolean
  if component == 'pose' then
    local a, b = first.pose, second.pose
    if a == nil or b == nil then
      return a == nil and b == nil
    end
    local left, right = { a:unpack(true) }, { b:unpack(true) }
    for index = 1, #left do
      if left[index] ~= right[index] then
        return false
      end
    end
    return true
  elseif component == 'contentSize' then
    local a, b = first.contentSize, second.contentSize
    if a == nil or b == nil then
      return a == nil and b == nil
    end
    return a.width == b.width and a.height == b.height
  elseif component == 'scale' then
    return first.scale == second.scale
  end
  local a, b = first.curvature, second.curvature
  if a == nil or b == nil then
    return a == nil and b == nil
  end
  return a.curve == b.curve and a.axis == b.axis
end

-- The named components of a state, copied, so a later change to the target cannot alter them.
function targetState.pick(state: TargetState, wanted: { read [Component]: boolean }): TargetState
  local pose, size, curvature = state.pose, state.contentSize, state.curvature
  return table.freeze {
    pose = if wanted.pose and pose then lovr.math.newMat4(pose) else nil,
    scale = if wanted.scale then state.scale else nil,
    contentSize = if wanted.contentSize and size
      then table.freeze { width = size.width, height = size.height }
      else nil,
    curvature = if wanted.curvature and curvature
      then table.freeze { curve = curvature.curve, axis = curvature.axis }
      else nil,
  }
end

return targetState
