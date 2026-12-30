-- Covers the reach of equal spacing: a panel takes part in a row's or a column's spacing only within the limit of the
-- longest gap, and a target centres between two panels only where its distances from them match within the limit.
local testing = require '@testing'
local alignment = require '@lunette-plugins/manipulation/alignment'
local support = require './support/panels'
local expect = testing.expect
local test = testing.suite()

local panel, position, kinds = support.panel, support.position, support.kinds
local NONE: alignment.View = {}

local function snapIn(scene: alignment.Scene, given: alignment.Panel): alignment.Snapped
  return alignment.snapIn(given, scene, NONE, support.FREE, support.TUNING)
end

test("a panel within the limit of the row's gap takes part in its spacing, and one beyond it does not", function()
  -- The row's gap runs from 0.5 to 0.7, so a panel beside it at 2.4 or at -1.2 repeats it.
  local scene = alignment.scene { panel(0, 0, -2), panel(1.2, 0, -2) }
  expect.near(position(snapIn(scene, panel(2.429, 0, -2)).pose).x, 2.4, 1e-5, 'a gap 0.029 longer on the right')
  expect.near(position(snapIn(scene, panel(-1.229, 0, -2)).pose).x, -1.2, 1e-5, 'a gap 0.029 longer on the left')
  local far = snapIn(scene, panel(2.431, 0, -2))
  expect.near(position(far.pose).x, 2.431, 1e-6, 'a gap 0.031 longer stays')
  expect.equal(kinds(far.guides).spacing, nil, 'and shows no spacing')
  expect.near(position(snapIn(scene, panel(-1.231, 0, -2)).pose).x, -1.231, 1e-6, 'on either side')
end)

test("a panel within the limit of the column's gap takes part in its spacing, and one beyond it does not", function()
  -- The column's gap runs from 0.25 to 0.45, so a panel over it at 1.4 or under it at -0.7 repeats it.
  local scene = alignment.scene { panel(0, 0, -2), panel(0, 0.7, -2) }
  expect.near(position(snapIn(scene, panel(0.1, 1.429, -2)).pose).y, 1.4, 1e-5, 'a gap 0.029 longer above')
  expect.near(position(snapIn(scene, panel(0.1, -0.729, -2)).pose).y, -0.7, 1e-5, 'a gap 0.029 longer below')
  expect.near(position(snapIn(scene, panel(0.1, 1.431, -2)).pose).y, 1.431, 1e-6, 'a gap 0.031 longer stays')
  expect.near(position(snapIn(scene, panel(0.1, -0.731, -2)).pose).y, -0.731, 1e-6, 'on either side')
end)

test('a panel centres between two others only where its distances from them match within the limit', function()
  -- The panels' facing edges are at 0.5 and 1.9, so a metre-wide panel centred between them is at 1.2.
  local scene = alignment.scene { panel(0, 0, -2), panel(2.4, 0, -2) }
  expect.near(position(snapIn(scene, panel(1.229, 0, -2)).pose).x, 1.2, 1e-5, 'nearer the right one')
  expect.near(position(snapIn(scene, panel(1.171, 0, -2)).pose).x, 1.2, 1e-5, 'nearer the left one')
  local far = snapIn(scene, panel(1.231, 0, -2))
  expect.near(position(far.pose).x, 1.231, 1e-6, 'a mismatch beyond the limit stays')
  expect.equal(kinds(far.guides).spacing, nil, 'and shows no spacing')
  expect.near(position(snapIn(scene, panel(1.169, 0, -2)).pose).x, 1.169, 1e-6, 'on either side')
end)

test('a panel far along the row takes no part in centring between the others', function()
  local near = { panel(0, 0, -2), panel(2.4, 0, -2) }
  local beside = alignment.snapIn(panel(1.21, 0, -2), alignment.scene(near), NONE, support.FREE, support.TUNING)
  local far = { near[1], near[2], panel(8, 0, -2) }
  local along = alignment.snapIn(panel(1.21, 0, -2), alignment.scene(far), NONE, support.FREE, support.TUNING)
  expect.near(position(along.pose).x, 1.2, 1e-5, 'the panel centres between the near two')
  expect.equal(kinds(along.guides).spacing, kinds(beside.guides).spacing, 'with only their spacing guides')
end)

return test
