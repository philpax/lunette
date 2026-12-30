-- Covers the chords that start a keyboard manipulation and the keys inside it: Super+G, Super+R, and Super+S start a
-- session that holds key routing on the selected panel, or on the panel under the mouse cursor when nothing is
-- selected, with the mouse attached; mouse motion drives it; X, Y, and Z constrain it to an axis, switch axes, and
-- clear the constraint, and Shift with one to a plane, each declaring its subspace; Enter and the primary button
-- commit it into the history, and Escape and the secondary button cancel it and return the panel.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local near, position = fixture.near, fixture.position

-- A panel one metre ahead, turned so that its own axes differ from the workspace frame's.
local TURNED = lovr.math.newMat4():translate(0, 0, -1):rotate(0.4, 0, 1, 0)

-- Expects two directions to be parallel, as the basis of a session's subspace is up to sign.
local function parallel(actual: vector, wanted: vector, context: string): ()
  near(vector.cross(actual, wanted), vector.zero, context)
end

local function axisOf(pose: Mat4, x: number, y: number, z: number): vector
  local dx, dy, dz = facing.orientation(pose):mul(x, y, z, 0)
  return vector.normalize(vector.pack(dx, dy, dz))
end

test('each chord starts its operation on the selected panel with the mouse attached and key routing held', function()
  local env = fixture.new()
  local panel = env:window(1)
  local mouse = env:mouse()
  env:point(mouse, vector.pack(2, 0, -1))
  env:select(panel)
  for _, key in { 'g', 'r', 's' } :: { KeyCode } do
    env:chord(key)
    local session = assert(fixture.sessionOf(env, panel), `Super+{string.upper(key)} starts a session`)
    expect.truthy(session.keyRouting, 'which holds key routing')
    expect.equal(session.interactors[1], mouse, 'with the mouse attached')
    expect.equal(session.kind, 'mouse', "so the mouse's precision and increment modifiers apply")
    env:press { 'escape' }
    expect.falsy(session.live, 'Escape cancels it')
  end
  env:close()
end)

test('with nothing selected a chord acts on the panel under the cursor', function()
  local env = fixture.new()
  local left = env:window(1, lovr.math.newMat4():translate(-0.5, 0, -1))
  local right = env:window(2, lovr.math.newMat4():translate(0.5, 0, -1))
  local mouse = env:mouse()
  env:point(mouse, vector.pack(0.5, 0, -1))
  env:chord 'g'
  expect.equal(fixture.sessionOf(env, left), nil, 'the panel away from the cursor stays put')
  local session = assert(fixture.sessionOf(env, right), 'the panel under the cursor moves')
  env:press { 'escape' }
  expect.falsy(session.live)
  env:close()
end)

test('without a mouse the keyboard alone drives a manipulation of the selected panel', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  env:chord 'g'
  local session = assert(fixture.sessionOf(env, panel), 'a session starts without a mouse')
  expect.equal(#session.interactors, 0, 'with no interactor')
  expect.truthy(session.keyRouting, 'and with key routing')
  env:type 'x0.2'
  env:press { 'return' }
  near(position(panel.pose), vector.pack(0.2, 0, -1), 'typed values place it')
  env:close()
end)

test('mouse motion moves the panel, an axis key keeps the travel along that axis, and again along the frame', function()
  local env = fixture.new()
  local panel = env:window(1, TURNED)
  env:select(panel)
  local mouse = env:mouse()
  env:point(mouse, vector.pack(0, 0, -1))
  env:chord 'g'
  local session = assert(fixture.sessionOf(env, panel))
  env:point(mouse, vector.pack(0, 0, -1))
  env:point(mouse, vector.pack(0.1, 0.05, -1))
  near(position(panel.pose), vector.pack(0.1, 0.05, -1), 'the panel follows the cursor across the view plane')
  env:press { 'y' }
  local own = axisOf(TURNED, 0, 1, 0)
  local moved = position(panel.pose) - vector.pack(0, 0, -1)
  near(vector.cross(moved, own), vector.zero, "Y keeps the travel along the panel's y axis")
  expect.equal(#session.subspace.translation, 1, 'and the subspace leaves that one direction free')
  parallel(session.subspace.translation[1], own, 'its axis')
  expect.equal(#session.subspace.rotation, 0, 'and no turn')
  env:press { 'x' }
  parallel(session.subspace.translation[1], axisOf(TURNED, 1, 0, 0), "X switches to the panel's x axis")
  env:press { 'x' }
  parallel(session.subspace.translation[1], vector.pack(1, 0, 0), "X again switches to the workspace frame's x axis")
  moved = position(panel.pose) - vector.pack(0, 0, -1)
  expect.near(moved.y, 0, 1e-5, "the panel keeps only the travel along the frame's x")
  expect.near(moved.z, 0, 1e-5)
  expect.truthy(moved.x > 0.09, 'which is most of it')
  env:press { 'x' }
  expect.equal(#session.subspace.translation, 3, 'a third X clears the constraint')
  near(position(panel.pose), vector.pack(0.1, 0.05, -1), 'so the panel follows the cursor across the view plane again')
  env:press { 'lshift', 'z' }
  expect.equal(#session.subspace.translation, 2, 'Shift+Z leaves the plane that excludes z free')
  local normal = vector.cross(session.subspace.translation[1], session.subspace.translation[2])
  parallel(normal, axisOf(TURNED, 0, 0, 1), "the panel's own plane")
  env:press { 'return' }
  expect.falsy(session.live, 'Enter commits')
  expect.equal(#env.history:view().entries, 1, 'and the move enters the history')
  env:close()
end)

test('a rotation turns about the view axis or the constrained axis, and a scale ignores axis keys', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  local mouse = env:mouse()
  env:point(mouse, vector.pack(0.1, 0, -1))
  env:chord 'r'
  env:point(mouse, vector.pack(0.1, 0, -1))
  env:point(mouse, vector.pack(0, 0.1, -1))
  local twist = facing.twist(lovr.math.newMat4(), panel.pose, vector.pack(0, 0, 1))
  expect.near(twist, math.pi / 2, 1e-4, 'a quarter sweep about the centre turns the panel a quarter turn')
  env:press { 'lshift', 'z' }
  local session = assert(fixture.sessionOf(env, panel))
  parallel(session.subspace.rotation[1], vector.pack(0, 0, 1), 'a plane constrains the turn to the axis it excludes')
  expect.equal(#session.subspace.translation, 0, 'and fixes the position')
  env:press { 'escape' }
  near(axisOf(panel.pose, 1, 0, 0), vector.pack(1, 0, 0), 'Escape returns the turn')
  env:chord 's'
  local scaling = assert(fixture.sessionOf(env, panel))
  env:point(mouse, vector.pack(0, 0.1, -1))
  env:point(mouse, vector.pack(0, 0.2, -1))
  expect.near(panel.width, 1.6, 1e-4, 'twice as far from the centre doubles the width')
  env:press { 'x' }
  expect.equal(#scaling.subspace.translation, 0, 'X does not constrain a scale')
  expect.near(panel.width, 1.6, 1e-4, 'and leaves it as it was')
  env:press { 'return' }
  expect.near(panel.width, 1.6, 1e-4, 'Enter keeps the scale')
  env:close()
end)

test('the primary button commits and the secondary button cancels, once each was pressed during the session', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  local mouse = env:mouse()
  env:point(mouse, vector.pack(0, 0, -1), { left = true })
  env:chord 'g'
  local held = assert(fixture.sessionOf(env, panel))
  env:point(mouse, vector.pack(0, 0, -1), { left = true })
  env:point(mouse, vector.pack(0.1, 0, -1), { left = true })
  expect.truthy(held.live, 'a button held from before the session does not commit it')
  env:point(mouse, vector.pack(0.1, 0, -1))
  env:point(mouse, vector.pack(0.1, 0, -1), { left = true })
  expect.falsy(held.live, 'a press of the primary button commits')
  near(position(panel.pose), vector.pack(0.1, 0, -1), 'and keeps the move')
  expect.equal(#env.history:view().entries, 1, 'which enters the history')
  env:point(mouse, vector.pack(0.1, 0, -1))
  env:chord 'g'
  local cancelled = assert(fixture.sessionOf(env, panel))
  env:point(mouse, vector.pack(0.1, 0, -1))
  env:point(mouse, vector.pack(0.3, 0, -1))
  env:point(mouse, vector.pack(0.3, 0, -1), { right = true })
  expect.falsy(cancelled.live, 'a press of the secondary button cancels')
  near(position(panel.pose), vector.pack(0.1, 0, -1), 'and returns the panel to where it started')
  expect.equal(#env.history:view().entries, 1, 'without a history entry')
  env:close()
end)

test('modal chords translate, rotate, and scale the group instead of the hovered panel', function()
  local env = fixture.new()
  local left = env:window(1, lovr.math.newMat4():translate(-0.5, 0, -1):rotate(0.4, 0, 1, 0))
  local right = env:window(2, lovr.math.newMat4():translate(0.5, 0, -1):rotate(-0.4, 0, 1, 0))
  local other = env:window(3, lovr.math.newMat4():translate(0, 0.8, -1))
  local mouse = env:mouse()
  env:point(mouse, position(other.pose))
  local a, b = env:target(left), env:target(right)
  assert(env.selection:replace { a, b })
  local group = assert(env.selection:toolTarget())

  env:chord 'g'
  local moved = assert(fixture.sessionOf(env, left))
  expect.equal(moved.target, group, 'the chord starts on the tool target')
  expect.equal(fixture.sessionOf(env, right), moved, 'both panels share the session')
  expect.equal(fixture.sessionOf(env, other), nil, 'the hovered panel has no session')
  env:type 'x0.2'
  env:press { 'return' }
  near(position(left.pose), vector.pack(-0.3, 0, -1), 'the left panel moves along workspace x')
  near(position(right.pose), vector.pack(0.7, 0, -1), 'the right panel moves by the same amount')

  env:chord 'r'
  env:type 'z90'
  env:press { 'return' }
  near(position(left.pose), vector.pack(0.2, -0.5, -1), 'rotation orbits the left panel about the group centre')
  near(position(right.pose), vector.pack(0.2, 0.5, -1), 'rotation orbits the right panel about the same centre')

  env:chord 's'
  env:type '2'
  near(position(left.pose), vector.pack(0.2, -1, -1), 'scale doubles the left offset from the group centre')
  near(position(right.pose), vector.pack(0.2, 1, -1), 'scale doubles the right offset too')
  expect.near(left.width, 1.6, 1e-4, 'the left panel doubles in width')
  expect.near(right.width, 1.6, 1e-4, 'the right panel doubles in width')
  env:press { 'escape' }
  near(position(left.pose), vector.pack(0.2, -0.5, -1), 'Escape restores the left offset')
  near(position(right.pose), vector.pack(0.2, 0.5, -1), 'Escape restores the right offset')
  expect.near(left.width, 0.8, 1e-4, 'Escape restores the left width')
  expect.near(right.width, 0.8, 1e-4, 'Escape restores the right width')
  near(position(other.pose), vector.pack(0, 0.8, -1), 'the hovered panel does not move')
  env:close()
end)

test('empty-space chords move every eligible panel and rotate and scale about the head', function()
  local env = fixture.new()
  local a = env:window(1, lovr.math.newMat4():translate(0.5, 0, -1))
  local b = env:window(2, lovr.math.newMat4():translate(-0.5, 0, -2))
  local locked = env:window(3, lovr.math.newMat4():translate(0, 0, -1))
  locked.transformLocked = true
  local mouse = env:mouse()
  env:point(mouse, vector.pack(3, 0, -1))

  env:chord 'g'
  local session = assert(fixture.sessionOf(env, a), 'empty space starts a session without selection')
  expect.equal(fixture.sessionOf(env, b), session, 'both panels share a session')
  expect.equal(fixture.sessionOf(env, locked), nil, 'the locked panel does not join')
  env:type 'x0.5'
  env:press { 'return' }
  near(position(a.pose), vector.pack(1, 0, -1), 'the first panel moves by half a metre')
  near(position(b.pose), vector.pack(0, 0, -2), 'the second panel moves by half a metre')

  env:chord 'r'
  env:type 'y90'
  env:press { 'return' }
  near(position(a.pose), vector.pack(-1, 0, -1), 'the first panel orbits the head')
  near(position(b.pose), vector.pack(-2, 0, 0), 'the second panel orbits the head')

  env:chord 's'
  env:type '2'
  env:press { 'return' }
  near(position(a.pose), vector.pack(-2, 0, -2), 'scale doubles the first distance from the head')
  near(position(b.pose), vector.pack(-4, 0, 0), 'scale doubles the second distance from the head')
  expect.near(a.width, 1.6, 1e-4, 'scale doubles the panel width')
  near(position(locked.pose), vector.pack(0, 0, -1), 'the locked panel stays in place')
  expect.equal(#env.selection:targets(), 0, 'the transient group never selects panels')
  expect.equal(#env.history:view().entries, 3, 'each operation records one history entry')
  env:close()
end)

test('mouse travel drives an empty-space scale about the head with only one panel', function()
  local env = fixture.new()
  local a = env:window(1)
  local mouse = env:mouse()
  env:point(mouse, vector.pack(0.5, 0, -1))
  env:chord 's'
  assert(fixture.sessionOf(env, a), 'one panel can scale about the head')
  env:point(mouse, vector.pack(0.5, 0, -1))
  env:point(mouse, vector.pack(1, 0, -1))
  near(position(a.pose), vector.pack(0, 0, -2), 'twice the cursor offset doubles the distance from the head')
  expect.near(a.width, 1.6, 1e-4, 'the width also doubles')
  env:press { 'escape' }
  near(position(a.pose), vector.pack(0, 0, -1), 'Escape restores the panel')
  env:close()
end)

return test
