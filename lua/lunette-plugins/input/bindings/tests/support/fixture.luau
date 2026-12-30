-- Boots the frame and the bindings with a plugin that binds Super+G and Super+Shift+Z through the broker, Ctrl+K with a
-- selection, and Super with the primary button as a mouse gesture, and records what reaches delivery.
local testing = require '@testing'
local plugin = require '@lunette-plugin'
local adapter = require '@lunette-plugin/adapter'
local bindings = require '@lunette-contracts/bindings'
local frame = require '@lunette-contracts/frame'
local bindingsPlugin = require '@lunette-plugins/input/bindings'
local registrations = require '@lunette-plugins/input/binding-registrations'

local fixture = {}

export type Fixture = {
  session: testing.Session,
  native: testing.Native,
  -- The keys that reach delivery, and the text, in order.
  delivered: { string },
  texts: { string },
  -- The keys of the chords that ran.
  ran: { string },
  set: registrations.Set,
  service: bindings.Service,
  owner: plugin.Context,
}

local function chord(name: string, key: KeyCode, modifiers: { bindings.Modifier }, into: { string }): bindings.Spec
  return {
    name = name,
    title = 'Test',
    description = 'Records its key.',
    context = if key == 'k' then 'selection' else 'always',
    keyboardMouse = { inputs = { { kind = 'key', controls = { key }, modifiers = modifiers } } },
    run = function(press: bindings.Press)
      table.insert(into, press.key)
    end,
  }
end

function fixture.start(config: { [string]: any }?): Fixture
  local session =
    testing.boot { 'frame', { id = 'bindings', definition = bindingsPlugin.definition, config = config or {} } }
  local made: { [string]: unknown } =
    { session = session, native = session.native, delivered = {}, texts = {}, ran = {} }
  local ran = made.ran :: { string }
  session:use(adapter.define {
    name = 'hotkeys',
    requires = { bindings.capability },
    init = function(context: adapter.Context)
      made.owner = context
      made.service = context:require(bindings.capability)
      made.set = registrations.connect(context, 'hotkeys/bindings', {
        chord('grab-chord', 'g', { 'lunette' }, ran),
        chord('undo', 'z', { 'lunette', 'shift' }, ran),
        chord('select-chord', 'k', { 'control' }, ran),
        {
          name = 'gesture',
          title = 'Test',
          description = 'A mouse gesture.',
          context = 'always',
          keyboardMouse = { inputs = { { kind = 'mouse', controls = { 'primary' }, modifiers = { 'lunette' } } } },
        },
      })
    end,
  })
  local result = (made :: any) :: Fixture
  local observed = session:observe(frame.capability)
  local service = assert(observed.service)
  local context = assert(observed.context)
  service:onKey(context, {
    phase = 'delivery',
    run = function(event: frame.HostKeyEvent): boolean?
      table.insert(result.delivered, event.key)
      return nil
    end,
  })
  service:onText(context, {
    phase = 'delivery',
    run = function(event: frame.HostTextEvent): boolean?
      table.insert(result.texts, event.text)
      return nil
    end,
  })
  return result
end

-- Presses a key, which stays held until `up`.
function fixture.down(self: Fixture, key: KeyCode): ()
  self.native.events.held[key] = true
  lovr.keypressed(key, 0, false)
end

function fixture.again(_self: Fixture, key: KeyCode): ()
  lovr.keypressed(key, 0, true)
end

function fixture.up(self: Fixture, key: KeyCode): ()
  self.native.events.held[key] = nil
  lovr.keyreleased(key, 0)
end

-- Presses the keys in order and releases them in the opposite order.
function fixture.tap(self: Fixture, ...: KeyCode): ()
  local keys = { ... }
  for _, key in keys do
    fixture.down(self, key)
  end
  for index = #keys, 1, -1 do
    fixture.up(self, keys[index])
  end
end

function fixture.update(self: Fixture, dt: number?): ()
  self.session:update(dt)
end

function fixture.joined(self: Fixture): string
  return table.concat(self.delivered, ' ')
end

return fixture
