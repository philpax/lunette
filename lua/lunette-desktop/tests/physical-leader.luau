-- The leader on the shipped desktop, over a mirror whose keys and gestures otherwise go to the host desktop whole.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

local function leader(): ()
  physical.chord(f, 'lgui', 'space')
end

test('the leader then R rotates the mirror, and the host receives nothing', function()
  physical.focus(f, 'mirror')
  leader()
  expect.truthy(physical.shows(f, 'Super+...'), 'the armed state shows')
  physical.chord(f, 'r')
  expect.falsy(physical.shows(f, 'Super+...'), 'and ends with the chord')
  physical.type(f, '30')
  physical.chord(f, 'return')
  -- The angle is about the line of sight, which meets this mirror at a slant.
  local turned = physical.turn(f, 'mirror')
  expect.truthy(turned > 15, 'the mirror turned')
  leader()
  physical.chord(f, 'lgui', 'z')
  expect.near(physical.turn(f, 'mirror'), 0, 0.1, 'the leader then Super+Z runs the same binding as the leader then Z')
  leader()
  physical.chord(f, 'lshift', 'z')
  expect.near(physical.turn(f, 'mirror'), turned, 0.1, 'and the leader then Shift+Z redoes')
  leader()
  physical.chord(f, 'z')
  expect.equal(physical.received(f), '', 'the host receives no part of them')
end)

test('the leader then a drag moves the mirror until the button is released', function()
  physical.focus(f, 'mirror')
  local before = physical.position(f, 'mirror')
  leader()
  physical.button(f, 1, true)
  physical.step()
  physical.move(f, 60, 0)
  physical.move(f, 60, 0)
  physical.button(f, 1, false)
  physical.step()
  expect.truthy(vector.magnitude(physical.position(f, 'mirror') - before) > 0.1, 'the mirror moved')
  expect.equal(physical.received(f), '', 'the host receives no part of the drag')
  physical.click(f)
  expect.equal(physical.received(f), 'mirror +left button, mirror -left button', 'the next click is the host again')
end)

test('the leader then the wheel changes the depth and stays armed for the notches that follow', function()
  physical.focus(f, 'mirror')
  local before = physical.position(f, 'mirror')
  leader()
  physical.wheel(f, 1)
  local once = physical.position(f, 'mirror')
  expect.truthy(vector.magnitude(once - before) > 0.01, 'the first notch')
  physical.step(0.1)
  physical.wheel(f, 1)
  expect.truthy(vector.magnitude(physical.position(f, 'mirror') - once) > 0.01, 'the second')
  expect.equal(physical.received(f), '', 'the host receives neither')
  for _ = 1, 8 do
    physical.step(0.1)
  end
  physical.wheel(f, 1)
  expect.equal(physical.received(f), 'mirror wheel', 'a notch after the interval is the host again')
end)

test('the leader pressed twice sends the leader chord itself', function()
  physical.focus(f, 'mirror')
  leader()
  expect.equal(physical.received(f), '', 'the first is lunette alone')
  leader()
  expect.equal(
    physical.received(f),
    'mirror +super, mirror +space, mirror -space, mirror -super',
    'the second reaches the host'
  )
  physical.settle(f)
  physical.press(f, 'lgui', 'space')
  physical.release(f, 'space')
  physical.press(f, 'space')
  physical.release(f, 'space', 'lgui')
  expect.equal(
    physical.received(f),
    'mirror +super, mirror +space, mirror -space, mirror -super',
    'also with Super held throughout'
  )
end)

test('Escape and an unbound key disarm, and a modifier alone does not', function()
  physical.focus(f, 'mirror')
  leader()
  physical.chord(f, 'lshift')
  expect.truthy(physical.shows(f, 'Super+...'), 'a modifier alone keeps the leader armed')
  physical.chord(f, 'escape')
  expect.falsy(physical.shows(f, 'Super+...'), 'Escape disarms')
  leader()
  physical.chord(f, 'q')
  expect.falsy(physical.shows(f, 'Super+...'), 'an unbound key disarms')
  expect.equal(physical.received(f), '', 'and all of them are swallowed')
  physical.chord(f, 'q')
  expect.equal(physical.received(f), 'mirror +q, mirror -q', 'the next key is the host again')
end)

test('a nudge keeps the leader armed for one second after each use', function()
  physical.point(f, 'mirror')
  leader()
  physical.chord(f, 'a')
  physical.settle(f)
  local before = physical.position(f, 'mirror')
  leader()
  for _ = 1, 3 do
    physical.chord(f, 'right')
    physical.step(0.3)
  end
  expect.near(vector.magnitude(physical.position(f, 'mirror') - before), 0.03, 1e-4, 'three nudges of a centimetre')
  physical.step(1.1)
  expect.falsy(physical.shows(f, 'Super+...'), 'a second without one disarms')
  physical.press(f, 'lgui', 'space')
  physical.chord(f, 'right')
  physical.step(2)
  physical.chord(f, 'right')
  physical.release(f, 'space', 'lgui')
  expect.near(vector.magnitude(physical.position(f, 'mirror') - before), 0.05, 1e-4, 'a held leader stays armed')
  expect.equal(physical.received(f), '', 'the host receives none of it')
  physical.close(f)
end)

return test
