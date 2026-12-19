local testing = require '@testing'
local fixture = require './support/protocol'
local expect = testing.expect
local test = testing.suite()

test('tracking loss cancels captures and ignores held buttons until all are released', function()
  local f = fixture()
  local pointer, target = f:pointer(), f:surface 'plate'
  f:update(pointer, { target }, { buttons = { left = true, right = true } })
  pointer:withdraw()
  expect.equal(#f:matching('release', pointer, target), 0, 'tracking loss is not release')
  local cancelled = f:matching('cancel', pointer, target)
  expect.equal(#cancelled, 2, 'both active buttons cancel')
  expect.equal(cancelled[1].reason, 'tracking-loss', 'the cancellation reason')
  f:update(pointer, { target }, { buttons = { left = true, middle = true } })
  f:update(pointer, { target }, { buttons = { middle = true } })
  expect.equal(#f:matching('press', pointer, target), 2, 'reacquisition cannot create held-button presses')
  f:update(pointer, { target })
  f:update(pointer, { target }, { buttons = { left = true } })
  expect.equal(#f:matching('press', pointer, target), 3, 'a fresh press after all-up resumes delivery')
  f:close()
end)

return test
