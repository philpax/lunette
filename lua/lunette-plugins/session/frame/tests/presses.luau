-- Covers what follows a key press: its repeats and its text go where the press went, every release handler hears its
-- release, and a binding handler can forward the press to delivery once.
local testing = require '@testing'
local expect = testing.expect
local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/frame'
local environment = require './support/environment'

local test = testing.suite()

type Fixture = {
  env: environment.Environment,
  trace: { string },
  service: contract.Service,
  -- The keys that the binding handler consumes, and its latest event.
  bound: { [string]: boolean },
  last: contract.HostKeyEvent?,
  delivery: any,
}

-- A binding handler, with its own text handler, and a delivery handler that consumes everything, each recording.
local function start(): Fixture
  local env = environment.start()
  local f: Fixture = { env = env, trace = {}, bound = {} } :: any
  local function add(line: string): ()
    f.trace[#f.trace + 1] = line
  end
  local function register(name: string, phase: contract.InputPhase, takes: (KeyCode) -> boolean): any
    return environment.consumer(env, 'frame-' .. name, function(context: plugin.Context, service: contract.Service)
      f.service = service
      service:onKey(context, {
        phase = phase,
        run = function(event: contract.HostKeyEvent): boolean?
          add(`{name} {event.key}{if event.isRepeat then '+' else ''}`)
          f.last = if phase == 'binding' then event else f.last
          return takes(event.key)
        end,
      })
      service:onKeyRelease(context, {
        phase = phase,
        run = function(event: contract.HostKeyRelease): ()
          add(`{name} -{event.key}{if event.ended then ' ended' else ''}`)
        end,
      })
      service:onText(context, {
        phase = phase,
        run = function(event: contract.HostTextEvent): boolean?
          add(`{name} '{event.text}'`)
          return nil
        end,
      })
    end)
  end
  f.delivery = register('delivery', 'delivery', function(): boolean
    return true
  end)
  register('binding', 'binding', function(key: KeyCode): boolean
    return f.bound[key] == true
  end)
  return f
end

local function taken(f: Fixture): string
  local trace = table.concat(f.trace, ', ')
  table.clear(f.trace)
  return trace
end

test('the repeats and the text of a key go only where its press went', function()
  local f = start()
  f.bound.q = true
  lovr.keypressed('q', 0, false)
  lovr.textinput('q', 113)
  lovr.keypressed('q', 0, true)
  lovr.textinput('q', 113)
  expect.equal(taken(f), "binding q, binding 'q', binding q+, binding 'q'", 'a bound key')
  lovr.keypressed('a', 0, false)
  lovr.textinput('a', 97)
  expect.equal(taken(f), "binding a, delivery a, binding 'a', delivery 'a'", 'the next key types')
  -- The handler that a press reached keeps its repeats, whatever would take a press now.
  f.bound.a = true
  lovr.keypressed('a', 0, true)
  expect.equal(taken(f), 'delivery a+', 'a delivered key')
  lovr.keypressed('q', 0, false)
  taken(f)
  lovr.textinput('x', 120)
  expect.equal(taken(f), "binding 'x'", 'text in the same update follows the latest press')
  f.env.session:update()
  lovr.textinput('é', 233)
  expect.equal(taken(f), "binding 'é', delivery 'é'", 'text without a key, as from an input method, passes')
  f.env.session:close()
end)

test('a modifier leaves the text of the key before it alone', function()
  local f = start()
  f.bound.lshift = true
  lovr.keypressed('a', 0, false)
  lovr.keypressed('lshift', 0, false)
  taken(f)
  lovr.textinput('a', 97)
  expect.equal(taken(f), "binding 'a', delivery 'a'", 'the text')
  f.env.session:close()
end)

test('the text of a key whose handler has stopped goes nowhere', function()
  local f = start()
  lovr.keypressed('a', 0, false)
  f.delivery:disable()
  f.delivery:enable()
  taken(f)
  lovr.textinput('a', 97)
  expect.equal(taken(f), '', 'the replacement did not receive the key')
  f.env.session:close()
end)

test('every release handler hears a release, and the end of capture releases what capture held', function()
  local f = start()
  f.bound.q = true
  lovr.keypressed('q', 0, false)
  taken(f)
  lovr.keyreleased('q', 0)
  expect.equal(taken(f), 'binding -q, delivery -q', 'whoever took the press')
  f.env.native.captureKey('lctrl', 'press', { control = true })
  f.env.native.captureKey('c', 'press', { control = true })
  lovr.keypressed('w', 0, false)
  taken(f)
  f.env.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'request' }
  expect.equal(
    taken(f),
    'binding -c ended, delivery -c ended, binding -lctrl ended, delivery -lctrl ended',
    'the latest first, and not the key that the window holds'
  )
  f.env.session:close()
end)

test('a binding handler forwards a press to delivery once, while the key is held', function()
  local f = start()
  f.bound.lgui = true
  lovr.keypressed('lgui', 0, false)
  taken(f)
  local event = assert(f.last)
  expect.truthy(f.service:forwardKey(event), 'delivery consumes it')
  expect.equal(taken(f), 'delivery lgui', 'the binding phase does not run again')
  expect.falsy(f.service:forwardKey(event), 'a second time')
  lovr.keyreleased('lgui', 0)
  lovr.keypressed('lgui', 0, false)
  expect.falsy(f.service:forwardKey(event), 'an earlier press of the key')
  expect.truthy(f.service:forwardKey(assert(f.last)), 'the current one')
  f.env.session:close()
end)

test('the held modifiers come from the events, in press order and by source', function()
  local f = start()
  f.env.native.captureKey('lshift', 'press', { shift = true })
  f.env.native.captureKey('a', 'press', { shift = true })
  f.env.native.captureKey('lgui', 'press', { shift = true, super = true })
  lovr.keypressed('lctrl', 0, false)
  expect.equal(table.concat(f.service:heldModifiers 'capture', ' '), '42 125', 'Shift, then Super')
  expect.equal(table.concat(f.service:heldModifiers 'window', ' '), '29', "the window's Ctrl")
  f.env.native.captureKey('lshift', 'release', { super = true })
  expect.equal(table.concat(f.service:heldModifiers 'capture', ' '), '125', 'after the release')
  f.env.session:close()
end)

test('a mouse handler in the binding phase runs first and can consume an event', function()
  local env = environment.start()
  local trace: { string } = {}
  environment.consumer(env, 'frame-mouse-order', function(context: plugin.Context, service: contract.Service)
    service:onMouse(context, {
      run = function(event: contract.HostMouseEvent)
        trace[#trace + 1] = 'delivery ' .. event.kind
      end,
    })
    service:onMouse(context, {
      phase = 'binding',
      run = function(event: contract.HostMouseEvent): boolean?
        trace[#trace + 1] = 'binding ' .. event.kind
        return event.kind == 'press'
      end,
    })
  end)
  lovr.mousepressed(0, 0, 1)
  lovr.wheelmoved(0, 1)
  expect.equal(table.concat(trace, ', '), 'binding press, binding wheel, delivery wheel', 'the order')
  env.session:close()
end)

test('a handler before a key runs while the key state is still the one before it', function()
  local f = start()
  local seen: { string } = {}
  environment.consumer(f.env, 'frame-before', function(context: plugin.Context, service: contract.Service)
    service:onBeforeKey(context, {
      run = function(): ()
        table.insert(seen, #service:heldModifiers 'capture' .. ' held after ' .. #f.trace)
      end,
    })
  end)
  local native = f.env.native
  native.captureKey('lctrl', 'press')
  native.captureKey('lctrl', 'repeat')
  native.captureKey('lctrl', 'release')
  expect.equal(
    table.concat(seen, ', '),
    '0 held after 0, 1 held after 3',
    'the press is not held yet, the repeat changes nothing, and the release is still held'
  )
  table.clear(seen)
  native.captureKey('lctrl', 'press')
  native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'chord' }
  expect.equal(#seen, 1, 'the end of capture lets keys go that the user did not release')
  f.env.session:close()
end)

return test
