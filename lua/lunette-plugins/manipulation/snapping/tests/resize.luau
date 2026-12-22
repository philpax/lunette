-- Covers resize drags: alignment snaps the edge a drag moves to another panel's edge or centre and draws its guide,
-- leaves an edge the drag does not move, and increment snapping rounds the change of content size in its place.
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
  -- Growing about its centre, the right edge reaches 1.495 at a width of 2.99 metres.
  control:propose { contentSize = { width = 2990, height = 500 } }
  expect.near(resized.width, 3, 1e-3, "the moved edge meets the neighbour's left edge")
  expect.near(resized.height, 0.5, 1e-9, 'the height the drag does not move stays')
  expect.truthy(#f:guides() > 0, 'the alignment draws a guide')
  control:propose { contentSize = { width = 2990, height = 520 } }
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
  control:propose { contentSize = { width = 2980, height = 539 } }
  expect.equal(resized.contentWidth, 1000 + 16 * 124, 'the width changes by whole steps from the start')
  expect.equal(resized.contentHeight, 500 + 16 * 2, 'and so does the height')
  expect.equal(#f:guides(), 0, 'rounding draws no alignment guide')
  control:commit()
  f:close()
end)

return test
