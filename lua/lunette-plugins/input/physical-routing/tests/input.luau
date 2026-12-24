-- Covers how the entry joins the frame to the focused route. The desktop's physical suites cover what the sinks receive
-- from captured keys.
local testing = require '@testing'
local focus = require '@lunette-contracts/focus'
local expect = testing.expect
local test = testing.suite()

type Fixture = { session: testing.Session, focus: focus.Service, owner: testing.Context, log: { string } }

local function boot(): Fixture
  local session = testing.boot { 'frame', 'focus', 'desktop/input' }
  local observed = session:observe(focus.capability)
  return { session = session, focus = observed.service, owner = observed.context, log = {} } :: any
end

local function native(f: Fixture, domain: 'window' | 'host'): focus.TargetHandle
  local seat: any = {
    id = 7,
    dead = false,
    setFocus = function(): boolean
      return true
    end,
  }
  local sink: any = { dead = false, domain = domain }
  function sink.key(_self: any, code: number, pressed: boolean): boolean
    table.insert(f.log, (if pressed then '+' else '-') .. code)
    return true
  end
  function sink.setModifiers(): boolean
    return true
  end
  return f.focus:register(f.owner :: any, { kind = 'native', seat = seat, sink = sink })
end

local function field(f: Fixture, name: string): focus.TargetHandle
  return f.focus:register(f.owner :: any, {
    kind = 'local',
    keymapSeat = nil,
    wantsKeyboard = true,
    receiver = {
      key = function(event: focus.KeyEvent): boolean
        table.insert(f.log, `{name} {event.code}`)
        return false
      end,
      text = function(value: string): boolean
        table.insert(f.log, `{name} '{value}'`)
        return true
      end,
    },
  })
end

test('the desktop window types in a window, and never in a mirror, which would return it', function()
  local f = boot()
  native(f, 'window'):focus()
  lovr.keypressed('a', 0, false)
  lovr.textinput('a', 97)
  lovr.keyreleased('a', 0)
  expect.equal(table.concat(f.log, ' '), '+30 -30', 'a window')
  table.clear(f.log)
  native(f, 'host'):focus()
  lovr.keypressed('lctrl', 0, false)
  lovr.keypressed('a', 0, false)
  lovr.keyreleased('a', 0)
  lovr.keyreleased('lctrl', 0)
  expect.equal(#f.log, 0, 'the host already receives the keys of its own window')
  f.session.native.captureKey('a', 'press')
  expect.equal(table.concat(f.log, ' '), '+30', 'a captured key has no other way there')
  f.session:close()
end)

test('a field gets the key and its text, and text left over from a stopped entry reaches no field', function()
  local f = boot()
  field(f, 'first'):focus()
  lovr.keypressed('a', 0, false)
  lovr.textinput('a', 97)
  expect.equal(table.concat(f.log, ' '), "first 30 first 'a'", 'the key, then its text')
  table.clear(f.log)
  lovr.keypressed('b', 0, false)
  local entry = f.session.instances['desktop/input']
  entry:disable()
  field(f, 'second'):focus()
  entry:enable()
  lovr.textinput('b', 98)
  expect.equal(table.concat(f.log, ' '), 'first 48', 'the pending text is dropped')
  f.session:close()
end)

return test
