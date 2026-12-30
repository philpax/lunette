-- Clicks, drags, and the wheel on the shipped desktop, with the modifiers that a client or the host receives with them.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

test('Ctrl+click reaches a window with Ctrl down, also when the click focuses it', function()
  physical.focus(f, 'other')
  physical.press(f, 'lctrl')
  physical.point(f, 'window')
  physical.click(f)
  physical.release(f, 'lctrl')
  expect.equal(
    physical.received(f),
    'other +ctrl, other -ctrl, window +ctrl, window +left button, window -left button, window -ctrl',
    'Ctrl moves with the focus before the button'
  )
  physical.settle(f)
  physical.press(f, 'lctrl')
  physical.click(f)
  physical.release(f, 'lctrl')
  expect.equal(
    physical.received(f),
    'window +ctrl, window +left button, window -left button, window -ctrl',
    'a focused window has it already'
  )
end)

test('the side buttons go back and forward in a window and on a mirror', function()
  for _, name in { 'window', 'mirror' } do
    physical.point(f, name :: any)
    physical.settle(f)
    physical.click(f, 4)
    physical.click(f, 5)
    expect.equal(
      physical.received(f),
      string.gsub('N +back button, N -back button, N +forward button, N -forward button', 'N', name)
    )
  end
end)

test('Super+drag over a mirror reaches the host with Super held, wherever keyboard focus is', function()
  physical.focus(f, 'window')
  physical.point(f, 'mirror')
  local before = physical.position(f, 'mirror')
  physical.settle(f)
  physical.press(f, 'lgui')
  physical.step()
  physical.button(f, 1, true)
  physical.step()
  physical.move(f, 30, 0)
  physical.button(f, 1, false)
  physical.step()
  physical.release(f, 'lgui')
  expect.equal(
    physical.received(f),
    'mirror +super, mirror +left button, mirror -left button, mirror -super',
    'the host moves its own window, and the focused window receives no stray Super'
  )
  expect.equal(physical.position(f, 'mirror'), before, 'the mirror stays')
end)

test('a wheel over a mirror carries the held modifiers to the host while a window has focus', function()
  physical.focus(f, 'window')
  physical.point(f, 'mirror')
  physical.settle(f)
  physical.press(f, 'lgui', 'lshift')
  physical.wheel(f, 1)
  physical.release(f, 'lshift', 'lgui')
  expect.equal(
    physical.received(f),
    'mirror +super, mirror +shift, mirror wheel, mirror -shift, mirror -super',
    'the window that has focus receives nothing'
  )
end)

test('Super+drag over a window moves the panel, and the window receives nothing', function()
  physical.focus(f, 'window')
  local before = physical.position(f, 'window')
  physical.press(f, 'lgui')
  physical.button(f, 1, true)
  physical.step()
  physical.move(f, 40, 0)
  physical.button(f, 1, false)
  physical.step()
  physical.release(f, 'lgui')
  expect.truthy(vector.magnitude(physical.position(f, 'window') - before) > 0.02, 'the panel moved')
  expect.equal(physical.received(f), '', 'no part of the gesture')
end)

test('Escape during a titlebar drag returns the panel, and the window receives nothing', function()
  for _, name: physical.Name in { 'window', 'mirror' } :: { physical.Name } do
    physical.focus(f, name)
    physical.titlebar(f, name)
    local before = physical.position(f, name)
    physical.settle(f)
    physical.button(f, 1, true)
    physical.step()
    physical.move(f, 40, 0)
    physical.move(f, 40, 0)
    expect.truthy(vector.magnitude(physical.position(f, name) - before) > 0.05, 'the drag moves the ' .. name)
    physical.chord(f, 'escape')
    expect.near(vector.magnitude(physical.position(f, name) - before), 0, 1e-5, 'Escape puts it back')
    physical.move(f, 40, 0)
    physical.button(f, 1, false)
    physical.step()
    expect.near(vector.magnitude(physical.position(f, name) - before), 0, 1e-5, 'and the held button moves it no more')
    expect.equal(physical.received(f), '', 'the content receives no key or button')
    physical.move(f, -120, -160)
  end
  physical.close(f)
end)

return test
