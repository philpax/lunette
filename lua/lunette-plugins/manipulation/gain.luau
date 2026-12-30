-- Gain stages for the motion of an interactor's pose: an adaptive filter in the manner of the One Euro filter,
-- speed-based gain that converges during fast motion, a velocity-scaling stage in the manner of PRISM, and the
-- precision reduction. A follower turns the stages' scale into an effective pose that keeps an offset from the
-- interactor's pose. Poses are rigid and in one frame, which the caller chooses. The library reads no device, caches
-- nothing, and acquires no resources. docs/development/ui/manipulation.md#gain-and-filtering specifies the pipeline.
local gain = {}

-- Cutoffs are in hertz. A beta raises the cutoff by that many hertz for each metre per second, or radian per second,
-- of smoothed speed. The filtered pose never trails the pose it filters by more than the lag distance, in metres, or
-- the lag angle, in radians, so a fast change of aim reaches the effective pose within one frame.
export type FilterSettings = {
  read minCutoff: number,
  read derivativeCutoff: number,
  read positionBeta: number,
  read rotationBeta: number,
  read lagDistance: number,
  read lagAngle: number,
}

-- An adaptive filter, which keeps its own motion. `step` answers the filtered pose of the pose `dt` seconds after the
-- last one, and a step without elapsed time starts again at the pose. `reset` forgets the motion.
export type Filter = {
  read step: (Filter, Mat4, number) -> Mat4,
  read reset: (Filter) -> (),
}

-- One frame of motion: the metres and radians the pose moved over `dt` seconds, and whether the precision modifier is
-- held.
export type Step = {
  read distance: number,
  read angle: number,
  read dt: number,
  read precise: boolean,
}

-- How the follower applies a frame's motion. A gain scales the motion's translation or rotation. A convergence is the
-- fraction of the motion by which the effective pose's offset from the interactor's pose shrinks.
export type Scale = {
  read positionGain: number,
  read rotationGain: number,
  read positionConvergence: number,
  read rotationConvergence: number,
}

-- A gain stage adjusts the scale that the stages before it answered for a frame's motion.
export type Stage = (Scale, Step) -> Scale

-- Speeds are in metres per second and turns in radians per second. At or below the slow speed the gain is `minimum`,
-- and at or above the fast speed it is full. Motion beyond the fast speed returns the offset, by up to `convergence`
-- of that motion.
export type SpeedSettings = {
  read minimum: number,
  read slowSpeed: number,
  read fastSpeed: number,
  read slowTurn: number,
  read fastTurn: number,
  read convergence: number,
}

-- Below the minimum speed the effective pose holds still. Up to the scaling speed the gain is the speed divided by the
-- scaling speed, and beyond it full. Motion beyond the recovery speed returns the offset, by up to `convergence` of
-- that motion.
export type PrismSettings = {
  read minimumSpeed: number,
  read scalingSpeed: number,
  read recoverySpeed: number,
  read minimumTurn: number,
  read scalingTurn: number,
  read recoveryTurn: number,
  read convergence: number,
}

-- The fraction of full gain that applies while the precision modifier is held.
export type PrecisionSettings = {
  read fraction: number,
}

-- A follower's last interactor pose and the effective pose's offset from it, which `step` and `follow` take and
-- answer.
export type Follower = {
  read input: Rigid,
  read offset: vector,
  read turn: Rotation,
}

-- A unit quaternion in double precision, because a float angle loses the small turns of slow motion. The arithmetic
-- passes a quaternion as its four components, and builds a table only for one that a follower keeps.
type Rotation = { read x: number, read y: number, read z: number, read w: number }
type Rigid = { read position: vector, read rotation: Rotation }
-- The filtered pose, the last pose it filtered, and the smoothed speed and turn rate of those poses. A filter owns its
-- state and updates it in place, so a step builds no tables.
type FilterState = {
  started: boolean,
  position: vector,
  x: number,
  y: number,
  z: number,
  w: number,
  rawPosition: vector,
  rawX: number,
  rawY: number,
  rawZ: number,
  rawW: number,
  speed: number,
  turn: number,
}

local IDENTITY: Rotation = table.freeze { x = 0, y = 0, z = 0, w = 1 }
local ZERO = vector.create(0, 0, 0)

-- The scale that applies motion unchanged.
gain.FULL = table.freeze {
  positionGain = 1,
  rotationGain = 1,
  positionConvergence = 0,
  rotationConvergence = 0,
} :: Scale

local decompose: (Mat4) -> (vector, number, number, number, number)
local matrix: (vector, number, number, number, number) -> Mat4
local multiply: (number, number, number, number, number, number, number, number) -> (number, number, number, number)
local angleOf: (number, number, number, number) -> number
local power: (number, number, number, number, number) -> (number, number, number, number, boolean)
local alpha: (number, number) -> number
local rate: (number, number) -> number
local smooth: (FilterState, Mat4, number, FilterSettings) -> Mat4
local finiteStep: (number, string) -> ()
local recovery: (number, number, number) -> number

function gain.filter(settings: FilterSettings): Filter
  local state: FilterState = {
    started = false,
    position = ZERO,
    x = 0,
    y = 0,
    z = 0,
    w = 1,
    rawPosition = ZERO,
    rawX = 0,
    rawY = 0,
    rawZ = 0,
    rawW = 1,
    speed = 0,
    turn = 0,
  }
  local filter: Filter = table.freeze {
    step = function(_self: Filter, pose: Mat4, dt: number): Mat4
      local filtered = smooth(state, pose, dt, settings)
      return filtered
    end,
    reset = function(_self: Filter): ()
      state.started = false
    end,
  }
  return filter
end

function gain.speed(settings: SpeedSettings): Stage
  local function ramp(speed: number, slow: number, fast: number): number
    if speed >= fast then
      return 1
    elseif speed <= slow then
      return settings.minimum
    end
    return settings.minimum + (1 - settings.minimum) * (speed - slow) / (fast - slow)
  end
  return function(scale: Scale, step: Step): Scale
    local speed, turn = rate(step.distance, step.dt), rate(step.angle, step.dt)
    return table.freeze {
      positionGain = scale.positionGain * ramp(speed, settings.slowSpeed, settings.fastSpeed),
      rotationGain = scale.rotationGain * ramp(turn, settings.slowTurn, settings.fastTurn),
      positionConvergence = math.max(
        scale.positionConvergence,
        recovery(speed, settings.fastSpeed, settings.convergence)
      ),
      rotationConvergence = math.max(
        scale.rotationConvergence,
        recovery(turn, settings.fastTurn, settings.convergence)
      ),
    }
  end
end

function gain.prism(settings: PrismSettings): Stage
  local function scaled(speed: number, minimum: number, scaling: number): number
    if speed < minimum then
      return 0
    end
    return if speed >= scaling then 1 else speed / scaling
  end
  return function(scale: Scale, step: Step): Scale
    local speed, turn = rate(step.distance, step.dt), rate(step.angle, step.dt)
    return table.freeze {
      positionGain = scale.positionGain * scaled(speed, settings.minimumSpeed, settings.scalingSpeed),
      rotationGain = scale.rotationGain * scaled(turn, settings.minimumTurn, settings.scalingTurn),
      positionConvergence = math.max(
        scale.positionConvergence,
        recovery(speed, settings.recoverySpeed, settings.convergence)
      ),
      rotationConvergence = math.max(
        scale.rotationConvergence,
        recovery(turn, settings.recoveryTurn, settings.convergence)
      ),
    }
  end
end

-- While the modifier is held, the gain is the fraction of full gain, whatever the stages before it answered, so the
-- modifier slows fast and slow motion alike to one known rate. The offset does not return while it is held, so a slow
-- placement is not undone by a quick correction.
function gain.precision(settings: PrecisionSettings): Stage
  local held: Scale = table.freeze {
    positionGain = gain.FULL.positionGain * settings.fraction,
    rotationGain = gain.FULL.rotationGain * settings.fraction,
    positionConvergence = 0,
    rotationConvergence = 0,
  }
  return function(scale: Scale, step: Step): Scale
    return if step.precise then held else scale
  end
end

-- The motion from the follower's last pose to `pose`. A follower that has not started has not moved.
function gain.step(follower: Follower?, pose: Mat4, dt: number, precise: boolean): Step
  finiteStep(dt, 'gain step')
  if not follower then
    return table.freeze { distance = 0, angle = 0, dt = dt, precise = precise }
  end
  local position, x, y, z, w = decompose(pose)
  local last = follower.input
  local q = last.rotation
  return table.freeze {
    distance = vector.magnitude(position - last.position),
    angle = angleOf(multiply(x, y, z, w, -q.x, -q.y, -q.z, q.w)),
    dt = dt,
    precise = precise,
  }
end

-- Moves the effective pose by the motion from the follower's last pose to `pose` under `scale`, and answers it with
-- the next follower. A follower that has not started answers the pose itself.
function gain.follow(follower: Follower?, pose: Mat4, scale: Scale): (Mat4, Follower)
  local position, x, y, z, w = decompose(pose)
  local input: Rigid = table.freeze { position = position, rotation = table.freeze { x = x, y = y, z = z, w = w } }
  if not follower then
    return lovr.math.newMat4(pose), table.freeze { input = input, offset = ZERO, turn = IDENTITY }
  end
  local last = follower.input
  local motion = position - last.position
  local offset = follower.offset + motion * (scale.positionGain - 1)
  local length = vector.magnitude(offset)
  local returned = scale.positionConvergence * vector.magnitude(motion)
  if returned >= length then
    offset = ZERO
  elseif returned > 0 then
    offset *= (length - returned) / length
  end
  local q = last.rotation
  local dx, dy, dz, dw = multiply(x, y, z, w, -q.x, -q.y, -q.z, q.w)
  local turn = follower.turn
  if turn ~= IDENTITY or scale.rotationGain ~= 1 then
    -- The effective rotation turns by the scaled motion, so its offset from the interactor's rotation becomes the
    -- scaled turn, the offset, and the inverse of the whole turn.
    local sx, sy, sz, sw = power(dx, dy, dz, dw, scale.rotationGain)
    local ox, oy, oz, ow = multiply(sx, sy, sz, sw, turn.x, turn.y, turn.z, turn.w)
    local tx, ty, tz, tw = multiply(ox, oy, oz, ow, -dx, -dy, -dz, dw)
    local angle = angleOf(tx, ty, tz, tw)
    local back = scale.rotationConvergence * angleOf(dx, dy, dz, dw)
    local none = back >= angle
    if not none and back > 0 then
      tx, ty, tz, tw, none = power(tx, ty, tz, tw, (angle - back) / angle)
    end
    -- A turn of no angle, or one that the motion returns entirely, is the identity itself, so the pose passes
    -- through exactly.
    turn = if none then IDENTITY else table.freeze { x = tx, y = ty, z = tz, w = tw }
  end
  local next: Follower = table.freeze { input = input, offset = offset, turn = turn }
  if offset == ZERO and turn == IDENTITY then
    return lovr.math.newMat4(pose), next
  end
  return matrix(position + offset, multiply(turn.x, turn.y, turn.z, turn.w, x, y, z, w)), next
end

-- The follower with the fraction `kept` of its offset, so a caller eases an offset away over several frames. A follower
-- that keeps nothing has no offset.
function gain.ease(follower: Follower, kept: number): Follower
  if type(kept) ~= 'number' or not (kept >= 0 and kept <= 1) then
    error('gain ease: the kept fraction ranges from 0 to 1', 2)
  end
  local offset, turn = follower.offset, follower.turn
  if offset == ZERO and turn == IDENTITY then
    return follower
  end
  if kept == 0 then
    return table.freeze { input = follower.input, offset = ZERO, turn = IDENTITY }
  end
  local x, y, z, w, none = power(turn.x, turn.y, turn.z, turn.w, kept)
  return table.freeze {
    input = follower.input,
    offset = offset * kept,
    turn = if none then IDENTITY else table.freeze { x = x, y = y, z = z, w = w },
  }
end

smooth = function(state: FilterState, pose: Mat4, dt: number, settings: FilterSettings): Mat4
  finiteStep(dt, 'gain filter')
  local position, x, y, z, w = decompose(pose)
  if not state.started or dt == 0 then
    state.started = true
    state.position, state.x, state.y, state.z, state.w = position, x, y, z, w
    state.rawPosition, state.rawX, state.rawY, state.rawZ, state.rawW = position, x, y, z, w
    state.speed, state.turn = 0, 0
    return lovr.math.newMat4(pose)
  end
  -- The speeds come from the poses themselves, as the reference One Euro filter measures them.
  local derivative = alpha(settings.derivativeCutoff, dt)
  local moved = vector.magnitude(position - state.rawPosition)
  local turned = angleOf(multiply(x, y, z, w, -state.rawX, -state.rawY, -state.rawZ, state.rawW))
  local speed = state.speed + (moved / dt - state.speed) * derivative
  local turn = state.turn + (turned / dt - state.turn) * derivative
  local previous, px, py, pz, pw = state.position, state.x, state.y, state.z, state.w
  local toward = position - previous
  local dx, dy, dz, dw = multiply(x, y, z, w, -px, -py, -pz, pw)
  local filtered = previous + toward * alpha(settings.minCutoff + settings.positionBeta * speed, dt)
  local sx, sy, sz, sw = power(dx, dy, dz, dw, alpha(settings.minCutoff + settings.rotationBeta * turn, dt))
  local rx, ry, rz, rw = multiply(sx, sy, sz, sw, px, py, pz, pw)
  -- The lag bounds keep the filtered pose within reach of the pose it follows.
  local trailing = filtered - position
  local distance = vector.magnitude(trailing)
  if distance > settings.lagDistance then
    filtered = position + trailing * (settings.lagDistance / distance)
  end
  local bx, by, bz, bw = multiply(rx, ry, rz, rw, -x, -y, -z, w)
  local angle = angleOf(bx, by, bz, bw)
  if angle > settings.lagAngle then
    local cx, cy, cz, cw = power(bx, by, bz, bw, settings.lagAngle / angle)
    rx, ry, rz, rw = multiply(cx, cy, cz, cw, x, y, z, w)
    angle = settings.lagAngle
  end
  state.position, state.x, state.y, state.z, state.w = filtered, rx, ry, rz, rw
  state.rawPosition, state.rawX, state.rawY, state.rawZ, state.rawW = position, x, y, z, w
  state.speed, state.turn = speed, turn
  if filtered == position and angle == 0 then
    return lovr.math.newMat4(pose)
  end
  return matrix(filtered, rx, ry, rz, rw)
end

-- The smoothing factor of a cutoff in hertz over `dt` seconds.
alpha = function(cutoff: number, dt: number): number
  return 1 / (1 + 1 / (2 * math.pi * cutoff * dt))
end

-- The fraction of a motion at `speed` that returns the offset: none up to `threshold`, rising towards `convergence`
-- as the speed grows past it, so a jump returns nearly the whole of its own size.
recovery = function(speed: number, threshold: number, convergence: number): number
  if speed <= threshold then
    return 0
  end
  return convergence * (1 - threshold / speed)
end

finiteStep = function(dt: number, context: string): ()
  if type(dt) ~= 'number' or dt ~= dt or dt < 0 or dt == math.huge then
    error(`{context}: dt is a finite nonnegative number`, 3)
  end
end

-- The speed of a motion over `dt` seconds. A motion without elapsed time is infinitely fast.
rate = function(amount: number, dt: number): number
  if dt > 0 then
    return amount / dt
  end
  return if amount > 0 then math.huge else 0
end

-- The position and rotation of a matrix, with the rotation computed in double precision from the matrix's columns.
decompose = function(pose: Mat4): (vector, number, number, number, number)
  local r00, r10, r20, _c0, r01, r11, r21, _c1, r02, r12, r22, _c2, px, py, pz = pose:unpack(true)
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
  return vector.create(px, py, pz), x / length, y / length, z / length, w / length
end

matrix = function(position: vector, x: number, y: number, z: number, w: number): Mat4
  local result = lovr.math.newMat4():translate(position)
  local sine = math.sqrt(x * x + y * y + z * z)
  if sine > 0 then
    result:rotate(2 * math.atan2(sine, w), x / sine, y / sine, z / sine)
  end
  return result
end

-- The product of two quaternions, each passed as its components, as four components.
multiply = function(
  ax: number,
  ay: number,
  az: number,
  aw: number,
  bx: number,
  by: number,
  bz: number,
  bw: number
): (number, number, number, number)
  return aw * bx + ax * bw + ay * bz - az * by,
    aw * by - ax * bz + ay * bw + az * bx,
    aw * bz + ax * by - ay * bx + az * bw,
    aw * bw - ax * bx - ay * by - az * bz
end

-- The rotation's angle, between 0 and pi.
angleOf = function(x: number, y: number, z: number, w: number): number
  return 2 * math.atan2(math.sqrt(x * x + y * y + z * z), math.abs(w))
end

-- The rotation about the same axis by `t` times the angle, taking the shorter way round. A rotation too small to have
-- an axis answers the identity, and true as a fifth value.
power = function(x: number, y: number, z: number, w: number, t: number): (number, number, number, number, boolean)
  local sign = if w < 0 then -1 else 1
  x, y, z, w = x * sign, y * sign, z * sign, w * sign
  local sine = math.sqrt(x * x + y * y + z * z)
  if sine < 1e-12 then
    return 0, 0, 0, 1, true
  end
  local half = t * math.atan2(sine, w)
  local k = math.sin(half) / sine
  return x * k, y * k, z * k, math.cos(half), false
end

return {
  FULL = gain.FULL,
  filter = gain.filter,
  speed = gain.speed,
  prism = gain.prism,
  precision = gain.precision,
  step = gain.step,
  follow = gain.follow,
  ease = gain.ease,
}
