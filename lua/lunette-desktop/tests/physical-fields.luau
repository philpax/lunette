-- Text fields and the virtual keyboard on the shipped desktop, with the mouse, the physical keyboard, and a controller.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local TITLEBAR = 'desktop/decorations/window/1'
local KEYBOARD = 'desktop/keyboard'
local FIELDS = 'header/band/settings/popup/sections/'
  .. uiHost.keyOf 'desktop/inspector/section'
  .. '/transform/position/fields/'

local f = physical.boot()

-- Clicks a position field of the window's settings with the mouse.
local function click(name: 'x' | 'y'): ()
  physical.over(f, assert(f.ui:node(TITLEBAR, FIELDS .. name), 'the field is open'))
  physical.click(f)
end

test('a mouse click on a field takes the keys without the virtual keyboard', function()
  -- The notification that capture started ends, which would cover the popup.
  for _ = 1, 20 do
    physical.step(1)
  end
  physical.point(f, 'window')
  f.ui:click(f.controls, TITLEBAR, 'header/band/settings')
  f.controls:tracked('right', false)
  physical.settle(f)
  click 'y'
  expect.falsy(f.ui:pressable(KEYBOARD), 'the virtual keyboard stays away')
  physical.press(f, 'lctrl')
  physical.chord(f, 'a')
  physical.release(f, 'lctrl')
  physical.type(f, '1.7')
  physical.chord(f, 'return')
  expect.near(physical.position(f, 'window').y, 1.7, 1e-4, 'the physical keyboard types into the field')
  expect.equal(physical.received(f), '', 'and no window receives it')
end)

test('a controller brings the virtual keyboard to a field, and the mouse leaves it there until another', function()
  f.ui:click(f.controls, TITLEBAR, FIELDS .. 'y')
  f.controls:tracked('right', false)
  physical.step()
  expect.truthy(f.ui:pressable(KEYBOARD), 'the controller shows it')
  -- Out of the way of the popup.
  assert(f.ui:panel(KEYBOARD)):setPose(lovr.math.newMat4():translate(0, 0.4, -0.6))
  click 'y'
  expect.truthy(f.ui:pressable(KEYBOARD), 'a click in the same field keeps it')
  click 'x'
  expect.falsy(f.ui:pressable(KEYBOARD), 'and a click in another field puts it away')
  physical.close(f)
end)

return test
