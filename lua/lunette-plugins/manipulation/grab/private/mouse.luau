-- The mouse's coarse gestures: the exact modifiers a gesture holds, the turn that a rotate drag makes, and the depth and
-- scale steps of the wheel. Poses and directions are in the workspace frame.
-- docs/development/ui/manipulation.md#coarse-manipulation specifies the mapping.
local lunette = require '@lunette'
local bindings = require '@lunette-contracts/bindings'
local vocabulary = require '@lunette-contracts/vocabulary'
local facing = require '@lunette-plugins/manipulation/facing'

local mouse = {}

-- The chord modifiers held now.
export type Held = { [lunette.ModifierName]: boolean }

local KEYS: { [lunette.ModifierName]: { KeyCode } } = {
  control = { 'lctrl', 'rctrl' },
  alt = { 'lalt' },
  logo = { 'lgui', 'rgui' },
  shift = { 'lshift', 'rshift' },
}

function mouse.held(isDown: (KeyCode) -> boolean): Held
  local held: Held = {}
  for name, keys in KEYS do
    for _, key in keys do
      if isDown(key) then
        held[name] = true
        break
      end
    end
  end
  return held
end

-- Whether exactly the wanted modifiers are held, with `lunette` standing for the lunette modifier.
function mouse.exactly(held: Held, wanted: { bindings.Modifier }, lunetteModifier: lunette.ModifierName): boolean
  local names: Held = {}
  for _, modifier in wanted do
    names[if modifier == 'lunette' then lunetteModifier else modifier :: lunette.ModifierName] = true
  end
  for name in KEYS do
    if (held[name] == true) ~= (names[name] == true) then
      return false
    end
  end
  return true
end

-- Turns a pose by a rotate drag of the cursor from one direction to another. Horizontal motion turns it about the up,
-- so that its front follows the cursor, and vertical motion pitches it about its own horizontal axis.
function mouse.rotate(pose: Mat4, before: vector, after: vector, up: vector, gain: number): Mat4
  local function flat(direction: vector): vector
    return direction - up * vector.dot(direction, up)
  end
  local from, to = flat(before), flat(after)
  local yaw = 0
  if vector.magnitude(from) > 1e-6 and vector.magnitude(to) > 1e-6 then
    yaw = math.atan2(vector.dot(vector.cross(from, to), up), vector.dot(from, to))
  end
  local pitch = math.asin(math.clamp(vector.dot(after, up), -1, 1))
    - math.asin(math.clamp(vector.dot(before, up), -1, 1))
  -- The cursor turning right is a negative turn about the up, and the front moves right under a positive one.
  local turned = facing.turn(pose, up, -yaw * gain)
  local rx, ry, rz = turned:mul(1, 0, 0, 0)
  return facing.turn(turned, vector.normalize(vector.pack(rx, ry, rz)), -pitch * gain)
end

-- Turns a pose by mouse motion in counts, rightward and downward, as `rotate` turns it by the cursor's: the front follows
-- the mouse. The gain is in radians for each count.
function mouse.turn(pose: Mat4, x: number, y: number, up: vector, gain: number): Mat4
  local turned = facing.turn(pose, up, x * gain)
  local rx, ry, rz = turned:mul(1, 0, 0, 0)
  return facing.turn(turned, vector.normalize(vector.pack(rx, ry, rz)), y * gain)
end

-- The pose with its yaw, pitch, and roll in the workspace frame each rounded to a multiple of the step in radians.
function mouse.square(pose: Mat4, step: number): Mat4
  local yaw, pitch, roll = facing.angles(facing.orientation(pose))
  local function round(angle: number): number
    return math.round(angle / step) * step
  end
  return facing.place(
    facing.position(pose),
    facing.fromAngles(round(yaw), round(pitch), round(roll)),
    facing.scale(pose)
  )
end

-- Moves a pose nearer or farther along the line from the ray's origin through its position, by wheel steps at a speed
-- proportional to its distance and within the reach limits. Answers nil when the pose does not move.
function mouse.depth(pose: Mat4, origin: vector, steps: number, tuning: vocabulary.Tuning): Mat4?
  local position = facing.position(pose)
  local outward = position - origin
  local distance = vector.magnitude(outward)
  if distance <= 1e-6 then
    return nil
  end
  local wanted = distance * math.exp(steps * tuning.reachScale)
  local reach = facing.reach(distance, wanted, tuning.reachMinimum, tuning.reachMaximum)
  if reach == distance then
    return nil
  end
  return facing.place(origin + outward / distance * reach, facing.orientation(pose), facing.scale(pose))
end

-- Scales a width by wheel steps, each a factor of e to the step, no smaller than the resize minimum.
function mouse.scale(width: number, steps: number, step: number, tuning: vocabulary.Tuning): number
  return math.max(tuning.resizeMinimum, width * math.exp(steps * step))
end

return mouse
