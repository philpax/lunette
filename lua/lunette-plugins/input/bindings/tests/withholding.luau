-- Covers when the broker withholds a pressed modifier, and what becomes of it: bound and unbound chords, taps, repeats,
-- mouse gestures, the text typed with it, and the end of its source. Physical delivery presses the modifiers that the
-- user holds before an unbound key, so the broker forwards only taps.
local testing = require '@testing'
local expect = testing.expect
local fixture = require './support/fixture'

local test = testing.suite()

test('a bound chord is lunette whole, and its repeats run nothing', function()
  local env = fixture.start()
  fixture.down(env, 'lgui')
  fixture.down(env, 'g')
  fixture.again(env, 'g')
  fixture.up(env, 'g')
  fixture.up(env, 'lgui')
  expect.equal(table.concat(env.ran, ' '), 'g', 'the chord runs once')
  expect.equal(fixture.joined(env), '', 'and no part of it reaches delivery')
  env.session:close()
end)

test('modifiers released alone reach delivery as taps, in the order they were pressed', function()
  local env = fixture.start()
  fixture.down(env, 'lgui')
  fixture.down(env, 'lshift')
  expect.equal(fixture.joined(env), '', 'both may begin a chord')
  fixture.up(env, 'lshift')
  expect.equal(fixture.joined(env), 'lgui lshift', 'the first release shows that they do not')
  fixture.up(env, 'lgui')
  expect.equal(fixture.joined(env), 'lgui lshift', 'and each goes once')
  env.session:close()
end)

test('a modifier that an unbound key or a click used is no tap', function()
  local env = fixture.start()
  fixture.tap(env, 'lgui', 'q')
  expect.equal(fixture.joined(env), 'q', 'delivery presses Super itself, because the user holds it')
  fixture.down(env, 'lgui')
  lovr.mousepressed(0, 0, 2)
  lovr.mousereleased(0, 0, 2)
  fixture.up(env, 'lgui')
  expect.equal(fixture.joined(env), 'q', 'an unbound mouse gesture')
  fixture.down(env, 'lgui')
  lovr.mousepressed(0, 0, 1)
  lovr.mousereleased(0, 0, 1)
  fixture.up(env, 'lgui')
  expect.equal(fixture.joined(env), 'q', 'a bound one')
  env.session:close()
end)

test('Ctrl and Shift reach delivery at once, because an application may read them alone', function()
  local env = fixture.start()
  env.service:enter(env.owner, 'selection', { 'keyboardMouse' })
  fixture.down(env, 'lctrl')
  expect.equal(fixture.joined(env), 'lctrl', 'although Ctrl+K is bound with a selection')
  fixture.down(env, 'k')
  expect.equal(table.concat(env.ran, ' '), 'k', 'which still runs')
  fixture.up(env, 'k')
  fixture.up(env, 'lctrl')
  fixture.tap(env, 'lshift', 'a')
  fixture.tap(env, 'lalt', 'ralt')
  expect.equal(fixture.joined(env), 'lctrl lshift a lalt ralt', 'Shift, and an Alt that begins no chord')
  env.session:close()
end)

test('text typed around a withheld modifier reaches delivery, and the text of a bound chord does not', function()
  local env = fixture.start()
  fixture.down(env, 'a')
  fixture.down(env, 'lgui')
  lovr.textinput('a', 97)
  expect.equal(table.concat(env.texts, ' '), 'a', 'a modifier types nothing itself')
  fixture.down(env, 'g')
  lovr.textinput('g', 103)
  expect.equal(table.concat(env.texts, ' '), 'a', 'the chord consumes its text')
  env.session:close()
end)

test('a modifier withheld when capture ends reaches delivery in no part', function()
  local env = fixture.start()
  env.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  env.native.captureKey('lgui', 'press', { super = true })
  env.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'request' }
  fixture.update(env)
  expect.equal(fixture.joined(env), '', 'the user pressed it to end capture')
  env.session:close()
end)

return test
