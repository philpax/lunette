-- Covers lua/lunette-plugins/manipulation/inspector/private/fields.luau: the intrinsic yaw, pitch, and roll that the
-- orientation entries read and write, the round trip of every field through its proposal, the values an entry
-- refuses, and the text an entry shows and parses.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local facing = require '@lunette-plugins/manipulation/facing'
local fields = require '../private/fields'
local expect = testing.expect
local test = testing.suite()

type Field = fields.Field
type TargetState = interaction.TargetState

local UP = vector.pack(0, 1, 0)

local function axis(pose: Mat4, x: number, y: number, z: number): vector
  local dx, dy, dz = pose:mul(x, y, z, 0)
  return vector.normalize(vector.pack(dx, dy, dz))
end

-- A window's state: 800 by 600 content units, 0.8 m wide, at a position with the angles in degrees.
local function state(yaw: number, pitch: number, roll: number): TargetState
  local orientation = facing.fromAngles(math.rad(yaw), math.rad(pitch), math.rad(roll))
  return {
    pose = facing.place(vector.pack(0.3, 1.2, -1.5), orientation, vector.one),
    scale = 0.8,
    contentSize = { width = 800, height = 600 },
  }
end

-- The state after a proposal applies, as a target applies one: an absent component stays.
local function applied(from: TargetState, proposal: TargetState): TargetState
  return {
    pose = proposal.pose or from.pose,
    scale = proposal.scale or from.scale,
    contentSize = proposal.contentSize or from.contentSize,
  }
end

test('an upright panel has no pitch or roll, and pitch tilts a turned panel rather than rolling it', function()
  local upright = state(70, 0, 0)
  expect.near(assert(fields.read(upright, 'yaw')), 70, 1e-4, 'the yaw')
  expect.near(assert(fields.read(upright, 'pitch')), 0, 1e-4, 'no pitch')
  expect.near(assert(fields.read(upright, 'roll')), 0, 1e-4, 'no roll')
  local tilted = assert(fields.propose(upright, 'pitch', 30))
  local pose = assert(tilted.pose)
  expect.near(vector.dot(axis(pose, 1, 0, 0), UP), 0, 1e-5, 'the right axis stays level')
  expect.near(axis(pose, 0, 0, 1).y, -math.sin(math.rad(30)), 1e-5, 'the front tilts down by the pitch')
  expect.near(assert(fields.read(applied(upright, tilted), 'yaw')), 70, 1e-4, 'and the yaw stays')
  local rolled = assert(fields.propose(upright, 'roll', 15))
  expect.near(axis(assert(rolled.pose), 0, 0, 1).y, 0, 1e-5, 'roll turns about the normal, which stays level')
end)

test('each orientation entry sets its angle and keeps the other two', function()
  for _, start in { { 0, 0, 0 }, { 30, 20, -10 }, { -150, -60, 170 }, { 179, 45, -90 }, { 90, -75, 0 } } do
    local from = state(start[1], start[2], start[3])
    for _, field in { 'yaw', 'pitch', 'roll' } :: { Field } do
      -- Pitch beyond a quarter turn is held there, which the refusal case covers.
      local values = if field == 'pitch' then { -60, -45, 0, 12.5, 80 } else { -170, -45, 0, 12.5, 80 }
      for _, value in values do
        local proposal = assert(fields.propose(from, field, value), `a {field} of {value}`)
        local after = applied(from, proposal)
        for index, name in { 'yaw', 'pitch', 'roll' } :: { Field } do
          local wanted = if name == field then value else start[index]
          expect.near(
            assert(fields.read(after, name)),
            wanted,
            1e-3,
            `the {name} after a {field} of {value} from {start[1]}, {start[2]}, {start[3]}`
          )
        end
        expect.near(
          vector.magnitude(facing.position(assert(after.pose)) - vector.pack(0.3, 1.2, -1.5)),
          0,
          1e-5,
          'turning keeps the position'
        )
      end
    end
  end
end)

test('every field reads back the value that its entry gives', function()
  local from = state(30, 20, -10)
  local cases: { { field: Field, value: number } } = {
    { field = 'x', value = -0.125 },
    { field = 'y', value = 2.5 },
    { field = 'z', value = 0 },
    { field = 'width', value = 1.25 },
    { field = 'factor', value = 1.5 },
    { field = 'contentWidth', value = 1024 },
    { field = 'contentHeight', value = 768 },
    { field = 'density', value = 1600 },
  }
  for _, case in cases do
    local proposal = assert(fields.propose(from, case.field, case.value, 0.8), `an entry in {case.field}`)
    local after = applied(from, proposal)
    expect.near(assert(fields.read(after, case.field, 0.8)), case.value, 1e-5, `the {case.field} reads back`)
    expect.equal(
      fields.format(case.field, assert(fields.read(after, case.field, 0.8))),
      fields.format(case.field, case.value),
      `and shows the text that was entered in {case.field}`
    )
  end
  local dense = assert(fields.propose(from, 'density', 2000))
  expect.equal(dense.scale, 0.8, 'a density keeps the width')
  expect.near(assert(dense.contentSize).width, 1600, 1e-9, 'and sets the content size that gives it')
  expect.near(assert(dense.contentSize).height, 1200, 1e-9, 'at the same proportions')
  local limits = { minWidth = 100, minHeight = 300, maxWidth = 1200, maxHeight = 1200, whole = true }
  local most = assert(assert(fields.propose(from, 'density', 2000, nil, limits)).contentSize)
  expect.near(most.width, 1200, 1e-9, 'the greatest width holds it')
  expect.near(most.height, 900, 1e-9, 'and the height with it, so the proportions stay')
  local least = assert(assert(fields.propose(from, 'density', 1, nil, limits)).contentSize)
  expect.near(least.height, 300, 1e-9, 'the least height holds it')
  expect.near(least.width, 400, 1e-9, 'and the width with it')
  local wider = assert(fields.propose(from, 'contentWidth', 1000))
  expect.equal(wider.scale, nil, 'a content size keeps the density, so the target sets the width')
  expect.equal(assert(wider.contentSize).height, 600, 'and keeps the other dimension')
  local moved = assert(fields.propose(from, 'x', 1))
  for index, value in { facing.orientation(assert(moved.pose)):unpack(true) } do
    expect.near(value, ({ facing.orientation(assert(from.pose)):unpack(true) })[index], 1e-6, 'moving keeps the turn')
  end
end)

test('an entry refuses values that its field does not take, and wraps or holds angles', function()
  local from = state(0, 0, 0)
  for _, field in { 'x', 'yaw', 'width', 'factor', 'contentWidth', 'density' } :: { Field } do
    expect.equal(fields.propose(from, field, 0 / 0, 0.8), nil, `{field} refuses NaN`)
    expect.equal(fields.propose(from, field, math.huge, 0.8), nil, `{field} refuses infinity`)
  end
  for _, field in { 'width', 'factor', 'contentWidth', 'contentHeight', 'density' } :: { Field } do
    expect.equal(fields.propose(from, field, 0, 0.8), nil, `{field} refuses zero`)
    expect.equal(fields.propose(from, field, -1, 0.8), nil, `{field} refuses a negative value`)
  end
  expect.equal(fields.propose(from, 'factor', 2), nil, 'a factor needs a reference width')
  expect.equal(fields.read(from, 'factor'), nil, 'and reads nothing without one')
  local bare = { pose = from.pose }
  for _, field in { 'width', 'factor', 'contentWidth', 'density' } :: { Field } do
    expect.equal(fields.read(bare, field, 0.8), nil, `a state without the component reads no {field}`)
    expect.equal(fields.propose(bare, field, 1, 0.8), nil, `and refuses a {field}`)
  end
  expect.equal(fields.read({}, 'x'), nil, 'a state without a pose reads no position')
  expect.near(
    assert(fields.read(applied(from, assert(fields.propose(from, 'yaw', 190))), 'yaw')),
    -170,
    1e-3,
    'yaw wraps'
  )
  expect.near(
    assert(fields.read(applied(from, assert(fields.propose(from, 'roll', -200))), 'roll')),
    160,
    1e-3,
    'roll wraps'
  )
  expect.near(
    assert(fields.read(applied(from, assert(fields.propose(from, 'pitch', 120))), 'pitch')),
    90,
    1e-3,
    'pitch holds at a quarter turn'
  )
end)

test('an entry shows its value without trailing zeros and parses only finite numbers', function()
  expect.equal(fields.format('x', 0.25), '0.25', 'trailing zeros go')
  expect.equal(fields.format('x', 1.0004), '1', 'a position shows millimetres')
  expect.equal(fields.format('x', -0.0001), '0', 'a negative zero shows as zero')
  expect.equal(fields.format('yaw', -12.34), '-12.3', 'an angle shows tenths of a degree')
  expect.equal(fields.format('density', 1000 / 1.5), '666.67', 'a density shows hundredths')
  expect.equal(fields.format('contentWidth', 800), '800', 'a whole size shows no point')
  expect.equal(fields.parse ' 1.5 ', 1.5, 'surrounding space is ignored')
  expect.equal(fields.parse '-2', -2, 'a sign is kept')
  for _, text in { '', 'abc', '1.5m', 'nan', '1e999', '-1e999' } do
    expect.equal(fields.parse(text), nil, `'{text}' is not a finite number`)
  end
end)

return test
