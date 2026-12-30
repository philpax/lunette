-- Passes a laser's rays through the gain pipeline. The stages act on the ray's pose: its origin, with -Z along its
-- direction and roll from the input pose's up. The effective ray picks and draws, and the same correction carries the
-- input pose to the effective pose that a grab beyond reach follows. The direct pose, which a grab within reach
-- follows, passes the precision stage alone, and starts again at the interactor's pose while the pointer drives no
-- session. Speed-based gain applies only while the pointer drives a session, so a pointing ray is the filtered pose,
-- and an offset left outside a session eases away.
-- docs/development/ui/manipulation.md#gain-and-filtering specifies the pipeline.
local schema = require '@lunette-plugin/schema'
local contracts = require '@lunette-contracts/laser'
local gain = require '@lunette-plugins/manipulation/gain'

local pipeline = {}

-- The stages for one hand, in order. A stage left out is skipped.
export type Stages = {
  read filter: gain.Filter?,
  read gain: gain.Stage?,
  read precision: gain.Stage?,
}

export type State = {
  read stages: Stages,
  effective: gain.Follower?,
  direct: gain.Follower?,
  -- Seconds since the effective ray's offset began to ease away.
  easing: number,
}

-- One frame of a hand. `precise` is whether the precision modifier is held, `driving` is whether the pointer drives a
-- session, during which the effective and direct poses keep their offsets, and `easeOut` is the seconds that an offset
-- takes to ease away outside a session.
export type Frame = {
  read input: contracts.Input,
  read precise: boolean,
  read driving: boolean,
  read easeOut: number,
}

local ray = schema.object { origin = schema.vector(), direction = schema.vector() }
local UPS = { vector.create(0, 1, 0), vector.create(0, 0, 1) }
local finite: (unknown) -> boolean
local aimPose: (vector, vector, Mat4?) -> Mat4
local rolled: (vector, vector, vector) -> Mat4?
local scaled: (Stages, gain.Step, boolean) -> gain.Scale
local checkScale: (number, string, boolean) -> ()
local corrected: (Mat4, Mat4, Mat4) -> Mat4
local eased: (State, number, number) -> gain.Follower?

-- Checks the stages that the stages hook answered.
function pipeline.new(stages: Stages): State
  if type(stages) ~= 'table' then
    error('laser: the stages hook answers a table of stages, not a ' .. type(stages), 0)
  end
  local filter = stages.filter
  if
    filter ~= nil and (type(filter) ~= 'table' or type(filter.step) ~= 'function' or type(filter.reset) ~= 'function')
  then
    error('laser: a filter stage is a table with step and reset methods', 0)
  end
  local function checkStage(stage: unknown, name: string): ()
    if stage ~= nil and type(stage) ~= 'function' then
      error(`laser: the {name} stage is a function, not a {type(stage)}`, 0)
    end
  end
  checkStage(stages.gain, 'gain')
  checkStage(stages.precision, 'precision')
  return { stages = stages, effective = nil, direct = nil, easing = 0 }
end

-- Forgets the motion and every offset, so the next ray passes through at the interactor's pose.
function pipeline.reset(state: State): ()
  local filter = state.stages.filter
  if filter then
    filter:reset()
  end
  state.effective = nil
  state.direct = nil
  state.easing = 0
end

-- Answers the effective input for a frame.
function pipeline.update(state: State, given: Frame): contracts.Input
  local frame, precise, driving = given.input, given.precise, given.driving
  -- The schema reports a malformed ray. A well-formed one, as every tracked frame's is, skips the tables it builds.
  if not finite(frame.origin) or not finite(frame.direction) then
    ray.parse({ origin = frame.origin, direction = frame.direction }, 'laser input')
  end
  local dt = frame.dt
  if dt ~= nil and (type(dt) ~= 'number' or dt ~= dt or dt < 0 or dt == math.huge) then
    error('laser: input dt is a finite nonnegative number', 0)
  end
  local length = vector.magnitude(frame.direction)
  if length == 0 then
    pipeline.reset(state)
    return frame
  end
  local held = frame.pose
  local aimed = aimPose(frame.origin, frame.direction / length, held)
  local elapsed = dt or 0
  local stages = state.stages
  local filter = stages.filter
  local filtered = if filter then filter:step(aimed, elapsed) else aimed
  if driving or precise then
    state.easing = 0
  else
    state.effective = eased(state, elapsed, given.easeOut)
  end
  local step = gain.step(state.effective, filtered, elapsed, precise)
  local effective, follower = gain.follow(state.effective, filtered, scaled(stages, step, driving))
  state.effective = follower
  local direct: Mat4? = nil
  -- The inverse of the ray's pose, which both corrections share.
  local inverse: Mat4? = nil
  if held then
    local last = if driving then state.direct else nil
    local directStep = gain.step(last, aimed, elapsed, precise)
    local directRay, directFollower = gain.follow(last, aimed, scaled(stages, directStep, false))
    state.direct = directFollower
    direct = held
    if not directRay:equals(aimed) then
      inverse = lovr.math.newMat4(aimed):invert()
      direct = corrected(directRay, inverse, held)
    end
  else
    state.direct = nil
  end
  local origin, direction, pose = frame.origin, frame.direction, held
  if not effective:equals(aimed) then
    local x, y, z = effective:mul(0, 0, -1, 0)
    origin = vector.create(effective:getPosition())
    direction = vector.normalize(vector.create(x, y, z))
    pose = if held then corrected(effective, inverse or lovr.math.newMat4(aimed):invert(), held) else nil
  end
  return {
    origin = origin,
    direction = direction,
    pose = pose,
    directPose = direct,
    trigger = frame.trigger,
    buttons = frame.buttons,
    grip = frame.grip,
    scrollX = frame.scrollX,
    scrollY = frame.scrollY,
    dt = frame.dt,
  }
end

-- The effective ray's follower after `dt` seconds of easing its offset away over `duration` seconds, along a smooth
-- step, so that the ray leaves its offset and reaches the interactor's pose without a jolt.
eased = function(state: State, dt: number, duration: number): gain.Follower?
  local follower = state.effective
  if not follower then
    return nil
  end
  local function remaining(elapsed: number): number
    local t = if duration > 0 then math.min(elapsed / duration, 1) else 1
    return 1 - t * t * (3 - 2 * t)
  end
  local before = state.easing
  state.easing = before + dt
  local left = remaining(before)
  return gain.ease(follower, if left > 0 then remaining(state.easing) / left else 0)
end

-- Whether a value is a vector with finite components, which the ray schema accepts.
finite = function(value: unknown): boolean
  if typeof(value) ~= 'vector' then
    return false
  end
  local x, y, z = vector.unpack(value :: vector)
  return math.abs(x) < math.huge and math.abs(y) < math.huge and math.abs(z) < math.huge
end

-- The ray's pose, with roll from the given pose's up, or from the first fixed up that the ray does not lie along.
aimPose = function(origin: vector, direction: vector, given: Mat4?): Mat4
  if given then
    local x, y, z = given:mul(0, 1, 0, 0)
    local aimed = rolled(origin, direction, vector.create(x, y, z))
    if aimed then
      return aimed
    end
  end
  for _, up in UPS do
    local aimed = rolled(origin, direction, up)
    if aimed then
      return aimed
    end
  end
  return lovr.math.newMat4():target(origin, origin + direction, UPS[2])
end

-- The ray's pose with roll from `up`, or nil when the ray lies along it.
rolled = function(origin: vector, direction: vector, up: vector): Mat4?
  local size = vector.magnitude(up)
  if size > 0 and math.abs(vector.dot(up / size, direction)) < 0.999 then
    return lovr.math.newMat4():target(origin, origin + direction, up / size)
  end
  return nil
end

-- The scale of the gain stages, or of the precision stage alone, for a frame's motion. A replacement stage answers
-- gains of at least zero and convergences from zero to one.
scaled = function(stages: Stages, step: gain.Step, speed: boolean): gain.Scale
  local scale = gain.FULL
  local speedStage, precision = stages.gain, stages.precision
  if speed and speedStage then
    scale = speedStage(scale, step)
  end
  if precision then
    scale = precision(scale, step)
  end
  checkScale(scale.positionGain, 'positionGain', false)
  checkScale(scale.rotationGain, 'rotationGain', false)
  checkScale(scale.positionConvergence, 'positionConvergence', true)
  checkScale(scale.rotationConvergence, 'rotationConvergence', true)
  return scale
end

checkScale = function(value: number, name: string, convergence: boolean): ()
  if type(value) ~= 'number' or value ~= value or value < 0 or value == math.huge then
    error(`laser: a gain stage answers a {name} that is not a finite nonnegative number`, 0)
  elseif convergence and value > 1 then
    error(`laser: a gain stage answers a {name} above 1`, 0)
  end
end

-- The input pose moved as the stages moved the ray's pose, given the inverse of the ray's pose.
corrected = function(moved: Mat4, inverse: Mat4, given: Mat4): Mat4
  return lovr.math.newMat4(moved):mul(inverse):mul(given)
end

return { new = pipeline.new, reset = pipeline.reset, update = pipeline.update }
