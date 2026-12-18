local testing = require '@testing'
local expect = testing.expect
local focusContract = require '@lunette-contracts/focus'
local keys = require '@lunette-contracts/keys'
local virtualKeyboard = require '@testing/virtual-keyboard'
local fixture = require './support/board'

local test = testing.suite()
local codes = keys.CODES

-- A window's sink and seat that record what reaches them, focused as the keyboard's native route.
local function window(env: fixture.Environment): { string }
  local events: { string } = {}
  local seat: any = { id = 90, dead = false }
  function seat.setFocus(): boolean
    return true
  end
  local sink: any = { dead = false, domain = 'window', id = 91 }
  function sink.setModifiers(_self: any, names: { string }?): boolean
    events[#events + 1] = 'mods:' .. table.concat(names or {}, '+')
    return true
  end
  function sink.key(_self: any, code: number, pressed: boolean): boolean
    events[#events + 1] = tostring(code) .. (if pressed then ' down' else ' up')
    return true
  end
  local target = env.focus:register(env.focusOwner, { kind = 'native', seat = seat, sink = sink })
  assert(target:focus(), 'the window takes the focus')
  return events
end

test('a key goes down at a window on press and up on release, so the window repeats it', function()
  local env = fixture.start()
  local events = window(env)
  virtualKeyboard.press(env.running, env.board.panel, 'backspace')
  expect.equal(table.concat(events, ','), 'mods:,14 down', 'the key goes down on press')
  for _ = 1, 60 do
    env.running:step()
  end
  expect.equal(#events, 2, 'the key stays down while the trigger is held')
  virtualKeyboard.release(env.running)
  expect.equal(table.concat(events, ','), 'mods:,14 down,14 up,mods:', 'the key comes up on release')
  env.running:close()
end)

test('a lost ray lets a held key go', function()
  local env = fixture.start()
  local events = window(env)
  virtualKeyboard.press(env.running, env.board.panel, 'backspace')
  env.running:tracked('left', false)
  for _ = 1, 30 do
    env.running:step()
  end
  expect.equal(events[#events - 1], '14 up', 'the cancelled press releases the key')
  env.running:close()
end)

test('a held key repeats into a toolkit receiver until the trigger is released', function()
  local env = fixture.start()
  local _, received = fixture.receiver(env, true)
  virtualKeyboard.press(env.running, env.board.panel, 'backspace')
  expect.equal(#received.keys, 1, 'the press types once')
  for _ = 1, 30 do
    env.running:step(0.025)
  end
  local count = #received.keys
  expect.truthy(count > 2, `the held key repeats after the delay, got {count} keys`)
  expect.truthy(received.keys[count].isRepeat, 'repeats are marked')
  virtualKeyboard.release(env.running)
  local released = #received.keys
  for _ = 1, 10 do
    env.running:step(0.025)
  end
  expect.equal(#received.keys, released, 'the release ends the repeat')
  env.running:close()
end)

test('a modifier held down applies while held, and a tapped one latches for one key', function()
  local env = fixture.start()
  local _, received = fixture.receiver(env, true)
  virtualKeyboard.press(env.running, env.board.panel, 'leftShift', 'right')
  fixture.click(env, 'a')
  fixture.click(env, 'b')
  expect.equal(fixture.typed(received), `{codes.a},{codes.b}`, 'both keys type')
  expect.equal(table.concat(received.keys[1].modifiers, '+'), 'shift', 'the first key takes the held Shift')
  expect.equal(table.concat(received.keys[2].modifiers, '+'), 'shift', 'so does the second')
  virtualKeyboard.release(env.running, 'right')
  fixture.click(env, 'c')
  expect.equal(fixture.held(received), '', 'a used Shift does not latch when it comes up')
  fixture.click(env, 'leftShift')
  fixture.click(env, 'd')
  expect.equal(fixture.held(received), 'shift', 'a tapped Shift latches')
  fixture.click(env, 'e')
  expect.equal(fixture.held(received), '', 'for one key')
  env.running:close()
end)

test('a focus change releases a held modifier and key', function()
  local env = fixture.start()
  local events = window(env)
  virtualKeyboard.press(env.running, env.board.panel, 'leftShift', 'right')
  virtualKeyboard.press(env.running, env.board.panel, 'a')
  expect.equal(table.concat(events, ','), `mods:shift,{codes.a} down`, 'the key goes down with Shift')
  local _, received = fixture.receiver(env, true)
  expect.equal(table.concat(events, ','), `mods:shift,{codes.a} down,{codes.a} up,mods:`, 'the focus change lets go')
  virtualKeyboard.release(env.running)
  virtualKeyboard.release(env.running, 'right')
  fixture.click(env, 'b')
  expect.equal(fixture.held(received), '', 'the held Shift does not carry over')
  env.running:close()
end)

return test
