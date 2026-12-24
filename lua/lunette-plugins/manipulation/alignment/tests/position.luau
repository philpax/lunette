-- Covers position alignment: edges and centres along the frame's up and in a shared plane, coplanarity of flat panels,
-- a shared cylinder of curved panels, touching side edges on an arc, the reach of a snap, and the subspace a snap
-- moves within.
local testing = require '@testing'
local alignment = require '@lunette-plugins/manipulation/alignment'
local support = require './support/panels'
local expect = testing.expect
local test = testing.suite()

local panel, position, kinds = support.panel, support.position, support.kinds
local NONE: alignment.View = {}

test('a panel beside another snaps to its height, and every aligned edge and centre has a guide', function()
  local snapped = alignment.snap(panel(2, 0.01, -2), { panel(0, 0, -2) }, NONE, support.FREE, support.TUNING)
  expect.near(position(snapped.pose).y, 0, 1e-5, 'the centres share a height')
  local found = kinds(snapped.guides)
  expect.truthy(found.centre, 'the centres have a guide')
  expect.truthy(found.edge, 'the tops and bottoms have guides')
  expect.truthy(found.plane, 'the shared plane has a guide')
end)

test("a panel in another's plane snaps its edge to the other's edge", function()
  local snapped = alignment.snap(panel(1.01, 0.2, -2), { panel(0, 0, -2) }, NONE, support.FREE, support.TUNING)
  local at = position(snapped.pose)
  expect.near(at.x, 1, 1e-5, "the left edge meets the other's right edge")
  expect.near(at.y, 0.2, 1e-5, 'no height is within reach')
end)

test("a parallel panel near another's plane snaps into it, turning onto its heading first", function()
  local snapped = alignment.snap(panel(2, 0.3, -1.99, 0.02), { panel(0, 0, -2) }, NONE, support.FREE, support.TUNING)
  expect.near(position(snapped.pose).z, -2, 1e-5, 'the panel moves into the plane')
  expect.near((support.angles(snapped.pose)), 0, 1e-5, "the panel turns onto the other's heading")
  expect.truthy(kinds(snapped.guides).plane, 'the plane has a guide')
end)

test('nothing beyond the reach of a snap moves the panel', function()
  local given = panel(2, 0.3, -1.9, 0.2)
  local snapped = alignment.snap(given, { panel(0, 0, -2) }, NONE, support.FREE, support.TUNING)
  expect.near(vector.magnitude(position(snapped.pose) - position(given.pose)), 0, 1e-6, 'the position stays')
  expect.near((support.angles(snapped.pose)), 0.2, 1e-5, 'the heading stays')
end)

test('curved panels share a plane when they share a bend axis and radius', function()
  local other = support.curved(lovr.math.newMat4():translate(0, 0, -2), 0.5)
  local near = support.curved(lovr.math.newMat4():rotate(0.6, 0, 1, 0):translate(0, 0, -2.01), 0.5)
  local snapped = alignment.snap(near, { other }, NONE, support.FREE, support.TUNING)
  local at = position(snapped.pose)
  expect.near(vector.magnitude(vector.pack(at.x, 0, at.z)), 2, 1e-4, 'the panel moves onto the shared cylinder')
  expect.truthy(kinds(snapped.guides).plane, 'the shared cylinder has a guide')

  local wider = support.curved(lovr.math.newMat4():rotate(0.6, 0, 1, 0):translate(0, 0, -2.01), 0.4)
  local apart = alignment.snap(wider, { other }, NONE, support.FREE, support.TUNING)
  expect.near(position(apart.pose).z, position(wider.pose).z, 1e-6, 'another radius shares no cylinder')
end)

test('panels on an arc snap their side edges together', function()
  -- Both face the origin at two metres, so their side edges lie on one circle, and the right panel's left edge stops
  -- just short of the other's right edge.
  local turn = 2 * math.atan(0.25) + 0.004
  local right = support.at(lovr.math.newMat4():rotate(-turn, 0, 1, 0):translate(0, 0, -2))
  local snapped = alignment.snap(right, { panel(0, 0, -2) }, NONE, support.FREE, support.TUNING)
  local left = snapped.pose:mul(vector.pack(-0.5, 0, 0))
  expect.near(vector.magnitude(left - vector.pack(0.5, 0, -2)), 0, 1e-4, 'the edges touch')
  expect.truthy(kinds(snapped.guides).edge, 'the touching edges have a guide')
end)

test('a snap moves only along the directions that the subspace leaves free', function()
  local given = panel(1.01, 0.01, -2)
  local alongX = { translation = { support.X }, rotation = support.FREE.rotation }
  local snapped = alignment.snap(given, { panel(0, 0, -2) }, NONE, alongX, support.TUNING)
  local at = position(snapped.pose)
  expect.near(at.x, 1, 1e-5, 'the edge snaps along the free axis')
  expect.near(at.y, 0.01, 1e-6, 'the height cannot change')

  local diagonal = vector.normalize(vector.pack(1, 1, 0))
  local slanted = alignment.snap(
    panel(2, 0.01, -2),
    { panel(0, 0, -2) },
    NONE,
    { translation = { diagonal }, rotation = support.FREE.rotation },
    support.TUNING
  )
  local moved = position(slanted.pose) - vector.pack(2, 0.01, -2)
  expect.near(position(slanted.pose).y, 0, 1e-5, 'a slanted axis still reaches the height')
  expect.near(vector.magnitude(vector.cross(moved, diagonal)), 0, 1e-6, 'by moving along the axis')

  local fixed = alignment.snap(given, { panel(0, 0, -2) }, NONE, { translation = {}, rotation = {} }, support.TUNING)
  expect.near(vector.magnitude(position(fixed.pose) - position(given.pose)), 0, 1e-6, 'a fixed position stays')
end)

test('beyond the hold a snap pulls more weakly, so a panel slides through it without a jump', function()
  local soft: alignment.Tuning = { distance = 0.03, angle = math.rad(3), hold = 0.5, near = 100 }
  local others = { panel(0, 0, -2) }
  local function heightAt(y: number): number
    return position(alignment.snap(panel(2, y, -2), others, NONE, support.FREE, soft).pose).y
  end
  expect.near(heightAt(0.014), 0, 1e-5, 'within the hold the panel is aligned')
  expect.near(heightAt(0.031), 0.031, 1e-6, 'beyond the reach it stays')
  local last = heightAt(-0.05)
  for step = -49, 50 do
    local now = heightAt(step / 1000)
    expect.truthy(now >= last - 1e-6 and now - last < 2.1e-3, 'each millimetre moves the panel two at most')
    last = now
  end
end)

test('two alignments closer than their reaches share the space between them', function()
  local soft: alignment.Tuning = { distance = 0.03, angle = math.rad(3), hold = 0.5, near = 100 }
  -- The two panels' heights differ by two centimetres, less than the reach of either.
  local others = { panel(0, 0, -2, 0.3), panel(2.4, 0.02, -2, -0.3) }
  local last = -math.huge
  for step = -40, 60 do
    local snapped = alignment.snap(panel(1.2, step / 1000, -1), others, NONE, support.FREE, soft)
    local now = position(snapped.pose).y
    expect.truthy(now - last < 3e-3 or step == -40, 'the panel crosses from one to the other without a jump')
    last = now
  end
end)

test('only panels near the target align with it', function()
  local near: alignment.Tuning = { distance = 0.03, angle = math.rad(3), hold = 1, near = 0.3 }
  local function heightBeside(gap: number): number
    local snapped = alignment.snap(panel(1 + gap, 0.01, -2), { panel(0, 0, -2) }, NONE, support.FREE, near)
    return position(snapped.pose).y
  end
  expect.near(heightBeside(0.1), 0, 1e-5, 'a panel beside it does')
  expect.near(heightBeside(0.31), 0.01, 1e-6, 'one across the room does not')
end)

return test
