local testing = require '@testing'
local deadline = require '../private/deadline'
local expect = testing.expect
local test = testing.suite()

test('frames before the limit accumulate their time without a failure', function()
  local elapsed, failure = deadline.advance(0, 0.25, 1)
  expect.equal(elapsed, 0.25, 'the first frame')
  expect.equal(failure, nil, 'no failure before the limit')
  elapsed, failure = deadline.advance(elapsed, 0.5, 1)
  expect.equal(elapsed, 0.75, 'the second frame')
  expect.equal(failure, nil, 'still no failure')
end)

test('the frame that reaches the limit answers the failure, naming the limit', function()
  local elapsed, failure = deadline.advance(0.75, 0.25, 1)
  expect.equal(elapsed, 1, 'the limit itself is reached')
  expect.truthy(failure, 'a failure at the limit')
  expect.truthy(
    string.find(failure or '', 'bindings reference: the reference was not written within 1 seconds', 1, true),
    'the failure names the limit'
  )
end)

test('one long frame past the limit fails at once', function()
  local _, failure = deadline.advance(0, 120, deadline.SECONDS)
  expect.truthy(failure, 'a stall in one frame')
end)

test('frames after the failure answer none, so the run reports and quits once', function()
  local elapsed, failure = deadline.advance(0, 2, 1)
  expect.truthy(failure, 'the first failure')
  local failures = 0
  for _ = 1, 3 do
    elapsed, failure = deadline.advance(elapsed, 0.5, 1)
    if failure then
      failures += 1
    end
  end
  expect.equal(failures, 0, 'no later failure')
end)

test('a zero, negative, or NaN step adds no time', function()
  for _, dt in { 0, -5, 0 / 0 } do
    local elapsed, failure = deadline.advance(0.5, dt, 1)
    expect.equal(elapsed, 0.5, `a step of {dt}`)
    expect.equal(failure, nil, `no failure from a step of {dt}`)
  end
end)

test('an infinite step reaches the limit', function()
  local _, failure = deadline.advance(0, math.huge, 1)
  expect.truthy(failure, 'an infinite frame fails')
end)

test('the shipped limit allows a run that boots in a few seconds', function()
  local elapsed, failure = 0, nil
  for _ = 1, 50 do
    elapsed, failure = deadline.advance(elapsed, 0.1, deadline.SECONDS)
    expect.equal(failure, nil, 'five seconds of frames do not fail')
  end
end)

return test
