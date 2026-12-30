-- Covers the scene that alignment snapping keeps for a session: the session's later proposals reuse the panels that its
-- first proposal read, a proposal of another session reads them again for its own scene, and a new session sees a
-- panel that moved since the last one.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local function at(x: number, y: number, z: number): Mat4
  return lovr.math.newMat4():translate(x, y, z)
end

local function position(panel: fixture.Panel): vector
  return facing.position(panel.pose)
end

test("a session's later proposals reuse the panels that its first proposal read", function()
  local f = fixture()
  local other = f:panel('other', 0, 0, -2)
  local moved = f:panel('moved', 1.1, 0.3, -2)
  local control = f:begin(moved)
  local listed = f.listed
  control:propose { pose = at(1.1, 0.005, -2) }
  expect.equal(f.listed, listed + 1, 'the first proposal reads the panels')
  expect.near(position(moved).y, 0, 1e-5, "the panel takes the other's height")
  local guides = #f:guides()
  expect.truthy(guides > 0, 'the snap draws guides')

  listed = f.listed
  control:propose { pose = at(1.1, 0.005, -2) }
  expect.equal(f.listed, listed, 'a later proposal does not read them again')
  expect.near(position(moved).y, 0, 1e-5, 'and snaps the same')
  expect.equal(#f:guides(), guides, 'with the same guides')

  other.pose:set(at(0, 0.03, -2))
  control:propose { pose = at(1.1, 0.005, -2) }
  expect.near(position(moved).y, 0, 1e-5, 'a panel that moves during the session keeps its place in the scene')
  control:commit()
  f:close()
end)

test('a new session sees a panel that moved since the last one', function()
  local f = fixture()
  local other = f:panel('other', 0, 0, -2)
  local moved = f:panel('moved', 1.1, 0.3, -2)
  local first = f:begin(moved)
  first:propose { pose = at(1.1, 0.005, -2) }
  expect.near(position(moved).y, 0, 1e-5, "the first session takes the other's height")
  first:commit()

  other:setPose(at(0, 0.1, -2))
  local second = f:begin(moved)
  second:propose { pose = at(1.1, 0.095, -2) }
  expect.near(position(moved).y, 0.1, 1e-5, "the next session takes the other's new height")
  second:commit()
  f:close()
end)

test("a proposal of another session reads the panels for that session's own scene", function()
  local f = fixture()
  local other = f:panel('other', 0, 0, -2)
  local one = f:panel('one', 1.1, 0.3, -2)
  local two = f:panel('two', -2, 1.5, -3)
  local first = f:begin(one)
  local second = f:begin(two)
  first:propose { pose = at(1.1, 0.005, -2) }
  expect.near(position(one).y, 0, 1e-5, "the first session takes the other's height")

  local listed = f.listed
  second:propose { pose = at(-2, 1.5, -3) }
  expect.equal(f.listed, listed + 1, 'the second session reads the panels')
  other:setPose(at(0, 0.01, -2))
  first:propose { pose = at(1.1, 0.005, -2) }
  expect.equal(f.listed, listed + 2, 'and the first session reads them again')
  expect.near(position(one).y, 0.01, 1e-5, "and takes the other's new height")
  first:commit()
  second:commit()
  f:close()
end)

return test
