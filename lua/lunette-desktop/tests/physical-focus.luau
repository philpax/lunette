-- Keyboard focus and held keys on the shipped desktop: focus that moves, a target that goes, capture that ends, and a
-- cursor that hides while the user types.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

test('a key held while focus moves is released where it was pressed, and pressed nowhere else', function()
  physical.focus(f, 'window')
  physical.point(f, 'mirror')
  physical.settle(f)
  physical.press(f, 'w')
  physical.click(f)
  f.native.captureKey('w', 'repeat')
  physical.release(f, 'w')
  expect.equal(
    physical.received(f),
    'window +w, window -w, mirror +left button, mirror -left button',
    'the window sees the release when it loses focus, and the mirror sees no part of the key'
  )
end)

test('typing past the idle timeout keeps focus, and the first click, wheel, and chord then act at once', function()
  physical.focus(f, 'window')
  local function idle(): ()
    for _ = 1, 8 do
      physical.chord(f, 'a')
      physical.step(0.5)
    end
    physical.settle(f)
  end
  idle()
  physical.chord(f, 'b')
  expect.equal(physical.received(f), 'window +b, window -b', 'keyboard focus stays')
  idle()
  physical.click(f)
  expect.equal(physical.received(f), 'window +left button, window -left button', 'the first click')
  idle()
  physical.wheel(f, 1)
  expect.equal(physical.received(f), 'window wheel', 'the first wheel step')
  idle()
  physical.chord(f, 'lgui', 'g')
  physical.type(f, '1')
  physical.chord(f, 'return')
  expect.near(physical.position(f, 'window').x, 1, 1e-3, 'Super+G moves the panel under the resting cursor')
  expect.equal(physical.received(f), '', 'and the window receives none of it')
  physical.chord(f, 'lgui', 'z')
end)

test('the end of capture releases what capture held, and forwards no withheld modifier', function()
  physical.focus(f, 'window')
  physical.press(f, 'w', 'lgui')
  f.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'request' }
  expect.equal(physical.received(f), 'window +w, window -w', 'the held key, and no Super tap')
  table.clear(f.held)
  f.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
end)

test('the capture chord sends a window nothing, and a mirror only its own keys, each let go once', function()
  for _, case in
    {
      { target = 'window', received = '' },
      { target = 'mirror', received = 'mirror +super, mirror +shift, mirror -shift, mirror -super' },
    } :: { { target: physical.Name, received: string } }
  do
    physical.focus(f, case.target)
    physical.settle(f)
    f.native.captureChord()
    physical.step()
    expect.equal(physical.received(f), case.received, case.target)
    f.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  end
end)

test('a window that closes with a key held releases it, and the next target takes keys', function()
  physical.focus(f, 'window')
  physical.press(f, 'lctrl', 'w')
  f.window.dead, f.window.sink.dead = true, true
  f.native.events.windows = { f.native.events.windows[2] }
  f.native.emit('onWindowClosed', { window = f.window })
  physical.step()
  expect.equal(physical.received(f), 'window +ctrl, window +w, window -w, window -ctrl', 'its seat keeps no key down')
  physical.release(f, 'w', 'lctrl')
  physical.focus(f, 'mirror')
  physical.type(f, 'q')
  expect.equal(physical.received(f), 'mirror +q, mirror -q', 'the mirror takes keys')
  physical.close(f)
end)

return test
