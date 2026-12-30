-- Gestures and chords that lunette takes and cannot carry out: whatever refuses them, the content receives no part of them,
-- and the user reads why.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

local LOCKED = 'The transform lock is on.'
local BUSY = 'Another manipulation holds the panel.'
local MISSING = 'No panel is selected or under the cursor.'

local function leader(): ()
  physical.chord(f, 'lgui', 'space')
end

-- Past the time in which a further refusal shows no notification.
local function later(): ()
  for _ = 1, 5 do
    physical.step(1)
  end
  physical.notices(f)
  physical.settle(f)
end

local function lock(name: physical.Name, locked: boolean): ()
  f.panels[name]:setTransformLocked(f.owner :: any, locked)
end

test('the leader over a locked mirror gives the host no click, drag, or wheel, and one notification', function()
  physical.focus(f, 'mirror')
  lock('mirror', true)
  later()
  local before = physical.position(f, 'mirror')
  leader()
  physical.button(f, 1, true)
  physical.step()
  -- Everything during the hold is still the gesture's.
  physical.move(f, 30, 0)
  physical.wheel(f, 1)
  physical.click(f, 3)
  physical.button(f, 1, false)
  physical.step()
  leader()
  physical.click(f, 2)
  leader()
  physical.wheel(f, 1)
  expect.equal(physical.received(f), '', 'the host receives nothing')
  expect.equal(physical.position(f, 'mirror'), before, 'the lock holds')
  expect.equal(physical.notices(f), LOCKED, 'one notification for the three')
  later()
  physical.click(f)
  expect.equal(physical.received(f), 'mirror +left button, mirror -left button', 'the next click is the host again')
  lock('mirror', false)
end)

test('Super gestures on a locked window reach no client', function()
  physical.focus(f, 'window')
  lock('window', true)
  later()
  physical.press(f, 'lgui')
  physical.click(f)
  physical.click(f, 2)
  physical.wheel(f, 1)
  f.native.captureMouse { kind = 'wheel', dx = 1, dy = 0 }
  physical.step()
  physical.press(f, 'lshift')
  physical.wheel(f, 1)
  physical.release(f, 'lshift', 'lgui')
  expect.equal(physical.received(f), '', 'no button, wheel, or modifier')
  expect.equal(physical.notices(f), LOCKED, 'and the reason shows')
  lock('window', false)
end)

test('a gesture on a panel that another manipulation holds reaches no client', function()
  physical.focus(f, 'window')
  later()
  local target = assert(f.interaction:targetFor(f.panels.window :: any))
  local holder = assert(f.interaction:begin(f.owner :: any, { target = target }))
  physical.press(f, 'lgui')
  physical.click(f)
  physical.wheel(f, 1)
  physical.release(f, 'lgui')
  expect.equal(physical.received(f), '', 'no part of it')
  expect.equal(physical.notices(f), BUSY, 'and the reason shows')
  holder:cancel 'user'
end)

test('the keys and the click that follow a refused keyboard manipulation reach nothing', function()
  physical.focus(f, 'mirror')
  lock('mirror', true)
  for _, mode: KeyCode in { 'g', 'r', 's' } :: { KeyCode } do
    later()
    leader()
    physical.chord(f, mode)
    physical.type(f, 'x1')
    physical.chord(f, 'return')
    expect.equal(physical.received(f), '', mode .. ' leaves the host alone')
    expect.equal(physical.notices(f), LOCKED, mode .. ' says why')
  end
  leader()
  physical.chord(f, 'g')
  physical.click(f)
  expect.equal(physical.received(f), '', 'the click that would commit')
  leader()
  physical.chord(f, 'g')
  physical.type(f, 'q1')
  expect.equal(
    physical.received(f),
    'mirror +q, mirror -q, mirror +1, mirror -1',
    'a key that no manipulation takes ends the wait'
  )
  physical.settle(f)
  leader()
  physical.chord(f, 'g')
  physical.step(1.1)
  physical.type(f, '1')
  expect.equal(physical.received(f), 'mirror +1, mirror -1', 'and so does a second without a key')
  lock('mirror', false)
end)

test('a nudge of a locked panel says why', function()
  physical.focus(f, 'window')
  physical.chord(f, 'lgui', 'a')
  lock('window', true)
  later()
  physical.chord(f, 'lgui', 'right')
  expect.equal(physical.received(f), '', 'the window receives nothing')
  expect.equal(physical.notices(f), LOCKED, 'and the reason shows')
  lock('window', false)
  physical.chord(f, 'lgui', 'a')
end)

test('over empty space a gesture and a chord say that there is no panel, and keep keyboard focus', function()
  physical.focus(f, 'mirror')
  physical.away(f)
  local gestures: { () -> () } = {
    function(): ()
      physical.click(f)
    end,
    function(): ()
      physical.chord(f, 'g')
      physical.type(f, '1')
      physical.chord(f, 'return')
    end,
    function(): ()
      physical.chord(f, 'a')
    end,
  }
  for index, run in gestures do
    later()
    leader()
    run()
    expect.equal(physical.received(f), '', `gesture {index} reaches nothing`)
    expect.equal(physical.notices(f), MISSING, `gesture {index} says why`)
  end
  physical.type(f, 'q')
  expect.equal(physical.received(f), 'mirror +q, mirror -q', 'the mirror still has the keyboard')
end)

test('trying again for the same reason shows no further notification, and another reason shows', function()
  physical.focus(f, 'mirror')
  physical.away(f)
  later()
  for attempt = 1, 4 do
    leader()
    physical.click(f)
    expect.equal(physical.notices(f), if attempt == 1 then MISSING else '', `attempt {attempt}`)
    -- Longer in all than the time in which a refusal shows none, and shorter each.
    physical.step(1)
    physical.step(1)
  end
  physical.focus(f, 'mirror')
  lock('mirror', true)
  leader()
  physical.click(f)
  expect.equal(physical.notices(f), LOCKED, 'the lock is news')
  lock('mirror', false)
  physical.close(f)
end)

return test
