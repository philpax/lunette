-- Super+Q on the shipped desktop: which panel it closes, for each kind of panel.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

test('over a toolkit panel it does what the close button does, and the window with the keys stays', function()
  physical.focus(f, 'window')
  physical.away(f)
  physical.click(f, 2)
  physical.run(f, 6)
  local menu = assert(f.ui:panel 'desktop/menu/list')
  local row = assert(f.ui:node('desktop/menu/list', 'header/band'), 'the menu shows')
  physical.over(f, row)
  physical.chord(f, 'lgui', 'q')
  physical.run(f, 3)
  expect.truthy(menu:surface().hidden, 'the menu closes')
  expect.equal(f.native.events.closed, 0, 'and no window is asked to')
end)

test('over a monitor mirror the host has it, and with the leader or on its titlebar the mirror closes', function()
  physical.point(f, 'mirror')
  physical.settle(f)
  physical.click(f)
  physical.received(f)
  physical.chord(f, 'lgui', 'q')
  expect.truthy(string.find(physical.received(f), 'mirror +q', 1, true), 'the host desktop has the chord')
  expect.falsy(f.panels.mirror.dead, 'and the mirror stays')
  physical.titlebar(f, 'mirror')
  physical.chord(f, 'lgui', 'q')
  physical.run(f, 3)
  expect.truthy(f.panels.mirror.dead, 'its titlebar is lunette')
end)

test('a window that ignores the request is named once, whether Super+Q or its close button asked', function()
  local asked = 0
  local close = f.window.close
  f.window.close = function(): boolean
    asked += 1
    return true
  end
  local function wait(): ()
    for _ = 1, 40 do
      physical.step(0.1)
    end
  end
  physical.notices(f)
  physical.point(f, 'window')
  physical.chord(f, 'lgui', 'q')
  physical.step(1)
  expect.equal(physical.notices(f), '', 'the application has some time')
  wait()
  local BODY = 'It was asked to close. It may be waiting for an answer, or not responding.'
  expect.equal(physical.notices(f), BODY, 'then the user hears that it stays')
  local button =
    assert(f.ui:node('desktop/decorations/window/1', 'header/band/close'), 'the titlebar has a close button')
  physical.over(f, button)
  physical.click(f)
  expect.equal(asked, 2, 'the button asks too')
  wait()
  expect.equal(physical.notices(f), BODY, 'and is watched as well')
  f.window.close = close
end)

test('over a window it asks the client to close it, and in empty space the window that has the keys', function()
  physical.focus(f, 'other')
  physical.focus(f, 'window')
  physical.away(f)
  physical.settle(f)
  physical.chord(f, 'lgui', 'q')
  physical.run(f, 3)
  expect.equal(f.native.events.closed, 1, 'one window is asked')
  expect.truthy(f.window.dead, 'the one with the keys')
  physical.point(f, 'other')
  physical.settle(f)
  physical.chord(f, 'lgui', 'q')
  physical.run(f, 3)
  expect.equal(f.native.events.closed, 2, 'and then the one under the cursor')
  physical.away(f)
  physical.chord(f, 'lgui', 'q')
  physical.run(f, 3)
  expect.equal(f.native.events.closed, 2, 'with neither, nothing closes')
end)

return test
