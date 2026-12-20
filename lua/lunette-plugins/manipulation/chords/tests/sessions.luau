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
  env:chord 'g'
  expect.equal(fixture.sessionOf(env, panel), nil, 'with nothing selected and nothing hovered nothing starts')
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

return test
