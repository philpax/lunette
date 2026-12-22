-- Covers key routing: the holding session receives keys and text before the bindings broker and consumes them, at most
-- one session holds it, every mouse session holds it, a coalescing holder gives way to a new request and to a key that
-- is not a modifier, Escape cancels the holder, a consumed key stays consumed until it is released, and the provider
-- holds the session and key routing binding contexts for the input methods that drive its sessions.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local frame = require '@lunette-contracts/frame'
local bindings = require '@lunette-contracts/bindings'
local fixture = require './support/sessions'
local expect = testing.expect
local test = testing.suite()

type Seen = { keys: { string }, texts: { string } }

-- Records what a binding-phase handler at the broker's order receives.
local function broker(f: fixture.Fixture): Seen
  local seen: Seen = { keys = {}, texts = {} }
  local observed = f.session:observe(frame.capability)
  local service, owner = assert(observed.service), assert(observed.context)
  service:onKey(owner, {
    phase = 'binding',
    run = function(event: frame.HostKeyEvent): boolean?
      seen.keys[#seen.keys + 1] = event.key .. (if event.isRepeat then '+' else '')
      return nil
    end,
  })
  service:onText(owner, {
    phase = 'binding',
    run = function(event: frame.HostTextEvent): boolean?
      seen.texts[#seen.texts + 1] = event.text
      return nil
    end,
  })
  return seen
end

test('a session that holds key routing receives keys and text before the broker and consumes them', function()
  local f = fixture()
  local seen = broker(f)
  local keys: { string } = {}
  local texts: { string } = {}
  local control = assert(f.service:begin(f.owner, {
    target = f:target(f:surface()),
    keyRouting = true,
    onKey = function(_control: interaction.SessionControl, event: frame.HostKeyEvent)
      keys[#keys + 1] = event.key
    end,
    onText = function(_control: interaction.SessionControl, event: frame.HostTextEvent)
      texts[#texts + 1] = event.text
    end,
  }))
  expect.truthy(control.session.keyRouting, 'the session holds key routing')
  lovr.keypressed('x', 27, false)
  lovr.textinput('x', 120)
  expect.equal(table.concat(keys, ','), 'x', 'the session receives the key')
  expect.equal(table.concat(texts, ','), 'x', 'and the text')
  expect.equal(#seen.keys + #seen.texts, 0, 'nothing reaches the broker')
  control:commit()
  lovr.keypressed('y', 28, false)
  lovr.textinput('y', 121)
  expect.equal(table.concat(seen.keys, ','), 'y', 'keys reach the broker once the session ends')
  expect.equal(table.concat(seen.texts, ','), 'y', 'and text')
  f:close()
end)

test('one session holds key routing, every mouse session holds it, and a coalescing holder gives way', function()
  local f = fixture()
  local first = assert(f.service:begin(f.owner, { target = f:target(f:surface()), keyRouting = true }))
  expect.equal(
    f.service:begin(f.owner, { target = f:target(f:surface()), keyRouting = true }),
    nil,
    'a second request for key routing is refused'
  )
  local mouse = f:pointer 'mouse'
  expect.equal(
    f.service:begin(f.owner, { target = f:target(f:surface()), interactor = mouse }),
    nil,
    'a mouse session needs key routing too'
  )
  local controller = assert(
    f.service:begin(f.owner, { target = f:target(f:surface()), interactor = f:pointer() }),
    'a controller session does not need it'
  )
  expect.falsy(controller.session.keyRouting, 'and does not hold it')
  first:cancel 'user'
  local driven = assert(f.service:begin(f.owner, { target = f:target(f:surface()), interactor = mouse }))
  expect.truthy(driven.session.keyRouting, 'a mouse session holds key routing')
  driven:commit()
  local coalescing =
    assert(f.service:begin(f.owner, { target = f:target(f:surface()), coalesce = true, keyRouting = true }))
  local next = f.service:begin(f.owner, { target = f:target(f:surface()), keyRouting = true })
  expect.truthy(next, 'a request for key routing commits a coalescing holder first')
  expect.falsy(coalescing.session.live, 'which has ended')
  f:close()
end)

test('a key the session consumed stays consumed until it is released', function()
  local f = fixture()
  local seen = broker(f)
  local control = assert(f.service:begin(f.owner, { target = f:target(f:surface()), keyRouting = true }))
  f.native.events.held.x = true
  lovr.keypressed('x', 27, false)
  control:commit()
  lovr.keypressed('x', 27, true)
  expect.equal(#seen.keys, 0, 'the repeat of a consumed key that is still held is consumed')
  f.native.events.held.x = nil
  lovr.keyreleased('x', 27)
  lovr.keypressed('x', 27, false)
  expect.equal(table.concat(seen.keys, ','), 'x', 'a new press after the release reaches the broker')
  f:close()
end)

test('a captured key the session consumed stays consumed while capture holds it', function()
  local f = fixture()
  local seen = broker(f)
  local control = assert(f.service:begin(f.owner, { target = f:target(f:surface()), keyRouting = true }))
  f.native.captureKey('x', 'press')
  control:commit()
  f.session:update(0.01)
  f.native.captureKey('x', 'repeat')
  expect.equal(#seen.keys, 0, 'the desktop window does not hold the key, but capture does')
  f.native.captureKey('x', 'release')
  f.session:update(0.01)
  f.native.captureKey('x', 'repeat')
  expect.equal(table.concat(seen.keys, ','), 'x+', 'after the captured release, the key is no longer consumed')
  f:close()
end)

test('Escape cancels the session that holds key routing, whoever started it, and reverts its target', function()
  local f = fixture()
  local seen = broker(f)
  for _, kind in { 'mouse', 'keyboard' } do
    local keys: { string } = {}
    local ending: interaction.Ending? = nil
    local target = f:target(f:surface())
    local before = assert(target:state().pose)
    local control = assert(f.service:begin(f.owner, {
      target = target,
      interactor = if kind == 'mouse' then f:pointer 'mouse' else nil,
      keyRouting = true,
      onKey = function(_control: interaction.SessionControl, event: frame.HostKeyEvent)
        keys[#keys + 1] = event.key
      end,
      onEnded = function(_control: interaction.SessionControl, ended: interaction.Ending)
        ending = ended
      end,
    }))
    control:propose({ pose = lovr.math.newMat4():translate(3, 2, 1) }, 'exact')
    lovr.keypressed('escape', 0, false)
    lovr.keypressed('escape', 0, true)
    lovr.keyreleased('escape', 0)
    expect.falsy(control.session.live, `the {kind} session ends`)
    local ended = assert(ending)
    expect.equal(if ended.kind == 'cancel' then ended.reason else 'commit', 'user', 'with the user reason')
    local x, y, z = assert(target:state().pose):getPosition()
    expect.equal(vector.pack(x, y, z), vector.pack(before:getPosition()), 'and its target returns')
    expect.equal(#keys, 0, 'the mechanism repeats no rule for it')
  end
  expect.equal(#seen.keys, 0, 'and nothing after the session receives the key')
  local burst = assert(f.service:begin(f.owner, {
    target = f:target(f:surface()),
    keyRouting = true,
    coalesce = true,
  }))
  lovr.keypressed('escape', 0, false)
  expect.falsy(burst.session.live, 'a burst of the wheel commits')
  expect.equal(table.concat(seen.keys, ','), 'escape', 'and Escape goes on to its target')
  f:close()
end)

test('a session request rejects malformed key routing fields', function()
  local f = fixture()
  local target = f:target(f:surface())
  expect.raises(function()
    f.service:begin(f.owner, { target = target, keyRouting = 'yes' } :: any)
  end, 'keyRouting is a boolean')
  expect.raises(function()
    f.service:begin(f.owner, { target = target, onKey = true } :: any)
  end, 'onKey is a function')
  f:close()
end)

test('a key other than a modifier commits a coalescing holder and then follows the routing order', function()
  local f = fixture()
  local seen = broker(f)
  local keys: { string } = {}
  local control = assert(f.service:begin(f.owner, {
    target = f:target(f:surface()),
    keyRouting = true,
    coalesce = true,
    onKey = function(_control: interaction.SessionControl, event: frame.HostKeyEvent)
      keys[#keys + 1] = event.key
    end,
  }))
  for _, key in { 'lgui', 'lshift', 'rctrl', 'lalt', 'ralt' } do
    lovr.keypressed(key, 0, false)
  end
  expect.truthy(control.session.live, 'modifier presses stay with the burst')
  expect.equal(table.concat(keys, ','), 'lgui,lshift,rctrl,lalt,ralt', 'which receives them')
  expect.equal(#seen.keys, 0, 'and consumes them')
  lovr.keypressed('z', 44, false)
  expect.falsy(control.session.live, 'another key commits the burst')
  expect.equal(#f.drops, 1, 'with its drop')
  expect.equal(table.concat(seen.keys, ','), 'z', 'and reaches the broker')
  lovr.textinput('a', 97)
  expect.equal(table.concat(seen.texts, ','), 'a', 'typing after it reaches the broker too')
  local plain = assert(f.service:begin(f.owner, { target = f:target(f:surface()), keyRouting = true }))
  lovr.keypressed('q', 16, false)
  expect.truthy(plain.session.live, 'a holder that does not coalesce keeps every key')
  expect.equal(table.concat(seen.keys, ','), 'z', 'and consumes it')
  plain:commit()
  f:close()
end)

test('the provider holds the session and key routing contexts for the methods that drive its sessions', function()
  local f = fixture { 'bindings' }
  local observed = f.session:observe(bindings.capability)
  local service = assert(observed.service)
  local function contexts(): string
    return service:inspect().state.contexts :: string
  end
  expect.equal(contexts(), '', 'no session is live')
  local controller = assert(f.service:begin(f.owner, { target = f:target(f:surface()), interactor = f:pointer() }))
  expect.equal(contexts(), 'session:controllers', 'a controller session')
  local keyboard = assert(f.service:begin(f.owner, { target = f:target(f:surface()), keyRouting = true }))
  expect.equal(
    contexts(),
    'key-routing:keyboardMouse session:controllers session:keyboardMouse',
    'a keyboard session holds key routing for the mouse and keyboard'
  )
  keyboard:commit()
  expect.equal(contexts(), 'session:controllers', 'its end releases them')
  local hand = assert(f.service:begin(f.owner, { target = f:target(f:surface()), interactor = f:pointer 'hand' }))
  expect.equal(contexts(), 'session:controllers session:hands', 'a hand session')
  controller:commit()
  hand:cancel 'user'
  expect.equal(contexts(), '', 'every session ended')
  f:close()
end)

return test
