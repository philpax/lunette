-- Covers resize alignment: a moved side edge meets the edges and centres of a coplanar panel while the opposite edge stays
-- in place, a moved top or bottom edge meets them along the frame's up, an edge the resize does not move stays, nothing
-- beyond the reach of a snap changes the size, and a curved panel's edge lands on its value along its arc.
local testing = require '@testing'
local alignment = require '@lunette-plugins/manipulation/alignment'
local support = require './support/panels'
local expect = testing.expect
local test = testing.suite()

local panel = support.panel

-- The resized panel at its start, a metre wide and half a metre high, from x = -1.5 to x = -0.5.
local START = panel(-1, 0, -2)

test("a moved side edge meets a coplanar panel's edge, and a guide shows it", function()
  -- The other panel's left edge is at x = 0.5, and the resized panel's right edge is at -1.5 + 2.01 = 0.51.
  local scene = alignment.scene { panel(1, 0, -2) }
  local snapped = alignment.resize(START, 2.01, 0.5, scene, { horizontal = 'right' }, support.TUNING)
  expect.near(snapped.width, 2, 1e-4, "the right edge meets the other's left edge")
  expect.equal(snapped.height, 0.5, 'the height the resize does not move stays')
  expect.truthy(support.kinds(snapped.guides).edge, 'the alignment has a guide')
end)

test("a moved left edge meets a panel on its left from the panel's right edge", function()
  -- The other panel's right edge is at x = -2.5, and the resized panel's left edge is at -0.5 - 1.99 = -2.49.
  local scene = alignment.scene { panel(-3, 0, -2) }
  local snapped = alignment.resize(START, 1.99, 0.5, scene, { horizontal = 'left' }, support.TUNING)
  expect.near(snapped.width, 2, 1e-4, "the left edge meets the other's right edge")
  -- The still right edge is on another panel's edge, which is not what the resize moves.
  local still = alignment.scene { panel(0, 0, -2) }
  local kept = alignment.resize(START, 1.2, 0.5, still, { horizontal = 'left' }, support.TUNING)
  expect.equal(kept.width, 1.2, 'the edge that stays in place pulls nothing')
  expect.equal(#kept.guides, 0, 'and has no guide')
end)

test("a moved bottom edge meets another panel's centre along the frame's up", function()
  -- The other panel's centre is at y = -0.3, and the resized panel's bottom edge is at 0.25 - 0.56 = -0.31.
  local scene = alignment.scene { panel(1, -0.3, -2.5, 0.4) }
  local snapped = alignment.resize(START, 1, 0.56, scene, { vertical = 'bottom' }, support.TUNING)
  expect.near(snapped.height, 0.55, 1e-4, "the bottom edge meets the other's centre, though the panels face apart")
  expect.equal(snapped.width, 1, 'the width stays')
end)

test('a moved corner meets a value with each of its edges', function()
  local scene = alignment.scene { panel(1, -0.3, -2) }
  local edges: alignment.Edges = { horizontal = 'right', vertical = 'bottom' }
  local snapped = alignment.resize(START, 2.01, 0.81, scene, edges, support.TUNING)
  expect.near(snapped.width, 2, 1e-4, "the right edge meets the other's left edge")
  expect.near(snapped.height, 0.8, 1e-4, "and the bottom edge the other's bottom edge")
end)

test('a resize beyond the reach of a snap keeps its size, and a facing-apart panel has no side edge to meet', function()
  local scene = alignment.scene { panel(1, 0, -2) }
  local far = alignment.resize(START, 2.2, 0.5, scene, { horizontal = 'right' }, support.TUNING)
  expect.equal(far.width, 2.2, 'the edge is too far to snap')
  expect.equal(#far.guides, 0, 'and has no guide')
  local turned = alignment.scene { panel(1, 0, -2, 0.5) }
  local apart = alignment.resize(START, 2.01, 0.5, turned, { horizontal = 'right' }, support.TUNING)
  expect.equal(apart.width, 2.01, 'a side edge aligns only within a shared plane')
end)

test('a panel curved about its horizontal finds the height that puts its edge on the value along its arc', function()
  -- Bent about its horizontal with a radius of two metres, the panel's top edge slides up the cylinder that the panel has
  -- at its start, whose centre line is at the start's centre. The edge is at 0.3 metres up at an arc of twice the arcsine
  -- of 0.15 above that line, and the bottom edge stays half the start's height below it.
  local target: alignment.Panel = {
    pose = lovr.math.newMat4():translate(0, 0, -2),
    width = 1,
    height = 0.62,
    curve = 0.5,
    curveAxis = math.pi / 2,
  }
  local scene = alignment.scene { panel(2, 0.3, -2) }
  local snapped = alignment.resize(target, 1, 0.62, scene, { vertical = 'top' }, support.TUNING)
  local height = 0.31 + 2 * math.asin(0.15)
  expect.near(snapped.height, height, 1e-4, "the top edge meets the other's centre along the frame's up")
end)

return test
