-- Covers the broker's execution of bound key chords during the frame provider's binding phase.
local testing = require '@testing'
local expect = testing.expect
local plugin = require '@lunette-plugin'
local adapter = require '@lunette-plugin/adapter'
local bindingsContract = require '@lunette-contracts/bindings'
local frameContract = require '@lunette-contracts/frame'

local test = testing.suite()

type Environment = {
  ran: { bindingsContract.Press },
  delivered: { string },
  session: testing.Session?,
  native: testing.Native?,
  hotkeys: adapter.Instance<{}>?,
  owner: plugin.Context?,
  bindings: bindingsContract.Service?,
  twin: bindingsContract.Registration?,
}

local function start(): Environment
  local env: Environment = { ran = {}, delivered = {} }
  env.session = testing.boot { 'frame', 'bindings' }
  env.native = env.session.native
  env.hotkeys = env.session:use(adapter.define {
    name = 'hotkeys',
    requires = { bindingsContract.capability, frameContract.capability },
    init = function(context: plugin.Context)
      env.owner = context
      env.bindings = context:require(bindingsContract.capability)
      env.bindings:register(context, {
        name = 'erase',
        description = 'Records the press.',
        context = 'always',
        keyboardMouse = { inputs = { { kind = 'key', controls = { 'backspace' }, modifiers = { 'alt', 'control' } } } },
        run = function(press: bindingsContract.Press)
          env.ran[#env.ran + 1] = press
        end,
      })
      env.bindings:register(context, {
        name = 'fail',
        description = 'Raises.',
        context = 'always',
        keyboardMouse = { inputs = { { kind = 'key', controls = { 'f9' } } } },
        run = function()
          error 'binding failure'
        end,
      })
      env.twin = env.bindings:register(context, {
        name = 'twin',
        description = 'Takes the erase chord a second time.',
        context = 'always',
        keyboardMouse = { inputs = { { kind = 'key', controls = { 'backspace' }, modifiers = { 'control', 'alt' } } } },
        run = function()
          error 'the refused twin ran'
        end,
      })
    end,
  })
  local frame = env.session:observe(frameContract.capability)
  frame.service:onKey(frame.context, {
    phase = 'delivery',
    run = function(event: frameContract.HostKeyEvent)
      env.delivered[#env.delivered + 1] = event.key
    end,
  })
  return env
end

local function press(env: Environment, key: string, held: { string }, isRepeat: boolean?)
  env.native.events.held = {}
  for _, name in ipairs(held) do
    env.native.events.held[name] = true
  end
  lovr.keypressed(key, 0, isRepeat == true)
  env.native.events.held = {}
end

test('a chord matches with exactly its modifiers held, whatever order, and is consumed before delivery', function()
  local env = start()
  press(env, 'backspace', {})
  expect.equal(#env.delivered, 1, 'an unbound press reaches delivery')
  press(env, 'backspace', { 'lctrl', 'lalt' })
  expect.equal(#env.ran, 1, 'the binding ran')
  expect.equal(env.ran[1].key, 'backspace', 'the key of the press the binding was given')
  expect.equal(#env.delivered, 1, 'a bound press does not reach delivery')
  press(env, 'backspace', { 'lctrl', 'lalt' }, true)
  expect.equal(#env.ran, 1, 'a repeat does not run the binding again')
  expect.equal(#env.delivered, 1, 'a repeat does not reach delivery')
  press(env, 'backspace', { 'lctrl', 'lalt', 'lshift' })
  expect.equal(#env.ran, 1, 'another modifier set is another chord')
  expect.equal(#env.delivered, 2, 'the press of another modifier set reaches delivery')
  press(env, 'f9', {})
  local reported = env.native.events.reported
  expect.equal(#reported, 1, 'the errors reported')
  expect.truthy(reported[1].message:find('binding failure', 1, true), 'the report: ' .. reported[1].message)
  expect.equal(#env.delivered, 2, 'a press whose binding raised is still consumed')
  env.session:close()
end)

test('a chord matches the modifiers the host event reports, as delivery sees them', function()
  local env = start()
  env.native.events.held = {}
  lovr.keypressed(
    'backspace',
    0,
    false,
    { shift = false, control = true, alt = true, super = false, capsLock = false, numLock = false }
  )
  expect.equal(#env.ran, 1, 'the binding ran without the keys being polled as held')
  expect.equal(#env.delivered, 0, 'the bound press does not reach delivery')
  env.session:close()
end)

test('a chord bound twice runs only the first binding, and ends with its owner', function()
  local env = start()
  expect.falsy(assert(env.twin):accepted(), 'the second binding of the chord is refused')
  press(env, 'backspace', { 'lctrl', 'lalt' })
  expect.equal(#env.ran, 1, 'the first binding ran')
  env.hotkeys:disable()
  press(env, 'backspace', { 'lctrl', 'lalt' })
  expect.equal(#env.ran, 1, 'the runs of the binding')
  expect.equal(#env.delivered, 1, 'the press reaches delivery')
  env.session:close()
end)

return test
