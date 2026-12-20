local testing = require '@testing'
local doubleTap = require '../private/double-tap'
local expect = testing.expect
local test = testing.suite()

-- A gesture whose button has been seen released.
local function released(): doubleTap.DoubleTap
  local state = doubleTap.new()
  doubleTap.step(state, false, 0.01)
  return state
end

test('a second tap within the window fires once, and a third starts a new pair', function()
  local state = released()
  expect.falsy(doubleTap.step(state, true, 0.01), 'the first tap')
  expect.falsy(doubleTap.step(state, false, 0.1), 'its release')
  expect.truthy(doubleTap.step(state, true, 0.1), 'the second tap')
  expect.falsy(doubleTap.step(state, true, 0.1), 'holding the second tap')
  expect.falsy(doubleTap.step(state, false, 0.1), 'its release')
  expect.falsy(doubleTap.step(state, true, 0.1), 'a third tap')
end)

test('a tap after the window is a first tap', function()
  local state = released()
  doubleTap.step(state, true, 0.01)
  doubleTap.step(state, false, 0.1)
  expect.falsy(doubleTap.step(state, true, doubleTap.WINDOW), 'a late tap')
  doubleTap.step(state, false, 0.1)
  expect.truthy(doubleTap.step(state, true, 0.1), 'which pairs with the next')
end)

test('a button held from the start is not a tap', function()
  local state = doubleTap.new()
  expect.falsy(doubleTap.step(state, true, 0.1), 'the held button')
  doubleTap.step(state, false, 0.1)
  expect.falsy(doubleTap.step(state, true, 0.1), 'the first tap after it')
end)

test('a reset forgets an unpaired tap and does not count a press held across it', function()
  local state = released()
  doubleTap.step(state, true, 0.01)
  doubleTap.step(state, false, 0.1)
  doubleTap.reset(state, false)
  expect.falsy(doubleTap.step(state, true, 0.1), 'the tap before the reset does not pair')
  doubleTap.step(state, false, 0.1)
  doubleTap.reset(state, true)
  expect.falsy(doubleTap.step(state, true, 0.1), 'a press held across the reset is not a tap')
  doubleTap.step(state, false, 0.1)
  expect.falsy(doubleTap.step(state, true, 0.1), 'the first tap after it')
  doubleTap.step(state, false, 0.1)
  expect.truthy(doubleTap.step(state, true, 0.1), 'pairs with the next')
end)

return test
