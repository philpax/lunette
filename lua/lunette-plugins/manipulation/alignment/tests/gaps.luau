-- Covers the gaps that equal spacing repeats: each panel keeps the gap to its nearest neighbour on each side, and a
-- target centred between its nearest panels has equal gaps to both, over random rows of panels.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local shape = require '../private/shape'
local gaps = require '../private/gaps'
local alignments = require '../private/alignments'
local spacing = require '../private/spacing'
local expect = testing.expect
local test = testing.suite()

type Shape = shape.Shape

-- A row of panels on a quarter-metre grid with random widths and slight turns, so that some gaps repeat.
-- It answers the panels out of their order along the row, as a desktop lists them, and the row's length.
local function row(random: RandomGenerator, count: number): ({ Shape }, number)
  local shapes: { Shape } = {}
  local x = 0
  for _ = 1, count do
    local width = if random:random() < 0.6 then 1 else 0.5
    local pose = lovr.math
      .newMat4()
      :translate(x, random:random(0, 2) * 0.25, -2 - random:random(0, 1) * 0.05)
      :mul(facing.fromAngles((random:random() - 0.5) * 0.4, 0, 0))
    shapes[#shapes + 1] = shape.of({ pose = pose, width = width, height = 0.5, curve = 0, curveAxis = 0 }, pose)
    x += width + random:random(0, 4) * 0.25
  end
  for index = #shapes, 2, -1 do
    local other = random:random(1, index)
    shapes[index], shapes[other] = shapes[other], shapes[index]
  end
  return shapes, x
end

test('no panel lies in the gap that a panel keeps, and a panel alone keeps none', function()
  local alone = row(lovr.math.newRandomGenerator(1), 1)
  expect.equal(next(gaps.of(alone)[alone[1]]), nil, 'a panel alone has no gap')
  local random = lovr.math.newRandomGenerator(20261220)
  local kept = 0
  for trial = 1, 60 do
    local shapes = row(random, random:random(2, 7))
    local found = gaps.of(shapes)
    for _, given in shapes do
      local right = found[given].right
      if right then
        kept += 1
        expect.equal(right.from, given.rightEdge, 'the gap starts at the panel')
        for _, other in shapes do
          local across = shape.flat(other.left - given.rightEdge)
          if
            other ~= given
            and gaps.level(given, other)
            and gaps.beside(given, across, 1)
            and gaps.beside(other, across, 1)
          then
            expect.truthy(vector.magnitude(across) >= right.length, `trial {trial}: no neighbour is nearer`)
          end
        end
      end
    end
  end
  expect.truthy(kept > 50, 'the rows have gaps')
end)

test('a target centred between its nearest panels has equal gaps to both', function()
  local random = lovr.math.newRandomGenerator(20261221)
  local centred = 0
  for trial = 1, 120 do
    local others, length = row(random, random:random(2, 7))
    local nearness = table.create(#others, 1)
    local pose = lovr.math.newMat4():translate(random:random() * length, 0.25, -2)
    local target = shape.of({ pose = pose, width = 0.5, height = 0.5, curve = 0, curveAxis = 0 }, pose)
    local list: { alignments.Alignment } = {}
    spacing.between(list, target, others, nearness, 0.5, 0.5)
    expect.truthy(#list <= 1, `trial {trial}: at most one centring`)
    local found = list[1]
    if found then
      assert(found.kind == 'between', 'centring finds only centring')
      -- Panels in a row that turn slightly leave the gaps equal to within the square of their turn.
      local left = alignments.residual(found, target.centre + found.normal * found.offset)
      expect.near(left, 0, 0.02, `trial {trial}: the gaps are equal once it has moved`)
      centred += 1
    end
  end
  expect.truthy(centred > 20, 'the rows centre the target often')
end)

return test
