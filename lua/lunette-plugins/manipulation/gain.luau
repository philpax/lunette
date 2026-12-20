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

-- A unit quaternion in double precision, because a float angle loses the small turns of slow motion.
type Rotation = { read x: number, read y: number, read z: number, read w: number }
type Rigid = { read position: vector, read rotation: Rotation }
-- The filtered pose, the last pose it filtered, and the smoothed speed and turn rate of those poses.
type FilterState = { read pose: Rigid, read raw: Rigid, read speed: number, read turn: number }

local IDENTITY: Rotation = table.freeze { x = 0, y = 0, z = 0, w = 1 }
local ZERO = vector.create(0, 0, 0)

-- The scale that applies motion unchanged.
gain.FULL = table.freeze {
  positionGain = 1,
  rotationGain = 1,
  positionConvergence = 0,
  rotationConvergence = 0,
} :: Scale

local rigid: (Mat4) -> Rigid
local matrix: (Rigid) -> Mat4
local multiply: (Rotation, Rotation) -> Rotation
local conjugate: (Rotation) -> Rotation
local angleOf: (Rotation) -> number
local power: (Rotation, number) -> Rotation
local rate: (number, number) -> number
local smooth: (FilterState?, Mat4, number, FilterSettings) -> (Mat4, FilterState)
local finiteStep: (number, string) -> ()
local recovery: (number, number, number) -> number

function gain.filter(settings: FilterSettings): Filter
  local state: FilterState? = nil
  local filter: Filter = table.freeze {
    step = function(_self: Filter, pose: Mat4, dt: number): Mat4
      local filtered, nextState = smooth(state, pose, dt, settings)
      state = nextState
      return filtered
    end,
    reset = function(_self: Filter): ()
      state = nil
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
  local input = rigid(pose)
  return table.freeze {
    distance = vector.magnitude(input.position - follower.input.position),
    angle = angleOf(multiply(input.rotation, conjugate(follower.input.rotation))),
    dt = dt,
    precise = precise,
  }
end

-- Moves the effective pose by the motion from the follower's last pose to `pose` under `scale`, and answers it with
-- the next follower. A follower that has not started answers the pose itself.
function gain.follow(follower: Follower?, pose: Mat4, scale: Scale): (Mat4, Follower)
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
  -- The effective rotation turns by the scaled motion, so its offset from the interactor's rotation becomes the scaled
  -- turn, the offset, and the inverse of the whole turn.
  local delta = multiply(input.rotation, conjugate(follower.input.rotation))
  local turn = follower.turn
  local unchanged = turn == IDENTITY and scale.rotationGain == 1
  if not unchanged then
    turn = multiply(multiply(power(delta, scale.rotationGain), turn), conjugate(delta))
    local angle = angleOf(turn)
    local back = scale.rotationConvergence * angleOf(delta)
    -- A turn of no angle, or one that the motion returns entirely, is the identity itself, so the pose passes
    -- through exactly.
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

smooth = function(state: FilterState?, pose: Mat4, dt: number, settings: FilterSettings): (Mat4, FilterState)
  finiteStep(dt, 'gain filter')
  local input = rigid(pose)
  if not state or dt == 0 then
    return lovr.math.newMat4(pose), table.freeze { pose = input, raw = input, speed = 0, turn = 0 }
  end
  local function alpha(cutoff: number): number
    return 1 / (1 + 1 / (2 * math.pi * cutoff * dt))
  end
  -- The speeds come from the poses themselves, as the reference One Euro filter measures them.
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
  -- The lag bounds keep the filtered pose within reach of the pose it follows.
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

-- The rigid pose of a matrix, with its rotation computed in double precision from the matrix's columns.
rigid = function(pose: Mat4): Rigid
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

matrix = function(pose: Rigid): Mat4
  local q = pose.rotation
  local result = lovr.math.newMat4():translate(pose.position)
  local sine = math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z)
  if sine > 0 then
    result:rotate(2 * math.atan2(sine, q.w), q.x / sine, q.y / sine, q.z / sine)
  end
  return result
end

multiply = function(a: Rotation, b: Rotation): Rotation
  return table.freeze {
    x = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
    y = a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
    z = a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
    w = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
  }
end

conjugate = function(q: Rotation): Rotation
  return table.freeze { x = -q.x, y = -q.y, z = -q.z, w = q.w }
end

-- The rotation's angle, between 0 and pi.
angleOf = function(q: Rotation): number
  return 2 * math.atan2(math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z), math.abs(q.w))
end

-- The rotation about the same axis by `t` times the angle, taking the shorter way round.
power = function(q: Rotation, t: number): Rotation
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

return {
  FULL = gain.FULL,
  filter = gain.filter,
  speed = gain.speed,
  prism = gain.prism,
  precision = gain.precision,
  step = gain.step,
  follow = gain.follow,
}
