-- Keyboard focus that follows the mouse on the shipped desktop: which of two windows, a mirror, and empty space receives
-- what the user types, and what does not move the focus.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

local function focusChanges(): string
  return table.concat(f.changes, ', ')
end

test('keys go to the panel that the mouse moves onto, without a click', function()
  physical.point(f, 'window')
  physical.settle(f)
  physical.type(f, 'a')
  physical.point(f, 'other')
  physical.type(f, 'b')
  physical.point(f, 'mirror')
  physical.type(f, 'c')
  expect.equal(
    physical.received(f),
    'window +a, window -a, other +b, other -b, mirror +c, mirror -c',
    'each panel receives what was typed over it'
  )
  physical.settle(f)
  physical.chord(f, 'lgui', 'r')
  expect.equal(
    physical.received(f),
    'mirror +super, mirror +r, mirror -r, mirror -super',
    'and over the mirror a chord is the host'
  )
  expect.near(physical.turn(f, 'mirror'), 0, 1e-6, 'so the mirror does not turn')
end)

test('the way out of a window through its frame into empty space loses no typing and no focus', function()
  physical.point(f, 'window')
  physical.settle(f)
  physical.edge(f, 'window')
  physical.away(f, 4)
  physical.type(f, 'a')
  expect.equal(physical.received(f), 'window +a, window -a', 'the last content receives it')
  expect.equal(focusChanges(), '', 'and the window sees no focus change')
  physical.point(f, 'window')
  physical.type(f, 'b')
  expect.equal(focusChanges(), '', 'nor on the way back')
end)

test('a panel that a controller carries under the still cursor takes no keys until the mouse moves on it', function()
  physical.point(f, 'window')
  physical.settle(f)
  local home = lovr.math.newMat4(f.panels.other.pose)
  f.panels.other:setPose(lovr.math.newMat4():translate(-0.7, 1.5, -0.8))
  local hand = vector.create(0.1, 1.2, -0.1)
  physical.aim(f, hand, physical.position(f, 'other'))
  physical.run(f, 10)
  f.controls:button('right', 'grip', true)
  physical.run(f, 2)
  for step = 1, 20 do
    physical.aim(f, hand, vector.create(-0.7 + 0.035 * step, 1.5, -0.8))
    physical.run(f, 2)
    if step % 5 == 0 then
      physical.type(f, 'a')
    end
  end
  f.controls:button('right', 'grip', false)
  physical.run(f, 2)
  f.controls:tracked('right', false)
  physical.run(f, 1)
  expect.equal(physical.hovered(f), f.panels.other, 'the panel is under the cursor now')
  physical.type(f, 'a')
  expect.equal(
    physical.received(f),
    'window +a, window -a' .. string.rep(', window +a, window -a', 4),
    'the window receives the keys all the while'
  )
  expect.equal(focusChanges(), '', 'without a focus change')
  physical.settle(f)
  physical.move(f, 1, 0)
  physical.type(f, 'b')
  expect.equal(physical.received(f), 'other +b, other -b', 'until the mouse moves on the panel')
  f.panels.other:setPose(home)
  physical.step()
end)

test('a notification under the cursor counts as empty space, also when the mouse moves on it', function()
  physical.point(f, 'window')
  physical.settle(f)
  local toast = f.notifications:notify(f.owner :: any, { title = 'Testing', body = 'A line', timeout = 1000 })
  for _ = 1, 30 do
    physical.step(0.05)
  end
  local over = false
  for _ = 1, 60 do
    physical.move(f, 0, 6)
    local hovered = physical.hovered(f)
    if hovered and hovered.kind == nil and hovered.followFocus and not hovered.grabTarget then
      over = true
      break
    end
  end
  expect.truthy(over, 'the mouse reaches the notification')
  physical.move(f, 1, 0)
  physical.type(f, 'a')
  expect.equal(physical.received(f), 'window +a, window -a', 'the window receives the keys')
  expect.equal(focusChanges(), '', 'without a focus change')
  toast:dismiss()
  physical.move(f, 0, -100)
end)

test('a controller takes the keys by a press and not by hovering, until the mouse moves onto another panel', function()
  physical.point(f, 'window')
  physical.settle(f)
  physical.aim(f, vector.create(-0.3, 1.2, -0.2), physical.position(f, 'other'))
  physical.run(f, 10)
  expect.truthy(f.interaction:hovered(f.panels.other :: any), 'the ray hovers the other window')
  physical.type(f, 'a')
  expect.equal(physical.received(f), 'window +a, window -a', 'and the first keeps the keys')
  physical.settle(f)
  f.controls:button('right', 'trigger', true)
  physical.run(f, 2)
  f.controls:button('right', 'trigger', false)
  physical.run(f, 2)
  physical.settle(f)
  physical.move(f, 2, 0)
  physical.type(f, 'b')
  expect.equal(
    physical.received(f),
    'other +b, other -b',
    'a press takes them, also while the mouse moves on the first'
  )
  f.controls:tracked('right', false)
  physical.run(f, 1)
  physical.point(f, 'mirror')
  physical.settle(f)
  physical.type(f, 'c')
  expect.equal(physical.received(f), 'mirror +c, mirror -c', 'the next panel takes them back')
end)

test('keys typed long after the cursor has hidden go where they went', function()
  physical.point(f, 'other')
  for _ = 1, 8 do
    physical.step(0.5)
  end
  physical.settle(f)
  physical.type(f, 'a')
  expect.equal(physical.received(f), 'other +a, other -a', 'the panel under the hidden cursor')
  physical.close(f)
end)

return test
