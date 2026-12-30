-- Typing and chords on the shipped desktop, from captured key events to what windows and the host desktop receive.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

-- One desktop serves every case, because its start is most of a case's time.
local f = physical.boot()

local function on(name: physical.Name, line: string): string
  return (string.gsub(line, '[+-]%w+', name .. ' %0'))
end

test('typing presses and releases each key on the focused window or mirror, and sends no text', function()
  for _, name: physical.Name in { 'window', 'mirror' } :: { physical.Name } do
    physical.focus(f, name)
    physical.type(f, 'hello')
    expect.equal(
      physical.received(f),
      on(name, '+h, -h, +e, -e, +l, -l, +l, -l, +o, -o'),
      'the client composes the text itself on the ' .. name
    )
  end
end)

test('a key that LÖVR does not name goes wherever the keyboard is', function()
  for _, name: physical.Name in { 'window', 'mirror' } :: { physical.Name } do
    physical.focus(f, name)
    physical.press(f, 'evdev:99' :: any, 'evdev:119' :: any)
    physical.release(f, 'evdev:99' :: any, 'evdev:119' :: any)
    expect.equal(physical.received(f), on(name, '+99, +119, -99, -119'), 'two at once on the ' .. name)
  end
end)

test('a held key stays down until its release, whatever its repeats', function()
  physical.focus(f, 'window')
  physical.press(f, 'w')
  for _ = 1, 5 do
    physical.step(0.1)
    f.native.captureKey('w', 'repeat')
  end
  expect.equal(physical.received(f), 'window +w', 'the client repeats the key itself')
  physical.press(f, 'lshift')
  expect.equal(physical.received(f), 'window +w, window +shift', 'a Shift alone reaches the window at once')
  physical.release(f, 'w', 'lshift')
  expect.equal(physical.received(f), 'window +w, window +shift, window -w, window -shift', 'each release')
end)

test('an unbound Super chord reaches the target whole, and a Super tap reaches it as a tap', function()
  for _, name: physical.Name in { 'window', 'mirror' } :: { physical.Name } do
    physical.focus(f, name)
    physical.chord(f, 'lgui', 'return')
    expect.equal(
      physical.received(f),
      on(name, '+super, +return, -return, -super'),
      'no stray tap precedes the chord on the ' .. name
    )
    physical.settle(f)
    physical.press(f, 'lgui')
    physical.step()
    expect.equal(physical.received(f), '', 'the modifier waits for what follows it')
    physical.release(f, 'lgui')
    expect.equal(physical.received(f), on(name, '+super, -super'), 'a tap')
  end
end)

test('Super+R goes to the host from a focused mirror, and rotates the panel over a window', function()
  physical.focus(f, 'mirror')
  physical.chord(f, 'lgui', 'r')
  physical.type(f, 'x')
  expect.equal(
    physical.received(f),
    on('mirror', '+super, +r, -r, -super, +x, -x'),
    'the host binds Super+R, and no rotation takes the next key'
  )

  physical.focus(f, 'window')
  physical.chord(f, 'lgui', 'r')
  physical.type(f, '30')
  physical.chord(f, 'return')
  expect.near(physical.turn(f, 'window'), 30, 0.1, 'the typed angle')
  expect.equal(physical.received(f), '', 'the window receives no part of it')
  physical.chord(f, 'lgui', 'z')
  expect.near(physical.turn(f, 'window'), 0, 0.1, 'Super+Z undoes it')
end)

test('Super held through a lunette chord still reaches the window with the next unbound key', function()
  physical.focus(f, 'window')
  physical.press(f, 'lgui', 'z')
  physical.release(f, 'z')
  expect.equal(physical.received(f), '', 'the bound chord is lunette whole')
  physical.press(f, 'return')
  physical.release(f, 'return', 'lgui')
  expect.equal(physical.received(f), on('window', '+super, +return, -return, -super'), 'the unbound chord is whole')
  physical.close(f)
end)

return test
