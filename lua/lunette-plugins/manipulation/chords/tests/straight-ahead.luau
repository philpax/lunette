-- Covers keyboard manipulations with the mouse of a panel straight ahead, whose cursor's ray starts at the head on the
-- panel's normal and in its horizontal plane: an X, Y, or Z rotation follows the cursor's sweep about the panel's
-- centre, a Z move pushes the panel away by the cursor's upward travel, and Shift+Y moves it across by the cursor's
-- sideways travel and away by its upward travel.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local near, position = fixture.near, fixture.position

local UNITS: { vector } = { vector.pack(1, 0, 0), vector.pack(0, 1, 0), vector.pack(0, 0, 1) }

test("an X, Y, or Z rotation follows the cursor's sweep about the centre of a panel straight ahead", function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  local mouse = env:mouse()
  for index, key in { 'x', 'y', 'z' } :: { KeyCode } do
    local before = lovr.math.newMat4(panel.pose)
    env:point(mouse, vector.pack(0.1, 0, -1))
    env:chord 'r'
    env:press { key }
    env:point(mouse, vector.pack(0.1, 0, -1))
    env:point(mouse, vector.pack(0, 0.1, -1))
    local name = string.upper(key)
    expect.near(facing.twist(before, panel.pose, UNITS[index]), math.pi / 2, 1e-4, `{name} turns it a quarter turn`)
    near(position(panel.pose), vector.pack(0, 0, -1), 'about its centre')
    env:press { 'escape' }
    near(vector.pack(panel.pose:mul(1, 0, 0, 0)), vector.pack(1, 0, 0), 'and Escape returns it')
  end
  env:close()
end)

test('a Z move pushes a panel straight ahead away, and Shift+Y moves it within its level plane', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  local mouse = env:mouse()
  env:point(mouse, vector.pack(0, 0, -1))
  env:chord 'g'
  env:press { 'z' }
  env:point(mouse, vector.pack(0, 0, -1))
  env:point(mouse, vector.pack(0.02, 0.1, -1))
  near(position(panel.pose), vector.pack(0, 0, -1.2), 'Z pushes it away by twice the upward travel at its depth')
  env:press { 'return' }
  env:point(mouse, vector.pack(0, 0, -1.2))
  env:chord 'g'
  env:press { 'lshift', 'y' }
  env:point(mouse, vector.pack(0, 0, -1.2))
  env:point(mouse, vector.pack(0.12, 0.06, -1.2))
  near(position(panel.pose), vector.pack(0.12, 0, -1.32), 'Shift+Y moves it across and away, at its height')
  env:press { 'return' }
  expect.equal(#env.history:view().entries, 2, 'and each move enters the history')
  env:close()
end)

return test
