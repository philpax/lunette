-- Covers each handle's drag on a selected window panel: an arrow moves the panel along its own axis, a plane handle
-- within its plane, a ring turns it about its axis through its centre, and the scale handle scales it, each changing
-- only that degree of freedom and entering the history; controllers, pinching hands, and the mouse drag them; and the
-- done handle clears the selection.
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

-- A panel one metre ahead, turned so that its own axes differ from the workspace frame's.
local TURNED = lovr.math.newMat4():translate(0.1, 0.05, -1):rotate(0.4, 0, 1, 0)

test("an arrow moves the panel along the panel's own axis alone, and the move enters the history", function()
  local env = fixture.new()
  local panel = env:window(1, TURNED)
  env:select(panel)
  expect.equal(env:gizmos(), 1, 'the selected panel shows its gizmo')
  local placement = env:placement(panel)
  local before = lovr.math.newMat4(panel.pose)
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  local axis = placement.axes[1]
  local from = fixture.middle(placement, handle('move', 1))
  env:drag(pointer, from, from + axis * 0.05)
  expect.falsy(pointer.session, 'the release commits')
  near(facing.position(panel.pose), facing.position(before) + axis * 0.05, 'the panel moves along its x axis')
  near(axis, vector.normalize(vector.pack(panel.pose:mul(1, 0, 0, 0))), 'and keeps its orientation')
  expect.near(panel.width, 0.8, 1e-9, 'and its size')
  local entries = env.history:view().entries
  expect.equal(#entries, 1, 'the move enters the history')
  expect.equal(env.history:undo().kind, 'applied', 'undo applies')
  near(facing.position(panel.pose), facing.position(before), 'and returns the panel')
  env:close()
end)

test('a plane handle moves the panel within its plane, and a pinching hand drags it', function()
  local env = fixture.new()
  local panel = env:window(2, TURNED)
  env:select(panel)
  local placement = env:placement(panel)
  local before = facing.position(panel.pose)
  local pointer = env.service:newPointer(env.pointers, { kind = 'hand' })
  local u, v, normal = placement.axes[1], placement.axes[2], placement.axes[3]
  local from = fixture.middle(placement, handle('plane', 3))
  env:drag(pointer, from, from + u * 0.04 - v * 0.03)
  local moved = facing.position(panel.pose) - before
  near(moved, u * 0.04 - v * 0.03, 'the panel moves across its plane')
  expect.near(vector.dot(moved, normal), 0, 1e-6, 'and not along its normal')
  env:close()
end)

test('a ring turns the panel about its axis through its centre, and the mouse drags it', function()
  local env = fixture.new()
  local panel = env:window(3, TURNED)
  env:select(panel)
  local placement = env:placement(panel)
  local before = lovr.math.newMat4(panel.pose)
  local pointer = env.service:newPointer(env.pointers, { kind = 'mouse' })
  local shape = geometry.shape(placement, handle('turn', 3))
  assert(shape.kind == 'ring', 'a ring')
  local pressed = shape.centre + (shape.u + shape.v) * (shape.radius / math.sqrt(2))
  -- The head sees the turned ring as an ellipse, and the mouse's drag measures the angle it sweeps about the centre on
  -- the view plane, so the release lies a quarter turn on from the press there.
  local view = assert(facing.view(placement.centre, vector.zero))
  local seen = facing.rayOnView(view, vector.zero, vector.normalize(pressed))
  local angle = assert(facing.viewAngle(view, seen)) + math.pi / 2
  local released = view.pivot
    + (view.right * math.cos(angle) + view.up * math.sin(angle)) * vector.magnitude(seen - view.pivot)
  env:point(pointer, pressed, false)
  env:point(pointer, pressed, true)
  local session = assert(pointer.session, 'the press on the ring starts a session')
  expect.truthy(session.keyRouting, 'a mouse drag holds key routing')
  expect.equal(#session.subspace.rotation, 1, 'its subspace turns about one axis')
  expect.equal(#session.subspace.translation, 0, 'and moves nowhere')
  env:point(pointer, released, true)
  env:point(pointer, released, false)
  near(facing.position(panel.pose), facing.position(before), 'the centre stays')
  expect.near(facing.twist(before, panel.pose, placement.axes[3]), math.pi / 2, 1e-4, 'the panel turns a quarter')
  local normal = vector.normalize(vector.pack(panel.pose:mul(0, 0, 1, 0)))
  near(normal, placement.axes[3], 'about its normal alone')
  env:close()
end)

test('Escape during a mouse drag of the gizmo returns the panel to where it started', function()
  local env = fixture.new()
  local panel = env:window(3, TURNED)
  env:select(panel)
  local placement = env:placement(panel)
  local before = facing.position(panel.pose)
  local pointer = env.service:newPointer(env.pointers, { kind = 'mouse' })
  local shape = geometry.shape(placement, handle('turn', 3))
  assert(shape.kind == 'ring', 'a ring')
  local start = lovr.math.newMat4(panel.pose)
  -- The ring meets no other handle halfway between its axes.
  local pressed = shape.centre + (shape.u + shape.v) * (shape.radius / math.sqrt(2))
  env:point(pointer, pressed, false)
  env:point(pointer, pressed, true)
  env:point(pointer, shape.centre + (shape.v - shape.u) * (shape.radius / math.sqrt(2)), true)
  expect.truthy(math.abs(facing.twist(start, panel.pose, placement.axes[3])) > 0.5, 'the drag turns the panel')
  lovr.keypressed('escape', 0, false)
  expect.equal(pointer.session, nil, 'Escape ends the drag')
  expect.near(facing.twist(start, panel.pose, placement.axes[3]), 0, 1e-4, 'and undoes the turn')
  near(facing.position(panel.pose), before, 'where it was')
  env:close()
end)

test('the scale handle scales the panel and keeps its pose and content size', function()
  local env = fixture.new()
  local panel, source = env:window(4, TURNED)
  env:select(panel)
  local placement = env:placement(panel)
  local before = lovr.math.newMat4(panel.pose)
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  local from = fixture.middle(placement, handle('scale', 0))
  env:drag(pointer, from, placement.centre + (from - placement.centre) * 1.5)
  expect.near(panel.width, 1.2, 1e-5, 'half as far again scales the panel half as wide again')
  near(facing.position(panel.pose), facing.position(before), 'about its centre')
  expect.equal(panel.contentWidth, 800, 'the content size is kept')
  expect.equal(#source.requests, 0, 'and no resize is requested')
  env:close()
end)

test('the done handle clears the selection, which hides the gizmo', function()
  local env = fixture.new()
  local panel = env:window(5)
  env:select(panel)
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  local done = fixture.middle(env:placement(panel), handle('done', 0))
  env:point(pointer, done, false)
  env:point(pointer, done, true)
  expect.falsy(pointer.session, 'the done handle starts no session')
  expect.equal(#env.selection:targets(), 0, 'it clears the selection')
  env:point(pointer, done, false)
  env.session:update(0.016)
  expect.equal(env:gizmos(), 0, 'and the gizmo leaves')
  env:close()
end)

test('a pointer drags one gizmo for the group and keeps dragging after the selection shrinks', function()
  local env = fixture.new()
  local left = env:window(1, lovr.math.newMat4():translate(-0.65, 0, -1):rotate(0.35, 0, 1, 0))
  local right = env:window(2, lovr.math.newMat4():translate(0.65, 0, -1):rotate(-0.35, 0, 1, 0))
  local a = assert(env.service:targetFor(left :: any))
  local b = assert(env.service:targetFor(right :: any))
  assert(env.selection:replace { a, b })
  env.session:update(0.016)
  expect.equal(env:gizmos(), 1, 'the selection offers one set of handles')
  table.clear(env.native.events.draw)
  env.session:draw()
  local cones = 0
  for _, call in env.native.events.draw do
    if call[1] == 'cone' then
      cones += 1
    end
  end
  expect.equal(cones, 3, 'one set of translation arrows draws')

  local pointer = env.service:newPointer(env.pointers, { kind = 'mouse' })
  local x = vector.pack(1, 0, 0)
  local from = vector.pack(math.tan(fixture.ANGLE) * 0.89, 0, -1)
  env:point(pointer, from, false)
  env:point(pointer, from, true)
  local session = assert(pointer.session, 'the arrow at the group centre starts a drag')
  expect.equal(session.target, env.selection:toolTarget(), 'the drag acts on the tool target')
  expect.equal(env.service:sessionOf(a), session, 'the left member shares the drag')
  expect.equal(env.service:sessionOf(b), session, 'the right member shares the drag')
  env:point(pointer, from + x * 0.05, true)
  near(facing.position(left.pose), vector.pack(-0.6, 0, -1), 'the left member moves along workspace x')
  near(facing.position(right.pose), vector.pack(0.7, 0, -1), 'the right member moves by the same amount')

  right:setHidden(env.owner, true)
  env.session:update(0.016)
  expect.equal(env.selection:toolTarget(), a, 'the remaining selection has a different tool target')
  expect.equal(pointer.session, session, 'retiring the group gizmo does not end the drag')
  env:point(pointer, from + x * 0.1, true)
  near(facing.position(left.pose), vector.pack(-0.55, 0, -1), 'the drag continues along its original track')
  near(facing.position(right.pose), vector.pack(0.7, 0, -1), 'the hidden member stops moving')
  env:point(pointer, from + x * 0.1, false)
  expect.falsy(session.live, 'release commits the surviving drag')
  env:close()
end)

return test
