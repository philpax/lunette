-- Covers key routing during a keyboard manipulation: every key goes to the session and none reaches the focused route,
-- including keys the session does not use; a key that the session consumed and that is still held when the session
-- ends produces no press elsewhere, while a key held from before the session keeps reaching nothing new until it is
-- released; and a chord reaches another session that holds key routing rather than starting a manipulation, unless
-- that session coalesces, which then commits first.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local frame = require '@lunette-contracts/frame'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

test(
  'every key goes to the manipulation, including keys it does not use, and none reaches the focused route',
  function()
    local env = fixture.new()
    local panel = env:window(1)
    env:select(panel)
    env:press { 'q' }
    expect.equal(table.concat(env.delivered, ','), 'q', 'before the manipulation a key reaches the focused route')
    table.clear(env.delivered)
    env:chord 'g'
    local session = assert(fixture.sessionOf(env, panel))
    env:press { 'q' }
    env:press { 'x' }
    env:press { '1' }
    env:press { 'lctrl', 'a' }
    env:press { 'tab' }
    lovr.textinput('w', 119)
    expect.equal(#env.delivered, 0, 'no key reaches the focused route during the manipulation')
    expect.truthy(session.live, 'and the keys it does not use leave it live')
    env:press { 'return' }
    expect.falsy(session.live, 'Enter commits')
    env:press { 'q' }
    expect.equal(table.concat(env.delivered, ','), 'q', 'and keys reach the focused route again')
    env:close()
  end
)

test('a key that the manipulation consumed and that is still held produces no press elsewhere after it ends', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  env:chord 'g'
  local session = assert(fixture.sessionOf(env, panel))
  env.native.events.held['return'] = true
  lovr.keypressed('return', 0, false)
  expect.falsy(session.live, 'Enter commits')
  lovr.keypressed('return', 0, true)
  env.session:update(0.016)
  expect.equal(#env.delivered, 0, 'a repeat of the held Enter does not reach the focused route')
  env.native.events.held['return'] = nil
  env.session:update(0.016)
  env:press { 'return' }
  expect.equal(table.concat(env.delivered, ','), 'return', 'a fresh press after the release does')
  env:close()
end)

test(
  'a key held from before the manipulation sends it no press, and Escape there cancels only the manipulation',
  function()
    local env = fixture.new()
    local panel = env:window(1)
    env:select(panel)
    env.native.events.held.a = true
    lovr.keypressed('a', 0, false)
    expect.equal(table.concat(env.delivered, ','), 'a', 'the key goes to the focused route before the manipulation')
    env:chord 'g'
    local session = assert(fixture.sessionOf(env, panel))
    lovr.keypressed('a', 0, true)
    expect.equal(table.concat(env.delivered, ','), 'a', 'its repeat during the manipulation goes nowhere else')
    env.native.events.held.a = nil
    env:press { 'escape' }
    expect.falsy(session.live, 'Escape cancels the manipulation')
    expect.equal(table.concat(env.delivered, ','), 'a', 'and does not reach the focused route')
    expect.truthy(env.selection:selected(env:target(panel)), 'nor clear the selection')
    env:close()
  end
)

test('a chord reaches another session that holds key routing, and a coalescing holder commits first', function()
  local env = fixture.new()
  local panel = env:window(1)
  local other = env:window(2, lovr.math.newMat4():translate(1, 0, -1))
  env:select(panel)
  local keys: { string } = {}
  local holder = assert(env.service:begin(env.pointers, {
    target = env:target(other),
    keyRouting = true,
    onKey = function(_control: interaction.SessionControl, event: frame.HostKeyEvent): ()
      table.insert(keys, event.key)
    end,
  }))
  env:chord 'g'
  expect.equal(fixture.sessionOf(env, panel), nil, 'no manipulation starts while another session holds key routing')
  expect.truthy(table.find(keys, 'g'), 'the chord goes to the session that holds it')
  holder:commit()
  local coalescing = assert(env.service:begin(env.pointers, {
    target = env:target(other),
    keyRouting = true,
    coalesce = true,
  }))
  env:chord 'g'
  expect.falsy(coalescing.session.live, 'a coalescing holder commits at the chord')
  local session = assert(fixture.sessionOf(env, panel), 'and the manipulation starts')
  expect.truthy(session.keyRouting, 'holding key routing')
  env:press { 'escape' }
  env:close()
end)

test(
  'a panel in another live session takes no keyboard manipulation, and later keys reach the focused route again',
  function()
    local env = fixture.new()
    local panel = env:window(1)
    env:select(panel)
    local controller = env.service:newPointer(env.pointers, { kind = 'controller' })
    local grab = assert(env.service:begin(env.pointers, { target = env:target(panel), interactor = controller }))
    env:chord 'g'
    expect.equal(fixture.sessionOf(env, panel), grab.session, 'the chord leaves the live session alone')
    env:press { 'x' }
    env:press { 'return' }
    expect.equal(table.concat(env.delivered, ','), '', 'the keys meant for the manipulation reach nothing')
    env:press { 'x' }
    expect.equal(table.concat(env.delivered, ','), 'x', 'and Return ends that')
    grab:commit()
    env:close()
  end
)

return test
