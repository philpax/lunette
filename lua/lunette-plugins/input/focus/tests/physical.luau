-- Covers the physical source: held presses on native targets, the locks and modifiers it brings to a sink, what a refused
-- or failed native call leaves behind, and the keys, repeats, and text of a local receiver.
local testing = require '@testing'
local contract = require '@lunette-contracts/focus'
local keys = require '@lunette-contracts/keys'
local expect = testing.expect
local test = testing.suite()

local CODES = keys.CODES

type Fixture = {
  session: testing.Session,
  service: contract.Service,
  owner: testing.Context,
  source: contract.PhysicalSource,
  log: { string },
  -- The modifier keys the user holds, by evdev code.
  held: { number },
  -- Answers a native call in place of accepting it.
  answer: ((string) -> boolean)?,
}

local function start(): Fixture
  local session = testing.boot { 'frame', 'focus' }
  local observed = session:observe(contract.capability)
  local f: Fixture =
    { session = session, service = observed.service, owner = observed.context, log = {}, held = {} } :: any
  f.source = f.service:newPhysicalSource(f.owner :: any, {
    modifiers = function(_domain: 'window' | 'host'): { number }
      return f.held
    end,
  })
  return f
end

local function sink(f: Fixture, name: string, domain: 'window' | 'host'): any
  local made: any = { dead = false, domain = domain }
  local function call(line: string): boolean
    table.insert(f.log, name .. ' ' .. line)
    local answer = f.answer
    return answer == nil or answer(line)
  end
  function made.key(_self: any, code: number, pressed: boolean): boolean
    return call((if pressed then '+' else '-') .. code)
  end
  function made.setModifiers(_self: any, names: { string }): boolean
    return call('locks ' .. table.concat(names, ','))
  end
  return made
end

local function target(f: Fixture, name: string, domain: 'window' | 'host', id: number): (contract.TargetHandle, any)
  local made = sink(f, name, domain)
  local seat: any = {
    id = id,
    dead = false,
    setFocus = function(): boolean
      return true
    end,
  }
  return f.service:register(f.owner :: any, { kind = 'native', seat = seat, sink = made }), made
end

local function field(f: Fixture, name: string, takes: (number) -> boolean): contract.TargetHandle
  return f.service:register(f.owner :: any, {
    kind = 'local',
    keymapSeat = nil,
    wantsKeyboard = true,
    receiver = {
      key = function(event: contract.KeyEvent): boolean
        table.insert(f.log, `{name} {event.code}{if event.isRepeat then '+' else ''}`)
        return takes(event.code)
      end,
      text = function(value: string): boolean
        table.insert(f.log, `{name} '{value}'`)
        return true
      end,
    },
  })
end

local function press(f: Fixture, code: number, modifiers: { any }?, isRepeat: boolean?): string
  return f.source:press({ code = code, modifiers = modifiers or {}, isRepeat = isRepeat == true }).kind
end

local function taken(f: Fixture): string
  local log = table.concat(f.log, ', ')
  table.clear(f.log)
  return log
end

test('keys roll over each other, and each is released on the sink that received it', function()
  local f = start()
  local window = target(f, 'window', 'window', 1)
  window:focus()
  press(f, CODES.a)
  press(f, CODES.b)
  expect.truthy(f.source:release(CODES.a), 'a held key')
  press(f, CODES.b, nil, true)
  expect.falsy(f.source:release(CODES.a), 'a second release')
  local other = target(f, 'other', 'window', 2)
  other:focus()
  expect.equal(taken(f), 'window +30, window +48, window -30, window -48', 'the route change releases the rest')
  f.session:close()
end)

test('a window seat takes the locks of the host before the first key, and a host keeps its own', function()
  local f = start()
  local window = target(f, 'window', 'window', 1)
  window:focus()
  press(f, CODES.a)
  f.source:release(CODES.a)
  expect.equal(taken(f), 'window +30, window -30', 'no lock to bring')
  press(f, CODES.a, { 'capsLock' })
  press(f, CODES.b, { 'capsLock' })
  f.source:release(CODES.a)
  f.source:release(CODES.b)
  expect.equal(
    taken(f),
    'window locks capsLock, window +30, window +48, window -30, window -48',
    'once while keys are held'
  )
  press(f, CODES.capsLock, { 'capsLock' })
  f.source:release(CODES.capsLock)
  expect.equal(taken(f), 'window +58, window -58', 'the lock key toggles the state of the seat itself')
  press(f, CODES.a)
  f.source:release(CODES.a)
  expect.equal(taken(f), 'window locks , window +30, window -30', 'the host turned it off')
  target(f, 'host', 'host', 1):focus()
  press(f, CODES.a, { 'capsLock' })
  expect.equal(taken(f), 'host +30', 'the host has its own locks')
  f.session:close()
end)

test('the held modifiers lead a key onto a new route, and a mouse gesture onto a host sink', function()
  local f = start()
  local window, windowSink = target(f, 'window', 'window', 1)
  window:focus()
  f.held = { CODES.leftCtrl }
  press(f, CODES.c)
  expect.equal(taken(f), 'window +29, window +46', 'Ctrl was pressed before the window had focus')
  f.service:leadModifiers(windowSink)
  expect.equal(taken(f), '', 'the window has it already')
  local mirror, unfocused = sink(f, 'mirror', 'host'), sink(f, 'other', 'window')
  f.service:leadModifiers(mirror)
  f.service:leadModifiers(unfocused)
  expect.equal(taken(f), 'mirror +29', 'a host takes them without focus, and a window does not')
  local second = sink(f, 'second', 'host')
  f.service:leadModifiers(second)
  expect.equal(taken(f), '', 'every mirror reaches the one host keyboard')
  f.source:release(CODES.leftCtrl)
  expect.equal(taken(f), 'mirror -29, window -29', 'one release ends both')
  f.session:close()
end)

test('a refused press leaves nothing held, and a refused release stops delivery', function()
  local f = start()
  local window = target(f, 'window', 'window', 1)
  window:focus()
  f.answer = function(line: string): boolean
    return line ~= '+30'
  end
  expect.equal(press(f, CODES.a), 'refused', 'the press')
  expect.falsy(f.source:release(CODES.a), 'nothing to release')
  f.answer = function(line: string): boolean
    return line ~= '-48'
  end
  expect.equal(press(f, CODES.b), 'consumed', 'another key')
  f.source:release(CODES.b)
  taken(f)
  expect.equal(press(f, CODES.c), 'refused', 'the key may still be down there')
  expect.equal(taken(f), '', 'so the sink receives nothing')
  f.answer = nil
  f.session:close()
  expect.equal(#testing.takeReports(), 1, 'the stop reports what it could not release')
end)

test('a target that dies with a key held releases it and blocks nothing', function()
  local f = start()
  local window, windowSink = target(f, 'window', 'window', 1)
  window:focus()
  press(f, CODES.a)
  windowSink.dead = true
  f.answer = function(): boolean
    return false
  end
  f.session:update()
  expect.equal(taken(f), 'window +30, window -30', 'its seat still held the key')
  f.answer = nil
  target(f, 'other', 'window', 2):focus()
  expect.equal(press(f, CODES.b), 'consumed', 'the next target takes keys')
  f.session:close()
end)

test('a local receiver gets keys, repeats, and the text of the keys it leaves', function()
  local f = start()
  local name = field(f, 'name', function(code: number): boolean
    return code == CODES.b
  end)
  name:focus()
  press(f, CODES.a)
  f.source:text 'a'
  press(f, CODES.a, nil, true)
  f.source:text 'a'
  expect.equal(taken(f), "name 30, name 'a', name 30+, name 'a'", 'an ordinary key')
  press(f, CODES.b)
  expect.equal(f.source:text('b').kind, 'unhandled', 'the receiver took the key')
  press(f, CODES.c, { 'control' })
  expect.equal(f.source:text('c').kind, 'unhandled', 'a command chord types nothing')
  f.source:settle()
  expect.equal(f.source:text('é').kind, 'consumed', "an input method's text needs no key")
  taken(f)

  local other = field(f, 'other', function(): boolean
    return false
  end)
  press(f, CODES.a)
  other:focus()
  expect.equal(f.source:text('a').kind, 'unhandled', 'the text of a key pressed before the change')
  expect.equal(press(f, CODES.a, nil, true), 'refused', 'and its repeats')
  expect.equal(taken(f), 'name 30', 'reach neither field')
  target(f, 'window', 'window', 1):focus()
  expect.equal(f.source:text('x').kind, 'unhandled', 'a native target composes its own text')
  f.session:close()
end)

test('malformed keys are refused, and a source needs to know the held modifiers', function()
  local f = start()
  target(f, 'window', 'window', 1):focus()
  for _, key in { {}, { code = -1, modifiers = {}, isRepeat = false }, { code = 30 } } :: { any } do
    expect.equal(f.source:press(key).kind, 'refused', 'a malformed key')
  end
  expect.raises(function()
    f.service:newPhysicalSource(f.owner :: any, {} :: any)
  end, 'modifiers is a function', 'the options')
  expect.equal(taken(f), '', 'nothing reaches the window')
  f.session:close()
end)

return test
