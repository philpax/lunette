-- Covers alignment snapping as an assist of every session: a proposal snaps to another panel and the snap draws a
-- guide while the session lasts, an exact proposal and a restore pass unchanged, a snap stays within the session's
-- subspace, and the setting turns alignment off.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local facing = require '@lunette-plugins/manipulation/facing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local X = vector.pack(1, 0, 0)

local function at(x: number, y: number, z: number): Mat4
  return lovr.math.newMat4():translate(x, y, z)
end

local function position(panel: fixture.Panel): vector
  return facing.position(panel.pose)
end

test('a proposal snaps to another panel, and a guide shows the snap while the session lasts', function()
  local f = fixture()
  f:panel('other', 0, 0, -2)
  local moved = f:panel('moved', 1.1, 0.3, -2)
  local control = f:begin(moved)
  control:propose { pose = at(1.1, 0.005, -2) }
  expect.near(position(moved).y, 0, 1e-5, "the panel takes the other's height")
  local guides = f:guides()
  expect.truthy(#guides > 0, 'the snap draws guides')
  local level = false
  for _, guide in guides do
    expect.truthy(guide.radius > 0, 'a guide has a thickness')
    if math.abs(guide.from.y) < 1e-5 and math.abs(guide.to.y) < 1e-5 and math.abs(guide.to.x) < 1e-5 then
      level = true
    end
  end
  expect.truthy(level, "a guide runs at the shared height to the other's centre")
  control:commit()
  expect.equal(#f:guides(), 0, 'the guides end with the session')
  f:close()
end)

test('an exact proposal and a restore pass unsnapped', function()
  local f = fixture()
  f:panel('other', 0, 0, -2)
  local moved = f:panel('moved', 1.1, 0.3, -2)
  local control = f:begin(moved)
  control:propose({ pose = at(1.1, 0.005, -2) }, 'exact')
  expect.near(position(moved).y, 0.005, 1e-6, 'a typed value stays')
  expect.equal(#f:guides(), 0, 'and draws no guide')
  control:propose({ pose = at(1.1, 0.006, -2) }, 'restore')
  expect.near(position(moved).y, 0.006, 1e-6, 'a restore stays')
  control:propose { pose = at(1.1, 0.006, -2) }
  expect.near(position(moved).y, 0, 1e-5, 'a motion proposal snaps')
  control:commit()
  f:close()
end)

test("a snap moves only within the subspace that the session's constraints leave free", function()
  local f = fixture()
  f:panel('other', 0, 0, -2)
  local moved = f:panel('moved', 1.1, 0.005, -2)
  -- The constraint leaves every proposal as it is, so only its declaration keeps the assist off the height and the
  -- roll.
  local declared: interaction.Constraint = {
    run = function(_session: interaction.Session, state: interaction.TargetState): interaction.TargetState
      return state
    end,
    free = { translation = { X }, rotation = {} },
  }
  local control = f:begin(moved, nil, { declared })
  control:propose { pose = at(1.005, 0.005, -2):rotate(0.005, 0, 0, 1) }
  local now = position(moved)
  -- The roll widens the panel along the axis, so its centre stops that much further from the other's edge.
  local reach = 0.5 * math.cos(0.005) + 0.25 * math.sin(0.005)
  expect.near(now.x, 0.5 + reach, 1e-5, "the edge snaps along the free axis to the other's edge")
  expect.near(now.y, 0.005, 1e-6, 'the height off the axis stays')
  local _, _, roll = facing.angles(facing.orientation(moved.pose))
  expect.near(roll, 0.005, 1e-4, 'the fixed orientation does not level')
  control:setConstraints {}
  control:propose { pose = at(1.005, 0.005, -2):rotate(0.005, 0, 0, 1) }
  expect.near(position(moved).y, 0, 1e-5, 'without the constraint the height snaps')
  expect.near(select(3, facing.angles(facing.orientation(moved.pose))), 0, 1e-5, 'and the roll levels')
  control:commit()
  f:close()
end)

test('the setting turns alignment snapping off', function()
  local f = fixture { config = { alignment = { enabled = false } } }
  f:panel('other', 0, 0, -2)
  local moved = f:panel('moved', 1.1, 0.3, -2)
  local control = f:begin(moved)
  control:propose { pose = at(1.1, 0.005, -2) }
  expect.near(position(moved).y, 0.005, 1e-6, 'the panel stays where it was proposed')
  expect.equal(#f:guides(), 0, 'and no guide is drawn')
  control:commit()
  f:close()
end)

test('an attached surface and a hidden panel are not references', function()
  local f = fixture()
  local hidden = f:panel('hidden', 0, 0, -2) :: any
  hidden.hidden = true
  local attached = f:panel('attached', 0, 0, -2.1) :: any
  attached.grabTarget = function(): unknown
    return hidden
  end
  local moved = f:panel('moved', 1.1, 0.3, -2.05)
  local control = f:begin(moved)
  control:propose { pose = at(1.1, 0.005, -2.05) }
  expect.near(position(moved).y, 0.005, 1e-6, 'nothing to align with')
  control:commit()
  f:close()
end)

return test
