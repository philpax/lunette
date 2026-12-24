-- Covers the gain library's arithmetic against a reference that builds a table for every quaternion: the filter, the
-- step, and the follower answer the same matrices and steps, element for element, over seeded random motion.
local testing = require '@testing'
local gain = require '@lunette-plugins/manipulation/gain'
local reference = require './support/reference-gain'
local expect = testing.expect
local test = testing.suite()

local DT = 1 / 90

-- Tight lag bounds, so the oracle reaches the branches that clamp the filtered pose as well as those that do not.
local FILTER: gain.FilterSettings = {
  minCutoff = 2,
  derivativeCutoff = 5,
  positionBeta = 40,
  rotationBeta = 4,
  lagDistance = 0.003,
  lagAngle = 0.005,
}

-- A fixed linear congruential sequence, so the motion is the same on every run.
local function sequence(seed: number): () -> number
  return function(): number
    seed = (seed * 1103515245 + 12345) % 2147483648
    return seed / 2147483648
  end
end

local function same(actual: Mat4, wanted: Mat4, context: string): ()
  local values = { wanted:unpack(true) }
  for index, value in { actual:unpack(true) } do
    expect.equal(value, values[index], `{context}: element {index}`)
  end
end

local function sameStep(actual: gain.Step, wanted: gain.Step, context: string): ()
  expect.equal(actual.distance, wanted.distance, `{context}: the distance`)
  expect.equal(actual.angle, wanted.angle, `{context}: the angle`)
end

-- Poses that hold still, tremble, drift, sweep, and jump, with turns about arbitrary axes up to a full turn, so the
-- quaternions cross into negative real parts.
local function motion(random: () -> number, frames: number): { Mat4 }
  local poses: { Mat4 } = {}
  local position = vector.create(0, 1.5, -0.5)
  local orientation = lovr.math.newMat4():rotate(random() * 6, random() - 0.5, random() - 0.5, random() - 0.5)
  for _ = 1, frames do
    local kind = random()
    local reach, turn = 0, 0
    if kind < 0.15 then
      reach, turn = 0, 0
    elseif kind < 0.45 then
      reach, turn = 0.0005, 0.001
    elseif kind < 0.75 then
      reach, turn = 0.005, 0.01
    elseif kind < 0.95 then
      reach, turn = 0.05, 0.2
    else
      reach, turn = 1, 3
    end
    position += vector.create(random() - 0.5, random() - 0.5, random() - 0.5) * (2 * reach)
    local axis =
      vector.normalize(vector.create(random() - 0.5, random() - 0.5, random() - 0.5) + vector.create(0, 1e-3, 0))
    orientation = lovr.math.newMat4():rotate((random() - 0.5) * 2 * turn, vector.unpack(axis)):mul(orientation)
    poses[#poses + 1] = lovr.math.newMat4():translate(position):mul(orientation)
  end
  return poses
end

-- A scale with gains below, at, and above one, and convergences from none to all, as replacement stages answer.
local function anyScale(random: () -> number): gain.Scale
  local gains = { 0, 0.25, 0.4, 1, 1, 1.5 }
  local convergences = { 0, 0, 0.3, 1 }
  return {
    positionGain = gains[1 + math.floor(random() * #gains)],
    rotationGain = gains[1 + math.floor(random() * #gains)],
    positionConvergence = convergences[1 + math.floor(random() * #convergences)],
    rotationConvergence = convergences[1 + math.floor(random() * #convergences)],
  }
end

test('the filter answers the reference matrices, including after a step without elapsed time', function()
  local random = sequence(7)
  for run = 1, 6 do
    local filter, oracle = gain.filter(FILTER), reference.filter(FILTER)
    for frame, pose in motion(random, 60) do
      local dt = if random() < 0.05 then 0 else DT
      same(filter:step(pose, dt), oracle.step(pose, dt), `run {run}, frame {frame}`)
    end
  end
end)

test('the step and the follower answer the reference over filtered and unfiltered motion', function()
  local random = sequence(12345)
  local speed = gain.speed {
    minimum = 0.4,
    slowSpeed = 0.02,
    fastSpeed = 0.3,
    slowTurn = 0.05,
    fastTurn = 0.6,
    convergence = 1,
  }
  local prism = gain.prism {
    minimumSpeed = 0.01,
    scalingSpeed = 0.2,
    recoverySpeed = 0.5,
    minimumTurn = 0.02,
    scalingTurn = 0.5,
    recoveryTurn = 1,
    convergence = 1,
  }
  local stages: { (gain.Step) -> gain.Scale } = {
    function(step: gain.Step): gain.Scale
      return speed(gain.FULL, step)
    end,
    function(step: gain.Step): gain.Scale
      return prism(gain.FULL, step)
    end,
    function(): gain.Scale
      return gain.FULL
    end,
    function(): gain.Scale
      return anyScale(random)
    end,
  }
  for run = 1, 8 do
    local stage = stages[1 + (run - 1) % #stages]
    local filter = if run % 2 == 0 then gain.filter(FILTER) else nil
    local follower: gain.Follower? = nil
    local oracle: reference.Follower? = nil
    for frame, raw in motion(random, 60) do
      local pose = if filter then filter:step(raw, DT) else raw
      local context = `run {run}, frame {frame}`
      local step = gain.step(follower, pose, DT, false)
      sameStep(step, reference.step(oracle, pose, DT, false), context)
      local scale = stage(step)
      local effective, wanted
      effective, follower = gain.follow(follower, pose, scale)
      wanted, oracle = reference.follow(oracle, pose, scale)
      same(effective, wanted, context)
    end
  end
end)

return test
