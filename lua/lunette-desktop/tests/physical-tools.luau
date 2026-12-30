-- One change by each precise tool of the shipped desktop, from the input that makes it to the panel or the client that takes
-- it. A case fails when its tool's entry leaves the desktop.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

local function drag(dx: number, dy: number): ()
  physical.button(f, 1, true)
  physical.step()
  physical.move(f, dx / 2, dy / 2)
  physical.move(f, dx / 2, dy / 2)
  physical.button(f, 1, false)
  physical.step()
end

test(
  'handles: a drag of the right edge of the frame resizes the window, and the client is asked for the size',
  function()
    physical.focus(f, 'window')
    physical.frameEdge(f)
    physical.settle(f)
    local width = f.panels.window.width
    drag(60, 0)
    local asked = f.window.requests[#f.window.requests]
    expect.truthy(asked and asked.width > 1010, 'a wider window')
    expect.equal(asked.height, 500, 'of the same height')
    f.window:answer(asked.width, asked.height)
    physical.step()
    expect.near(f.panels.window.width / width, asked.width / 1000, 1e-3, 'the panel grows with its content')
    expect.equal(physical.received(f), '', 'and the content receives no button')
    physical.chord(f, 'lgui', 'z')
    f.window:answer(1000, 500)
    physical.step()
  end
)

test(
  'handles: the scale handle of a mirror stays while the cursor goes to it, and a drag of it scales the mirror',
  function()
    local panel = f.panels.mirror
    physical.point(f, 'mirror')
    for _ = 1, 3 do
      physical.step()
    end
    physical.handle(f, 'mirror')
    local width = panel.width
    drag(60, 40)
    expect.truthy(panel.width > width * 1.02, 'a larger mirror')
    physical.chord(f, 'lgui', 'z')
    physical.away(f)
    physical.step()
    physical.step()
    local under = f.interaction:under 'mouse'
    expect.equal(under, nil, 'and away from the mirror nothing is left to press')
  end
)

test('handles: the grip scales a window, and the client keeps its size', function()
  local panel = f.panels.window
  physical.focus(f, 'window')
  physical.handle(f, 'window')
  local width, before = panel.width, #f.window.requests
  drag(60, 40)
  expect.equal(#f.window.requests, before, 'the client keeps its size')
  expect.truthy(panel.width > width * 1.02, 'and the panel is larger')
  physical.chord(f, 'lgui', 'z')
end)

test('handles: the grip with Shift fits more in a window of the same size, at the full speed of the cursor', function()
  local panel, source = f.panels.window, f.window
  physical.focus(f, 'window')
  physical.handle(f, 'window')
  local width, before, content = panel.width, #source.requests, source.width
  physical.press(f, 'lshift')
  physical.button(f, 1, true)
  physical.step()
  local cursor = assert(f.cursor)
  physical.move(f, 60, 0)
  local after = assert(f.cursor)
  local turned = math.atan2(after.x, -after.z) - math.atan2(cursor.x, -cursor.z)
  expect.near(turned, 60 * 0.002, 0.005, 'the Shift that chose the drag does not slow it')
  physical.button(f, 1, false)
  physical.step()
  physical.release(f, 'lshift')
  local asked = source.requests[#source.requests]
  expect.truthy(#source.requests > before and asked.width > content * 1.02, 'the client is asked for a larger size')
  expect.near(panel.width, width, 1e-9, 'the panel keeps its width meanwhile')
  source:answer(asked.width, asked.height)
  physical.step()
  physical.step()
  expect.near(panel.width, width, 1e-9, 'and once the client has the size')
  physical.chord(f, 'lgui', 'z')
  asked = source.requests[#source.requests]
  expect.equal(asked.width, content, 'undo asks for the size it had')
  source:answer(asked.width, asked.height)
  physical.step()
  expect.near(panel.width, width, 1e-9, 'at the same width')
end)

test("gizmo: a drag of an arrow moves the selected panel along that arrow's axis alone", function()
  physical.focus(f, 'window')
  physical.chord(f, 'lgui', 'a')
  physical.step()
  physical.settle(f)
  physical.gizmo(f, 'move', 1)
  local before = physical.position(f, 'window')
  drag(80, 60)
  local moved = physical.position(f, 'window') - before
  expect.truthy(moved.x > 0.02, 'to the right')
  expect.near(math.abs(moved.y) + math.abs(moved.z), 0, 1e-5, 'and in no other direction')
  expect.equal(physical.received(f), '', 'the content receives no button')
  physical.chord(f, 'lgui', 'a')
end)

test('inspector: a position typed into the Transform section moves the panel there', function()
  f.ui:click(f.controls, 'desktop/decorations/window/1', 'header/band/settings/gear')
  physical.step()
  local field = 'header/band/settings/popup/sections/'
    .. uiHost.keyOf 'desktop/inspector/section'
    .. '/transform/position/fields/y'
  f.ui:click(f.controls, 'desktop/decorations/window/1', field)
  physical.settle(f)
  physical.press(f, 'lctrl')
  physical.chord(f, 'a')
  physical.release(f, 'lctrl')
  physical.type(f, '1.7')
  physical.chord(f, 'return')
  expect.near(physical.position(f, 'window').y, 1.7, 1e-4, 'the panel is at the typed height')
  expect.equal(physical.received(f), '', 'and the keys reach no application')
  physical.close(f)
end)

return test
