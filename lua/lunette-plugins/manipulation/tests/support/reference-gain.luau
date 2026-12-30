-- The gain library's filter, step, and follower with a frozen table for every quaternion, the arithmetic that the
-- library's allocation-free form must reproduce exactly. The oracle test feeds both the same poses and compares every
-- matrix element.
local gain = require '@lunette-plugins/manipulation/gain'

type Rotation = { read x: number, read y: number, read z: number, read w: number }
type Rigid = { read position: vector, read rotation: Rotation }
type FilterState = { read pose: Rigid, read raw: Rigid, read speed: number, read turn: number }
export type Follower = { read input: Rigid, read offset: vector, read turn: Rotation }
export type Filter = { step: (Mat4, number) -> Mat4 }

local IDENTITY: Rotation = table.freeze { x = 0, y = 0, z = 0, w = 1 }
local ZERO = vector.create(0, 0, 0)

local function rigid(pose: Mat4): Rigid
  local m = { pose:unpack(true) }
  local r00, r10, r20 = m[1], m[2], m[3]
  local r01, r11, r21 = m[5], m[6], m[7]
  local r02, r12, r22 = m[9], m[10], m[11]
  local trace = r00 + r11 + r22
  local x, y, z, w
  if trace > 0 then
    local s = math.sqrt(trace + 1) * 2
    w, x, y, z = s / 4, (r21 - r12) / s, (r02 - r20) / s, (r10 - r01) / s
  elseif r00 > r11 and r00 > r22 then
    local s = math.sqrt(1 + r00 - r11 - r22) * 2
    w, x, y, z = (r21 - r12) / s, s / 4, (r01 + r10) / s, (r02 + r20) / s
  elseif r11 > r22 then
    local s = math.sqrt(1 + r11 - r00 - r22) * 2
    w, x, y, z = (r02 - r20) / s, (r01 + r10) / s, s / 4, (r12 + r21) / s
  else
    local s = math.sqrt(1 + r22 - r00 - r11) * 2
    w, x, y, z = (r10 - r01) / s, (r02 + r20) / s, (r12 + r21) / s, s / 4
  end
  local length = math.sqrt(x * x + y * y + z * z + w * w)
  return table.freeze {
    position = vector.create(m[13], m[14], m[15]),
    rotation = table.freeze { x = x / length, y = y / length, z = z / length, w = w / length },
  }
end

local function matrix(pose: Rigid): Mat4
  local q = pose.rotation
  local result = lovr.math.newMat4():translate(pose.position)
  local sine = math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z)
  if sine > 0 then
    result:rotate(2 * math.atan2(sine, q.w), q.x / sine, q.y / sine, q.z / sine)
  end
  return result
end

local function multiply(a: Rotation, b: Rotation): Rotation
  return table.freeze {
    x = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
    y = a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
    z = a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
    w = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
  }
end

local function conjugate(q: Rotation): Rotation
  return table.freeze { x = -q.x, y = -q.y, z = -q.z, w = q.w }
end

local function angleOf(q: Rotation): number
  return 2 * math.atan2(math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z), math.abs(q.w))
end

local function power(q: Rotation, t: number): Rotation
  local sign = if q.w < 0 then -1 else 1
  local x, y, z, w = q.x * sign, q.y * sign, q.z * sign, q.w * sign
  local sine = math.sqrt(x * x + y * y + z * z)
  if sine < 1e-12 then
    return IDENTITY
  end
  local half = t * math.atan2(sine, w)
  local k = math.sin(half) / sine
  return table.freeze { x = x * k, y = y * k, z = z * k, w = math.cos(half) }
end

local function smooth(state: FilterState?, pose: Mat4, dt: number, settings: gain.FilterSettings): (Mat4, FilterState)
  local input = rigid(pose)
  if not state or dt == 0 then
    return lovr.math.newMat4(pose), table.freeze { pose = input, raw = input, speed = 0, turn = 0 }
  end
  local function alpha(cutoff: number): number
    return 1 / (1 + 1 / (2 * math.pi * cutoff * dt))
  end
  local derivative = alpha(settings.derivativeCutoff)
  local moved = vector.magnitude(input.position - state.raw.position)
  local turned = angleOf(multiply(input.rotation, conjugate(state.raw.rotation)))
  local speed = state.speed + (moved / dt - state.speed) * derivative
  local turn = state.turn + (turned / dt - state.turn) * derivative
  local previous = state.pose
  local toward = input.position - previous.position
  local delta = multiply(input.rotation, conjugate(previous.rotation))
  local position = previous.position + toward * alpha(settings.minCutoff + settings.positionBeta * speed)
  local rotation = multiply(power(delta, alpha(settings.minCutoff + settings.rotationBeta * turn)), previous.rotation)
  local trailing = position - input.position
  local distance = vector.magnitude(trailing)
  if distance > settings.lagDistance then
    position = input.position + trailing * (settings.lagDistance / distance)
  end
  local behind = multiply(rotation, conjugate(input.rotation))
  local angle = angleOf(behind)
  if angle > settings.lagAngle then
    rotation = multiply(power(behind, settings.lagAngle / angle), input.rotation)
    angle = settings.lagAngle
  end
  local filtered: Rigid = table.freeze { position = position, rotation = rotation }
  local next: FilterState = table.freeze { pose = filtered, raw = input, speed = speed, turn = turn }
  if position == input.position and angle == 0 then
    return lovr.math.newMat4(pose), next
  end
  return matrix(filtered), next
end

local reference = {}

function reference.filter(settings: gain.FilterSettings): Filter
  local state: FilterState? = nil
  return {
    step = function(pose: Mat4, dt: number): Mat4
      local filtered, nextState = smooth(state, pose, dt, settings)
      state = nextState
      return filtered
    end,
  }
end

function reference.step(follower: Follower?, pose: Mat4, dt: number, precise: boolean): gain.Step
  if not follower then
    return table.freeze { distance = 0, angle = 0, dt = dt, precise = precise }
  end
  local input = rigid(pose)
  return table.freeze {
    distance = vector.magnitude(input.position - follower.input.position),
    angle = angleOf(multiply(input.rotation, conjugate(follower.input.rotation))),
    dt = dt,
    precise = precise,
  }
end

function reference.follow(follower: Follower?, pose: Mat4, scale: gain.Scale): (Mat4, Follower)
  local input = rigid(pose)
  if not follower then
    return lovr.math.newMat4(pose), table.freeze { input = input, offset = ZERO, turn = IDENTITY }
  end
  local motion = input.position - follower.input.position
  local offset = follower.offset + motion * (scale.positionGain - 1)
  local length = vector.magnitude(offset)
  local returned = scale.positionConvergence * vector.magnitude(motion)
  if returned >= length then
    offset = ZERO
  elseif returned > 0 then
    offset *= (length - returned) / length
  end
  local delta = multiply(input.rotation, conjugate(follower.input.rotation))
  local turn = follower.turn
  local unchanged = turn == IDENTITY and scale.rotationGain == 1
  if not unchanged then
    turn = multiply(multiply(power(delta, scale.rotationGain), turn), conjugate(delta))
    local angle = angleOf(turn)
    local back = scale.rotationConvergence * angleOf(delta)
    if back >= angle then
      turn = IDENTITY
    elseif back > 0 then
      turn = power(turn, (angle - back) / angle)
    end
  end
  local next: Follower = table.freeze { input = input, offset = offset, turn = turn }
  if offset == ZERO and turn == IDENTITY then
    return lovr.math.newMat4(pose), next
  end
  return matrix { position = input.position + offset, rotation = multiply(turn, input.rotation) }, next
end

return reference
