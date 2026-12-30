-- Covers the claims on the keys: while they are lunette's, chords run without the leader and nothing else is delivered, and
-- the first claim in composition order decides.
local testing = require '@testing'
local bindings = require '@lunette-contracts/bindings'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

test("while the keys are lunette's, a chord runs and every other key, its text, and a tap are swallowed", function()
  local env = fixture.start()
  local claim: bindings.Claim? = 'lunette'
  local swallowed = 0
  env.service:claims(env.owner, 'keys', function(): bindings.Claim?
    return claim
  end)
  env.service:onSwallowed(env.owner, {
    run = function(): ()
      swallowed += 1
    end,
  })
  expect.equal(env.service:claimed 'keys', 'lunette', 'the service answers the claim')
  fixture.tap(env, 'lgui', 'g')
  expect.equal(table.concat(env.ran, ' '), 'g', 'the chord runs')
  expect.equal(swallowed, 0, 'and is not swallowed')
  fixture.down(env, 'a')
  lovr.textinput('a', 97)
  fixture.again(env, 'a')
  fixture.up(env, 'a')
  fixture.tap(env, 'lgui', '1')
  fixture.tap(env, 'lgui')
  fixture.tap(env, 'lctrl')
  expect.equal(fixture.joined(env) .. table.concat(env.texts), '', 'nothing else is delivered')
  expect.equal(swallowed, 2, 'the letter and the unbound chord are reported, and modifiers are not')
  fixture.tap(env, 'lgui', 'space')
  fixture.tap(env, 'lgui', 'space')
  expect.equal(fixture.joined(env), '', 'the leader pressed twice reaches nobody either')
  fixture.down(env, 'lgui')
  claim = nil
  fixture.tap(env, '1')
  fixture.up(env, 'lgui')
  expect.equal(fixture.joined(env), '1', 'a modifier from before is spent, and the next key is delivered')
  fixture.down(env, 'lgui')
  claim = 'lunette'
  fixture.up(env, 'lgui')
  expect.equal(fixture.joined(env), '1', 'a modifier withheld from a target becomes no tap')
  env.session:close()
end)

test('the first claim in order decides, and an answer that is no claim is reported', function()
  local env = fixture.start()
  local answers: { any } = { nil, 'host', 'lunette' }
  for index = 1, 3 do
    env.service:claims(env.owner, 'keys', function(): bindings.Claim?
      return answers[index]
    end)
  end
  expect.equal(env.service:claimed 'keys', 'host', 'the second, because the first makes none')
  answers[1] = 'nobody'
  expect.equal(env.service:claimed 'keys', 'host', 'a wrong answer counts as none')
  expect.truthy(#env.native.events.reported > 0, 'and is reported')
  env.session:close()
end)

test('no claim takes the mouse while it carries a payload', function()
  local env = fixture.start()
  env.service:claims(env.owner, 'mouse', function(): bindings.Claim?
    return 'host'
  end)
  expect.falsy(env.set:applies('gesture', 'keyboardMouse'), 'the gesture is the host')
  local effect = env.service:enter(env.owner, 'payload', { 'keyboardMouse' })
  expect.equal(env.service:claimed 'mouse', nil, 'the payload keeps the mouse')
  effect:dispose()
  expect.equal(env.service:claimed 'mouse', 'host', 'until it is dropped')
  env.session:close()
end)

return test
