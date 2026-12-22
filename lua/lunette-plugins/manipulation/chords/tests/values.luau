-- Covers typed values inside a keyboard manipulation: digits, a period, and a minus set a negative or decimal distance
-- along the constrained axis, an angle in degrees, or a scale factor; Backspace edits the value and, once it is empty,
-- returns the manipulation to the mouse; the text that a key types on the user's layout decides the character, a
-- comma types a decimal point, and a held minus switches the sign once; a typed value is an exact proposal, which
-- alignment snapping leaves alone, while the mouse's motion snaps, and the increment modifier rounds the mouse's
-- motion.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local near, position = fixture.near, fixture.position
local AHEAD = vector.pack(0, 0, -1)

test('typed digits, a period, and a minus set a negative or decimal value, which Backspace edits', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  local mouse = env:mouse()
  env:point(mouse, AHEAD)
  env:chord 'g'
  env:point(mouse, AHEAD)
  env:press { 'x' }
  env:type '-0.25'
  near(position(panel.pose), vector.pack(-0.25, 0, -1), 'a negative decimal moves the panel back along x')
  env:point(mouse, vector.pack(0.3, 0, -1))
  near(position(panel.pose), vector.pack(-0.25, 0, -1), 'and the mouse no longer moves it')
  env:type '5-'
  near(position(panel.pose), vector.pack(0.255, 0, -1), 'a later minus switches the sign')
  env:press { 'backspace' }
  near(position(panel.pose), vector.pack(0.25, 0, -1), 'Backspace erases the last digit')
  env:key('kp7', '7')
  near(position(panel.pose), vector.pack(0.257, 0, -1), 'a keypad digit types too')
  for _ = 1, 5 do
    env:press { 'backspace' }
  end
  near(position(panel.pose), vector.pack(0.3, 0, -1), 'with nothing typed the mouse drives the panel again')
  env:press { 'y' }
  env:type '1'
  near(position(panel.pose), vector.pack(0, 1, -1), 'a typed value follows a new axis')
  env:press { 'return' }
  near(position(panel.pose), vector.pack(0, 1, -1), 'Enter commits the typed value')
  env:close()
end)

test('the text a key types decides the character, a comma is a decimal point, and a held minus acts once', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  env:chord 'g'
  env:press { 'x' }
  -- On a layout whose digit row types symbols unless Shift is held.
  env:key('1', '&')
  near(position(panel.pose), vector.pack(0, 0, -1), 'a digit key that types a symbol types nothing')
  env:key('1', '1', { 'lshift' })
  env:key(',', ',')
  env:key('5', '5')
  near(position(panel.pose), vector.pack(1.5, 0, -1), 'Shift with it types its digit, and a comma a decimal point')
  env:key('-', '-')
  for _ = 1, 3 do
    env:key('-', '-', nil, true)
  end
  env.native.events.held['-'] = nil
  env.session:update(0.016)
  near(position(panel.pose), vector.pack(-1.5, 0, -1), 'a held minus switches the sign once, whatever its repeats')
  env:key('.', '.', nil, true)
  env:key('2', '2')
  near(position(panel.pose), vector.pack(-1.52, 0, -1), 'and a repeated period types nothing')
  env:press { 'escape' }
  env:close()
end)

test('a typed rotation is degrees about the constrained axis, and a typed scale is a factor', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  env:chord 'r'
  env:press { 'y' }
  env:type '90'
  local twist = facing.twist(lovr.math.newMat4(), panel.pose, vector.pack(0, 1, 0))
  expect.near(twist, math.pi / 2, 1e-4, 'R Y 90 turns the panel a quarter turn about its y axis')
  env:press { 'escape' }
  expect.near(facing.twist(lovr.math.newMat4(), panel.pose, vector.pack(0, 1, 0)), 0, 1e-4, 'Escape returns it')
  env:chord 'r'
  env:type '-45'
  twist = facing.twist(lovr.math.newMat4(), panel.pose, vector.pack(0, 0, 1))
  expect.near(twist, -math.pi / 4, 1e-4, 'without an axis a rotation turns about the view axis')
  env:press { 'escape' }
  env:chord 's'
  env:type '1.5'
  expect.near(panel.width, 1.2, 1e-4, 'S 1.5 scales the width by half again')
  env:type '-'
  expect.near(panel.width, 0.8, 1e-4, 'a factor that is not positive keeps the width')
  env:press { 'return' }
  expect.near(panel.width, 0.8, 1e-4)
  env:close()
end)

test('alignment snapping moves the mouse motion but leaves a typed value exactly as typed', function()
  local env = fixture.new { entries = { 'desktop/snapping' } }
  local panel = env:window(1)
  -- A neighbour whose left edge lies a centimetre right of the panel's right edge.
  env:window(2, lovr.math.newMat4():translate(0.81, 0, -1))
  env:select(panel)
  local mouse = env:mouse()
  env:point(mouse, AHEAD)
  env:chord 'g'
  env:point(mouse, AHEAD)
  env:press { 'x' }
  env:point(mouse, vector.pack(0.007, 0, -1))
  near(position(panel.pose), vector.pack(0.01, 0, -1), "the mouse's motion snaps the edges together")
  env:type '0.007'
  near(position(panel.pose), vector.pack(0.007, 0, -1), 'a typed value stays as typed')
  env:press { 'return' }
  near(position(panel.pose), vector.pack(0.007, 0, -1), 'and commits as typed')
  env:close()
end)

test("the increment modifier rounds the mouse's motion along the constrained axis", function()
  local env = fixture.new { entries = { 'desktop/snapping' } }
  local panel = env:window(1)
  env:select(panel)
  local mouse = env:mouse()
  env:point(mouse, AHEAD)
  env:chord 'g'
  env:point(mouse, AHEAD)
  env:press { 'x' }
  env.native.events.held.lctrl = true
  env:point(mouse, vector.pack(0.07, 0, -1))
  near(position(panel.pose), vector.pack(0.05, 0, -1), 'Ctrl rounds the travel to the increment')
  env.native.events.held.lctrl = nil
  env:point(mouse, vector.pack(0.07, 0, -1))
  near(position(panel.pose), vector.pack(0.07, 0, -1), 'and its release lets the travel through')
  env:press { 'escape' }
  env:close()
end)

return test
