-- Gestures and chords that lunette takes and cannot carry out: whatever refuses them, the content receives no part of them,
-- and the user reads why.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()
local NAMES: { physical.Name } = { 'window', 'other', 'mirror' }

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
  physical.chord(f, 'lgui', 'lshift', 'a')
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
  physical.chord(f, 'lgui', 'lshift', 'a')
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
  physical.modifiedClick(f)
  lock('window', true)
  later()
  physical.chord(f, 'lgui', 'right')
  expect.equal(physical.received(f), '', 'the window receives nothing')
  expect.equal(physical.notices(f), LOCKED, 'and the reason shows')
  lock('window', false)
  physical.chord(f, 'lgui', 'lshift', 'a')
end)

test('an empty-space click needs no target, and empty-space drags and chords need eligible panels', function()
  physical.focus(f, 'window')
  local bindingsPanel = assert(f.ui:panel 'desktop/bindings')
  bindingsPanel:setTransformLocked(true)
  for _, name in NAMES do
    lock(name, true)
  end
  expect.equal(#f.selection:allTargets(), 0, 'there is no eligible target')
  physical.away(f)
  later()
  physical.modifiedClick(f)
  expect.equal(physical.notices(f), '', 'clearing an empty selection does not refuse')
  physical.chord(f, 'lgui', 'a')
  expect.equal(physical.notices(f), '', 'selecting all with no eligible target does not refuse')
  physical.press(f, 'lgui')
  physical.button(f, 1, true)
  physical.step()
  expect.equal(physical.notices(f), '', 'the press waits for the drag dead zone')
  physical.move(f, 30, 0)
  physical.button(f, 1, false)
  physical.release(f, 'lgui')
  physical.step()
  expect.equal(physical.notices(f), MISSING, 'the drag has no eligible panels')
  later()
  physical.chord(f, 'lgui', 'g')
  physical.type(f, '1')
  physical.chord(f, 'return')
  expect.equal(physical.notices(f), MISSING, 'the chord has no eligible panels either')
  expect.equal(physical.received(f), '', 'the gesture and chord reach no client')
  physical.type(f, 'q')
  expect.equal(physical.received(f), 'window +q, window -q', 'the window still has the keyboard')
  for _, name in NAMES do
    lock(name, false)
  end
  bindingsPanel:setTransformLocked(false)
end)

test('trying again for the same reason shows no further notification, and another reason shows', function()
  physical.focus(f, 'mirror')
  lock('mirror', true)
  later()
  for attempt = 1, 4 do
    leader()
    physical.click(f, 2)
    expect.equal(physical.notices(f), if attempt == 1 then LOCKED else '', `attempt {attempt}`)
    -- Each attempt refreshes the quiet period, and the total time exceeds it.
    physical.step(1)
    physical.step(1)
  end
  physical.focus(f, 'window')
  local holder =
    assert(f.interaction:begin(f.owner :: any, { target = assert(f.selection:forSurface(f.panels.window)) }))
  physical.press(f, 'lgui')
  physical.wheel(f, 1)
  physical.release(f, 'lgui')
  expect.equal(physical.notices(f), BUSY, 'a different reason is not suppressed')
  holder:cancel 'user'
  lock('mirror', false)
  physical.close(f)
end)

return test
