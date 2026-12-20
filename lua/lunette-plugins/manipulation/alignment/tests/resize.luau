-- Covers resize alignment: a moved side edge meets the edges and centres of a coplanar panel, a moved top or bottom
-- edge meets them along the frame's up, an edge the resize does not move stays, nothing beyond the reach of a snap
-- changes the size, and a curved panel's edge lands on its value along its arc.
local testing = require '@testing'
local alignment = require '@lunette-plugins/manipulation/alignment'
local support = require './support/panels'
local expect = testing.expect
local test = testing.suite()

local panel = support.panel

-- A resized panel centred at the origin's left, a metre wide and half a metre high before the resize.
local function resized(width: number, height: number): alignment.Panel
  local given = panel(-1, 0, -2)
  return { pose = given.pose, width = width, height = height, curve = 0, curveAxis = 0 }
end

test("a moved side edge meets a coplanar panel's edge, and a guide shows it", function()
  -- The other panel's left edge is at x = 0.5, and the resized panel's right edge is at -1 + 3.02 / 2 = 0.51.
  local scene = alignment.scene { panel(1, 0, -2) }
  local snapped = alignment.resize(resized(3.02, 0.5), scene, { horizontal = 'right' }, support.TUNING)
  expect.near(snapped.width, 3, 1e-4, "the right edge meets the other's left edge")
  expect.equal(snapped.height, 0.5, 'the height the resize does not move stays')
  expect.truthy(support.kinds(snapped.guides).edge, 'the alignment has a guide')
end)

test("a moved bottom edge meets another panel's centre along the frame's up", function()
  -- The other panel's centre is at y = -0.3, and the resized panel's bottom edge is at -0.62 / 2 = -0.31.
  local scene = alignment.scene { panel(1, -0.3, -2.5, 0.4) }
  local snapped = alignment.resize(resized(1, 0.62), scene, { vertical = 'bottom' }, support.TUNING)
  expect.near(snapped.height, 0.6, 1e-4, "the bottom edge meets the other's centre, though the panels face apart")
  expect.equal(snapped.width, 1, 'the width stays')
end)

test('a resize beyond the reach of a snap keeps its size, and a facing-apart panel has no side edge to meet', function()
  local scene = alignment.scene { panel(1, 0, -2) }
  local far = alignment.resize(resized(3.2, 0.5), scene, { horizontal = 'right' }, support.TUNING)
  expect.equal(far.width, 3.2, 'the edge is too far to snap')
  expect.equal(#far.guides, 0, 'and has no guide')
  local turned = alignment.scene { panel(1, 0, -2, 0.5) }
  local apart = alignment.resize(resized(3.02, 0.5), turned, { horizontal = 'right' }, support.TUNING)
  expect.equal(apart.width, 3.02, 'a side edge aligns only within a shared plane')
end)

test('a panel curved about its horizontal finds the height that puts its edge on the value along its arc', function()
  -- Bent about its horizontal, the panel's top edge rises as the sine of half its arc, so it is at 0.3 metres up when
  -- the height is four times the arcsine of 0.15.
  local target: alignment.Panel = {
    pose = lovr.math.newMat4():translate(0, 0, -2),
    width = 1,
    height = 0.62,
    curve = 0.5,
    curveAxis = math.pi / 2,
  }
  local scene = alignment.scene { panel(2, 0.3, -2) }
  local snapped = alignment.resize(target, scene, { vertical = 'top' }, support.TUNING)
  expect.near(snapped.height, 4 * math.asin(0.15), 1e-4, "the top edge meets the other's centre along the frame's up")
end)

return test
