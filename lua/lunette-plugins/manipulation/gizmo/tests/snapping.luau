-- Covers handle drags with snapping enabled: alignment snapping acts only along the degree of freedom that the handle
-- leaves free, and increment snapping rounds a move, a turn, and a scale along it.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local geometry = require '@lunette-plugins/manipulation/gizmo-geometry'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local handle = fixture.handle

local function at(x: number, y: number, z: number): Mat4
  return lovr.math.newMat4():translate(x, y, z)
end

test("alignment snapping acts only along the handle's degree of freedom", function()
  local env = fixture.new { entries = { 'desktop/snapping' } }
  env:window(1, at(-0.75, 0, -1))
  -- Beside the other panel, within the hold of its height, and out of reach of its edges.
  local panel = env:window(2, at(0.1, 0.002, -1))
  env:select(panel)
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  local placement = env:placement(panel)
  local arrow = fixture.middle(placement, handle('move', 1))
  env:drag(pointer, arrow, arrow + vector.create(0.02, 0, 0))
  local moved = facing.position(panel.pose)
  expect.near(moved.x, 0.12, 1e-6, 'the arrow moves the panel along its axis')
  expect.near(moved.y, 0.002, 1e-6, "and the other panel's height does not pull it off the axis")
  placement = env:placement(panel)
  local square = fixture.middle(placement, handle('plane', 3))
  env:drag(pointer, square, square + vector.create(0.01, 0.001, 0))
  moved = facing.position(panel.pose)
  expect.near(moved.y, 0, 1e-5, "within the plane, the panel snaps to the other panel's height")
  expect.near(moved.x, 0.13, 1e-5, 'and keeps its move along the plane')
  expect.near(moved.z, -1, 1e-6, 'and stays in the plane')
  env:close()
end)

test('increment snapping rounds a move, a turn, and a scale along the handle', function()
  local env = fixture.new { entries = { 'desktop/snapping' } }
  local panel = env:window(3)
  env:select(panel)
  local pointer = env.service:newPointer(env.pointers, { kind = 'mouse' })
  env.native.events.held.rctrl = true
  local placement = env:placement(panel)
  local arrow = fixture.middle(placement, handle('move', 2))
  env:drag(pointer, arrow, arrow + vector.create(0, 0.07, 0))
  local moved = facing.position(panel.pose)
  expect.near(moved.y, 0.05, 1e-5, 'a move rounds to the distance step')
  expect.near(moved.x, 0, 1e-6, 'along the arrow alone')

  placement = env:placement(panel)
  local before = lovr.math.newMat4(panel.pose)
  local ring = geometry.shape(placement, handle('turn', 3)) :: any
  local function on(angle: number): vector
    return ring.centre + (ring.u * math.cos(angle) + ring.v * math.sin(angle)) * ring.radius
  end
  env:drag(pointer, on(math.pi / 4), on(math.pi / 4 + math.rad(50)))
  expect.near(facing.twist(before, panel.pose, vector.create(0, 0, 1)), math.rad(45), 1e-4, 'a turn rounds to its step')
  expect.near(vector.magnitude(facing.position(panel.pose) - moved), 0, 1e-6, 'about the centre')

  placement = env:placement(panel)
  local ball = fixture.middle(placement, handle('scale', 0))
  env:drag(pointer, ball, placement.centre + (ball - placement.centre) * 1.17)
  expect.near(panel.width, 0.95, 1e-5, 'a scale rounds its width to the scale step')
  env.native.events.held.rctrl = nil
  env:close()
end)

return test
