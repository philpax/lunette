-- Covers equal spacing: a panel beside a row repeats the row's gap, a panel between two others centres itself, and a
-- panel over a column repeats the column's gap.
local testing = require '@testing'
local alignment = require '@lunette-plugins/manipulation/alignment'
local support = require './support/panels'
local expect = testing.expect
local test = testing.suite()

local panel, position, kinds = support.panel, support.position, support.kinds
local NONE: alignment.View = {}

test("a panel beside a row repeats the row's gap", function()
  -- The row's gap runs from 0.5 to 0.7, and the panel's left edge starts 0.21 past the row's last edge at 1.7.
  local row = { panel(0, 0, -2), panel(1.2, 0, -2) }
  local snapped = alignment.snap(panel(2.41, 0, -2), row, NONE, support.FREE, support.TUNING)
  expect.near(position(snapped.pose).x, 2.4, 1e-5, 'the gap repeats')
  expect.equal(kinds(snapped.guides).spacing, 2, 'both gaps have a guide')
end)

test('a panel between two others centres itself between them', function()
  local snapped =
    alignment.snap(panel(1.21, 0, -2), { panel(0, 0, -2), panel(2.4, 0, -2) }, NONE, support.FREE, support.TUNING)
  expect.near(position(snapped.pose).x, 1.2, 1e-5, 'the gaps on both sides are equal')
  expect.equal(kinds(snapped.guides).spacing, 2, 'both gaps have a guide')
end)

test("a panel over a column repeats the column's gap", function()
  -- The column's gap runs from 0.25 to 0.45, and the panel's bottom starts 0.21 over the column's top at 0.95.
  local column = { panel(0, 0, -2), panel(0, 0.7, -2) }
  local snapped = alignment.snap(panel(0.1, 1.41, -2), column, NONE, support.FREE, support.TUNING)
  expect.near(position(snapped.pose).y, 1.4, 1e-5, 'the gap repeats')
  expect.truthy(kinds(snapped.guides).spacing, 'the gaps have guides')
end)

return test
