-- The Transform section's fields as pure functions of a target's state: what each field reads, the exact proposal
-- that an entry in it makes, and how its value is written and parsed. A pose is in the workspace frame, so the
-- position and the angles are in the frame. The scale factor is relative to a reference width, the width the panel
-- had when its popup opened.
local vocabulary = require '@lunette-contracts/vocabulary'
local facing = require '@lunette-plugins/manipulation/facing'

local fields = {}

type TargetState = vocabulary.TargetState
type Component = vocabulary.Component

export type Field =
  'x'
  | 'y'
  | 'z'
  | 'yaw'
  | 'pitch'
  | 'roll'
  | 'width'
  | 'factor'
  | 'contentWidth'
  | 'contentHeight'
  | 'density'

-- The component of a target's state that a field changes, which the target supports or not. Density changes the width
-- in metres and keeps the content size, so it is a scale.
function fields.component(field: Field): Component
  if field == 'x' or field == 'y' or field == 'z' or field == 'yaw' or field == 'pitch' or field == 'roll' then
    return 'pose'
  elseif field == 'contentWidth' or field == 'contentHeight' then
    return 'contentSize'
  end
  return 'scale'
end

-- The decimal places a field shows: millimetres, tenths of a degree, and hundredths of a factor or a density.
local DECIMALS: { [Field]: number } = {
  x = 3,
  y = 3,
  z = 3,
  yaw = 1,
  pitch = 1,
  roll = 1,
  width = 3,
  factor = 2,
  contentWidth = 3,
  contentHeight = 3,
  density = 2,
}

-- Pitch beyond a quarter turn is the same orientation as a smaller pitch with yaw and roll turned half a turn, so an
-- entry holds it at the quarter turn.
local PITCH_LIMIT = 90

local function finite(value: number): boolean
  return value == value and math.abs(value) ~= math.huge
end

-- An angle in degrees wrapped into (-180, 180].
local function wrapped(degrees: number): number
  local turned = degrees % 360
  return if turned > 180 then turned - 360 else turned
end

local function angles(pose: Mat4): (number, number, number)
  local yaw, pitch, roll = facing.angles(facing.orientation(pose))
  return math.deg(yaw), math.deg(pitch), math.deg(roll)
end

local function density(state: TargetState): number?
  local size, scale = state.contentSize, state.scale
  if size == nil or scale == nil or scale <= 0 then
    return nil
  end
  return size.width / scale
end

-- The value a field shows for a state, or nil where the state has no such component. The factor needs a positive
-- reference width.
function fields.read(state: TargetState, field: Field, reference: number?): number?
  local pose = state.pose
  if field == 'x' or field == 'y' or field == 'z' then
    if pose == nil then
      return nil
    end
    local position = facing.position(pose)
    return if field == 'x' then position.x elseif field == 'y' then position.y else position.z
  elseif field == 'yaw' or field == 'pitch' or field == 'roll' then
    if pose == nil then
      return nil
    end
    local yaw, pitch, roll = angles(pose)
    return if field == 'yaw' then yaw elseif field == 'pitch' then pitch else roll
  elseif field == 'width' then
    return state.scale
  elseif field == 'factor' then
    local scale = state.scale
    if scale == nil or reference == nil or not (reference > 0) then
      return nil
    end
    return scale / reference
  elseif field == 'contentWidth' or field == 'contentHeight' then
    local size = state.contentSize
    if size == nil then
      return nil
    end
    return if field == 'contentWidth' then size.width else size.height
  end
  return density(state)
end

-- The exact proposal that entering a value in a field makes from a state, or nil for a value the field does not take:
-- a value that is not finite, a size, factor, or density that is not positive, or a field whose component the state
-- lacks. A pose keeps its scale, and an angle keeps the other two angles.
function fields.propose(state: TargetState, field: Field, value: number, reference: number?): TargetState?
  if not finite(value) then
    return nil
  end
  local pose = state.pose
  if field == 'x' or field == 'y' or field == 'z' then
    if pose == nil then
      return nil
    end
    local position = facing.position(pose)
    local moved = vector.pack(
      if field == 'x' then value else position.x,
      if field == 'y' then value else position.y,
      if field == 'z' then value else position.z
    )
    return { pose = facing.place(moved, facing.orientation(pose), facing.scale(pose)) }
  elseif field == 'yaw' or field == 'pitch' or field == 'roll' then
    if pose == nil then
      return nil
    end
    local yaw, pitch, roll = angles(pose)
    if field == 'yaw' then
      yaw = wrapped(value)
    elseif field == 'pitch' then
      pitch = math.clamp(value, -PITCH_LIMIT, PITCH_LIMIT)
    else
      roll = wrapped(value)
    end
    local turned = facing.fromAngles(math.rad(yaw), math.rad(pitch), math.rad(roll))
    return { pose = facing.place(facing.position(pose), turned, facing.scale(pose)) }
  end
  if not (value > 0) then
    return nil
  end
  if field == 'width' then
    return if state.scale ~= nil then { scale = value } else nil
  elseif field == 'factor' then
    if state.scale == nil or reference == nil or not (reference > 0) then
      return nil
    end
    return { scale = reference * value }
  elseif field == 'contentWidth' or field == 'contentHeight' then
    local size = state.contentSize
    if size == nil then
      return nil
    end
    return {
      contentSize = {
        width = if field == 'contentWidth' then value else size.width,
        height = if field == 'contentHeight' then value else size.height,
      },
    }
  end
  local size = state.contentSize
  if size == nil or state.scale == nil then
    return nil
  end
  return { scale = size.width / value }
end

-- A field's value as its entry shows it, at the field's precision without trailing zeros.
function fields.format(field: Field, value: number): string
  local text = string.format(`%.{DECIMALS[field]}f`, value)
  if string.find(text, '.', 1, true) then
    text = string.gsub(string.gsub(text, '0+$', ''), '%.$', '')
  end
  return if text == '-0' then '0' else text
end

-- The number an entry holds, or nil for text that is not a finite number.
function fields.parse(text: string): number?
  local value = tonumber((string.gsub(text, '^%s*(.-)%s*$', '%1')))
  if value == nil or not finite(value) then
    return nil
  end
  return value
end

-- A text that changes when anything the section shows of a target changes, which the plugin compares each frame.
function fields.signature(state: TargetState): string
  local parts: { string } = {}
  local pose = state.pose
  if pose then
    for _, element in { pose:unpack(true) } do
      table.insert(parts, string.format('%.9g', element))
    end
  end
  table.insert(parts, if state.scale then string.format('%.9g', state.scale) else '-')
  local size = state.contentSize
  table.insert(parts, if size then string.format('%.9gx%.9g', size.width, size.height) else '-')
  return table.concat(parts, ',')
end

return fields
