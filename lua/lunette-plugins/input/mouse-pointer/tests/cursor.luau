-- Covers the cursor model and the button state: the pixel gain on near and far panels, the angular gain off panels,
-- continuity across a flat, curved, or overhead panel's edge, motion on a panel turned about its normal, re-anchoring
-- to an occluding surface, a panel that moves under the cursor, aiming, and the depth held off panels.
local testing = require '@testing'
local projection = require '@lunette-plugins/manipulation/cursor-projection'
local model = require '../private/model'
local buttons = require '../private/buttons'
local expect = testing.expect

local test = testing.suite()

local GAINS: model.Gains = { pixel = 1, angular = 0.002 }
local HEAD = vector.pack(0, 0, 0)

local function near(actual: vector, wanted: vector, tolerance: number, context: string): ()
  expect.near(vector.magnitude(actual - wanted), 0, tolerance, context)
end

-- A one-by-half-metre panel facing +Z at a point, with millimetre pixels, turned about the up by `yaw`.
local function surface(at: vector, yaw: number?): any
  return {
    dead = false,
    pose = lovr.math.newMat4():translate(at):rotate(yaw or 0, 0, 1, 0),
    width = 1,
    height = 0.5,
    contentWidth = 1000,
    kind = 'window',
  }
end

local function sceneWith(head: vector?): model.Scene
  local frame = lovr.math.newMat4()
  return {
    head = head or HEAD,
    frame = frame,
    panel = function(target: model.Surface): projection.Panel?
      return projection.panelOf(target, frame)
    end,
  }
end

-- Anchors a fresh cursor on a panel at a pixel.
local function onPanel(target: any, x: number, y: number): model.Cursor
  local cursor = model.new({ yaw = 0, pitch = 0 }, 1)
  cursor.anchor = { kind = 'panel', surface = target, x = x, y = y }
  return cursor
end

test('on a panel the cursor moves by pixels, whatever the panel distance and angle', function()
  local world = sceneWith()
  for _, case in { { vector.pack(0, 0, -0.6), 0 }, { vector.pack(0, 0, -6), 0 }, { vector.pack(0.4, 0, -2), 0.9 } } do
    local target = surface(case[1], case[2])
    local cursor = onPanel(target, 500, 250)
    local before = model.point(cursor, world)
    model.move(cursor, 30, -20, GAINS, world)
    local after = model.point(cursor, world)
    local label = `a panel at {case[1]} turned {case[2]}`
    expect.near(vector.magnitude(after - before), math.sqrt(30 ^ 2 + 20 ^ 2) * 0.001, 1e-6, label .. ' moves 36 pixels')
    local anchor = cursor.anchor
    assert(anchor.kind == 'panel', 'the cursor stays on the panel')
    expect.near(anchor.x, 530, 1e-9, label .. ' moves right')
    expect.near(anchor.y, 230, 1e-9, label .. ' moves up')
  end
end)

test('the pixel gain scales the pixels each unit of motion moves', function()
  local world = sceneWith()
  local cursor = onPanel(surface(vector.pack(0, 0, -2)), 500, 250)
  model.move(cursor, 10, 0, { pixel = 2.5, angular = 0.002 }, world)
  local anchor = cursor.anchor
  assert(anchor.kind == 'panel', 'on the panel')
  expect.near(anchor.x, 525, 1e-9, 'ten units move twenty-five pixels')
end)

test('off panels the cursor turns by the angular gain and keeps its depth', function()
  local world = sceneWith()
  local cursor = model.new({ yaw = 0, pitch = 0 }, 3)
  model.move(cursor, 100, -50, GAINS, world)
  local point = model.point(cursor, world)
  expect.near(vector.magnitude(point - HEAD), 3, 1e-5, 'the depth stays')
  local direction = projection.directionOf(point)
  expect.near(direction.yaw, 0.2, 1e-6, 'moving right turns right')
  expect.near(direction.pitch, 0.1, 1e-6, 'moving up turns up')
end)

test('a motion across a panel edge leaves at the edge and turns by the rest, so the point is continuous', function()
  local world = sceneWith()
  local target = surface(vector.pack(0, 0, -2))
  local cursor = onPanel(target, 990, 250)
  model.move(cursor, 10, 0, GAINS, world)
  local edge = model.point(cursor, world)
  near(edge, vector.pack(0.5, 0, -2), 1e-6, 'ten pixels reach the right edge')
  local cursor2 = onPanel(target, 990, 250)
  model.move(cursor2, 10.001, 0, GAINS, world)
  near(model.point(cursor2, world), edge, 1e-4, 'a hair further stays next to the edge')
  expect.equal(cursor2.anchor.kind, 'space', 'and is off the panel')
  expect.near(cursor2.depth, vector.magnitude(edge), 1e-6, 'at the depth of the panel it left')

  local cursor3 = onPanel(target, 990, 250)
  model.move(cursor3, 110, 0, GAINS, world)
  local leftAt = projection.directionOf(edge)
  local turned = projection.directionOf(model.point(cursor3, world))
  expect.near(turned.yaw - leftAt.yaw, 100 * GAINS.angular, 1e-6, 'the rest of the motion turns at the angular gain')
end)

test('a motion across the edge of a panel overhead stays continuous past the turning limit', function()
  local world = sceneWith()
  -- A panel three metres up, facing down at the head, whose top edge lies behind the head's vertical.
  local target = surface(vector.pack(0, 3, -0.1))
  target.pose = lovr.math.newMat4():translate(0, 3, -0.1):rotate(math.pi / 2, 1, 0, 0)
  local edge = projection.pointOf(assert(projection.panelOf(target, world.frame)), 500, 0)
  local edgePitch = math.asin(edge.y / vector.magnitude(edge))
  expect.truthy(edgePitch > projection.PITCH_LIMIT, 'the edge is steeper than the limit')
  local cursor = onPanel(target, 500, 10)
  model.move(cursor, 0, -10.001, GAINS, world)
  expect.equal(cursor.anchor.kind, 'space', 'the cursor leaves the panel')
  near(model.point(cursor, world), edge, 1e-4, 'next to the edge it left')
  model.move(cursor, 0, 20, GAINS, world)
  local turned = projection.directionOf(model.point(cursor, world))
  expect.near(turned.pitch, edgePitch - 20 * GAINS.angular, 1e-4, 'and turns down from there')
end)

test('a motion across the edge of a curved panel leaves where the curved surface ends', function()
  local world = sceneWith()
  local target = surface(vector.pack(0, 0, -2))
  target.curve = 1
  local panel = assert(projection.panelOf(target, world.frame))
  local edge = projection.pointOf(panel, 1000, 250)
  expect.truthy(edge.z > -2 + 1e-3, 'the curved edge bends towards the head')
  local cursor = onPanel(target, 990, 250)
  model.move(cursor, 10.001, 0, GAINS, world)
  expect.equal(cursor.anchor.kind, 'space', 'the cursor leaves the panel')
  near(model.point(cursor, world), edge, 1e-4, 'next to the curved edge')
end)

test("on a panel turned about its normal the cursor moves along the panel's own axes", function()
  local world = sceneWith()
  local target = surface(vector.pack(0, 0, -2))
  target.pose = lovr.math.newMat4():translate(0, 0, -2):rotate(0.5, 0, 0, 1)
  local cursor = onPanel(target, 500, 250)
  local before = model.point(cursor, world)
  model.move(cursor, 30, 0, GAINS, world)
  local moved = model.point(cursor, world) - before
  near(moved, vector.pack(math.cos(0.5), math.sin(0.5), 0) * 0.03, 1e-6, "thirty pixels along the panel's turned x")
end)

test('re-anchoring takes the first surface hit, keeps a pixel on the same panel, and holds depth off panels', function()
  local world = sceneWith()
  local back = surface(vector.pack(0, 0, -3))
  local cursor = onPanel(back, 500, 250)
  local direction = vector.normalize(model.point(cursor, world))
  model.reanchor(cursor, world, direction, back, 2.9)
  local anchor = cursor.anchor
  assert(anchor.kind == 'panel', 'the same panel')
  expect.equal(anchor.x, 500, 'keeps its pixel')

  local front = surface(vector.pack(-0.2, 0, -1))
  model.reanchor(cursor, world, direction, front, 1)
  anchor = cursor.anchor
  assert(anchor.kind == 'panel', 'an occluding panel')
  expect.equal(anchor.surface, front, 'takes the cursor')
  expect.near(anchor.x, 700, 1e-3, 'at the pixel the ray hits')
  near(model.point(cursor, world), vector.pack(0, 0, -1), 1e-6, 'the point stays on the ray')

  front.dead = true
  model.reanchor(cursor, world, direction, nil, nil)
  expect.equal(cursor.anchor.kind, 'space', 'a ray that hits nothing holds the cursor off panels')
  expect.near(cursor.depth, 1, 1e-6, 'at the depth where it was')
  model.reanchor(cursor, world, direction, back, 3)
  expect.equal((cursor.anchor :: any).surface, back, 'and the next hit takes it again')
end)

test('a panel that moves carries the cursor, and leaning keeps it on the same pixel', function()
  local target = surface(vector.pack(0, 0, -2))
  local cursor = onPanel(target, 600, 250)
  local world = sceneWith()
  near(model.point(cursor, world), vector.pack(0.1, 0, -2), 1e-6, 'on the panel')
  target.pose:set(lovr.math.newMat4():translate(1, 0.5, -3))
  near(model.point(cursor, world), vector.pack(1.1, 0.5, -3), 1e-6, 'the moved panel carries the cursor')
  near(model.point(cursor, sceneWith(vector.pack(0.3, 0, 0.2))), vector.pack(1.1, 0.5, -3), 1e-6, 'leaning keeps it')
end)

test('a cursor whose panel goes stays where it was, off panels', function()
  local target = surface(vector.pack(0, 0, -2))
  local cursor = onPanel(target, 500, 250)
  local world = sceneWith()
  local before = model.point(cursor, world)
  target.hidden = true
  near(model.point(cursor, world), before, 1e-6, 'the hidden panel leaves the cursor in place')
  expect.equal(cursor.anchor.kind, 'space', 'off panels')
end)

test('aiming points the cursor along a direction at its depth, and the depth changes off panels', function()
  local world = sceneWith()
  local cursor = onPanel(surface(vector.pack(0, 0, -2)), 500, 250)
  model.aim(cursor, world, vector.normalize(vector.pack(1, 0, -1)))
  near(model.point(cursor, world), vector.normalize(vector.pack(1, 0, -1)) * 2, 1e-6, 'at the depth it had')
  model.setDepth(cursor, 4)
  near(model.point(cursor, world), vector.normalize(vector.pack(1, 0, -1)) * 4, 1e-6, 'at the new depth')
  model.setDepth(cursor, 0)
  expect.equal(cursor.depth, model.NEAREST, 'never at the head')
end)

test('a direction off panels is held in the workspace frame, so a recenter carries it', function()
  local frame = lovr.math.newMat4()
  local world: model.Scene = {
    head = HEAD,
    frame = frame,
    panel = function(_target: model.Surface): projection.Panel?
      return nil
    end,
  }
  local cursor = model.new({ yaw = 0.3, pitch = 0 }, 2)
  local before = model.point(cursor, world)
  local turn = lovr.math.newMat4():rotate(math.pi / 2, 0, 1, 0)
  frame:set(turn)
  local x, y, z = turn:mul(before.x, before.y, before.z, 1)
  near(model.point(cursor, world), vector.pack(x, y, z), 1e-6, 'the direction turns with the frame')
end)

test('a quick click is reported down for a frame, and a source that ends forgets its buttons', function()
  local state = buttons.new()
  buttons.press(state, 'left', 'window')
  buttons.release(state, 'left')
  expect.truthy(buttons.sample(state).left, 'a press released before the frame still reports down')
  expect.equal(buttons.sample(state).left, nil, 'and up on the next')
  buttons.press(state, 'right', 'capture')
  expect.truthy(buttons.forget(state, 'capture'), 'capture held a button')
  expect.equal(buttons.sample(state).right, nil, 'forgotten')
  expect.equal(buttons.fromNumber(4), 'back', 'the first side button')
  expect.equal(buttons.fromNumber(5), 'forward', 'and the second')
end)

return test
