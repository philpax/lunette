-- Covers the gain stages: the adaptive filter's smoothing and lag bounds, speed-based gain and its convergence, the
-- precision reduction, the PRISM stage, the follower that turns their scale into an effective pose, and the easing of
-- its offset.
local testing = require '@testing'
local gain = require '@lunette-plugins/manipulation/gain'
local expect = testing.expect
local test = testing.suite()

local DT = 1 / 90

local FILTER: gain.FilterSettings = {
  minCutoff = 2,
  derivativeCutoff = 5,
  positionBeta = 40,
  rotationBeta = 4,
  lagDistance = 0.003,
  lagAngle = 0.005,
}

local SPEED: gain.SpeedSettings = {
  minimum = 0.4,
  slowSpeed = 0.02,
  fastSpeed = 0.3,
  slowTurn = 0.05,
  fastTurn = 0.6,
  convergence = 1,
}

-- A pose at x along the X axis, turned by `yaw` radians about +Y.
local function pose(x: number, yaw: number?): Mat4
  return lovr.math.newMat4():translate(x, 1, -1):rotate(yaw or 0, 0, 1, 0)
end

local function xOf(m: Mat4): number
  return (m:getPosition())
end

-- The pose's turn about +Y in radians, from its forward axis.
local function yawOf(m: Mat4): number
  local fx, _, fz = m:mul(0, 0, -1, 0)
  return math.atan2(-fx, -fz)
end

local function same(a: Mat4, b: Mat4, context: string): ()
  local wanted = { b:unpack(true) }
  for index, value in { a:unpack(true) } do
    expect.equal(value, wanted[index], `{context}: element {index}`)
  end
end

-- Runs a follower over the poses with the stages, and answers the last effective pose.
local function follow(poses: { Mat4 }, stages: { gain.Stage }, precise: boolean?): Mat4
  local follower: gain.Follower? = nil
  local effective = poses[1]
  for _, each in poses do
    local step = gain.step(follower, each, DT, precise == true)
    local scale = gain.FULL
    for _, stage in stages do
      scale = stage(scale, step)
    end
    effective, follower = gain.follow(follower, each, scale)
  end
  return effective
end

-- Poses that move at a constant speed in metres per second and turn rate in radians per second for `frames` frames.
local function moving(frames: number, speed: number, turn: number, from: Mat4?): { Mat4 }
  local start = from or pose(0)
  local x0, yaw0 = xOf(start), yawOf(start)
  local poses: { Mat4 } = {}
  for frame = 0, frames do
    poses[#poses + 1] = pose(x0 + speed * DT * frame, yaw0 + turn * DT * frame)
  end
  return poses
end

test('the filter passes a still pose through exactly and smooths tremor around it', function()
  local filter = gain.filter(FILTER)
  local still = pose(0.2, 0.3)
  for _ = 1, 5 do
    same(filter:step(still, DT), still, 'a still pose passes through')
  end
  local worst, worstTurn = 0, 0
  for frame = 1, 90 do
    local sign = if frame % 2 == 0 then 1 else -1
    local filtered = filter:step(pose(0.2 + 0.0005 * sign, 0.3 + 0.001 * sign), DT)
    if frame > 30 then
      worst = math.max(worst, math.abs(xOf(filtered) - 0.2))
      worstTurn = math.max(worstTurn, math.abs(yawOf(filtered) - 0.3))
    end
  end
  expect.truthy(worst < 0.0005 * 0.3, `tremor of half a millimetre keeps under a third of it, not {worst}`)
  expect.truthy(worstTurn < 0.001 * 0.3, `tremor of a milliradian keeps under a third of it, not {worstTurn}`)
end)

test('the filter lags slow motion longer than fast motion, and never trails by more than its bounds', function()
  -- Wide bounds show the adaptive cutoff alone: the lag in seconds is the trailing distance over the speed.
  local wide = table.clone(FILTER)
  wide.lagDistance, wide.lagAngle = 10, 10
  local function lag(speed: number, turn: number): (number, number)
    local filter = gain.filter(wide)
    local filtered = pose(0)
    local poses = moving(90, speed, turn)
    for _, each in poses do
      filtered = filter:step(each, DT)
    end
    local last = poses[#poses]
    return (xOf(last) - xOf(filtered)) / speed, (yawOf(last) - yawOf(filtered)) / turn
  end
  local slowLag, slowTurnLag = lag(0.01, 0.02)
  local fastLag, fastTurnLag = lag(1, 2)
  expect.truthy(slowLag > fastLag * 3, `slow motion lags {slowLag} s and fast motion {fastLag} s`)
  expect.truthy(slowTurnLag > fastTurnLag * 3, `a slow turn lags {slowTurnLag} s and a fast one {fastTurnLag} s`)

  -- A fast re-aim, such as a jump to another panel, lands within the bounds in the same frame.
  local filter = gain.filter(FILTER)
  filter:step(pose(0), DT)
  local jumped = filter:step(pose(0.5, 0.6), DT)
  expect.truthy(math.abs(xOf(jumped) - 0.5) <= FILTER.lagDistance + 1e-6, 'the position lands within its bound')
  expect.truthy(math.abs(yawOf(jumped) - 0.6) <= FILTER.lagAngle + 1e-6, 'the turn lands within its bound')
end)

test('a step without elapsed time, or after a reset, starts the filter again at the pose', function()
  local filter = gain.filter(FILTER)
  filter:step(pose(0), DT)
  same(filter:step(pose(0.4, 0.2), 0), pose(0.4, 0.2), 'a step without elapsed time starts again')
  filter:step(pose(0), DT)
  filter:reset()
  same(filter:step(pose(0.3), DT), pose(0.3), 'a reset forgets the motion')
  expect.raises(function()
    filter:step(pose(0), -1)
  end, 'dt is a finite nonnegative number')
end)

test('speed-based gain scales slow motion down to its minimum and passes fast motion at full gain', function()
  local speed = gain.speed(SPEED)
  local slow = moving(90, 0.01, 0.02)
  local effective = follow(slow, { speed })
  expect.near(xOf(effective), 0.01 * 0.4, 1e-5, 'slow motion moves the effective pose at the minimum gain')
  expect.near(yawOf(effective), 0.02 * 0.4, 1e-5, 'a slow turn turns it at the minimum gain')
  local fast = moving(10, 1, 2)
  same(follow(fast, { speed }), fast[#fast], 'fast motion keeps the effective pose on the interactor')
end)

test('fast motion returns the offset that slow motion accumulated, and a jump returns all of it', function()
  local speed = gain.speed(SPEED)
  local follower: gain.Follower? = nil
  local function feed(each: Mat4): Mat4
    local effective
    effective, follower = gain.follow(follower, each, speed(gain.FULL, gain.step(follower, each, DT, false)))
    return effective
  end
  local poses = moving(90, 0.01, 0)
  for _, each in poses do
    feed(each)
  end
  local offset = 0.01 * 0.6
  -- One frame at twice the fast speed returns half its own motion of the offset.
  local start = xOf(poses[#poses])
  local motion = SPEED.fastSpeed * 2 * DT
  local effective = feed(pose(start + motion))
  expect.near((start + motion) - xOf(effective), offset - motion / 2, 1e-6, 'half the motion returns')
  same(feed(pose(start + 1)), pose(start + 1), 'a jump returns the whole offset')

  local turning = moving(90, 0, 0.02, pose(start + 1))
  for _, each in turning do
    feed(each)
  end
  local x = xOf(turning[1])
  expect.truthy(math.abs(yawOf(feed(pose(x, 0.02))) - 0.02) > 0.01, 'a slow turn accumulates an offset')
  same(feed(pose(x, 1)), pose(x, 1), 'a fast turn returns the turned offset')
end)

test('the precision stage answers its fraction of full gain and holds the offset while held', function()
  local speed, precision = gain.speed(SPEED), gain.precision { fraction = 0.25 }
  local fast = moving(10, 1, 2)
  local effective = follow(fast, { speed, precision }, true)
  expect.near(xOf(effective), xOf(fast[#fast]) * 0.25, 1e-5, 'fast motion moves at the fraction')
  expect.near(yawOf(effective), yawOf(fast[#fast]) * 0.25, 1e-5, 'a fast turn turns at the fraction')
  -- Slow motion that speed-based gain alone moves at its minimum moves at the fraction of full gain, not the product.
  local slow = moving(90, 0.01, 0.02)
  local held = follow(slow, { speed, precision }, true)
  expect.near(xOf(held), 0.01 * 0.25, 1e-5, 'slow motion moves at the fraction of full gain')
  expect.near(yawOf(held), 0.02 * 0.25, 1e-5, 'a slow turn turns at the fraction of full gain')
  local prism = gain.prism {
    minimumSpeed = 0.05,
    scalingSpeed = 0.2,
    recoverySpeed = 0.5,
    minimumTurn = 0.05,
    scalingTurn = 0.5,
    recoveryTurn = 1,
    convergence = 1,
  }
  expect.near(xOf(follow(slow, { prism, precision }, true)), 0.01 * 0.25, 1e-5, 'whatever the stage before answered')
  local quick: gain.Step = { distance = 1, angle = 2, dt = DT, precise = true }
  local converging = speed(gain.FULL, quick)
  expect.truthy(converging.positionConvergence > 0, 'fast motion returns the offset without the modifier')
  local still = precision(converging, quick)
  expect.equal(still.positionConvergence + still.rotationConvergence, 0, 'and none of it while the modifier is held')
  local alone = follow(slow, { precision }, false)
  same(alone, slow[#slow], 'without the modifier the precision stage leaves the motion')
end)

test('easing keeps a fraction of the offset, and keeping none passes the pose through exactly', function()
  local precision = gain.precision { fraction = 0.25 }
  local follower: gain.Follower? = nil
  for _, each in { pose(0, 0), pose(0.1, 0.2) } do
    local step = gain.step(follower, each, DT, true)
    local _, following = gain.follow(follower, each, precision(gain.FULL, step))
    follower = following
  end
  local offset = assert(follower)
  local half = gain.follow(gain.ease(offset, 0.5), pose(0.1, 0.2), gain.FULL)
  expect.near(xOf(half), 0.1 - 0.075 / 2, 1e-6, 'half of the position offset stays')
  expect.near(yawOf(half), 0.2 - 0.15 / 2, 1e-5, 'and half of the turn')
  same(gain.follow(gain.ease(offset, 0), pose(0.1, 0.2), gain.FULL), pose(0.1, 0.2), 'without an offset')
  expect.raises(function()
    gain.ease(offset, 1.5)
  end, 'the kept fraction ranges from 0 to 1')
end)

test('the PRISM stage holds still below its minimum speed and scales by speed below its scaling speed', function()
  local prism = gain.prism {
    minimumSpeed = 0.01,
    scalingSpeed = 0.2,
    recoverySpeed = 0.5,
    minimumTurn = 0.02,
    scalingTurn = 0.5,
    recoveryTurn = 1,
    convergence = 1,
  }
  local held = follow(moving(90, 0.005, 0.01), { prism })
  expect.near(xOf(held), 0, 1e-6, 'motion below the minimum speed holds still')
  expect.near(yawOf(held), 0, 1e-6, 'a turn below the minimum rate holds still')
  local scaled = follow(moving(90, 0.1, 0.25), { prism })
  expect.near(xOf(scaled), 0.1 * 0.1 / 0.2, 1e-5, 'motion moves at its speed over the scaling speed')
  expect.near(yawOf(scaled), 0.25 * 0.25 / 0.5, 1e-5, 'a turn turns at its rate over the scaling rate')
end)

test('at full gain the offset never grows, whatever the motion', function()
  local speed = gain.speed(SPEED)
  -- A fixed linear congruential sequence, so the motion is the same on every run.
  local seed = 12345
  local function random(): number
    seed = (seed * 1103515245 + 12345) % 2147483648
    return seed / 2147483648
  end
  for _ = 1, 20 do
    local follower: gain.Follower? = nil
    local x, yaw = 0, 0
    local before = 0
    for _ = 1, 40 do
      local fast = random() < 0.5
      local rate = if fast then 0.31 + random() * 2 else random() * 0.3
      x += (random() - 0.5) * 2 * rate * DT
      yaw += (random() - 0.5) * 2 * rate * 2 * DT
      local each = pose(x, yaw)
      local step = gain.step(follower, each, DT, false)
      local scale = speed(gain.FULL, step)
      local effective
      effective, follower = gain.follow(follower, each, scale)
      local offset = math.abs(xOf(effective) - x)
      if scale.positionGain == 1 then
        expect.truthy(offset <= before + 1e-6, `a full-gain frame grows the offset from {before} to {offset}`)
      end
      before = offset
    end
  end
end)

return test
