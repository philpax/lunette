-- Covers the geometry of a keyboard manipulation: the track that a ray falls on and the proposal that its travel makes
-- for a free, axis, and plane move, a turn about the view axis and about an axis past half a turn, and a scale; the
-- proposal of a typed value for each operation; and the constraint that each declares, which keeps a proposal on its
-- degree of freedom.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local facing = require '@lunette-plugins/manipulation/facing'
local modal = require '../private/modal'
local motion = require '../private/motion'
local expect = testing.expect
local test = testing.suite()

-- A panel one metre ahead of a viewer at the origin, turned about the up so that its axes differ from the frame's.
local TURNED = lovr.math.newMat4():translate(0, 0, -1):rotate(0.4, 0, 1, 0)
local START: interaction.TargetState = { pose = TURNED, scale = 0.8 }
local VIEW = vector.pack(0, 0, 1)

local function near(actual: vector, wanted: vector, context: string): ()
  expect.near(vector.magnitude(actual - wanted), 0, 1e-5, context)
end

local function ray(through: vector): motion.Ray
  return { origin = vector.zero, direction = vector.normalize(through) }
end

local function axis(index: number, axes: modal.Axes): modal.Constraint
  return { kind = 'axis', axis = index, axes = axes }
end

local function plane(index: number): modal.Constraint
  return { kind = 'plane', axis = index, axes = 'target' }
end

local function geometry(mode: modal.Mode, constraint: modal.Constraint): motion.Geometry
  return assert(motion.geometry(mode, constraint, START, VIEW), 'the state has what the operation changes')
end

-- The proposal that the ray's travel from one point to another makes, with its amount.
local function dragged(
  made: motion.Geometry,
  from: vector,
  to: vector,
  least: number?
): (interaction.TargetState, number)
  local drag = motion.begin(made, assert(motion.onTrack(made, ray(from)), 'the first ray falls on the track'))
  return motion.propose(made, drag, assert(motion.onTrack(made, ray(to)), 'the ray falls on the track'), least or 0)
end

local function positionOf(state: interaction.TargetState): vector
  return facing.position(assert(state.pose, 'the proposal has a pose'))
end

test('a free move follows the cursor across the view plane, keeping the orientation and the depth', function()
  local made = geometry('move', { kind = 'free' })
  local proposal, amount = dragged(made, vector.pack(0, 0, -1), vector.pack(0.1, 0.05, -1))
  near(positionOf(proposal), vector.pack(0.1, 0.05, -1), 'the panel follows the cursor across the view plane')
  expect.near(amount, math.sqrt(0.0125), 1e-6, 'the amount is the distance moved')
  expect.near(facing.twist(TURNED, assert(proposal.pose), vector.pack(0, 1, 0)), 0, 1e-6, 'and keeps its turn')
end)

test("an axis move keeps the travel along the target's axis, or along the frame's", function()
  local axes = motion.axes(TURNED, 'target')
  local made = geometry('move', axis(1, 'target'))
  local proposal, amount = dragged(made, vector.pack(0, 0, -1), vector.pack(0.1, 0.05, -1))
  local moved = positionOf(proposal) - vector.pack(0, 0, -1)
  near(vector.cross(moved, axes[1]), vector.zero, 'the panel moves along its own x axis alone')
  expect.near(amount, vector.dot(moved, axes[1]), 1e-6, 'by the signed distance along it')
  expect.truthy(amount > 0, 'towards where the cursor went')
  local frame = geometry('move', axis(2, 'frame'))
  local lifted = dragged(frame, vector.pack(0, 0, -1), vector.pack(0.1, 0.05, -1))
  -- The point of the vertical line through the panel nearest the cursor's ray, which passes just beside it.
  near(positionOf(lifted), vector.pack(0, 0.1 / 2.02, -1), "a frame axis keeps the travel along the frame's y")
end)

test('a plane move keeps the travel within the plane that excludes its axis', function()
  local axes = motion.axes(TURNED, 'target')
  local made = geometry('move', plane(3))
  local proposal = dragged(made, vector.pack(0, 0, -1), vector.pack(0.1, 0.05, -1))
  local moved = positionOf(proposal) - vector.pack(0, 0, -1)
  expect.near(vector.dot(moved, axes[3]), 0, 1e-6, 'nothing along the excluded axis')
  expect.truthy(vector.magnitude(moved) > 0.05, 'and the rest of the travel')
end)

test('a turn follows the angle the cursor sweeps about the pivot, past half a turn', function()
  local made = geometry('rotate', { kind = 'free' })
  local drag = motion.begin(made, assert(motion.onTrack(made, ray(vector.pack(0.1, 0, -1)))))
  local amount = 0
  local proposal: interaction.TargetState = {}
  -- Sweep the cursor three quarters of the way around the pivot, counterclockwise as the viewer sees it.
  for step = 1, 9 do
    local angle = step * math.pi / 6
    local point = vector.pack(0.1 * math.cos(angle), 0.1 * math.sin(angle), -1)
    proposal, amount = motion.propose(made, drag, assert(motion.onTrack(made, ray(point))), 0)
  end
  expect.near(amount, 270, 1e-3, 'the turn counts past half a turn')
  expect.near(
    facing.twist(TURNED, assert(proposal.pose), VIEW),
    math.rad(270) - 2 * math.pi,
    1e-4,
    'and turns the panel about the view axis'
  )
  near(positionOf(proposal), vector.pack(0, 0, -1), 'about its centre')
end)

test('a scale follows the ratio of the cursor distances from the pivot, no smaller than the least width', function()
  local made = geometry('scale', { kind = 'free' })
  local proposal, amount = dragged(made, vector.pack(0.1, 0, -1), vector.pack(0.2, 0, -1))
  expect.near(assert(proposal.scale), 1.6, 1e-6, 'twice as far from the pivot doubles the width')
  expect.near(amount, 2, 1e-6, 'a factor of two')
  expect.equal(proposal.pose, nil, 'a scale proposes no pose')
  local shrunk = dragged(made, vector.pack(0.1, 0, -1), vector.pack(0.05, 0, -1), 0.5)
  expect.near(assert(shrunk.scale), 0.5, 1e-6, 'and keeps the least width')
  local centred = dragged(made, vector.pack(0.001, 0, -1), vector.pack(0.04, 0, -1))
  expect.near(assert(centred.scale), 0.8, 1e-6, 'a cursor that starts at the pivot does not scale until it leaves it')
end)

test(
  'a typed value moves along the axis, the first axis of a plane, or x, turns in degrees, and scales by a factor',
  function()
    local axes = motion.axes(TURNED, 'target')
    local centre = vector.pack(0, 0, -1)
    near(positionOf(motion.typed(geometry('move', axis(2, 'target')), -0.5, 0)), centre - axes[2] * 0.5, 'along y')
    near(positionOf(motion.typed(geometry('move', plane(1)), 0.25, 0)), centre + axes[2] * 0.25, 'along y in yz')
    near(positionOf(motion.typed(geometry('move', plane(3)), 0.25, 0)), centre + axes[1] * 0.25, 'along x in xy')
    near(positionOf(motion.typed(geometry('move', { kind = 'free' }), 1.5, 0)), centre + axes[1] * 1.5, 'along x')
    local turned = motion.typed(geometry('rotate', axis(3, 'frame')), 90, 0)
    expect.near(
      facing.twist(TURNED, assert(turned.pose), vector.pack(0, 0, 1)),
      math.rad(90),
      1e-5,
      'a typed turn is degrees about the axis'
    )
    local scaled, factor = motion.typed(geometry('scale', { kind = 'free' }), 1.5, 0)
    expect.near(assert(scaled.scale), 1.2, 1e-9, 'a typed scale is a factor of the width')
    expect.near(factor, 1.5, 1e-9, 'with the factor as its amount')
    local kept = motion.typed(geometry('scale', { kind = 'free' }), -2, 0)
    expect.equal(kept.scale, 0.8, 'a factor that is not positive keeps the width')
  end
)

test('each constraint declares what it leaves free and holds a proposal to it', function()
  local axes = motion.axes(TURNED, 'target')
  local session = ({ start = START } :: any) :: interaction.Session
  local along = geometry('move', axis(1, 'target')).constraint
  local free = assert(along.free)
  expect.equal(#assert(free.translation), 1, 'an axis move leaves one direction free')
  near(assert(free.translation)[1], axes[1], 'its axis')
  expect.equal(#assert(free.rotation), 0, 'and no turn')
  expect.equal(free.scale, false, 'nor scale')
  local held = along.run(session, { pose = lovr.math.newMat4():translate(0.3, 0.2, -1) })
  near(vector.cross(positionOf(held) - vector.pack(0, 0, -1), axes[1]), vector.zero, 'it holds a pose to its line')
  local within = assert(geometry('move', plane(2)).constraint.free)
  expect.equal(#assert(within.translation), 2, 'a plane move leaves two directions free')
  local turning = assert(geometry('rotate', axis(2, 'frame')).constraint.free)
  expect.equal(#assert(turning.translation), 0, 'a turn fixes the position')
  near(assert(turning.rotation)[1], vector.pack(0, 1, 0), 'and turns about its axis')
  local loose = assert(geometry('move', { kind = 'free' }).constraint.free)
  expect.equal(loose.translation, nil, 'a free move leaves the position free')
  expect.equal(#assert(loose.rotation), 0, 'and fixes the turn')
  local scaling = geometry('scale', { kind = 'free' }).constraint
  expect.equal(#assert(assert(scaling.free).translation), 0, 'a scale fixes the position')
  expect.equal(scaling.run(session, { pose = TURNED, scale = 1 }).pose, nil, 'and holds a proposal to its scale')
end)

return test
