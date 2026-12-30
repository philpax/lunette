-- Covers the modifiers: increment snapping rounds movement, rotation, and scale from the start in place of alignment
-- while its modifier is held, within the session's subspace, the suspension modifier turns alignment off during a
-- mouse drag, and the precision modifier does so for the mouse and for controllers. Each input method reads only its
-- own modifiers.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local facing = require '@lunette-plugins/manipulation/facing'
local panelDesk = require '@testing/panel-desk'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local X, Y = vector.pack(1, 0, 0), vector.pack(0, 1, 0)

local function at(x: number, y: number, z: number, yaw: number?): Mat4
  return lovr.math.newMat4():translate(x, y, z):rotate(yaw or 0, 0, 1, 0)
end

local function position(panel: fixture.Panel): vector
  return facing.position(panel.pose)
end

local function yaw(panel: fixture.Panel): number
  return (facing.angles(facing.orientation(panel.pose)))
end

test('Ctrl during a mouse drag rounds from the start in place of alignment, and Alt suspends alignment', function()
  local f = fixture()
  f:panel('other', 0, 0, -2)
  local moved = f:panel('moved', 1.06, 0, -2)
  local control = f:begin(moved, f:pointer 'mouse')
  f:keys { 'lctrl' }
  control:propose { pose = at(1.1, 0.006, -2, 0.2), scale = 1.07 }
  local now = position(moved)
  expect.near(now.x, 1.11, 1e-5, 'the movement rounds to a step')
  expect.near(now.y, 0, 1e-5, 'along each free direction')
  expect.near(yaw(moved), math.rad(15), 1e-5, 'the turn rounds to a step')
  expect.near(moved.width, 1.05, 1e-5, 'the scale rounds to a step')
  expect.equal(#f:guides(), 0, 'rounding draws no alignment guide')

  f:keys {}
  control:propose { pose = at(1.1, 0.006, -2, 0.2), scale = 1 }
  expect.near(position(moved).y, 0, 1e-5, 'released, alignment snaps the height')
  expect.near(position(moved).x, 1.1, 1e-6, 'and leaves the movement unrounded')
  expect.truthy(#f:guides() > 0, 'with its guides')

  f:keys { 'ralt' }
  control:propose { pose = at(1.1, 0.006, -2, 0.2) }
  expect.near(position(moved).y, 0.006, 1e-6, 'Alt suspends alignment')
  expect.equal(#f:guides(), 0, 'and its guides')
  f:keys {}
  control:propose { pose = at(1.1, 0.006, -2, 0.2) }
  expect.near(position(moved).y, 0, 1e-5, 'until it is released')
  control:commit()
  f:close()
end)

test('group motion skips alignment but still rounds from the group start with the increment modifier', function()
  local f = fixture()
  f:panel('reference', 0, 0, -2)
  local left = f:panel('left', -1.1, 0.3, -2)
  local right = f:panel('right', 1.1, 0.3, -2)
  local group = assert(f.service:groupTarget {
    assert(f.service:targetFor(left :: any)),
    assert(f.service:targetFor(right :: any)),
  })
  local control = assert(f.service:begin(f.owner, { target = group, interactor = f:pointer 'mouse' }))
  control:propose { pose = at(0.04, 0.006, -2) }
  expect.near(position(left).x, -1.06, 1e-5, 'without the modifier travel is not rounded')
  expect.near(position(left).y, 0.006, 1e-6, 'the left member does not snap to the reference height')
  expect.near(position(right).y, 0.006, 1e-6, 'nor does the right member')
  expect.equal(#f:guides(), 0, 'there are no alignment guides')

  f:keys { 'lctrl' }
  control:propose { pose = at(0.04, 0.006, -2), scale = 1.07 }
  expect.near(position(left).x, 0.05 - 1.1 * 1.05, 1e-5, 'translation and scale round from the group start')
  expect.near(position(right).x, 0.05 + 1.1 * 1.05, 1e-5, 'both offsets scale about the rounded centre')
  expect.near(position(left).y, 0, 1e-5, 'the height rounds from the start too')
  expect.near(left.width, 1.05, 1e-5, 'the rounded scale applies to the left member')
  expect.near(right.width, 1.05, 1e-5, 'and the right member')
  expect.equal(#f:guides(), 0, 'rounding still draws no alignment guides')
  control:commit()
  f:close()
end)

test("increment snapping rounds only within the session's subspace", function()
  local f = fixture()
  local moved = f:panel('moved', 1.06, 0, -2)
  -- The constraint leaves every proposal as it is, so only its declaration limits the rounding.
  local declared: interaction.Constraint = {
    run = function(_session: interaction.Session, state: interaction.TargetState): interaction.TargetState
      return state
    end,
    free = { translation = { X }, rotation = { Y }, scale = false },
  }
  local control = f:begin(moved, f:pointer 'mouse', { declared })
  f:keys { 'rctrl' }
  control:propose { pose = at(1.13, 0.006, -2, 0.2), scale = 1.07 }
  local now = position(moved)
  expect.near(now.x, 1.11, 1e-5, 'the free axis rounds')
  expect.near(now.y, 0.006, 1e-6, 'the height off the axis stays')
  expect.near(yaw(moved), math.rad(15), 1e-5, 'the turn about the free axis rounds')
  expect.near(moved.width, 1.07, 1e-5, 'a fixed scale is not rounded')
  control:commit()
  f:close()
end)

test("a controller grab rounds while either upper face button is held, and ignores the mouse's modifiers", function()
  local f = fixture { entries = { 'laser' } }
  f:panel('other', 0, 0, -2)
  local moved = f:panel('moved', 1.06, 0, -2)
  local control = f:begin(moved, f:pointer 'controller')
  f:upper(true)
  control:propose { pose = at(1.1, 0.006, -2) }
  expect.near(position(moved).x, 1.11, 1e-5, 'the upper face button rounds')
  expect.near(position(moved).y, 0, 1e-5, 'from the start')
  f:upper(false)
  f:keys { 'lctrl', 'lalt' }
  control:propose { pose = at(1.1, 0.006, -2) }
  expect.near(position(moved).x, 1.1, 1e-6, 'Ctrl does not round a controller grab')
  expect.near(position(moved).y, 0, 1e-5, 'and Alt does not suspend its alignment')
  control:commit()

  local hand = f:begin(moved, f:pointer 'hand')
  f:upper(true)
  hand:propose { pose = at(1.1, 0.3, -2) }
  expect.near(position(moved).x, 1.1, 1e-6, 'a hand has no increment modifier')
  hand:commit()
  f:close()
end)

-- Grabs a panel through the headset beside another on an arc, whose height is two millimetres off, and answers how far the
-- panel's height is from the other's once the hand has held it still.
local function heightAfter(precise: boolean): number
  local desk = panelDesk.boot { 'desktop/snapping' }
  local other = desk:window(panelDesk.facing(vector.create(-0.628, 1.502, -1.485)))
  local held = desk:window(panelDesk.facing(vector.create(0.2, 1.5, -1.6)))
  desk:grab(held)
  desk.controls:button('left', 'x', precise)
  desk:pointAt(vector.create(0.3, 1.5, -1.6))
  desk:run(30)
  local height = position(held :: any).y - position(other :: any).y
  desk:close()
  return math.abs(height)
end

test('the precision modifier suspends alignment during a controller grab', function()
  expect.near(heightAfter(false), 0, 1e-5, "the panel takes the other's height")
  expect.truthy(heightAfter(true) > 1e-3, 'and with the modifier held it stays where the hand puts it')
end)

test('the precision modifier suspends alignment during a mouse drag', function()
  local f = fixture()
  f:panel('other', 0, 0, -2)
  local moved = f:panel('moved', 1.06, 0, -2)
  local control = f:begin(moved, f:pointer 'mouse')
  f:keys { 'lshift' }
  control:propose { pose = at(1.1, 0.006, -2) }
  expect.near(position(moved).y, 0.006, 1e-6, 'Shift suspends alignment as it slows the cursor')
  f:keys {}
  control:propose { pose = at(1.1, 0.006, -2) }
  expect.near(position(moved).y, 0, 1e-5, 'until it is released')
  control:commit()
  f:close()
end)

return test
