-- The keyboard focus setting that waits for a click, on the shipped desktop.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

test('with the click rule the keys stay where the last click put them, and frames still take them', function()
  local f = physical.boot { settings = { ['desktop/keyboard-focus'] = { rule = 'click' } } }
  physical.focus(f, 'window')
  physical.point(f, 'other')
  physical.type(f, 'a')
  expect.equal(physical.received(f), 'window +a, window -a', 'the cursor alone moves no focus')
  physical.click(f)
  physical.settle(f)
  physical.type(f, 'b')
  expect.equal(physical.received(f), 'other +b, other -b', 'a click does')
  physical.settle(f)
  physical.edge(f, 'other')
  physical.type(f, 'c')
  expect.equal(physical.received(f), '', 'a frame takes the keys')
  physical.away(f)
  physical.type(f, 'd')
  expect.equal(physical.received(f), 'other +d, other -d', 'and gives them back')
  physical.close(f)
end)

return test
