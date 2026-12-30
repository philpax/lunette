-- Covers fingertip touch on the gizmo: a fingertip near a handle stands its hand's ray down, one that enters an arrow
-- drags the panel along the arrow's axis and commits once it leaves the track, one that loses tracking commits after
-- the grace period, one already inside a handle as the gizmo appears or as its tracking returns presses nothing, and
-- one that touches the done handle clears the selection.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local handle = fixture.handle

-- Tracks the right hand as a bare hand, whose fingertip the runtime reports at the point.
local function fingertip(env: fixture.Fixture, point: vector?): ()
  env.native.events.controllers.right = {
    tracked = true,
    origin = vector.zero,
    direction = vector.create(0, 0, -1),
    pose = lovr.math.newMat4(),
    buttons = {},
    axisX = 0,
    axisY = 0,
    skeleton = {},
  }
  env.native.events.pokePoses['hand/right/poke'] = point
  env.session:update(0.016)
end

test("a fingertip drags an arrow along its axis, stands its hand's ray down, and commits off the track", function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  local placement = env:placement(panel)
  local target = assert(env.service:targetFor(panel :: any))
  local axis = placement.axes[1]
  local arrow = fixture.middle(placement, handle('move', 1))
  local normal = placement.axes[3]
  fingertip(env, arrow + normal * 0.5)
  expect.falsy(env.service:isNear 'right', 'a far fingertip leaves its ray alone')
  fingertip(env, arrow + normal * 0.03)
  expect.truthy(env.service:isNear 'right', 'a fingertip near a handle stands its ray down')
  expect.equal(env.service:sessionOf(target), nil, 'and presses nothing')
  fingertip(env, arrow)
  expect.truthy(env.service:sessionOf(target), 'entering the arrow presses it')
  fingertip(env, arrow + axis * 0.03 + normal * 0.01)
  expect.near(facing.position(panel.pose).x, 0.03, 1e-6, 'the panel follows the fingertip along the axis')
  expect.near(facing.position(panel.pose).z, -1, 1e-6, 'and not off it')
  fingertip(env, arrow + axis * 0.03 + normal * 0.06)
  expect.equal(env.service:sessionOf(target), nil, 'leaving the track commits')
  expect.near(facing.position(panel.pose).x, 0.03, 1e-6, 'where the panel was')
  expect.equal(#env.history:view().entries, 1, 'and the drag enters the history')
  fingertip(env, arrow + normal * 1)
  expect.falsy(env.service:isNear 'right', 'the ray returns once the fingertip leaves')
  env:close()
end)

test('a fingertip that loses tracking commits after the grace period', function()
  local env = fixture.new()
  local panel = env:window(2)
  env:select(panel)
  local placement = env:placement(panel)
  local target = assert(env.service:targetFor(panel :: any))
  local plane = fixture.middle(placement, handle('plane', 3))
  fingertip(env, plane + placement.axes[3] * 0.2)
  fingertip(env, plane)
  expect.truthy(env.service:sessionOf(target), 'touching the plane handle presses it')
  fingertip(env, plane + vector.create(0.02, 0.01, 0))
  env.native.events.pokePoses['hand/right/poke'] = nil
  env.native.events.controllers.right.tracked = false
  env.session:update(0.1)
  expect.truthy(env.service:sessionOf(target), 'a brief loss keeps the drag')
  env.session:update(0.1)
  expect.equal(env.service:sessionOf(target), nil, 'a longer loss commits it')
  local moved = facing.position(panel.pose)
  expect.near(moved.x, 0.02, 1e-6, 'where the fingertip left the panel')
  expect.near(moved.y, 0.01, 1e-6, 'within the plane')
  env:close()
end)

test('a fingertip inside a handle as the gizmo appears or as its tracking returns presses nothing', function()
  local env = fixture.new()
  local panel = env:window(4)
  local placement = env:placement(panel)
  local target = assert(env.service:targetFor(panel :: any))
  local arrow = fixture.middle(placement, handle('move', 1))
  local away = arrow + placement.axes[3] * 0.2
  fingertip(env, arrow)
  env:select(panel)
  fingertip(env, arrow)
  expect.equal(env.service:sessionOf(target), nil, 'a fingertip in the arrow as the gizmo appears presses nothing')
  fingertip(env, away)
  fingertip(env, arrow)
  expect.truthy(env.service:sessionOf(target), 'until it enters the arrow from outside')
  fingertip(env, away)
  expect.equal(env.service:sessionOf(target), nil, 'leaving the track commits')
  env.native.events.pokePoses['hand/right/poke'] = nil
  env.native.events.controllers.right.tracked = false
  env.session:update(0.016)
  fingertip(env, arrow)
  expect.equal(
    env.service:sessionOf(target),
    nil,
    'a fingertip whose tracking returns inside the arrow presses nothing'
  )
  fingertip(env, away)
  fingertip(env, arrow)
  expect.truthy(env.service:sessionOf(target), 'until it enters the arrow from outside again')
  env:close()
end)

test('a fingertip that touches the done handle clears the selection', function()
  local env = fixture.new()
  local panel = env:window(3)
  env:select(panel)
  local placement = env:placement(panel)
  local done = fixture.middle(placement, handle('done', 0))
  fingertip(env, done + placement.axes[3] * 0.2)
  fingertip(env, done)
  expect.equal(#env.selection:targets(), 0, 'the selection clears')
  env:close()
end)

test('a fingertip keeps dragging the original group after the selection changes', function()
  local env = fixture.new()
  local left = env:window(1, lovr.math.newMat4():translate(-0.65, 0, -1))
  local right = env:window(2, lovr.math.newMat4():translate(0.65, 0, -1))
  local other = env:window(3, lovr.math.newMat4():translate(0, 0.8, -1))
  local a = assert(env.service:targetFor(left :: any))
  local b = assert(env.service:targetFor(right :: any))
  assert(env.selection:replace { a, b })
  local arrow = vector.pack(math.tan(fixture.ANGLE) * 0.89, 0, -1)
  local away = vector.pack(0, 0, 0.2)
  fingertip(env, arrow + away)
  fingertip(env, arrow)
  local session = assert(env.service:sessionOf(a), 'the fingertip presses the group arrow')
  expect.equal(env.service:sessionOf(b), session, 'both members share the drag')

  env:select(other)
  local to = arrow + vector.pack(0.03, 0, 0)
  fingertip(env, to)
  expect.truthy(session.live, 'the drag survives replacement of the gizmo')
  expect.truthy(env.service:isNear 'right', 'the drag still stands the hand ray down')
  expect.near(facing.position(left.pose).x, -0.62, 1e-6, 'the left member follows the original track')
  expect.near(facing.position(right.pose).x, 0.68, 1e-6, 'the right member follows it too')
  expect.near(facing.position(other.pose).x, 0, 1e-6, 'the newly selected panel does not move')
  fingertip(env, to + away)
  expect.falsy(session.live, 'leaving the original track commits')
  env:close()
end)

return test
