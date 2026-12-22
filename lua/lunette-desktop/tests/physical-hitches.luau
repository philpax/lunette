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
end)

test('Escape right after a press cancels the drag that the leader made of it', function()
  physical.focus(f, 'mirror')
  local before = physical.position(f, 'mirror')
  physical.chord(f, 'lgui', 'space')
  physical.button(f, 1, true)
  physical.chord(f, 'escape')
  physical.move(f, 60, 0)
  physical.button(f, 1, false)
  expect.equal(finish(), '', 'the host receives nothing')
  expect.near(vector.magnitude(physical.position(f, 'mirror') - before), 0, 1e-5, 'and the mirror stays')
  physical.close(f)
end)

return test
