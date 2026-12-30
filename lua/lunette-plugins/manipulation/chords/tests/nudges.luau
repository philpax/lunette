-- Covers the nudges: with a selection, Super and an arrow key move the selected panel by one increment within its own
-- plane, and Super and Page Up or Page Down move it in depth; consecutive nudges extend one coalescing session that
-- commits after the coalescing interval as one history entry; a nudge is an exact proposal, which alignment snapping
-- leaves alone; a held chord nudges again with each repeat, and its burst stays one session until the key's release
-- even where the first repeat comes after the interval; and without a selection the chords reach the focused route.
local testing = require '@testing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local near, position = fixture.near, fixture.position

-- A panel one metre ahead, turned so that its own axes differ from the workspace frame's.
local TURNED = lovr.math.newMat4():translate(0, 0, -1):rotate(0.4, 0, 1, 0)

local function axisOf(pose: Mat4, x: number, y: number, z: number): vector
  local dx, dy, dz = pose:mul(x, y, z, 0)
  return vector.normalize(vector.pack(dx, dy, dz))
end

test('each nudge moves the selected panel one increment along its own axes, and a burst is one entry', function()
  local env = fixture.new { config = { nudge = 0.02 } }
  local panel = env:window(1, TURNED)
  env:select(panel)
  local start = vector.pack(0, 0, -1)
  local right, up, front = axisOf(TURNED, 1, 0, 0), axisOf(TURNED, 0, 1, 0), axisOf(TURNED, 0, 0, 1)
  local cases: { { any } } = {
    { 'right', right },
    { 'right', right * 2 },
    { 'left', right },
    { 'up', right + up },
    { 'down', right },
    { 'pageup', right - front },
    { 'pagedown', right },
  }
  local session = nil
  for _, case in cases do
    local key, offset = case[1] :: KeyCode, case[2] :: vector
    env:chord(key)
    near(position(panel.pose), start + offset * 0.02, `Super+{key} nudges the panel along its own axes`)
    local live = assert(fixture.sessionOf(env, panel), 'through a live session')
    session = session or live
    expect.equal(live, session, 'which every nudge of the burst extends')
  end
  expect.equal(#env.history:view().entries, 0, 'the burst records nothing while it lasts')
  env.session:update(0.6)
  expect.falsy(assert(session).live, 'the session commits once the coalescing interval passes')
  expect.equal(#env.history:view().entries, 1, 'as one history entry')
  expect.equal(env.history:undo().kind, 'applied', 'which one undo reverts')
  near(position(panel.pose), start, 'to where the burst started')
  env:chord 'up'
  local next = assert(fixture.sessionOf(env, panel), 'a nudge after the commit starts a new session')
  expect.truthy(next ~= session)
  env.session:update(0.6)
  expect.equal(#env.history:view().entries, 1, 'whose entry replaces the undone one')
  env:close()
end)

test('a nudge is exact, so alignment snapping leaves it alone, and its repeat nudges again', function()
  local env = fixture.new { entries = { 'desktop/snapping' } }
  local panel = env:window(1)
  -- A neighbour whose left edge lies a centimetre and a half right of the panel's right edge, so each nudge ends
  -- within snapping reach of it.
  env:window(2, lovr.math.newMat4():translate(0.815, 0, -1))
  env:select(panel)
  env:chord 'right'
  near(position(panel.pose), vector.pack(0.01, 0, -1), 'a nudge stops short of the snap')
  env.native.events.held.lgui = true
  env.native.events.held.right = true
  lovr.keypressed('right', 0, false)
  lovr.keypressed('right', 0, true)
  env.native.events.held.lgui = nil
  env.native.events.held.right = nil
  lovr.keyreleased('right', 0)
  env.session:update(0.016)
  near(position(panel.pose), vector.pack(0.03, 0, -1), 'and the next one and its repeat pass it')
  env:close()
end)

test("a held nudge chord repeats, and its burst stays one session until the key's release", function()
  local env = fixture.new { config = { nudge = 0.01 } }
  local panel = env:window(1)
  env:select(panel)
  env.native.events.held.lgui = true
  env.native.events.held.right = true
  lovr.keypressed('lgui', 0, false)
  lovr.keypressed('right', 0, false)
  env.session:update(0.016)
  local session = assert(fixture.sessionOf(env, panel), 'the press nudges through a session')
  -- The host's repeat delay can outlast the coalescing interval.
  env.session:update(0.6)
  expect.truthy(session.live, 'which stays open while the key is held')
  for _ = 1, 3 do
    lovr.keypressed('right', 0, true)
    env.session:update(0.03)
  end
  near(position(panel.pose), vector.pack(0.04, 0, -1), 'each repeat nudges again')
  expect.equal(fixture.sessionOf(env, panel), session, 'within the same session')
  env.native.events.held.right = nil
  env.native.events.held.lgui = nil
  lovr.keyreleased('right', 0)
  lovr.keyreleased('lgui', 0)
  env.session:update(0.016)
  env.session:update(0.4)
  expect.truthy(session.live, 'the release starts the coalescing interval')
  env.session:update(0.2)
  expect.falsy(session.live, 'which then commits the burst')
  expect.equal(#env.history:view().entries, 1, 'as one history entry')
  env:close()
end)

test('a held group nudge extends the same session after a member hides', function()
  local env = fixture.new { config = { nudge = 0.02 } }
  local left = env:window(1, lovr.math.newMat4(TURNED):translate(-0.5, 0, 0))
  local right = env:window(2, lovr.math.newMat4():translate(0.5, 0, -1))
  local before = position(left.pose)
  local a, b = env:target(left), env:target(right)
  assert(env.selection:replace { a, b })

  env.native.events.held.lgui = true
  env.native.events.held.right = true
  lovr.keypressed('lgui', 0, false)
  lovr.keypressed('right', 0, false)
  env.session:update(0.016)
  local session = assert(env.service:sessionOf(a))
  expect.equal(session.target, env.selection:toolTarget(), 'the nudge starts on the tool target')
  expect.equal(env.service:sessionOf(b), session, 'both panels share the burst')
  near(position(left.pose), before + vector.pack(0.02, 0, 0), 'the left panel nudges along workspace x')
  near(position(right.pose), vector.pack(0.52, 0, -1), 'the right panel moves with it')

  right:setHidden(env.owner, true)
  env.session:update(0.6)
  expect.equal(env.selection:toolTarget(), a, 'the tool target changes to the remaining member')
  lovr.keypressed('right', 0, true)
  env.session:update(0.016)
  expect.equal(env.service:sessionOf(a), session, 'the repeat extends the original burst')
  near(position(left.pose), before + vector.pack(0.04, 0, 0), 'the repeat keeps the original workspace axis')
  near(position(right.pose), vector.pack(0.52, 0, -1), 'the hidden panel no longer moves')

  env.native.events.held.right = nil
  env.native.events.held.lgui = nil
  lovr.keyreleased('right', 0)
  lovr.keyreleased('lgui', 0)
  env.session:update(0.6)
  expect.falsy(session.live, 'the release lets the burst commit')
  expect.equal(#env.history:view().entries, 1, 'one history entry covers the burst')
  env:close()
end)

test('explicitly removing a visible member starts a nudge on the remaining selection', function()
  local env = fixture.new { config = { nudge = 0.02 } }
  local left = env:window(1, lovr.math.newMat4():translate(-0.5, 0, -1))
  local right = env:window(2, lovr.math.newMat4():translate(0.5, 0, -1))
  local a, b = env:target(left), env:target(right)
  assert(env.selection:replace { a, b })
  env:chord 'right'
  local group = assert(env.service:sessionOf(a))

  assert(env.selection:remove(b))
  env:chord 'right'
  expect.falsy(group.live, 'the old group burst commits')
  local single = assert(env.service:sessionOf(a))
  expect.equal(single.target, a, 'a new burst nudges only the remaining member')
  near(position(left.pose), vector.pack(-0.46, 0, -1), 'the remaining member moves again')
  near(position(right.pose), vector.pack(0.52, 0, -1), 'the deselected member does not move again')
  env:close()
end)

test('without a selection the nudge chords do nothing and reach the focused route', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:chord 'right'
  near(position(panel.pose), vector.pack(0, 0, -1), 'the panel stays put')
  expect.equal(fixture.sessionOf(env, panel), nil, 'without a session')
  expect.truthy(table.find(env.delivered, 'right'), 'and the chord reaches the focused route')
  env:close()
end)

return test
