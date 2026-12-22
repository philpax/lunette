-- What holds keyboard focus while the mouse crosses to another panel of the shipped desktop: a held key, a held button,
-- and nothing else.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

test('a held key keeps the focus until its release, and a repeat follows no one', function()
  physical.point(f, 'window')
  physical.settle(f)
  physical.press(f, 'w')
  physical.point(f, 'other')
  f.native.captureKey('w', 'repeat')
  physical.press(f, 'e')
  physical.release(f, 'w')
  physical.step()
  physical.release(f, 'e')
  physical.type(f, 'a')
  expect.equal(
    physical.received(f),
    'window +w, window +e, window -w, window -e, other +a, other -a',
    'the window has every key pressed before the last release'
  )
end)

test('a held modifier follows the focus', function()
  physical.point(f, 'window')
  physical.settle(f)
  physical.press(f, 'lctrl')
  physical.chord(f, 'c')
  physical.point(f, 'other')
  physical.chord(f, 'v')
  physical.release(f, 'lctrl')
  expect.equal(
    physical.received(f),
    'window +ctrl, window +c, window -c, window -ctrl, other +ctrl, other +v, other -v, other -ctrl',
    'copy in one window and paste in the other'
  )
end)

test('a drag that leaves a window keeps the focus until the button is released', function()
  physical.point(f, 'window')
  physical.settle(f)
  physical.button(f, 1, true)
  physical.step()
  physical.point(f, 'other')
  physical.press(f, 'lctrl')
  physical.chord(f, 'c')
  physical.release(f, 'lctrl')
  expect.equal(
    physical.received(f),
    'window +left button, window +ctrl, window +c, window -c, window -ctrl',
    'the window with the selection receives the copy'
  )
  physical.settle(f)
  physical.button(f, 1, false)
  physical.step()
  physical.type(f, 'a')
  expect.equal(physical.received(f), 'window -left button, other +a, other -a', 'and then the panel under the cursor')
end)

test('motion ahead of a key in one frame goes first', function()
  physical.point(f, 'window')
  physical.settle(f)
  local from, to = f.panels.window, f.panels.other
  local steps = 0
  while physical.hovered(f) == from do
    f.native.captureMouse { kind = 'move', x = 0, y = 0, dx = -500, dy = 0 }
    physical.press(f, 'a')
    physical.release(f, 'a')
    steps += 1
    assert(steps < 10, 'the cursor never leaves the window')
  end
  expect.equal(physical.hovered(f), to, 'the cursor is on the other window')
  expect.equal(f.log[#f.log], 'other -a', 'and it has the key')
end)

test('a window under the input lock counts as empty space', function()
  physical.point(f, 'window')
  f.panels.other:setLocked(f.owner :: any, true)
  physical.point(f, 'other')
  physical.settle(f)
  physical.type(f, 'a')
  expect.equal(physical.received(f), 'window +a, window -a', 'the keys go where they went last')
  f.panels.other:setLocked(f.owner :: any, false)
  physical.move(f, 1, 0)
  physical.type(f, 'b')
  expect.equal(f.log[#f.log], 'other -b', 'and motion after the unlock takes them')
end)

test('a click on empty space ends the focus, and moving back onto the panel restores it', function()
  physical.point(f, 'window')
  physical.away(f)
  physical.click(f)
  physical.settle(f)
  physical.type(f, 'a')
  expect.equal(physical.received(f), '', 'nobody has the keys')
  physical.point(f, 'window')
  physical.type(f, 'b')
  expect.equal(physical.received(f), 'window +b, window -b', 'the panel has them again')
end)

test('a window that closes leaves the keys to nobody until the mouse moves', function()
  physical.point(f, 'other')
  physical.point(f, 'window')
  f.window.dead, f.window.sink.dead = true, true
  f.native.events.windows = { f.native.events.windows[2] }
  f.native.emit('onWindowClosed', { window = f.window })
  physical.step()
  physical.settle(f)
  physical.type(f, 'a')
  expect.equal(physical.received(f), '', 'the window before it receives nothing')
  physical.point(f, 'other')
  physical.move(f, 1, 0)
  physical.type(f, 'b')
  expect.equal(physical.received(f), 'other +b, other -b', 'until the mouse reaches it')
  physical.close(f)
end)

return test
