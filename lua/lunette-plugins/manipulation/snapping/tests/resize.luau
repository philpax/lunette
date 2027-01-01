-- Covers drags that move edges: alignment snaps the edge a resize moves to another panel's edge or centre and draws its
-- guide while the opposite edge stays in place, and leaves an edge the drag does not move. Increment snapping rounds the
-- change of content size in its place, and the width of a scale that keeps a corner in place.
local testing = require '@testing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

test("a resize drag snaps the edge it moves to a neighbour's edge, with a guide", function()
  local f = fixture()
  -- The neighbour's left edge is at x = 1.5, a metre to the right of the resized panel's right edge at its start.
  f:panel('neighbour', 2, 0, -2)
  local resized = f:resizable('resized', 0, 0, -2)
  local control = f:resize(resized, f:pointer 'mouse', { horizontal = 'right' })
  -- From the left edge at x = -0.5, the right edge reaches 1.495 at a width of 1.995 metres.
  control:propose { contentSize = { width = 1995, height = 500 } }
  expect.near(resized.width, 2, 1e-4, "the moved edge meets the neighbour's left edge")
  expect.near((resized.pose:getPosition()), 0.5, 1e-4, 'and the left edge stays in place')
  expect.near(resized.height, 0.5, 1e-9, 'the height the drag does not move stays')
  expect.truthy(#f:guides() > 0, 'the alignment draws a guide')
  control:propose { contentSize = { width = 1995, height = 520 } }
  expect.near(resized.height, 0.52, 1e-9, 'an edge the drag does not move is not snapped')
  control:commit()
  f:close()
end)

test('increment snapping rounds the change of content size in place of alignment', function()
  local f = fixture()
  f:panel('neighbour', 2, 0, -2)
  local resized = f:resizable('resized', 0, 0, -2)
  local control = f:resize(resized, f:pointer 'mouse', { horizontal = 'right', vertical = 'bottom' })
  f:keys { 'lctrl' }
  control:propose { contentSize = { width = 1990, height = 539 } }
  expect.equal(resized.contentWidth, 1000 + 16 * 62, 'the width changes by whole steps from the start')
  expect.equal(resized.contentHeight, 500 + 16 * 2, 'and so does the height')
  local x, y = resized.pose:getPosition()
  expect.near(x - resized.width / 2, -0.5, 1e-6, 'the left edge stays in place at the rounded size')
  expect.near(y + resized.height / 2, 0.25, 1e-6, 'and so does the top edge')
  expect.equal(#f:guides(), 0, 'rounding draws no alignment guide')
  control:commit()
  f:close()
end)

test('a scale that keeps a corner rounds its width by increments, and aligns with nothing', function()
  local f = fixture()
  f:panel('neighbour', 2, 0, -2)
  local scaled = f:panel('scaled', 0, 0, -2)
  local control = f:resize(scaled, f:pointer 'mouse', { horizontal = 'right', vertical = 'bottom' })
  -- The right edge comes within reach of the neighbour's left edge at x = 1.5.
  control:propose { scale = 1.995 }
  expect.equal(scaled.width, 1.995, 'a scale does not align')
  expect.equal(#f:guides(), 0, 'and draws no guide')
  f:keys { 'lctrl' }
  control:propose { scale = 1.43 }
  local steps = (scaled.width - 1) / 0.05
  expect.near(steps, math.round(steps), 1e-6, 'the width changes by whole steps')
  expect.truthy(scaled.width ~= 1.43, 'which the proposal did not')
  local x, y = scaled.pose:getPosition()
  expect.near(x - scaled.width / 2, -0.5, 1e-6, 'the left edge stays in place at the rounded width')
  expect.near(y + scaled.height / 2, 0.25, 1e-6, 'and so does the top edge')
  control:cancel 'user'
  expect.equal(scaled.width, 1, 'a cancellation restores the width')
  expect.near((scaled.pose:getPosition()), 0, 0, 'and the exact place')
  f:close()
end)

return test
