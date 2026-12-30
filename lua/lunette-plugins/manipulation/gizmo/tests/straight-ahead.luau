-- Covers the mouse's drags of the gizmo on a panel straight ahead, whose cursor's ray starts at the head on the panel's
-- normal and in the planes of its rings about x and y: a ring seen edge on turns the panel by the travel along its
-- tangent, the arrow seen end on pushes the panel away by the upward travel, and the plane handles seen edge on are
-- muted and take no press.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local geometry = require '@lunette-plugins/manipulation/gizmo-geometry'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local handle = fixture.handle

local function near(actual: vector, wanted: vector, context: string): ()
  expect.near(vector.magnitude(actual - wanted), 0, 1e-5, context)
end

-- The point that a ray from the head through a point meets at the depth of the gizmo's centre.
local function atCentre(placement: geometry.Placement, point: vector): vector
  return point * (placement.centre.z / point.z)
end

test('the mouse turns a panel straight ahead with a ring it sees edge on', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  local placement = env:placement(panel)
  local before = lovr.math.newMat4(panel.pose)
  local pointer = env.service:newPointer(env.pointers, { kind = 'mouse' })
  local ring = geometry.shape(placement, handle('turn', 1))
  assert(ring.kind == 'ring', 'a ring')
  -- Beyond the y arrow's tip on the ring's near half; the head sees the ring as an upright segment, and its tangent
  -- there as running down.
  local pressed = ring.centre + vector.pack(0, 0.92, 0.39) * ring.radius
  local released = atCentre(placement, pressed) - vector.pack(0, ring.radius * math.pi / 4, 0)
  env:drag(pointer, pressed, released)
  expect.near(facing.twist(before, panel.pose, vector.pack(1, 0, 0)), math.pi / 4, 1e-4, 'it turns an eighth about x')
  near(facing.position(panel.pose), vector.pack(0, 0, -1), 'about its centre')
  expect.equal(#env.history:view().entries, 1, 'and the turn enters the history')
  env:close()
end)

test('the mouse pushes a panel straight ahead away with the arrow it sees end on', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  local placement = env:placement(panel)
  local arrow = geometry.shape(placement, handle('move', 3))
  assert(arrow.kind == 'arrow', 'an arrow')
  local pointer = env.service:newPointer(env.pointers, { kind = 'mouse' })
  env:drag(pointer, arrow.tip, placement.centre + vector.pack(0, 0.05, 0))
  near(facing.position(panel.pose), vector.pack(0, 0, -1.1), 'upward travel pushes it away at twice the travel')
  env:close()
end)

test('the plane handles that a panel straight ahead shows edge on are muted and take no press', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  local placement = env:placement(panel)
  local pointer = env.service:newPointer(env.pointers, { kind = 'mouse' })
  for _, axis in { 1, 2 } do
    local which = handle('plane', axis)
    expect.truthy(geometry.muted(placement, which), `the plane handle about {axis} is muted`)
    local square = fixture.middle(placement, which)
    env:point(pointer, square, false)
    env:point(pointer, square, true)
    local session = pointer.session
    expect.truthy(session == nil or #session.subspace.translation ~= 2, 'a press there starts no plane move')
    if session then
      env:point(pointer, square, false)
    end
    env.session:update(0.016)
  end
  env:close()
end)

return test
