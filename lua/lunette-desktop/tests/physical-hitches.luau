-- Input that arrives within one long frame on the shipped desktop: each target receives it in the order that the user made
-- it, with the modifiers that were held then.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

local function wheel(): ()
  f.native.captureMouse { kind = 'wheel', dx = 0, dy = 1 }
end

local function click(): ()
  physical.button(f, 1, true)
  physical.button(f, 1, false)
end

local function finish(): string
  physical.step()
  physical.step()
  local received = physical.received(f)
  physical.settle(f)
  return received
end

test('a click and a wheel step reach the host inside the modifiers that they were made with', function()
  physical.focus(f, 'mirror')
  physical.press(f, 'lgui')
  click()
  physical.release(f, 'lgui')
  expect.equal(finish(), 'mirror +super, mirror +left button, mirror -left button, mirror -super', 'Super+click')
  physical.press(f, 'lctrl')
  wheel()
  physical.release(f, 'lctrl')
  expect.equal(finish(), 'mirror +ctrl, mirror wheel, mirror -ctrl', 'Ctrl+wheel')
  physical.press(f, 'lgui')
  physical.button(f, 1, true)
  physical.step()
  physical.button(f, 1, false)
  physical.release(f, 'lgui')
  expect.equal(finish(), 'mirror +super, mirror +left button, mirror -left button, mirror -super', 'the end of a drag')
end)

test('a key pressed after a click does not change the click, and goes where the click put the keyboard', function()
  physical.focus(f, 'window')
  physical.point(f, 'mirror')
  physical.settle(f)
  click()
  physical.press(f, 'lctrl', 'a')
  physical.release(f, 'a', 'lctrl')
  expect.equal(
    finish(),
    'mirror +left button, mirror -left button, mirror +ctrl, mirror +a, mirror -a, mirror -ctrl',
    'the click is plain, and the mirror takes the chord'
  )
end)

test('a gesture with Super acts on a window panel, and the window receives nothing', function()
  physical.focus(f, 'window')
  local before = physical.position(f, 'window')
  physical.press(f, 'lgui')
  wheel()
  physical.release(f, 'lgui')
  expect.equal(finish(), '', 'the wheel')
  expect.truthy(vector.magnitude(physical.position(f, 'window') - before) > 0.01, 'moves the panel in depth')
  physical.press(f, 'lgui')
  click()
  physical.release(f, 'lgui')
  expect.equal(finish(), '', 'the click')
  local target = assert(f.selection:forSurface(f.panels.window))
  expect.equal(
    f.selection:toolTarget(),
    target,
    'the click selects the window even when Super releases in the same frame'
  )
  expect.falsy(
    f.ui:node('desktop/decorations/window/1', 'header/band/settings/popup'),
    'selection does not open Settings'
  )
  physical.chord(f, 'lgui', 'lshift', 'a')
end)

test('additive clicks toggle members, Select all skips locked panels, and both clear gestures work', function()
  local window = assert(f.selection:forSurface(f.panels.window))
  local other = assert(f.selection:forSurface(f.panels.other))
  local mirror = assert(f.selection:forSurface(f.panels.mirror))
  local guide = assert(f.selection:forSurface(assert(f.ui:panel 'desktop/bindings'):surface() :: any))
  assert(f.panels.mirror:setTransformLocked(f.owner :: any, true))
  physical.focus(f, 'window')
  physical.modifiedClick(f)
  physical.point(f, 'other')
  physical.modifiedClick(f, true)
  expect.equal(#f.selection:targets(), 2, 'Shift adds a member')
  expect.truthy(f.selection:selected(window) and f.selection:selected(other), 'both windows are selected')
  physical.modifiedClick(f, true)
  expect.equal(f.selection:toolTarget(), window, 'Shift removes the same member')
  physical.chord(f, 'lgui', 'a')
  expect.equal(#f.selection:targets(), 3, 'Select all includes the two windows and a movable toolkit panel')
  expect.truthy(f.selection:selected(window) and f.selection:selected(other) and f.selection:selected(guide))
  expect.falsy(f.selection:selected(mirror), 'the locked mirror is not selected')
  physical.chord(f, 'lgui', 'lshift', 'a')
  expect.equal(#f.selection:targets(), 0, 'Super+Shift+A clears the selection')
  physical.chord(f, 'lgui', 'a')
  physical.away(f)
  physical.modifiedClick(f)
  expect.equal(#f.selection:targets(), 0, 'Super+click in empty space clears the selection')
  expect.equal(physical.received(f), '', 'no client receives selection input')
  f.panels.mirror:setTransformLocked(f.owner :: any, false)
end)

test('Escape cancels a leader drag across a long frame', function()
  physical.focus(f, 'mirror')
  local before = physical.position(f, 'mirror')
  physical.chord(f, 'lgui', 'space')
  physical.button(f, 1, true)
  physical.step()
  f.native.captureMouse { kind = 'move', x = 60, y = 0, dx = 60, dy = 0 }
  physical.chord(f, 'escape')
  physical.move(f, 60, 0)
  physical.button(f, 1, false)
  expect.equal(finish(), '', 'the host receives nothing')
  expect.near(vector.magnitude(physical.position(f, 'mirror') - before), 0, 1e-5, 'and the mirror stays')
  physical.close(f)
end)

return test
