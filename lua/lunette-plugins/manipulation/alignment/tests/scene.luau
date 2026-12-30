-- Covers scenes: snapping in a scene answers what snapping among its panels answers, proposal after proposal, a scene
-- keeps the geometry that its panels had when it was built, and it holds no panel.
local testing = require '@testing'
local alignment = require '@lunette-plugins/manipulation/alignment'
local support = require './support/panels'
local expect = testing.expect
local test = testing.suite()

local panel, position, kinds = support.panel, support.position, support.kinds
local NONE: alignment.View = {}

test('every proposal snaps in a scene as it snaps among the panels', function()
  local row = { panel(0, 0, -2), panel(1.2, 0, -2) }
  local scene = alignment.scene(row)
  for _, x in { 2.41, 2.39, -1.21, 0.62, 5 } do
    local proposal = panel(x, 0.01, -2.01)
    local inScene = alignment.snapIn(proposal, scene, NONE, support.FREE, support.TUNING)
    local among = alignment.snap(proposal, row, NONE, support.FREE, support.TUNING)
    local wanted = { among.pose:unpack(true) }
    for index, value in { inScene.pose:unpack(true) } do
      expect.equal(value, wanted[index], 'the pose at ' .. x)
    end
    expect.equal(#inScene.guides, #among.guides, 'the guides at ' .. x)
  end
end)

test('a scene keeps the place that a panel had when it was built', function()
  local other = panel(0, 0, -2)
  local scene = alignment.scene { other }
  local proposal = panel(2, 0.01, -2)
  expect.near(position(alignment.snapIn(proposal, scene, NONE, support.FREE, support.TUNING).pose).y, 0, 1e-5, 'built')
  other.pose:set(lovr.math.newMat4():translate(0, 0.02, -2))
  local kept = alignment.snapIn(proposal, scene, NONE, support.FREE, support.TUNING)
  expect.near(position(kept.pose).y, 0, 1e-5, 'the moved panel keeps its place in the scene')
  local rebuilt = alignment.snapIn(proposal, alignment.scene { other }, NONE, support.FREE, support.TUNING)
  expect.near(position(rebuilt.pose).y, 0.02, 1e-5, 'a new scene sees where it is now')
end)

test('a scene holds no panel', function()
  local held = setmetatable({}, { __mode = 'v' })
  local function build(): alignment.Scene
    local row = { panel(0, 0, -2), panel(1.2, 0, -2) }
    held[1], held[2], held[3] = row[1], row[2], row[1].pose
    return alignment.scene(row)
  end
  local scene = build()
  collectgarbage 'collect'
  expect.equal(next(held), nil, 'the panels and their poses are collected')
  local snapped = alignment.snapIn(panel(2.41, 0, -2), scene, NONE, support.FREE, support.TUNING)
  expect.near(position(snapped.pose).x, 2.4, 1e-5, "while the scene still repeats the row's gap")
  expect.equal(kinds(snapped.guides).spacing, 2, 'and shows it')
end)

return test
