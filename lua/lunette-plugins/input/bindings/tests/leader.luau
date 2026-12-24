-- Covers the leader beside its use on the desktop: its setting, the routes that go to the host desktop whole, what it
-- swallows, how long it stays armed, and how other plugins hear of it.
local testing = require '@testing'
local expect = testing.expect
local bindings = require '@lunette-contracts/bindings'
local frame = require '@lunette-contracts/frame'
local fixture = require './support/fixture'

local test = testing.suite()

test('the leader arms from every route, and a route that goes to the host keeps its chords and gestures', function()
  local env = fixture.start()
  env.service:claims(env.owner, 'keys', function(): bindings.Claim?
    return 'host'
  end)
  env.service:claims(env.owner, 'mouse', function(): bindings.Claim?
    return 'host'
  end)
  fixture.tap(env, 'lgui', 'g')
  expect.equal(#env.ran, 0, 'the chord is the host')
  expect.equal(fixture.joined(env), 'g', 'and reaches delivery')
  expect.falsy(env.set:applies('gesture', 'keyboardMouse'), 'and so is the gesture')
  fixture.tap(env, 'lgui', 'space')
  expect.truthy(env.service:armed(), 'the leader arms')
  expect.truthy(env.set:applies('gesture', 'keyboardMouse'), 'for a gesture')
  expect.truthy(assert(env.set:modifiers()).logo, 'as if the lunette modifier were held')
  fixture.tap(env, 'g')
  expect.equal(table.concat(env.ran, ' '), 'g', 'and for a chord')
  expect.falsy(env.service:armed(), 'which uses it')
  expect.equal(fixture.joined(env), 'g', 'delivery receives nothing more')
  env.session:close()
end)

test('a route whose answer raises stays with lunette, and one whose owner ends too', function()
  local env = fixture.start()
  local effect = env.service:claims(env.owner, 'keys', function(): bindings.Claim?
    error 'fixture failure'
  end)
  fixture.tap(env, 'lgui', 'g')
  expect.equal(#env.ran, 1, 'the chord runs')
  expect.truthy(#env.native.events.reported > 0, 'and the failure is reported')
  effect:dispose()
  env.service
    :claims(env.owner, 'keys', function(): bindings.Claim?
      return 'host'
    end)
    :dispose()
  fixture.tap(env, 'lgui', 'g')
  expect.equal(#env.ran, 2, 'after the owner withdraws')
  env.session:close()
end)

test('a button or a wheel step that no gesture takes is swallowed with its release, and disarms', function()
  local env = fixture.start()
  local seen: { string } = {}
  local observed = env.session:observe(frame.capability)
  assert(observed.service):onMouse(assert(observed.context), {
    run = function(event: frame.HostMouseEvent): ()
      table.insert(seen, event.kind)
    end,
  })
  fixture.tap(env, 'lgui', 'space')
  lovr.mousepressed(0, 0, 3)
  expect.falsy(env.service:armed(), 'the middle button is unbound')
  lovr.mousereleased(0, 0, 3)
  fixture.tap(env, 'lgui', 'space')
  lovr.wheelmoved(0, 1)
  expect.equal(#seen, 0, 'no handler sees them')
  lovr.mousepressed(0, 0, 3)
  expect.equal(table.concat(seen, ' '), 'press', 'the next press is the target again')
  env.session:close()
end)

test('a bound press keeps lunette armed until its release', function()
  local env = fixture.start()
  fixture.tap(env, 'lgui', 'space')
  lovr.mousepressed(0, 0, 1)
  fixture.update(env)
  expect.truthy(env.service:armed(), 'during the gesture')
  lovr.wheelmoved(0, 1)
  expect.truthy(env.service:armed(), 'the wheel belongs to the gesture')
  lovr.mousereleased(0, 0, 1)
  expect.truthy(env.service:armed(), 'the pointing of this update still sees a quick click armed')
  fixture.update(env)
  expect.falsy(env.service:armed(), 'and then it ends')
  env.session:close()
end)

test('a held leader stays armed through its uses, and listeners hear each change', function()
  local env = fixture.start()
  local heard: { string } = {}
  env.service:onArmed(env.owner, {
    run = function(armed: boolean): ()
      table.insert(heard, tostring(armed))
    end,
  })
  fixture.down(env, 'lgui')
  fixture.down(env, 'space')
  fixture.tap(env, 'g')
  fixture.tap(env, 'q')
  fixture.tap(env, 'g')
  expect.equal(table.concat(env.ran, ' '), 'g g', 'each chord runs')
  expect.equal(fixture.joined(env), '', 'and an unbound key is swallowed')
  fixture.up(env, 'space')
  expect.falsy(env.service:armed(), 'its release disarms once it was used')
  fixture.up(env, 'lgui')
  expect.equal(table.concat(heard, ' '), 'true false', 'one change each way')
  expect.equal(fixture.joined(env), '', 'and no Super tap follows')
  env.session:close()
end)

test('a plugin that spends the leader keeps it from arming, and one that raises does not', function()
  local env = fixture.start()
  local spends = true
  local effect = env.service:spendsLeader(env.owner, function(): boolean
    return spends
  end)
  fixture.tap(env, 'lgui', 'space')
  expect.falsy(env.service:armed(), 'the press is spent')
  fixture.tap(env, 'g')
  expect.equal(fixture.joined(env), 'g', 'the next key is delivered, and nothing of the leader is')
  spends = false
  fixture.tap(env, 'lgui', 'space')
  expect.truthy(env.service:armed(), 'the plugin leaves the next press')
  fixture.tap(env, 'escape')
  effect:dispose()
  env.service:spendsLeader(env.owner, function(): boolean
    error 'fixture failure'
  end)
  fixture.tap(env, 'lgui', 'space')
  expect.truthy(env.service:armed(), 'a failure spends nothing')
  expect.truthy(#env.native.events.reported > 0, 'and is reported')
  env.session:close()
end)

test('the end of capture disarms', function()
  local env = fixture.start()
  env.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  env.native.captureKey('lgui', 'press', { super = true })
  env.native.captureKey('space', 'press', { super = true })
  expect.truthy(env.service:armed(), 'armed')
  env.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'request' }
  expect.falsy(env.service:armed(), 'the keyboard went back to the host')
  env.session:close()
end)

test('the leader follows its setting', function()
  local env = fixture.start { leader = { key = 'f12', modifiers = {} } }
  fixture.tap(env, 'f12')
  expect.truthy(env.service:armed(), 'a key without modifiers')
  fixture.tap(env, 'escape')
  fixture.tap(env, 'lgui', 'space')
  expect.falsy(env.service:armed(), 'the default no longer arms')
  expect.equal(fixture.joined(env), 'space', 'and is an ordinary chord')
  env.session:close()
end)

return test
