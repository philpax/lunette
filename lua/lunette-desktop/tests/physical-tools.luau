-- One change by each precise tool of the shipped desktop, from the input that makes it to the panel or the client that takes
-- it. A case fails when its tool's entry leaves the desktop.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local gizmo = require '@lunette-plugins/manipulation/gizmo-geometry'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

-- Moves the cursor to the right from the window's centre until it rests on something that `accepts`.
local function seek(what: string, accepts: (any, any) -> boolean): ()
  physical.point(f, 'window')
  local pointer: any = f.interaction:pointerOf 'mouse'
  physical.move(f, 500 - pointer.hitX, 250 - pointer.hitY)
  for _ = 1, 80 do
    physical.move(f, 8, 0)
    local hovered = f.interaction:hoveredBy 'mouse'
    if hovered and accepts(hovered, f.interaction:pointerOf 'mouse') then
      return
    end
  end
  error('the cursor never reached ' .. what, 2)
end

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
    seek('the right edge of the frame', function(surface: any): boolean
      return surface.grabTarget == nil and surface.grabbable == false and surface.triggerDrags ~= nil
    end)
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

test("gizmo: a drag of an arrow moves the selected panel along that arrow's axis alone", function()
  physical.focus(f, 'window')
  physical.chord(f, 'lgui', 'a')
  physical.step()
  physical.settle(f)
  seek('the arrow to the right', function(surface: any, pointer: any): boolean
    local handle = if surface.grabTarget then gizmo.HANDLES[pointer.hitX] else nil
    return handle ~= nil and handle.kind == 'move' and handle.axis == 1
  end)
  local before = physical.position(f, 'window')
  drag(80, 60)
  local moved = physical.position(f, 'window') - before
  expect.truthy(moved.x > 0.02, 'to the right')
  expect.near(math.abs(moved.y) + math.abs(moved.z), 0, 1e-5, 'and in no other direction')
  expect.equal(physical.received(f), '', 'the content receives no button')
  physical.chord(f, 'lgui', 'a')
end)

test('inspector: a position typed into the Transform section moves the panel there', function()
  physical.point(f, 'window')
  physical.chord(f, 'lgui', 'a')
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
