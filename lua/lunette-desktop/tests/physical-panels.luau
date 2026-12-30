-- Keyboard focus between windows and toolkit panels on the shipped desktop: the menu that opens with focus, and a field that
-- the mouse leaves half typed.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local MENU = 'desktop/menu/list'
local HIDE = 'desktop/panels/hide'
local TITLEBAR = 'desktop/decorations/window/1'
local FIELD = 'header/band/settings/popup/sections/'
  .. uiHost.keyOf 'desktop/inspector/section'
  .. '/transform/position/fields/y'

local f = physical.boot()

local ran: { string } = {}
f.menu:register(f.owner :: any, {
  id = 'testing/first',
  label = 'First',
  group = 'Main',
  -- Before the shipped actions.
  order = 0,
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
    physical.run(f, 6)
    physical.move(f, 1, 0)
    physical.chord(f, 'down')
    physical.chord(f, 'up')
    physical.chord(f, 'return')
    expect.equal(table.concat(ran, ' '), 'first', 'the arrows and Return use the menu, opened over the ' .. place)
    expect.equal(physical.received(f), '', 'and the window receives none of it')
    f.ui:click(f.controls, MENU, 'header/band/close')
    f.controls:tracked('right', false)
    physical.run(f, 20)
    if place == 'content' then
      physical.type(f, 'a')
      expect.equal(physical.received(f), 'window +a, window -a', 'the user types on in the window')
    end
  end
end)

test('the menu hides the other panels and brings them back by mouse, and leaves the keys alone', function()
  physical.focus(f, 'window')
  physical.away(f)
  physical.click(f, 2)
  physical.run(f, 6)
  physical.settle(f)
  local function hide(): uiHost.Node
    return assert(f.ui:node(MENU, 'actions/' .. uiHost.keyOf(HIDE)), 'the menu has the action')
  end
  -- The wheel scrolls the action into the list's space, as the user would.
  physical.over(f, assert(f.ui:node(MENU, 'actions/' .. uiHost.keyOf 'testing/first')))
  local band = assert(f.ui:node(MENU, 'header')):panelBounds()
  for _ = 1, 60 do
    local row = hide():panelBounds()
    if row.y + row.height <= band.y then
      break
    end
    physical.wheel(f, -1)
  end
  physical.over(f, hide())
  physical.type(f, 'a')
  expect.equal(physical.received(f), 'window +a, window -a', 'the window still has the keys')
  physical.click(f)
  physical.run(f, 20)
  expect.falsy(f.ui:pressable 'desktop/bindings', 'the other panels are hidden')
  expect.truthy(f.ui:pressable(MENU), 'and the menu stays')
  physical.over(f, hide())
  physical.click(f)
  physical.run(f, 20)
  expect.truthy(f.ui:pressable 'desktop/bindings', 'the mouse brings them back')
  f.ui:click(f.controls, MENU, 'header/band/close')
  f.controls:tracked('right', false)
  physical.run(f, 2)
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
