-- Covers cursor projection: a pixel's world point and its inverse on flat and curved panels, the pixel size of each
-- kind of surface, the fraction of a motion that stays on a panel, and directions in the workspace frame.
local testing = require '@testing'
local projection = require '@lunette-plugins/manipulation/cursor-projection'
local expect = testing.expect
local test = testing.suite()

local function near(actual: vector, wanted: vector, tolerance: number, context: string): ()
  expect.near(vector.magnitude(actual - wanted), 0, tolerance, context)
end

-- A two-by-one-metre panel two metres ahead, at a millimetre per pixel.
local function panel(curve: number?, axis: number?): projection.Panel
  return {
    pose = lovr.math.newMat4():translate(0.3, 1.2, -2):rotate(0.4, 0, 1, 0),
    width = 2,
    height = 1,
    curve = curve or 0,
    curveAxis = axis or 0,
    pixel = 0.001,
  }
end

test('a flat panel maps its corners and centre to the world', function()
  local flat: projection.Panel = {
    pose = lovr.math.newMat4():translate(0, 1, -2),
    width = 2,
    height = 1,
    curve = 0,
    curveAxis = 0,
    pixel = 0.001,
  }
  near(projection.pointOf(flat, 0, 0), vector.pack(-1, 1.5, -2), 1e-6, 'the top-left corner')
  near(projection.pointOf(flat, 1000, 500), vector.pack(0, 1, -2), 1e-6, 'the centre')
  near(projection.pointOf(flat, 2000, 1000), vector.pack(1, 0.5, -2), 1e-6, 'the bottom-right corner')
  near(
    projection.pointOf(flat, 2500, 500),
    vector.pack(1.5, 1, -2),
    1e-6,
    'a pixel beyond the edge continues the plane'
  )
  local width, height = projection.extent(flat)
  expect.equal(width, 2000, 'the width in pixels')
  expect.equal(height, 1000, 'the height in pixels')
end)

test('a pixel maps back to itself on flat and curved panels, at every axis', function()
  for _, shape in { { 0, 0 }, { 0.8, 0 }, { -0.8, 0 }, { 0.8, math.pi / 2 }, { 0.5, 0.6 } } do
    local target = panel(shape[1], shape[2])
    for _, pixel in { { 0, 0 }, { 1000, 500 }, { 1999, 13 }, { 250, 900 }, { 1700, 333 } } do
      local x, y = projection.pixelOf(target, projection.pointOf(target, pixel[1], pixel[2]))
      local label = `pixel {pixel[1]}, {pixel[2]} at curve {shape[1]} and axis {shape[2]}`
      expect.near(x, pixel[1], 1e-2, label .. ' keeps x')
      expect.near(y, pixel[2], 1e-2, label .. ' keeps y')
    end
  end
end)

test('a pixel on a curved panel lies along its arc', function()
  local target = panel(0.8)
  local left = projection.pointOf(target, 0, 500)
  local centre = projection.pointOf(target, 1000, 500)
  local chord = vector.magnitude(left - centre)
  expect.truthy(chord < 1 - 1e-3, 'the arc of a metre spans a shorter chord')
  local radius = 1 / 0.8
  expect.near(chord, 2 * radius * math.sin(0.5 / radius), 1e-5, 'the chord of a one-metre arc')
end)

test('a window or mirror pixel is its logical pixel, and a toolkit pixel is a millimetre of its layout', function()
  local pose = lovr.math.newMat4():translate(0, 0, -2)
  local window = projection.panelOf(
    { kind = 'window', pose = pose, width = 1.6, height = 0.9, contentWidth = 1600 } :: any,
    lovr.math.newMat4()
  )
  expect.near(assert(window).pixel, 0.001, 1e-12, 'a window pixel')
  local mirror = projection.panelOf(
    { kind = 'monitor', pose = pose, width = 1.92, height = 1.08, contentWidth = 960 } :: any,
    lovr.math.newMat4()
  )
  expect.near(assert(mirror).pixel, 0.002, 1e-12, 'a mirror pixel')
  local scaled =
    projection.panelOf({ pose = pose, width = 0.8, height = 0.4, contentWidth = 0.4 } :: any, lovr.math.newMat4())
  expect.near(assert(scaled).pixel, 0.002, 1e-12, 'a toolkit panel scaled twofold has a pixel of two millimetres')
  local bare = projection.panelOf({ pose = pose, width = 0.1, height = 0.1 } :: any, lovr.math.newMat4())
  expect.near(assert(bare).pixel, projection.SURFACE_PIXEL, 1e-12, 'a surface without content')
  expect.equal(projection.panelOf({ width = 1, height = 1 } :: any, lovr.math.newMat4()), nil, 'no pose, no panel')
end)

test('a surface pose is converted through the workspace frame', function()
  local frame = lovr.math.newMat4():translate(1, 0, 0):rotate(math.pi / 2, 0, 1, 0)
  local surface = { pose = lovr.math.newMat4():translate(0, 0, -2), width = 1, height = 1 }
  local converted = assert(projection.panelOf(surface :: any, frame))
  near(vector.pack(converted.pose:getPosition()), vector.pack(-1, 0, 0), 1e-6, 'the panel sits ahead in the frame')
end)

test('the fraction of a motion that stays on the panel ends at the first edge it crosses', function()
  local target = panel()
  expect.equal(projection.exit(target, 1000, 500, 300, -200), 1, 'a motion within the panel stays')
  expect.near(projection.exit(target, 1900, 500, 200, 0), 0.5, 1e-9, 'half the way to the right edge')
  expect.near(projection.exit(target, 100, 100, -50, -400), 0.25, 1e-9, 'a quarter of the way to the top edge')
  expect.equal(projection.exit(target, -5, 500, 10, 0), 0, 'a pixel off the panel stays nowhere')
  expect.equal(projection.exit(target, 2000, 1000, 0, 0), 1, 'no motion stays where it is')
end)

test('a direction maps between runtime space and the workspace frame, and turns with its pitch held', function()
  local frame = lovr.math.newMat4():rotate(0.7, 0, 1, 0)
  for _, direction in { { 0, 0 }, { 0.3, 0.2 }, { -2.5, -0.9 }, { 3, 1.2 } } do
    local given: projection.Direction = { yaw = direction[1], pitch = direction[2] }
    local back = projection.fromRuntime(frame, projection.toRuntime(frame, given))
    expect.near(math.cos(back.yaw - given.yaw), 1, 1e-9, `yaw {given.yaw} round trips`)
    expect.near(back.pitch, given.pitch, 1e-6, `pitch {given.pitch} round trips`)
  end
  local forward = projection.vectorOf { yaw = 0, pitch = 0 }
  near(forward, vector.pack(0, 0, -1), 1e-9, 'no yaw and no pitch is the frame forward')
  local turned = projection.turn({ yaw = 0, pitch = 0 }, 0.2, 0.1)
  local along = projection.vectorOf(turned)
  expect.truthy(along.x > 0 and along.y > 0, 'a positive turn goes right and up')
  local steep = projection.turn({ yaw = 0, pitch = 1.4 }, 0, 1)
  expect.equal(steep.pitch, projection.PITCH_LIMIT, 'the pitch stops short of the up')
  local straightUp = projection.directionOf(vector.pack(0, 1, 0))
  expect.near(straightUp.pitch, math.pi / 2, 1e-12, 'a direction keeps its exact pitch, the up included')
  local past = projection.turn({ yaw = 0, pitch = 1.55 }, 0.2, 0.1)
  expect.equal(past.pitch, 1.55, 'a steeper direction turns no further')
  expect.near(past.yaw, 0.2, 1e-12, 'and still turns in yaw')
  expect.near(projection.turn(past, 0, -0.1).pitch, 1.45, 1e-12, 'but turns towards the level')
  expect.equal(projection.turn({ yaw = 0, pitch = -1.55 }, 0, -0.1).pitch, -1.55, 'below as above')
end)

test('the ray pose points its -Z along the direction with its right axis level in the frame', function()
  local frame = lovr.math.newMat4():rotate(0.5, 1, 0, 0)
  local direction: projection.Direction = { yaw = 0.6, pitch = -0.3 }
  local origin = vector.pack(0.2, 1.5, 0.1)
  local pose = projection.pose(frame, origin, direction)
  near(vector.pack(pose:getPosition()), origin, 1e-6, 'the pose sits at the origin')
  local fx, fy, fz = pose:mul(0, 0, -1, 0)
  near(vector.pack(fx, fy, fz), projection.toRuntime(frame, direction), 1e-6, 'the -Z axis is the direction')
  local rx, ry, rz = pose:mul(1, 0, 0, 0)
  local ux, uy, uz = frame:mul(0, 1, 0, 0)
  expect.near(vector.dot(vector.pack(rx, ry, rz), vector.pack(ux, uy, uz)), 0, 1e-6, 'the right axis is level')
end)

return test
