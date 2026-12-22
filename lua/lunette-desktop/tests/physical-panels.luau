-- Keyboard focus between windows and toolkit panels on the shipped desktop: the menu that opens with focus, and a field that
-- the mouse leaves half typed.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local wristMenu = require '@testing/wrist-menu'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local TITLEBAR = 'desktop/decorations/window/1'
local FIELD = 'header/band/settings/popup/sections/'
  .. uiHost.keyOf 'desktop/inspector/section'
  .. '/transform/position/fields/y'

local f = physical.boot()

local ran: { string } = {}
f.menu:register(f.owner :: any, {
  id = 'testing/first',
  label = 'First',
  group = 'A test',
  run = function(): ()
    table.insert(ran, 'first')
  end,
})

test('the menu keeps the focus it opens with, and returns the keys to the window when it closes', function()
  for _, place in { 'content', 'titlebar' } do
    table.clear(ran)
    physical.point(f, 'window')
    if place == 'titlebar' then
      physical.titlebar(f, 'window')
    end
    physical.settle(f)
    physical.chord(f, 'lgui', 'm')
    physical.move(f, 1, 0)
    physical.chord(f, 'down')
    physical.chord(f, 'up')
    physical.chord(f, 'return')
    expect.equal(table.concat(ran, ' '), 'first', 'the arrows and Return use the menu, opened over the ' .. place)
    expect.equal(physical.received(f), '', 'and the window receives none of it')
    f.ui:click(f.controls, wristMenu.LIST, 'header/band/close')
    f.controls:tracked('right', false)
    physical.run(f, 20)
    if place == 'content' then
      physical.type(f, 'a')
      expect.equal(physical.received(f), 'window +a, window -a', 'the user types on in the window')
    end
  end
end)

test('a half-typed field waits while the mouse is on a window, and takes up where it was', function()
  -- The notification that capture started ends, which would cover the popup.
  for _ = 1, 20 do
    physical.step(1)
  end
  physical.point(f, 'window')
  f.ui:click(f.controls, TITLEBAR, 'header/band/settings')
  f.ui:click(f.controls, TITLEBAR, FIELD)
  physical.press(f, 'lctrl')
  physical.chord(f, 'a')
  physical.release(f, 'lctrl')
  physical.type(f, '1.')
  expect.truthy(f.ui:pressable 'desktop/keyboard', 'the virtual keyboard shows for the field')
  -- Out of the way of the popup.
  assert(f.ui:panel 'desktop/keyboard'):setPose(lovr.math.newMat4():translate(0, 0.4, -0.6))
  local before = physical.position(f, 'window').y
  physical.point(f, 'other')
  physical.settle(f)
  physical.type(f, 'x')
  expect.equal(physical.received(f), 'other +x, other -x', 'the window that the mouse reached has the keys')
  expect.truthy(f.ui:pressable 'desktop/keyboard', 'the virtual keyboard stays')
  expect.near(physical.position(f, 'window').y, before, 1e-6, 'and the half-typed value moves nothing')
  physical.over(f, assert(f.ui:node(TITLEBAR, FIELD), 'the field is open'))
  physical.settle(f)
  physical.type(f, '7')
  physical.chord(f, 'return')
  expect.near(physical.position(f, 'window').y, 1.7, 1e-4, 'the rest of the value completes the first part')
  expect.equal(physical.received(f), '', 'and no window receives it')
  physical.close(f)
end)

return test
