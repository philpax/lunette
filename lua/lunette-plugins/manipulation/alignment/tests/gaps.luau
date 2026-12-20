-- Covers the sorted gaps that equal spacing searches: the nearest gap is the one that a scan in pairing order finds,
-- and centring pairs exactly the panels that a check of every pair finds, over random rows of panels.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local shape = require '../private/shape'
local gaps = require '../private/gaps'
local alignments = require '../private/alignments'
local spacing = require '../private/spacing'
local expect = testing.expect
local test = testing.suite()

type Shape = shape.Shape
type Gap = gaps.Gap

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

-- The gap nearest the length, the first in pairing order of those equally near.
local function scanned(rows: { Gap }, length: number): Gap?
  local ordered = table.clone(rows)
  table.sort(ordered, function(first: Gap, second: Gap): boolean
    return first.order < second.order
  end)
  local best: Gap? = nil
  for _, candidate in ordered do
    if best == nil or math.abs(candidate.length - length) < math.abs(best.length - length) then
      best = candidate
    end
  end
  return best
end

test('the nearest gap is the one that a scan in pairing order finds', function()
  expect.equal(gaps.nearest({}, 1), nil, 'no gap is nearest without a gap')
  local random = lovr.math.newRandomGenerator(20261220)
  for trial = 1, 60 do
    local found = gaps.of(row(random, random:random(1, 7)))
    local rows = found.rows
    local queries = { 0, -1, found.longestRow + 1, random:random() * 4 }
    for index, gap in rows do
      queries[#queries + 1] = gap.length
      local following = rows[index + 1]
      if following then
        queries[#queries + 1] = (gap.length + following.length) / 2
      end
    end
    for index = 2, #rows do
      expect.truthy(rows[index - 1].length <= rows[index].length, 'the rows are sorted by length')
    end
    for _, length in queries do
      expect.equal(gaps.nearest(rows, length), scanned(rows, length), 'trial ' .. trial .. ' at ' .. length)
    end
  end
end)

-- The target centred between each two panels beside each other that it lies between, checking every pair.
local function centred(
  target: Shape,
  others: { Shape },
  limit: number
): { { first: vector, second: vector, offset: number } }
  local found = {}
  local left, right = target.left - target.centre, target.rightEdge - target.centre
  for _, first in others do
    for _, second in others do
      local span = shape.flat(second.left - first.rightEdge)
      if
        first ~= second
        and gaps.beside(first, span, 1)
        and gaps.beside(second, span, 1)
        and gaps.beside(first, shape.flat(target.left - first.rightEdge), 1)
        and gaps.beside(second, shape.flat(second.left - target.rightEdge), 1)
      then
        local before = alignments.leftSpace(target.centre, left, first.rightEdge)
        local offset = (alignments.rightSpace(target.centre, right, second.left) - before) / 2
        if math.abs(offset) <= limit then
          found[#found + 1] = { first = first.rightEdge, second = second.left, offset = offset }
        end
      end
    end
  end
  return found
end

test('centring pairs the panels that a check of every pair finds', function()
  local random = lovr.math.newRandomGenerator(20261221)
  local paired = 0
  for trial = 1, 120 do
    local others, length = row(random, random:random(2, 7))
    local pose = lovr.math.newMat4():translate(random:random() * length, 0.25, -2)
    local target = shape.of({ pose = pose, width = 0.5, height = 0.5, curve = 0, curveAxis = 0 }, pose)
    local limit = if random:random() < 0.5 then 0.5 else 0.03
    local list: { alignments.Alignment } = {}
    spacing.between(list, target, others, gaps.of(others), limit)
    local wanted = centred(target, others, limit)
    expect.equal(#list, #wanted, 'trial ' .. trial .. ' pairs')
    for index, found in list do
      assert(found.kind == 'between', 'centring finds only centring')
      expect.equal(found.first, wanted[index].first, 'trial ' .. trial .. ' the left panel')
      expect.equal(found.second, wanted[index].second, 'trial ' .. trial .. ' the right panel')
      expect.equal(found.offset, wanted[index].offset, 'trial ' .. trial .. ' the offset')
    end
    paired += #list
  end
  expect.truthy(paired > 50, 'the rows centre the target often')
end)

return test
