-- Covers orientation alignment: level roll and pitch, lying flat, facing the head, another flat panel's heading, a
-- curved panel's bend axis, the reach of a turn, and the rotation that the subspace leaves free.
local testing = require '@testing'
local alignment = require '@lunette-plugins/manipulation/alignment'
local support = require './support/panels'
local expect = testing.expect
local test = testing.suite()

local panel, kinds = support.panel, support.kinds
local NONE: alignment.View = {}
local HEAD: alignment.View = { head = vector.pack(0, 0, 0) }

test('a panel turned slightly off level snaps level, upright, or flat', function()
  local rolled = alignment.snap(panel(0, 0, -2, 0.3, 0.02, 0.03), {}, NONE, support.FREE, support.TUNING)
  local yaw, pitch, roll = support.angles(rolled.pose)
  expect.near(yaw, 0.3, 1e-5, 'the heading stays')
  expect.near(pitch, 0, 1e-5, 'the panel stands upright')
  expect.near(roll, 0, 1e-5, 'and level')
  expect.equal(kinds(rolled.guides).level, 2, 'upright and level each have a guide')

  local lying = alignment.snap(panel(0, -0.5, -1, 0, math.rad(88)), {}, NONE, support.FREE, support.TUNING)
  local fx, fy, fz = lying.pose:mul(0, 0, 1, 0)
  expect.near(fy, -1, 1e-6, 'a panel nearly flat lies flat')
  expect.near(vector.magnitude(vector.pack(fx, 0, fz)), 0, 1e-3, 'facing straight down')

  local tilted = alignment.snap(panel(0, 0, -2, 0, 0.2, 0.2), {}, NONE, support.FREE, support.TUNING)
  local _, tiltedPitch, tiltedRoll = support.angles(tilted.pose)
  expect.near(tiltedPitch, 0.2, 1e-5, 'a tilt beyond the reach of a turn stays')
  expect.near(tiltedRoll, 0.2, 1e-5, 'as does a roll')
  expect.equal(#tilted.guides, 0, 'and nothing holds to show')
end)

test('a panel turned slightly away from the head turns to face it', function()
  local facingYaw = math.atan2(-1, 2)
  local snapped = alignment.snap(panel(1, 0, -2, facingYaw + 0.02), {}, HEAD, support.FREE, support.TUNING)
  expect.near((support.angles(snapped.pose)), facingYaw, 1e-5, 'the panel faces the head')
  expect.truthy(kinds(snapped.guides).facing, 'facing has a guide')
  local unseen = alignment.snap(panel(1, 0, -2, facingYaw + 0.02), {}, NONE, support.FREE, support.TUNING)
  expect.near((support.angles(unseen.pose)), facingYaw + 0.02, 1e-5, 'without a tracked head nothing faces')
end)

test("a flat panel turns onto another flat panel's heading and tilt", function()
  local other = panel(0, 0, -2, 0.5, 0.3)
  local snapped = alignment.snap(panel(2, 1, -3, 0.52, 0.31), { other }, NONE, support.FREE, support.TUNING)
  local yaw, pitch = support.angles(snapped.pose)
  expect.near(yaw, 0.5, 1e-5, 'the heading matches')
  expect.near(pitch, 0.3, 1e-5, 'the tilt matches')
  expect.truthy(kinds(snapped.guides).plane, 'the shared heading has a guide')
end)

test("a curved panel turns its bend axis onto another's of the same radius", function()
  local other = support.curved(lovr.math.newMat4():rotate(0.4, 1, 0, 0):translate(0, 0, -2), 0.5)
  local near = support.curved(lovr.math.newMat4():rotate(0.42, 1, 0, 0):rotate(0.7, 0, 1, 0):translate(0, 0, -2), 0.5)
  local snapped = alignment.snap(near, { other }, NONE, support.FREE, support.TUNING)
  local function up(pose: Mat4): vector
    local x, y, z = pose:mul(0, 1, 0, 0)
    return vector.normalize(vector.pack(x, y, z))
  end
  local bend, wanted = up(snapped.pose), up(other.pose)
  expect.near(vector.dot(bend, wanted), 1, 1e-6, 'the bend axes are parallel')
end)

test('a turn happens only about the axis that the subspace leaves free', function()
  local facingYaw = math.atan2(-1, 2)
  local given = panel(1, 0, -2, facingYaw + 0.02, 0, 0.03)
  local aboutUp = { translation = support.FREE.translation, rotation = { support.Y } }
  local snapped = alignment.snap(given, {}, HEAD, aboutUp, support.TUNING)
  local yaw, _, roll = support.angles(snapped.pose)
  expect.near(yaw, facingYaw, 1e-5, 'the free turn about the up faces the head')
  expect.near(roll, 0.03, 1e-5, 'the roll cannot change')

  local fixed = { translation = support.FREE.translation, rotation = {} }
  local kept = alignment.snap(given, {}, HEAD, fixed, support.TUNING)
  local keptYaw, _, keptRoll = support.angles(kept.pose)
  expect.near(keptYaw, facingYaw + 0.02, 1e-5, 'a fixed orientation keeps its heading')
  expect.near(keptRoll, 0.03, 1e-5, 'and its roll')
end)

return test
